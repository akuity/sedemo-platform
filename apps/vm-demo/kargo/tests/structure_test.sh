#!/usr/bin/env bash
# Structural checks on the vm-demo Kargo manifests that schema validation
# misses: step config keys Kargo rejects at run time, and Stage references to
# vm-render outputs that the task never composes. Requires yq.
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
if printf '%s\n' "$copy_outs" | grep -qx './out/packages.txt'; then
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
if printf '%s\n' "$render_steps" | grep -qx 'copy ./out/deploy.auto.tfvars' \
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
    grep -qE "^$k[[:space:]]*=" "$f" || missing_tf="$missing_tf $stage:$k"
  done
done
if [ -n "$tf_keys" ] && [ -z "$missing_tf" ]; then ok "every stage tfvars template has every key hcl-update sets"; else not_ok "every stage tfvars template has every key hcl-update sets" "missing:${missing_tf:- (no hcl-update keys)}"; fi

# Every outputs.converge.<key> a Stage uses must be composed by vm-converge.
composed_c="$(yq 'select(.metadata.name == "vm-converge") | .spec.steps[] | select(.uses == "compose-output") | .config | keys | .[]' "$dir"/tasks.yaml | sort -u)"
used_c="$(grep -oE 'outputs\.converge\??\.[A-Za-z]+' "$dir"/stages.yaml | sed -E 's/.*\.//' | sort -u)"
missing_c="$(comm -23 <(printf '%s\n' "$used_c" | sed '/^$/d') <(printf '%s\n' "$composed_c" | sed '/^$/d'))"
if [ -z "$missing_c" ]; then ok "every outputs.converge.* used by Stages is composed by vm-converge"; else not_ok "every outputs.converge.* used by Stages is composed by vm-converge" "missing: ${missing_c//$'\n'/ }"; fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
