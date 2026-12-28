#!/usr/bin/env bash
# Structural checks on the deploy-anywhere-vm Kargo manifests that schema validation
# misses: step config keys Kargo rejects at run time, and Stage references to
# vm-render outputs that the task never composes. Requires yq, jq and
# hcl2json.
set -uo pipefail
dir="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok() { echo "ok   - $1"; pass=$((pass + 1)); }
not_ok() { echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; fail=$((fail + 1)); }

# record-audit-event accepts only type, message, actor, data.
bad="$(yq ea '.. | select(has("uses") and .uses == "record-audit-event") | .as + ": " + ([.config | keys | .[] | select(. != "type" and . != "message" and . != "actor" and . != "data")] | join(","))' "$dir"/tasks.yaml "$dir"/stages.yaml | grep -v -e ': $' -e '^---$' || true)"
if [ -z "$bad" ]; then ok "record-audit-event configs use only type/message/actor/data"; else not_ok "record-audit-event configs use only type/message/actor/data" "$bad"; fi

# Every outputs.render.<key> a Stage uses must be composed by vm-render.
composed="$(yq 'select(.metadata.name == "vm-render") | .spec.steps[] | select(.uses == "compose-output") | .config | keys | .[]' "$dir"/tasks.yaml | sort -u)"
used="$(grep -oE 'outputs\.render\??\.[A-Za-z]+' "$dir"/stages.yaml | sed -E 's/.*\.//' | sort -u)"
missing="$(comm -23 <(printf '%s\n' "$used") <(printf '%s\n' "$composed"))"
if [ -z "$missing" ]; then ok "every outputs.render.* used by Stages is composed by vm-render"; else not_ok "every outputs.render.* used by Stages is composed by vm-render" "missing: ${missing//$'\n'/ }"; fi

# The rendered branch carries the image's package manifest, so the SysOps PR
# shows OS package changes for base-image promotions.
# Capture first: with pipefail, `yq | grep -q` fails when grep exits on an
# early match and yq gets SIGPIPE writing the remaining copy steps.
copy_outs="$(yq 'select(.metadata.name == "vm-render") | .spec.steps[] | select(.uses == "copy") | .config.outPath' "$dir"/tasks.yaml)"
if grep -qx './out/packages.txt' <<<"$copy_outs"; then
  ok "vm-render copies the base image package manifest to the rendered branch"
else
  not_ok "vm-render copies the base image package manifest to the rendered branch"
fi

# The rendered branch also carries the deploy pin as OpenTofu/Terraform tfvars
# (what a Spacelift-style stack would read): vm-render copies each stage's
# template and fills it with hcl-update, before the commit.
render_steps="$(yq 'select(.metadata.name == "vm-render") | .spec.steps[] | .uses + " " + (.config.outPath // .config.path // "")' "$dir"/tasks.yaml)"
hcl_line="$(printf '%s\n' "$render_steps" | grep -n -x 'hcl-update ./out/deploy.auto.tfvars' | cut -d: -f1)"
commit_line="$(printf '%s\n' "$render_steps" | grep -n '^git-commit' | cut -d: -f1)"
if grep -qx 'copy ./out/deploy.auto.tfvars' <<<"$render_steps" \
  && [ -n "$hcl_line" ] && [ -n "$commit_line" ] && [ "$hcl_line" -lt "$commit_line" ]; then
  ok "vm-render copies and fills deploy.auto.tfvars before committing"
else
  not_ok "vm-render copies and fills deploy.auto.tfvars before committing"
fi

# Every key hcl-update sets must already exist in each stage's tfvars
# template, so the rendered file always has the same shape.
tf_keys="$(yq 'select(.metadata.name == "vm-render") | .spec.steps[] | select(.uses == "hcl-update") | .config.updates[].key' "$dir"/tasks.yaml | sort -u)"
missing_tf=""
for stage_dir in "$dir"/../env/*/; do
  stage="$(basename "$stage_dir")"
  f="$stage_dir/deploy.auto.tfvars"
  if [ ! -f "$f" ]; then missing_tf="$missing_tf $stage:(no file)"; continue; fi
  for k in $tf_keys; do
    grep -qE "^${k}[[:space:]]*=" "$f" || missing_tf="$missing_tf $stage:$k"
  done
done
if [ -n "$tf_keys" ] && [ -z "$missing_tf" ]; then ok "every stage tfvars template has every key hcl-update sets"; else not_ok "every stage tfvars template has every key hcl-update sets" "missing:${missing_tf:- (no hcl-update keys)}"; fi

# Every outputs.converge.<key> a Stage uses must be composed by vm-converge.
composed_c="$(yq 'select(.metadata.name == "vm-converge") | .spec.steps[] | select(.uses == "compose-output") | .config | keys | .[]' "$dir"/tasks.yaml | sort -u)"
used_c="$(grep -oE 'outputs\.converge\??\.[A-Za-z]+' "$dir"/stages.yaml | sed -E 's/.*\.//' | sort -u)"
missing_c="$(comm -23 <(printf '%s\n' "$used_c" | sed '/^$/d') <(printf '%s\n' "$composed_c" | sed '/^$/d'))"
if [ -z "$missing_c" ]; then ok "every outputs.converge.* used by Stages is composed by vm-converge"; else not_ok "every outputs.converge.* used by Stages is composed by vm-converge" "missing: ${missing_c//$'\n'/ }"; fi

# --- deploy-anywhere-vm: what must differ from the demo this was copied from ---
# Manifests are read as JSON and compared in jq: yq's own == is unreliable for
# sequences and combined with `and`.
app="$dir/.."
script="$app/scripts/new-freight.sh"
docs() { yq -o=json '.' "$1" | jq -s '.'; }
manifests=("$dir"/*.yaml)
for f in project warehouses tasks stages; do
  [ -f "$dir/$f.yaml" ] || not_ok "kargo/$f.yaml exists"
done
# assert <description> <file> <jq filter over the array of documents>
assert() {
  local out
  if out="$(docs "$2" 2>&1 | jq -e "$3" 2>&1)" && [ "$out" = true ]; then ok "$1"; else not_ok "$1" "$out"; fi
}

# a. Nothing points at the old demo.
old="$(grep -rniE 'vm-demo|proxmox|vmid|team-ada|homelab' --exclude-dir=tests "$dir" "$app/env" 2>&1 || true)"
if [ -d "$app/env" ] && [ -z "$old" ]; then ok "a: no reference to the old demo in kargo/ or env/"; else not_ok "a: no reference to the old demo in kargo/ or env/" "$old"; fi

# b. The Stages, their namespace and their shard.
assert "b: Stages are dev, qa, sit, uat, prod on shard sedemo-primary" "$dir/stages.yaml" '
  [.[] | select(.kind == "Stage")]
  | (map(.metadata.name) | sort) == ["dev","prod","qa","sit","uat"]
    and all(.[]; .spec.shard == "sedemo-primary" and .metadata.namespace == "deploy-anywhere-vm")'

for stage in dev qa sit uat prod; do
  # c. A push without a targetBranch must generate one, for a PR.
  assert "c: $stage pushes and opens PRs only to rendered/deploy-anywhere-vm/$stage" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$stage"'") | .spec.promotionTemplate.spec.steps[]
      | select(.uses == "git-push" or .uses == "git-open-pr")]
    | ([.[].config | select(has("targetBranch")) | .targetBranch] | unique) == ["rendered/deploy-anywhere-vm/'"$stage"'"]
      and all(.[]; .config | has("targetBranch") or .generateTargetBranch == true)'

  # f. and m. The verification args.
  case "$stage" in
    prod) hosts="prod-1.deploy-anywhere-vm.internal:8080 prod-2.deploy-anywhere-vm.internal:8080" ;;
    *) hosts="$stage.deploy-anywhere-vm.internal:8080" ;;
  esac
  assert "f: $stage verifies hosts $hosts" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$stage"'") | .spec.verification.args[] | select(.name == "hosts") | .value] == ["'"$hosts"'"]'
  assert "m: $stage passes no expectedCount" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$stage"'") | .spec.verification.args[].name]
    | length > 0 and index("expectedCount") == null'

  # g. Every key the promotion sets exists in the stage's templates.
  for pair in yaml-update:deploy.yaml hcl-update:deploy.auto.tfvars; do
    step="${pair%%:*}"; name="${pair#*:}"; f="$app/env/$stage/$name"
    case "$name" in *.tfvars) keys="$(hcl2json "$f" 2>/dev/null | jq -c 'keys')" ;; *) keys="$(yq -o=json '.' "$f" 2>/dev/null | jq -c 'keys')" ;; esac
    # shellcheck disable=SC2016 # $have is a jq variable
    HAVE="${keys:-[]}" assert "g: $stage $name has ami_id and every key $step sets" "$dir/tasks.yaml" '
      (env.HAVE | fromjson) as $have
      | [.[] | select(.metadata.name == "vm-render") | .spec.steps[] | select(.uses == "'"$step"'") | .config.updates[].key]
      | if index("ami_id") != null and ($have | index("ami_id")) != null and (. - $have) == [] then true
        else "missing: \(((. + ["ami_id"]) | unique) - $have), set by the step: \(.)" end'
  done
done

# d. What vm-converge dispatches, and how long it waits.
assert "d: vm-converge dispatches aws-converge.yml with stage and platform_ref, waits 120m, uses no http step" "$dir/tasks.yaml" '
  .[] | select(.metadata.name == "vm-converge") | .spec
  | ([.steps[] | select(.uses == "gha-dispatch-workflow") | .config | [.workflowFile, .ref, (.inputs | keys)]]
      == [["aws-converge.yml", "main", ["platform_ref", "stage"]]])
    and ([.steps[] | select(.uses == "gha-wait-for-workflow") | .retry.timeout] == ["120m"])
    and all(.steps[]; .uses != "http")
    and all(.vars[]; .name | test("vmid") | not)'

# e. includePaths are base directories, so aws/images never matches images.
assert "e: base-image Warehouse watches aws/images only" "$dir/warehouses.yaml" '
  [.[] | select(.metadata.name == "base-image") | .spec.subscriptions[].git.includePaths] == [["aws/images"]]'

# g. The AMI is read from the image record and guarded.
assert "g: vm-render reads ami_id from the image record and refuses Freight without it" "$dir/tasks.yaml" '
  .[] | select(.metadata.name == "vm-render") | .spec.steps
  | ([.[] | select(.as == "base") | .config.outputs[] | select(.name == "ami_id") | .fromExpression] == ["ami_id"])
    and ([.[] | select(.uses == "fail") | .if | contains("task.outputs.base.ami_id")] == [true])'

# h. and l. The Freight script, by text only: it is never run here.
if grep -qx 'PROJECT="deploy-anywhere-vm"' "$script" 2>/dev/null \
  && grep -qx 'BAKE_WORKFLOW="aws-bake-base-image.yml"' "$script" \
  && [[ "$(sed -n '2,/^$/p' "$script")" == *"WARNING: app also creates Freight in vm-demo"* ]]; then
  ok "h: new-freight.sh targets this project and bake, and warns about shared Freight"
else
  not_ok "h: new-freight.sh targets this project and bake, and warns about shared Freight"
fi
if [ -f "$script" ] && ! grep -q 'aws-destroy' "$script"; then ok "l: new-freight.sh does not name aws-destroy.yml"; else not_ok "l: new-freight.sh does not name aws-destroy.yml"; fi
for f in "${manifests[@]}"; do
  assert "l: ${f##*/} does not name aws-destroy.yml" "$f" 'length > 0 and ([.. | strings | select(contains("aws-destroy"))] == [])'
done

# j. Every images/ path is under aws/.
bad=""
for f in "${manifests[@]}" "$app"/env/*/*; do
  case "$f" in *.tfvars) json="$(hcl2json "$f" 2>&1)" ;; *) json="$(yq -o=json '.' "$f" 2>&1)" ;; esac
  hits="$(jq -rs '.. | strings | select(gsub("aws/images/"; "") | contains("images/"))' <<<"$json" 2>&1)" || hits="unreadable: $hits"
  [ -z "$hits" ] || bad="$bad${f#"$app"/}: $hits"$'\n'
done
if [ -z "$bad" ]; then ok "j: every images/ path is under aws/"; else not_ok "j: every images/ path is under aws/" "$bad"; fi

# k. Only dev and qa promote automatically, each by plain name, so a Stage
# added later never does.
assert "k: only dev and qa auto-promote, by plain name" "$dir/project.yaml" '
  [.[] | select(.kind == "ProjectConfig") | .spec.promotionPolicies[] | select(.autoPromotionEnabled == true)]
  | (map(.stageSelector.name) | sort) == ["dev","qa"] and all(.[]; (.stageSelector | keys) == ["name"])'

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
