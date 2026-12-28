#!/usr/bin/env bash
# Offline checks for the Cloud Custodian backstop. Installs and pulls nothing.
# Set CUSTODIAN_PYTHON to a Python that has c7n to run the filter test (s9).
# Manifests are compared in jq: yq's own == is unreliable for lists and maps.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../../.."

readonly APP=components/declarations/custodian/custodian.yaml
readonly DIR=components/custodian
readonly IMAGE='cloudcustodian/c7n@sha256:44cb9106961e57363b190be0bb6a07010a08f9e8a192ecc3273c5d58e7fcc131'
readonly ROLE='arn:aws:iam::218691292270:role/sedemo-primary-irsa-role-custodian'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/policy"
chmod 755 "$tmp/policy"

n_ok=0 n_fail=0 n_skip=0
ok()   { printf 'ok: %s\n' "$1"; n_ok=$((n_ok + 1)); }
fail() { printf 'FAIL: %s\n' "$1"; n_fail=$((n_fail + 1)); }
skip() { printf 'SKIPPED: %s\n' "$1"; n_skip=$((n_skip + 1)); }

# check <label> <json> <jq filter> [jq args...]
check() {
  local label=$1 json=$2 filter=$3
  shift 3
  if jq -e "$@" "$filter" <<<"$json" >/dev/null 2>&1; then ok "$label"; else fail "$label"; fi
}

# equal <label> <expected> <actual>
equal() {
  if [[ "$2" == "$3" ]]; then
    ok "$1"
  else
    fail "$1 (expected: $2; got: $3)"
  fi
}

# Prints the file as JSON, or null when it is missing or not YAML.
json() { yq -o=json '.' "$1" 2>/dev/null || printf 'null\n'; }

# Prints all documents of the given files as one JSON list.
all_json() { yq ea -o=json '[.]' "$@" 2>/dev/null || printf 'null\n'; }

app=$(json "$APP")
sa=$(json "$DIR/serviceaccount.yaml")
ns=$(json "$DIR/namespace.yaml")
cm=$(json "$DIR/configmap.yaml")
cj=$(json "$DIR/cronjob.yaml")

# s1 Application
check 's1 Application identity and project' "$app" \
  '.kind == "Application" and .metadata.name == "custodian" and .metadata.namespace == "argocd" and .spec.project == "components"'
check 's1 Application source' "$app" \
  '.spec.source == {"repoURL":"https://github.com/akuity/sedemo-platform.git","targetRevision":"main","path":"components/custodian"}'
check 's1 Application destination is sedemo-primary' "$app" \
  '.spec.destination == {"name":"sedemo-primary","namespace":"custodian"}'
check 's1 Application syncs automatically' "$app" \
  '.spec.syncPolicy.automated == {"enabled":true,"prune":true,"selfHeal":true}'

# s2 nothing but the Application reaches the control plane
check 's2 only an Application under components/declarations/custodian' \
  "$(all_json components/declarations/custodian/*.yaml)" 'map(.kind) == ["Application"]'
check 's2 the four workload kinds in components/custodian' \
  "$(all_json "$DIR"/*.yaml)" '(map(.kind) | sort) == ["ConfigMap","CronJob","Namespace","ServiceAccount"]'
declarations=()
while IFS= read -r f; do declarations+=("$f"); done \
  < <(find components/declarations -type f \( -name '*.yaml' -o -name '*.yml' -o -name '*.json' \) | sort)
check 's2 no custodian workload manifest anywhere under components/declarations' \
  "$(all_json "${declarations[@]}")" \
  'type == "array" and ([.[] | select(type == "object")
    | select(.kind | IN("Namespace","ServiceAccount","ConfigMap","CronJob"))
    | select(.metadata.name == "custodian" or .metadata.namespace == "custodian")] == [])'

# s3 identity
check 's3 Namespace custodian' "$ns" '.kind == "Namespace" and .metadata.name == "custodian"'
# shellcheck disable=SC2016 # $role is a jq variable
check 's3 ServiceAccount carries the role' "$sa" \
  '.kind == "ServiceAccount" and .metadata.name == "custodian" and .metadata.namespace == "custodian"
   and .metadata.annotations["eks.amazonaws.com/role-arn"] == $role' --arg role "$ROLE"
check 's3 the pod uses the ServiceAccount' "$cj" \
  '.metadata.namespace == "custodian" and .spec.jobTemplate.spec.template.spec.serviceAccountName == "custodian"'

# s4 policy
check 's4 ConfigMap identity and keys' "$cm" \
  '.metadata.name == "custodian-policy" and .metadata.namespace == "custodian"
   and (.data | keys) == ["policy.yaml","report.py","run.sh"]'
for key in policy.yaml run.sh report.py; do
  jq -j --arg k "$key" '.data[$k] // ""' <<<"$cm" >"$tmp/policy/$key"
done
check 's4 policy selects only running demo VMs up 3 hours or more, and only stops' \
  "$(json "$tmp/policy/policy.yaml")" \
  '. == {"policies":[{"name":"demo-vm-backstop","resource":"aws.ec2",
     "filters":[{"State.Name":"running"},{"tag:demo":"deploy-anywhere-vm"},
                {"type":"instance-uptime","op":"ge","days":0.125}],
     "actions":["stop"]}]}'

# s5 schedule and limits
check 's5 daily at 05:17 UTC' "$cj" \
  '.kind == "CronJob" and .metadata.name == "custodian" and .spec.schedule == "17 5 * * *" and .spec.timeZone == "Etc/UTC"'
check 's5 runs never overlap' "$cj" '.spec.concurrencyPolicy == "Forbid"'
check 's5 history limits' "$cj" '.spec.successfulJobsHistoryLimit == 3 and .spec.failedJobsHistoryLimit == 3'
check 's5 ends within 10 minutes, no retry' "$cj" \
  '.spec.jobTemplate.spec | .activeDeadlineSeconds == 600 and .backoffLimit == 0 and .template.spec.restartPolicy == "Never"'

# s6 image and dry run
pod=$(jq '.spec.jobTemplate.spec.template.spec' <<<"$cj")
check 's6 one container, no init containers' "$pod" \
  '(.containers | map(.name)) == ["custodian"] and (has("initContainers") | not)'
# shellcheck disable=SC2016 # $image is a jq variable
check 's6 image pinned by digest' "$pod" '.containers[0].image == $image' --arg image "$IMAGE"
check 's6 args are exactly --dryrun' "$pod" '.containers[0].args == ["--dryrun"]'
check 's6 command runs run.sh' "$pod" '.containers[0].command == ["/bin/sh","/policy/run.sh"]'
# shellcheck disable=SC2016 # literal "$@"
equal 's6 run.sh passes its arguments to one custodian run' 1 \
  "$(grep -c '^custodian run "\$@"' "$tmp/policy/run.sh" || true)"

# s7 lockdown
check 's7 pod security context' "$pod" \
  '.securityContext == {"runAsNonRoot":true,"runAsUser":1001,"runAsGroup":1001,"fsGroup":1001,"seccompProfile":{"type":"RuntimeDefault"}}'
check 's7 container security context' "$pod" \
  '.containers[0].securityContext == {"allowPrivilegeEscalation":false,"readOnlyRootFilesystem":true,"capabilities":{"drop":["ALL"]}}'
check 's7 mounts: /policy read-only, /tmp writable' "$pod" \
  '(.containers[0].volumeMounts | map({mountPath, readOnly: (.readOnly // false)}) | sort_by(.mountPath))
   == [{"mountPath":"/policy","readOnly":true},{"mountPath":"/tmp","readOnly":false}]'
# shellcheck disable=SC2016 # $m is a jq variable
check 's7 volumes: ConfigMap at /policy, emptyDir at /tmp' "$pod" \
  '(.containers[0].volumeMounts | map({key: .mountPath, value: .name}) | from_entries) as $m
   | (.volumes | length) == 2
   and any(.volumes[]; .name == $m["/policy"] and .configMap.name == "custodian-policy")
   and any(.volumes[]; .name == $m["/tmp"] and has("emptyDir"))'
check 's7 environment' "$pod" \
  '(.containers[0].env | map({key: .name, value}) | from_entries) == {"HOME":"/tmp","AWS_DEFAULT_REGION":"us-west-2"}'
check 's7 resources' "$pod" \
  '.containers[0].resources == {"requests":{"cpu":"50m","memory":"128Mi"},"limits":{"memory":"512Mi"}}'

# s8 report script
cat >"$tmp/two.json" <<'JSON'
[{"InstanceId": "i-0aaa", "Tags": [{"Key": "demo", "Value": "deploy-anywhere-vm"}, {"Key": "Name", "Value": "deploy-anywhere-vm-dev"}]},
 {"InstanceId": "i-0bbb", "Tags": [{"Key": "demo", "Value": "deploy-anywhere-vm"}]}]
JSON
printf '[]\n' >"$tmp/empty.json"
report() { python3 "$tmp/policy/report.py" "$1" 2>&1 || printf 'exit %s\n' "$?"; }
equal 's8 report names each matched instance' \
  $'MATCHED i-0aaa deploy-anywhere-vm-dev\nMATCHED i-0bbb -' "$(report "$tmp/two.json")"
equal 's8 report on no match' 'MATCHED none' "$(report "$tmp/empty.json")"
equal 's8 report on a missing file exits 0' \
  'MATCHED unknown (no resources.json)' "$(report "$tmp/absent.json")"

# s9 the filters, in real Custodian
PY=${CUSTODIAN_PYTHON:-python3}
if "$PY" -c 'import c7n' >/dev/null 2>&1; then
  equal "s9 Custodian filter test matches ['forgotten']" "['forgotten']" \
    "$("$PY" "$DIR/tests/filter_test.py" "$tmp/policy/policy.yaml" 2>&1 || true)"
else
  skip 's9 Custodian filter test (c7n is not installed; set CUSTODIAN_PYTHON to a Python that has it)'
fi

# s10 the policy, validated by the pinned image
if docker image inspect "$IMAGE" >/dev/null 2>&1; then
  out=$(docker run --rm --pull never --network none --read-only -v "$tmp/policy:/policy:ro" \
    "$IMAGE" validate /policy/policy.yaml 2>&1) || true
  if [[ "$out" == *'Configuration valid'* ]]; then
    ok 's10 image validate: Configuration valid'
  else
    fail "s10 image validate ($out)"
  fi
else
  skip 's10 image validate (image not present locally; nobody pulls)'
fi

printf '%d ok, %d FAIL, %d SKIPPED\n' "$n_ok" "$n_fail" "$n_skip"
((n_fail == 0))
