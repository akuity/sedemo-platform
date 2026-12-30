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

# The rendered branch carries the image's package manifest, so its history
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
# docs <file, or directory for all of its manifests>
docs() {
  if [ -d "$1" ]; then set -- "$1"/*.yaml; fi
  yq -o=json '.' "$@" | jq -s '.'
}
manifests=("$dir"/*.yaml)
for f in project warehouses tasks stages; do
  [ -f "$dir/$f.yaml" ] || not_ok "kargo/$f.yaml exists"
done
# assert <description> <file or directory> <jq filter over the array of documents>
assert() {
  local out
  if out="$(docs "$2" 2>&1 | jq -e "$3" 2>&1)" && [ "$out" = true ]; then ok "$1"; else not_ok "$1" "$out"; fi
}

# a. Nothing points at the old demo.
old="$(grep -rniE 'vm-demo|proxmox|vmid|team-ada|homelab' --exclude-dir=tests "$dir" "$app/env" 2>&1 || true)"
if [ -d "$app/env" ] && [ -z "$old" ]; then ok "a: no reference to the old demo in kargo/ or env/"; else not_ok "a: no reference to the old demo in kargo/ or env/" "$old"; fi

# b. and p11. The Stages, their namespace and their shard.
assert "b, p11: Stages are dev, qa, prod-approval, prod-east, prod-west, wake, sleep on shard sedemo-primary" "$dir/stages.yaml" '
  [.[] | select(.kind == "Stage")]
  | (map(.metadata.name) | sort) == ["dev","prod-approval","prod-east","prod-west","qa","sleep","wake"]
    and all(.[]; .spec.shard == "sedemo-primary" and .metadata.namespace == "deploy-anywhere-vm")'

# t. Where Freight comes from. The prods must take it only from prod-approval: any
# other source would let them deploy Freight nobody approved.
sources() {
  assert "t: $1 requests app and base-image from $2" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$1"'") | .spec.requestedFreight[] | [.origin.name, .sources]] | sort
    == [["app", '"$2"'], ["base-image", '"$2"']]'
}
sources dev '{"direct":true}'
sources qa '{"stages":["dev"]}'
sources prod-approval '{"stages":["qa"]}'
# MatchUpstream: a prod deploys the Freight prod-approval holds, which is the Freight
# approved last. The default policy takes the newest, so it can ignore an approval.
sources prod-east '{"stages":["prod-approval"],"autoPromotionOptions":{"selectionPolicy":"MatchUpstream"}}'
sources prod-west '{"stages":["prod-approval"],"autoPromotionOptions":{"selectionPolicy":"MatchUpstream"}}'
assert "t: only the prods set autoPromotionOptions" "$dir/stages.yaml" '
  [.[] | select(.kind == "Stage" and any(.spec.requestedFreight[]; .sources | has("autoPromotionOptions"))) | .metadata.name]
  | sort == ["prod-east","prod-west"]'

# u. One VM per stage, with the short name of the stage, in every place that names it.
envs="$(cd "$app/env" && printf '%s ' */)"
if [ "$envs" = "dev/ prod-east/ prod-west/ qa/ " ]; then ok "u: env/ holds dev, prod-east, prod-west, qa"; else not_ok "u: env/ holds dev, prod-east, prod-west, qa" "$envs"; fi
# shellcheck disable=SC2016 # $s is a jq variable
assert "u: the ingress sends one host per stage to its Service, all under TLS" "$app/ingress/ingress.yaml" '
  ["dev","prod-east","prod-west","qa"] as $s | .[0].spec
  | ([.rules[] | [.host, (.http.paths[] | .path, .backend.service.name, .backend.service.port.number)]] | sort)
      == [$s[] | ["deploy-anywhere-vm-\(.).akpdemoapps.link", "/", ., 80]]
    and ([.tls[].hosts[]] | sort) == [$s[] | "deploy-anywhere-vm-\(.).akpdemoapps.link"]'
assert "u: one ExternalName Service per stage points at its private name" "$app/ingress/services.yaml" '
  ([.[] | [.metadata.name, .spec.type, .spec.externalName, .spec.ports[].targetPort]] | sort)
  == [("dev","prod-east","prod-west","qa") | [., "ExternalName", "\(.).deploy-anywhere-vm.internal.", 8080]]'
# shellcheck disable=SC2016 # ${{ }} is a Kargo expression
assert "u: appLinks is the URL of the stage, with no special case" "$dir/tasks.yaml" '
  [.[] | select(.metadata.name == "vm-converge") | .spec.steps[] | select(.as == "links") | .config.appLinks]
  == ["${{ \u0027https://deploy-anywhere-vm-\u0027 + ctx.stage + \u0027.akpdemoapps.link\u0027 }}"]'

# v. Freight is named by hand, and every tag is wanted.
assert "v: no set-freight-alias step and no expressionFilter" "$dir" '
  [.. | objects | select(.uses == "set-freight-alias" or has("expressionFilter"))] == []'

# c. No step opens a pull request, or waits for one.
assert "c: no Stage or task uses a pull request" "$dir" '
  [.. | objects | select((.uses // "" | test("-pr$|^http$")) or has("generateTargetBranch"))] == []'

for stage in dev qa prod-east prod-west; do
  assert "c: $stage pushes only to rendered/deploy-anywhere-vm/$stage" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$stage"'") | .spec.promotionTemplate.spec.steps[]
      | select(.uses == "git-push") | .config]
    == [{path: "./out", targetBranch: "rendered/deploy-anywhere-vm/'"$stage"'"}]'

  # f. and m. The verification args.
  hosts="$stage.deploy-anywhere-vm.internal:8080"
  assert "f: $stage verifies hosts $hosts" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$stage"'") | .spec.verification.args[] | select(.name == "hosts") | .value] == ["'"$hosts"'"]'
  assert "m: $stage passes no expectedCount" "$dir/stages.yaml" '
    [.[] | select(.metadata.name == "'"$stage"'") | .spec.verification.args[].name]
    | length > 0 and index("expectedCount") == null'

  counts="$(yq '.vm_count' "$app/env/$stage/deploy.yaml") $(hcl2json "$app/env/$stage/deploy.auto.tfvars" | jq '.vm_count')"
  if [ "$counts" = "1 1" ]; then ok "u: $stage has vm_count 1 in both files"; else not_ok "u: $stage has vm_count 1 in both files" "$counts"; fi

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
assert "d: vm-converge dispatches aws-converge.yml with stage and platform_ref, waits 120m with errorThreshold 16, uses no http step" "$dir/tasks.yaml" '
  .[] | select(.metadata.name == "vm-converge") | .spec
  | ([.steps[] | select(.uses == "gha-dispatch-workflow") | .config | [.workflowFile, .ref, (.inputs | keys)]]
      == [["aws-converge.yml", "main", ["platform_ref", "stage"]]])
    and ([.steps[] | select(.uses == "gha-wait-for-workflow") | .retry] == [{timeout: "120m", errorThreshold: 16}])
    and all(.steps[]; .uses != "http")
    and all(.vars[]; .name | test("vmid") | not)'

assert "d: no gha-dispatch-workflow step has a retry, which could start a second run" "$dir" '
  [.. | objects | select(.uses == "gha-dispatch-workflow") | has("retry")]
  | length > 0 and (any | not)'

# e. includePaths are base directories, so aws/images never matches images.
assert "e: base-image Warehouse watches aws/images only" "$dir/warehouses.yaml" '
  [.[] | select(.metadata.name == "base-image") | .spec.subscriptions[].git.includePaths] == [["aws/images"]]'

# g. The AMI is read from the image record and guarded.
assert "g: vm-render reads ami_id from the image record and refuses Freight without it" "$dir/tasks.yaml" '
  .[] | select(.metadata.name == "vm-render") | .spec.steps
  | ([.[] | select(.as == "base") | .config.outputs[] | select(.name == "ami_id") | .fromExpression] == ["ami_id"])
    and ([.[] | select(.uses == "fail" and .as == null) | .if | contains("task.outputs.base.ami_id")] == [true])'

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
  assert "l, p10: ${f##*/} does not name aws-destroy.yml" "$f" 'length > 0 and ([.. | strings | select(contains("aws-destroy"))] == [])'
done

# j. Every images/ path is under aws/.
bad=""
for f in "${manifests[@]}" "$app"/env/*/*; do
  case "$f" in *.tfvars) json="$(hcl2json "$f" 2>&1)" ;; *) json="$(yq -o=json '.' "$f" 2>&1)" ;; esac
  hits="$(jq -rs '.. | strings | select(gsub("aws/images/"; "") | contains("images/"))' <<<"$json" 2>&1)" || hits="unreadable: $hits"
  [ -z "$hits" ] || bad="$bad${f#"$app"/}: $hits"$'\n'
done
if [ -z "$bad" ]; then ok "j: every images/ path is under aws/"; else not_ok "j: every images/ path is under aws/" "$bad"; fi

# k. and p4. The exact policies, each by plain name, so a Stage added later never
# promotes on its own. prod-approval has none: it is the manual gate. Only dev rolls
# back on its own.
assert "k, p4: dev, qa, prod-east, prod-west auto-promote, prod-approval has no policy, only dev rolls back" "$dir/project.yaml" '
  [.[] | select(.kind == "ProjectConfig") | .spec.promotionPolicies[]] | sort_by(.stageSelector.name)
  == [{stageSelector: {name: "dev"}, autoPromotionEnabled: true, autoRollback: {}},
      ({stageSelector: {name: ("prod-east", "prod-west", "qa")}, autoPromotionEnabled: true})]'

# --- p: Stages wake and sleep start and stop the demo, outside the chain ---
# shellcheck disable=SC2016 # ${{ }} is a Kargo expression, $n a jq variable
{
defs='
  def stage($n): .[] | select(.kind == "Stage" and .metadata.name == $n);
  def steps($n): [stage($n) | .spec.promotionTemplate.spec.steps[]];
  def step($n; $uses): steps($n)[] | select(.uses == $uses);
'
assert "p1: Warehouse power watches only the two workflow files on main" "$dir/warehouses.yaml" '
  [.[] | select(.metadata.name == "power") | .spec | [.interval, .subscriptions]]
  == [["5m0s", [{git: {
      repoURL: "https://github.com/akuity/sedemo-vm-infra", branch: "main", discoveryLimit: 1,
      includePaths: [".github/workflows/aws-wake.yml", ".github/workflows/aws-sleep.yml"]}}]]]'
assert "p3: no other Stage requests power, and none has wake or sleep upstream" "$dir/stages.yaml" '
  [.[] | select(.kind == "Stage")]
  | ([.[] | select(any(.spec.requestedFreight[]; .origin.name == "power")) | .metadata.name] | sort) == ["sleep","wake"]
    and ([.[].spec.requestedFreight[].sources.stages[]? | select(. == "wake" or . == "sleep")] == [])'

for stage in wake sleep; do
  assert "p2: $stage requests only Warehouse power, direct" "$dir/stages.yaml" "$defs"'
    [stage("'"$stage"'") | .spec.requestedFreight]
    == [[{origin: {kind: "Warehouse", name: "power"}, sources: {direct: true}}]]'
  assert "p5: $stage has no verification" "$dir/stages.yaml" "$defs"'
    [stage("'"$stage"'") | .spec | has("verification")] == [false]'
  assert "p6, p7: $stage only dispatches a workflow and waits for it" "$dir/stages.yaml" "$defs"'
    [steps("'"$stage"'")[].uses] == ["gha-dispatch-workflow","gha-wait-for-workflow"]'
  assert "p8: $stage dispatches on main, timeout 120, never retried" "$dir/stages.yaml" "$defs"'
    [step("'"$stage"'"; "gha-dispatch-workflow") | [.as, .config.repoURL, .config.ref, .config.timeout, has("retry")]]
    == [["dispatch", "https://github.com/akuity/sedemo-vm-infra", "main", 120, false]]'
  assert "p9: $stage waits up to 120m, errorThreshold 16, for its own run to succeed" "$dir/stages.yaml" "$defs"'
    [step("'"$stage"'"; "gha-wait-for-workflow") | [.retry, .config]]
    == [[{timeout: "120m", errorThreshold: 16}, {
        repoURL: "https://github.com/akuity/sedemo-vm-infra", runID: "${{ outputs.dispatch.runID }}",
        expectedConclusion: "success", pollInterval: "15s"}]]'
  assert "p12: $stage cannot deploy: no task, no converge, no ref" "$dir/stages.yaml" "$defs"'
    [stage("'"$stage"'") | .spec | (any(.. | objects; has("task")))
      or (tojson | test("aws-converge|vm-converge|platform_ref|platformRef|rendered/"))] == [false]'
done
assert "p6: wake dispatches aws-wake.yml with no inputs" "$dir/stages.yaml" "$defs"'
  [step("wake"; "gha-dispatch-workflow") | .config | [.workflowFile, has("inputs")]] == [["aws-wake.yml", false]]'
assert "p7: sleep dispatches aws-sleep.yml with now true" "$dir/stages.yaml" "$defs"'
  [step("sleep"; "gha-dispatch-workflow") | .config | [.workflowFile, .inputs]] == [["aws-sleep.yml", {now: "true"}]]'
tag="$(yq 'select(.metadata.name == "sleep") | .spec.promotionTemplate.spec.steps[] | select(.uses == "gha-dispatch-workflow") | .config.inputs.now | tag' "$dir/stages.yaml" 2>&1)"
if [ "$tag" = '!!str' ]; then ok "p7: sleep sends now as a YAML string"; else not_ok "p7: sleep sends now as a YAML string" "tag: $tag"; fi

# p12. Only a promotion deploys, always with an explicit ref.
assert "p12: only vm-converge dispatches aws-converge.yml, with platform_ref from vars" "$dir" '
  [.[] | [.kind, .metadata.name] as $owner | .. | objects
    | select(.uses == "gha-dispatch-workflow" and (.config.workflowFile | tostring | contains("aws-converge")))
    | [$owner, (.config.inputs // {} | keys), .config.inputs.platform_ref]]
  == [[["PromotionTask", "vm-converge"], ["platform_ref", "stage"], "${{ vars.platformRef }}"]]'
assert "p12: every Stage that runs vm-converge passes a platformRef" "$dir/stages.yaml" '
  [.[] | select(.kind == "Stage") | .metadata.name as $n | .spec.promotionTemplate.spec.steps[]
    | select(.task.name == "vm-converge")
    | {stage: $n, refs: [.vars[]? | select(.name == "platformRef") | .value]}]
  | if length > 0 and all(.[]; .refs | length == 1 and (.[0] | type == "string" and test("\\S"))) then true
    else . end'

# --- w: one approval, then both prods ---
assert "w1: prod-approval has no verification, so a successful promotion is the approval" "$dir/stages.yaml" "$defs"'
  [stage("prod-approval") | .spec | has("verification")] == [false]'
# An exact list, so a step that pushes, deploys or runs a workflow cannot slip in.
# It is also the order that y1 to y4 rely on.
assert "w2: prod-approval only guards, renders, compares, asks, waits and records" "$dir/stages.yaml" "$defs"'
  [steps("prod-approval")[] | [(.uses // .task.name), .as]]
  == [["fail","rejected-freight"], ["vm-render","render"], ["git-clone","infra-prev"], ["vm-release-diff","diff"],
      ["set-metadata","remember-request"], ["jira","change"], ["set-metadata",null], ["jira","change-approved"],
      ["jira","approval"], ["record-audit-event","audit-change-approved"], ["set-metadata","remember-approval"]]'
assert "w3: prod-approval renders as prod-east, to read what prod runs now" "$dir/stages.yaml" "$defs"'
  [steps("prod-approval")[] | select(.as == "render") | .vars] == [[{name: "stage", value: "prod-east"}]]'
assert "w3: the audit of a request names the promoted Stage, not the rendered one" "$dir/tasks.yaml" '
  [.[] | select(.metadata.name == "vm-render") | .spec.steps[] | select(.as == "audit-requested") | .config
    | [.data.stage, (.message | endswith(" to ${{ ctx.stage }}"))]] == [["${{ ctx.stage }}", true]]'
assert "w4: the issue key is the only Freight metadata, on the promoted Freight" "$dir/stages.yaml" "$defs"'
  [steps("prod-approval")[] | select(.uses == "set-metadata") | .config.updates | map(select(.kind != "Stage")) | select(. != [])]
  == [[{kind: "Freight", name: "${{ ctx.targetFreight.name }}", values: {"jira-issue-key": "${{ outputs.change.key }}"}}]]'
assert "w4: prod-approval waits for that issue to be Approved" "$dir/stages.yaml" "$defs"'
  [steps("prod-approval")[] | select(.as == "change-approved") | .config.waitForStatus]
  == [{issueKey: "${{ outputs.change.key }}", expectedStatus: "Approved"}]'
# The text of the issue, link targets included, in reading order.
assert "w5: the issue names both prods and compares the app, the config chart and the base image" "$dir/stages.yaml" "$defs"'
  def r: "outputs.render."; def d: "outputs.diff."; def gh: "https://github.com/akuity/";
  def ex: "${{ \(.) }}"; def q: "\u0027\(.)\u0027";
  def was($k): "((\(r)\($k) ?? \u0027\u0027) != \u0027\u0027 ? \(r)\($k) : \("(none)" | q))" | ex;
  def since($repo; $prev; $new):
    "\(r)\($prev) != \u0027\u0027 ? \(gh + $repo + "/compare/" | q) + \(r)\($prev) + \("..." | q) + \(r)\($new) : \(gh + $repo + "/commit/" | q) + \(r)\($new)";
  def appver: r + "appVersion" | ex; def base: r + "baseTemplate" | ex;
  [steps("prod-approval")[] | select(.as == "change") | .config.createIssue] | .[0]
  | . as $issue | [.adfDescription | .. | objects | select(has("text")) | .text, (.marks[]? | select(.type == "link") | .attrs.href)] as $got
  | [ "Release to prod-east and prod-west",
      "Kargo promotion: ", ("ctx.promotion" | ex),
      "https://kargo.akpdemoapps.link/project/${{ ctx.project }}/promotion/${{ ctx.promotion }}",
      ". Move this issue to Approved to release. prod-east and prod-west then deploy at the same time.",
      "Application", "rollouts-app ", "\(was("prevAppVersion")) -> \(appver)", " (", "source changes",
      ("\(r)appRevision == \u0027\u0027 ? \(gh + "sedemo-monorepo/tree/main/rollouts-app" | q) : (\(since("sedemo-monorepo"; "prevAppRevision"; "appRevision")))" | ex),
      ")", (d + "appLog" | ex),
      "Configuration", "Config chart vm-app/config-chart (", "chart changes",
      (since("sedemo-monorepo"; "prevChartCommit"; "chartCommit") | ex), ")", (d + "chartLog" | ex),
      "Base image", "\(was("prevBaseTemplate")) -> \(base)", ", OS packages: ", (d + "packagesSummary" | ex), " (",
      "image build changes", (since("sedemo-vm-infra"; "prevInfraCommit"; "infraCommit") | ex), ")", (d + "packagesDiff" | ex)
    ] as $want
  | if $got == $want and $issue.projectKey == "CHANGE"
      and $issue.summary == "deploy-anywhere-vm prod-east and prod-west: rollouts-app \(appver) on base \(base)"
    then true else {summary: $issue.summary, unexpected: ($got - $want), missing: ($want - $got)} end'

# --- y: rejected Freight does not go out with an approval of the other kind ---
# The Stage remembers in its metadata what it requested and what was approved. No
# other Stage writes there, and prod-approval writes only its own.
assert "y1: the last request is remembered before its issue is opened, with no issue key yet" "$dir/stages.yaml" "$defs"'
  steps("prod-approval") | map(.as) as $order
  | ($order | index("remember-request")) == ($order | index("change")) - 1
    and (.[$order | index("remember-request")] | del(.as)) == {uses: "set-metadata", config: {updates: [
      {kind: "Stage", name: "${{ ctx.stage }}", values: {
        "requested-by": "${{ ctx.promotion }}", "requested-issue": "",
        "requested-app": "${{ vars.heldApp }}", "requested-app-name": "app ${{ outputs.render.appVersion }}",
        "requested-base-image": "${{ vars.heldBaseImage }}",
        "requested-base-image-name": "base-image ${{ outputs.render.baseTemplate }}"}}]}}'
assert "y2: the issue key is remembered right after the issue is opened, before the wait" "$dir/stages.yaml" "$defs"'
  steps("prod-approval") | (map(.as) | index("change")) as $i
  | [.[$i + 1] | .uses, (.config.updates[] | select(.kind == "Stage")), has("if")]
    == ["set-metadata", {kind: "Stage", name: "${{ ctx.stage }}", values: {"requested-issue": "${{ outputs.change.key }}"}}, false]
    and .[$i + 2].as == "change-approved"'
assert "y3: the approval is remembered last, after the wait, and cannot be skipped" "$dir/stages.yaml" "$defs"'
  steps("prod-approval") | .[-1] == {uses: "set-metadata", as: "remember-approval", retry: {errorThreshold: 3}, config: {updates: [
      {kind: "Stage", name: "${{ ctx.stage }}", values: {
        "approved-app": "${{ vars.heldApp }}", "approved-base-image": "${{ vars.heldBaseImage }}"}}]}}
    and ([.[:-1][] | .config.updates[]?.values | keys[] | select(startswith("approved-"))] == [])'
assert "y4: the guard is the first step, before any clone or Jira call, and nothing softens it" "$dir/stages.yaml" "$defs"'
  steps("prod-approval")[0] | [.uses, .as, keys] == ["fail", "rejected-freight", ["as","config","if","uses","vars"]]'
# An empty identity (kind not held) must stay empty, and reading it must not fail.
assert "y5: held Freight is identified by its artifacts, image digest included" "$dir/stages.yaml" "$defs"'
  "imageFrom(\"ghcr.io/akuity/sedemo-monorepo-rollouts-app\", warehouse(\"app\"))" as $image
  | "commitFrom(\"https://github.com/akuity/sedemo-monorepo\", warehouse(\"app\"))" as $chart
  | "commitFrom(\"https://github.com/akuity/sedemo-vm-infra\", warehouse(\"base-image\"))" as $infra
  | [stage("prod-approval") | .spec.promotionTemplate.spec.vars[] | [.name, .value]]
  == [["heldApp", ("${{ \($image) == nil ? \u0027\u0027 : \($image).Tag + \u0027@\u0027 + \($image).Digest"
        + " + \u0027 chart@\u0027 + (\($chart)?.ID ?? \u0027\u0027) }}")],
      ["heldBaseImage", "${{ \($infra) == nil ? \u0027\u0027 : \u0027infra@\u0027 + \($infra).ID }}"]]'
# s3 holds the condition itself.
assert "y6: rejected means held, requested last and not approved last" "$dir/stages.yaml" "$defs"'
  def rejected($held; $kind): "${{ vars.\($held) != \u0027\u0027 && vars.\($held) == vars.memory?.[\u0027requested-\($kind)\u0027]"
    + " && vars.\($held) != vars.memory?.[\u0027approved-\($kind)\u0027] }}";
  [steps("prod-approval")[0].vars[] | [.name, .value]]
  == [["memory", "${{ stageMetadata(ctx.stage) }}"], ["appRejected", rejected("heldApp"; "app")],
      ["baseImageRejected", rejected("heldBaseImage"; "base-image")],
      ["other", "${{ ctx.targetFreight.origin.name == \u0027app\u0027 ? \u0027base-image\u0027 : \u0027app\u0027 }}"]]'
assert "y7: the guard says what was held back, that nothing is broken, and both ways out" "$dir/stages.yaml" "$defs"'
  def key: "vars.memory[\u0027requested-issue\u0027]"; def other: "${{ vars.other }}";
  steps("prod-approval")[0].config == {message: (
    "prod-approval still holds ${{ vars.memory[\u0027requested-\u0027 + vars.other + \u0027-name\u0027] }}. "
    + "${{ (\(key) ?? \u0027\u0027) != \u0027\u0027 ? \u0027It was requested in \u0027 + \(key)"
    + " + \u0027 and not approved: that promotion did not succeed.\u0027"
    + " : \u0027It was requested earlier and not approved: that promotion stopped before its Jira issue was recorded.\u0027 }} "
    + "This promotion would release it too, so it stopped. Nothing is broken, and no Jira issue was opened. "
    + "To continue, do one of these: (1) to leave it out, promote an approved \(other) Freight to prod-approval; "
    + "(2) to request it again, promote the same \(other) Freight to prod-approval again. "
    + "The Freight of this promotion is remembered and goes with either one.")}'

assert "w9: no step of prod-approval sets continueOnError, so no release passes without its approval" "$dir/stages.yaml" "$defs"'
  steps("prod-approval") | if length > 0 and all(.[]; has("continueOnError") | not) then true
    else map(select(has("continueOnError")) | .as) end'
for stage in prod-east prod-west; do
  # Everything but the names and the comment step is what qa already proved.
  assert "w6: $stage is qa with its own names, plus one Jira comment" "$dir/stages.yaml" "$defs"'
    ([stage("qa") | .spec | del(.requestedFreight)] | .[0]
      | (.verification.args[] | select(.name == "smoke") | .value) = "false"
      | (.promotionTemplate.spec.steps[] | select(.task.name == "vm-converge")) |= . + {as: "converge"}
      | tojson | gsub("\"qa\""; "\"'"$stage"'\"") | gsub("\"qa\\.deploy"; "\"'"$stage"'.deploy")
      | gsub("vm/qa\""; "vm/'"$stage"'\"") | fromjson) as $want
    | [stage("'"$stage"'") | .spec | del(.requestedFreight)] | .[0]
    | (.promotionTemplate.spec.steps | [.[-1] | .uses, .as]) == ["jira", "comment"]
      and (.promotionTemplate.spec.steps |= .[:-1]) == $want'
  # Freight that never had an issue has no key. The step must then be skipped, and
  # must not read a key from metadata that is not there.
  assert "w7: $stage comments on the issue of its Freight, and only when there is one" "$dir/stages.yaml" "$defs"'
    "freightMetadata(ctx.targetFreight.name)?.[\u0027jira-issue-key\u0027] ?? \u0027\u0027" as $key
    | [steps("'"$stage"'")[] | select(.as == "comment") | [.if, .config.commentOnIssue]]
    == [["${{ success() && ((\($key)) != \u0027\u0027) }}", {issueKey: "${{ \($key) }}",
         body: ("Deployed ${{ outputs.render.appVersion }} on base ${{ outputs.render.baseTemplate }} to deploy-anywhere-vm-'"$stage"' and verified."
           + " App: ${{ outputs.converge.appLinks }}. Promotion: ${{ ctx.promotion }}.")}]]'
done

# Kargo skips a step after a failure only when the step has no `if`: any `if`
# replaces that default. So the step that deploys must have none.
assert "w8: no vm-converge step has an if, so it never runs after a failed step" "$dir/stages.yaml" '
  [.[] | .metadata.name as $n | .spec.promotionTemplate.spec.steps[] | select(.task.name == "vm-converge") | [$n, .if]] | sort
  == [["dev",null],["prod-east",null],["prod-west",null],["qa",null]]'
# The same rule for every step that has an `if`: success() comes first, so a
# failed step ends the promotion, and outputs that a failed step never set are
# not read. A skipped step is not a failure, nor is one with continueOnError.
# IF_EXCEPTIONS lists the steps that must run after a failure, each as
# {"kind","object","step","reason"}. There are none.
export IF_EXCEPTIONS='[]'
defs_if='
  def ifs: [.[] | select(.kind == "Stage" or .kind == "PromotionTask")
    | {kind, object: .metadata.name} as $o
    | (if .kind == "Stage" then .spec.promotionTemplate.spec.steps else .spec.steps end)[]?
    | select(has("if")) | $o + {step: (.as // .uses), if: (.if | tostring)}];
  def id: "\(.kind)/\(.object)/\(.step)";
  def form: "^\\$\\{\\{ success\\(\\) && \\((?<cond>.+)\\) \\}\\}$";
  def same($want): . as $got | if $got == $want then true
    else {unexpected: ($got - $want), missing: ($want - $got)} end;
  def conditions:
      [("prod-east", "prod-west") | {id: "Stage/\(.)/comment", cond:
            ("(freightMetadata(ctx.targetFreight.name)?.[\u0027jira-issue-key\u0027] ?? \u0027\u0027) != \u0027\u0027")}]
      + [{id: "Stage/prod-approval/infra-prev", cond:
            ("outputs.render.prevInfraCommit != \u0027\u0027 && "
              + "outputs.render.prevInfraCommit != outputs.render.infraCommit")},
         {id: "Stage/prod-approval/rejected-freight", cond:
            ("vars.memory?.[\u0027requested-by\u0027] != ctx.promotion && (vars.other == \u0027app\u0027 "
              + "? vars.appRejected && !vars.baseImageRejected : vars.baseImageRejected && !vars.appRejected)")},
         {id: "PromotionTask/vm-render/need-app-freight", cond:
            "commitFrom(vars.appRepo, warehouse(\"app\")) == nil"},
         {id: "PromotionTask/vm-render/need-base-image-freight", cond:
            "commitFrom(vars.infraRepo, warehouse(\"base-image\")) == nil"},
         {id: "PromotionTask/vm-render/fail", cond:
            ("(task.outputs.base.template ?? \u0027\u0027) == \u0027\u0027 || "
              + "(task.outputs.base.ami_id ?? \u0027\u0027) == \u0027\u0027")}]
    | sort_by(.id);
'
assert "s1: every if starts with success() &&, so no step runs after a failure" "$dir" "$defs_if"'
  (env.IF_EXCEPTIONS | fromjson) as $exceptions
  | [$exceptions[] | select([.kind, .object, .step, .reason] | all(.[]; type == "string" and test("\\S")) | not)] as $incomplete
  | [ifs[] | select(.if | test(form) | not) | select(id as $id | any($exceptions[]; id == $id) | not)] as $bad
  | if $incomplete == [] and $bad == [] then true else {bad: $bad, incomplete: $incomplete} end'
assert "s2: exactly the seven known steps have an if" "$dir" "$defs_if"'
  [ifs[] | id] | sort | same([conditions[].id])'
assert "s3: the condition after success() is unchanged on each of them" "$dir" "$defs_if"'
  [ifs[] | {id: id, cond: ((.if | capture(form) | .cond) // .if)}] | sort_by(.id) | same([conditions[]])'

# --- x: vm-render on a stage that does not hold both Freight kinds, or is new ---
defs_render="$defs_if"'
  def render: .[] | select(.metadata.name == "vm-render") | .spec.steps;
'
assert "x1: vm-render starts with the two guards, before any git-clone, and nothing softens them" "$dir/tasks.yaml" "$defs_render"'
  render | (.[:2] | map([.uses, .as, keys]))
    == [("need-app-freight", "need-base-image-freight") | ["fail", ., ["as","config","if","uses"]]]
    and .[2].uses == "git-clone"'
# The whole text: a person acts on it. ctx.stage is the stage that person sees;
# vars.stage would name prod-east on prod-approval.
for guard in "app:an app" "base-image:a base-image"; do
  assert "x2: the ${guard%%:*} guard names the stage and says what to do on it" "$dir/tasks.yaml" "$defs_render"'
    "'"${guard%%:*}"'" as $kind | "'"${guard#*:}"' Freight" as $one
    | [render[] | select(.as == "need-\($kind)-freight") | .config.message]
    | same(["${{ ctx.stage }} has no \($kind) Freight yet. Nothing is broken, and this promotion did nothing. "
        + "${{ ctx.stage == \u0027prod-approval\u0027"
        + " ? \u0027To continue, promote \($one) to prod-approval by hand. The Freight of this promotion is remembered and goes with it. No Jira issue was opened.\u0027"
        + " : \u0027Wait: Kargo normally promotes \($kind) Freight to \u0027 + ctx.stage + \u0027 by itself."
        + " If no such promotion appears, promote \($one) to \u0027 + ctx.stage + \u0027 by hand.\u0027"
        + " + (ctx.stage startsWith \u0027prod-\u0027 ? \u0027 It must first be approved in prod-approval.\u0027 : \u0027\u0027) }}"])'
done
# A new branch has no deploy.yaml. The empty template must be there first, or prev
# shows red on every first release. ./out must stay as it is: it is committed.
assert "x3: prev reads the old pin from ./prev, over the empty template, before ./out is cleared" "$dir/tasks.yaml" "$defs_render"'
  render | .[(map(.uses) | rindex("git-clone")) + 1 : (map(.uses) | index("git-clear")) + 1]
  | map([.uses, .config.inPath, .config.outPath, .config.path, .continueOnError])
  | same([["copy", "./platform/apps/deploy-anywhere-vm/env/${{ vars.stage }}/deploy.yaml", "./prev/deploy.yaml", null, null],
      ["copy", "./out", "./prev", null, null],
      ["yaml-parse", null, null, "./prev/deploy.yaml", true],
      ["git-clear", null, null, "./out", null]])'
}

# --- r: the README ---
readme="$app/README.md"
# flat <file>: the text on one line, so a wrapped sentence still matches.
flat() { tr -s '[:space:]' ' ' 2>/dev/null <"$1"; }
# section <heading>: the README lines under "## <heading>", up to the next one.
section() { awk -v h="## $1" '/^## /{on = ($0 == h); next} on' "$readme" 2>/dev/null; }
# items <heading>: how many top-level list items the section has.
items() { section "$1" | grep -cE '^([0-9]+\.|[-*]) ' || true; }
# has <description> <text> <wanted>...: every wanted string is in the text.
has() {
  local desc="$1" text="$2" want lost=""
  shift 2
  for want in "$@"; do [[ "$text" == *"$want"* ]] || lost="$lost$want"$'\n'; done
  if [ -z "$lost" ]; then ok "$desc"; else not_ok "$desc" "missing: $lost"; fi
}
# hasnt <description> <file> <unwanted>...: the file exists and has none of them.
hasnt() {
  local desc="$1" text bad found=""
  text="$(flat "$2" | tr '[:upper:]' '[:lower:]')"
  shift 2
  for bad in "$@"; do
    [[ "$text" != *"$(tr '[:upper:]' '[:lower:]' <<<"$bad")"* ]] || found="$found$bad"$'\n'
  done
  if [ -n "$text" ] && [ -z "$found" ]; then ok "$desc"; else not_ok "$desc" "found: ${found:-no such file}"; fi
}
count() { if [ "$2" = "$3" ]; then ok "$1"; else not_ok "$1" "want $3, got $2"; fi; }

# shellcheck disable=SC2016 # the backticks are Markdown
{
readme_text="$(flat "$readme")"
start_text="$(flat <(section "Start and stop"))"
limits_text="$(flat <(section "Known limits"))"
for short in dev qa prod-east prod-west; do
  has "r1: README shows the $short URL" "$readme_text" "https://deploy-anywhere-vm-$short.akpdemoapps.link"
done
has 'r2: "Start and stop" says to promote wake first' "$start_text" 'Promote `wake` before every demo'
count 'r2: "Start and stop" has eight items' "$(items "Start and stop")" 8
count 'r3: "Known limits" has eleven items' "$(items "Known limits")" 11
count 'r4: "Pre-demo checklist" has three items' "$(items "Pre-demo checklist")" 3
has 'r4: the first check is wake, 15 minutes ahead' \
  "$(section "Pre-demo checklist" | awk '/^([0-9]+\.|[-*]) /{n++} n == 1' | tr -s '[:space:]' ' ')" '`wake`' '15 minutes'
hasnt "r5: README names no cost control that does not exist" "$readme" "budget" "cost allocation"
has "r5: README gives the time of the backstop" "$readme_text" "05:17 UTC"
has "r6: README states the assumptions and the shared Freight" "$readme_text" \
  "deploy-anywhere-vm.internal" "3 hours or more. GitHub can start a scheduled run late" "vm-demo"
has 'r6: README says when the VMs stop and how to restart the clock' "$start_text" \
  "3 to 4 hours after its last wake or deploy" 'promote `wake` again: that restarts the clock'
has 'r7: "Start and stop" says that waking never deploys' "$start_text" "Waking never deploys"
has 'r7: "Known limits" says that wake recreates nothing' "$limits_text" '`wake` does not recreate anything'
has "r8: README gives the yearly cost" "$readme_text" 'about $47 to $52 a year'
hasnt "r8: README claims no rolling replacement" "$readme" "one at a time" "keeps serving"
has "r8: README says both prods can be down while their VMs are replaced" "$readme_text" "both can be briefly down"
has "r9: README says where both prods run" "$readme_text" \
  "Both prod VMs run in us-west-2: east and west are names in the demo, not AWS regions"
hasnt "r9: README has no PR step" "$readme" "open the pr" "merge the pr"
count "r9: README does not name the removed stage uat" "$(grep -ciw uat "$readme")" 0
has 'r9: "Known limits" covers the first release, failures and rollbacks' "$limits_text" \
  "has no app Freight yet" "Nothing is broken" "On prod-approval, promote the missing kind by hand" \
  "On the other stages, wait" "Only that second promotion opens an issue" "are approved separately" "A failed prod promotion is not retried" \
  "from the last render of prod-east only" "approving older Freight again rolls both back" "Resume auto-promotion" \
  "puts a hold on it when prod-approval holds other Freight of that kind, or none"
hasnt "r9: README does not deny that an approval rolls the prods back" "$readme" "does not roll them back" "newest approved freight"
has 'r10: "Known limits" covers rejected Freight, the comments and the second issue' "$limits_text" \
  "It does not read a rejection from Jira" "It remembers only the last request" "goes around prod-approval and this check" \
  "comments on the last issue it opened itself, which can be an older or a rejected one" "leaves no comment if it never opened one" \
  "gets a comment only for the kind that opened it" "opens another issue, which needs its own approval"
has "r11: the talk track says what a rejection stops, and both ways out" "$readme_text" \
  "that promotion stops at its first step, opens no Jira issue" "promote an approved Freight of the same kind to prod-approval" \
  "promote the same Freight to prod-approval again" "so the new issue covers both"
hasnt "r11: README no longer says that rejected Freight goes out with the next approval" "$readme" "includes the rejected freight too"
has "r10: README says that every stage has been deployed live" "$readme_text" \
  "prod-approval, prod-east and prod-west have been deployed live" "this page gives no measured times"
hasnt "r10: README calls no first promotion an error" "$readme" "not been deployed yet" "can error" "one errors"
has "r8: README shows how to name Freight" "$readme_text" '`<n>-<color>`' '`bad-<n>-<color>`' \
  "kargo update freight --project deploy-anywhere-vm --old-alias <current> --new-alias 2-blue"
hasnt "r7: README never says that wake recreates a stage" "$readme" 'wake` recreates' "recreates every stage"
}

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
