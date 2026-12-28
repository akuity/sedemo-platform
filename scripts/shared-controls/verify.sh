#!/usr/bin/env bash
# Checks the shared prod-control tasks in kargo-shared/controls/, offline:
#   1. every task file follows the general rules (kind, names, aliases, vars,
#      conditions, audit retries), and those checks catch a file that doesn't
#   2. kargo-shared/controls/ holds only the seven tasks and the guide, and the
#      governed-teams suite still passes
#   3. each task has the vars, steps, conditions, config and outputs its callers
#      rely on
#   4. the caller guide is complete and its two examples fit the task files
# It does not look at what else a branch changes: that is a review question.
# The Kargo schema check (kubeconform) needs network access, so it is a separate
# command and never runs from here.
#
# Usage (from anywhere):  scripts/shared-controls/verify.sh
# Needs yq (mikefarah v4), helm and python3. Works with bash 3.2.
# CONTROLS_DIR=/some/dir checks the tasks in another directory.
# SHARED_CONTROLS_SELFTEST=1 runs only the general checks (used by the self-tests).
#
# The tests are strings that check() evaluates later, so single quotes around
# expressions and variables that look unused are intended.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2086,SC2329
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
C="${CONTROLS_DIR:-$ROOT/kargo-shared/controls}"
pass=0; fail=0

ok()  { echo "  PASS  $1"; pass=$((pass+1)); }
bad() { echo "  FAIL  $1"; fail=$((fail+1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }  # description, shell test
finish() { echo; echo "$pass passed, $fail failed."; [ "$fail" -eq 0 ]; exit $?; }

step() { # task alias -> that step as YAML; nothing when the file or step is missing
  [ -f "$C/$1.yaml" ] || return 0
  a="$2" yq '.spec.steps[] | select(.as == strenv(a))' "$C/$1.yaml"
}

section() { echo "== $1"; }
flat() { tr -s '[:space:]' ' ' | sed -e 's/^ //' -e 's/ $//'; }
cond() { step "$1" "$2" | yq '.if' | flat; }   # that step's `if` on one line; "null" when it has none
is() { _want=$5; check "$1" "[ \"\$(step $2 $3 | yq '$4' | flat)\" = \"\$_want\" ]"; }   # is <description> <task> <alias> <yq path> <expected>: exact match, whitespace squeezed
has() { _want=$5; check "$1" "step $2 $3 | yq '$4' | flat | grep -qF -- \"\$_want\""; }   # has <description> <task> <alias> <yq path> <text>: the value contains the literal text
required() { local t=$1 v; shift; for v in "$@"; do check "$t: $v is required (declared, no default)" "[ \"\$(yq '.spec.vars[] | select(.name == \"$v\") | has(\"value\")' $C/$t.yaml)\" = false ]"; done; }
defaults() { local t=$1 d; shift; for d in "$@"; do check "$t: default $d" "[ \"\$(yq '.spec.vars[] | select(.name == \"${d%%=*}\") | .value' $C/$t.yaml)\" = '${d#*=}' ]"; done; }
varcount() { check "$1 declares exactly $2 vars" "[ \"\$(yq '.spec.vars | length' $C/$1.yaml)\" = $2 ]"; }
order() { check "$1 steps, in order: $2" "[ \"\$(yq '[.spec.steps[].as] | join(\" \")' $C/$1.yaml)\" = '$2' ]"; }
uses() { local t=$1 p; shift; for p in "$@"; do check "$t: ${p%%=*} uses ${p#*=}" "[ \"\$(step $t ${p%%=*} | yq .uses)\" = '${p#*=}' ]"; done; }
only_for() { local ty=$1 t=$2 a; shift 2; for a in "$@"; do check "$t: $a runs only for $ty" "cond $t $a | grep -qF \"vars.releaseType == '$ty'\" && ! cond $t $a | grep -qF '||'"; done; }   # only_for <normal|emergency> <task> <alias>...
validate_shape() {   # validate_shape <task> <clause>...: validate's `if` is success() && exactly these clauses (any order), and nothing else
  local t=$1 c body want=@ i=1 n pre='${{ success() && ' post=' }}'
  shift; n=$#
  body="$(cond "$t" validate)"
  case "$body" in "$pre"*"$post") ;; *) return 1 ;; esac
  body=${body#"$pre"}; body=${body%"$post"}
  if [ "$n" -gt 1 ]; then   # several clauses: one pair of brackets round the whole list
    case "$body" in '('*')') ;; *) return 1 ;; esac
    body=${body#'('}; body=${body%')'}
  fi
  for c in "$@"; do   # a clause with && or || in it has its own brackets; take those out first
    case "$c" in *' && '*|*' || '*) ;; *) continue ;; esac
    case "$body" in *"($c)"*) body=${body/"($c)"/@} ;; *) return 1 ;; esac
  done
  for c in "$@"; do
    case "$c" in *' && '*|*' || '*) continue ;; esac
    case "$body" in *"$c"*) body=${body/"$c"/@} ;; *) return 1 ;; esac
  done
  while [ "$i" -lt "$n" ]; do want="$want || @"; i=$((i+1)); done
  [ "$body" = "$want" ]
}
validates() {   # validates <task> <clause>...: validate is a fail step, first, not limited by release type, and its condition is success() && exactly these clauses
  local t=$1 c; shift
  check "$t: validate is the first step and uses fail" "[ \"\$(yq '.spec.steps[0].as' $C/$t.yaml)\" = validate ] && [ \"\$(step $t validate | yq .uses)\" = fail ]"
  check "$t: validate runs for every releaseType" "cond $t validate | grep -qF 'success() &&' && ! cond $t validate | grep -qE 'releaseType *(==|!=)'"
  for c in "$@"; do has "$t: validate fires on: $c" "$t" validate .if "$c"; done
  _task=$t; _clauses=("$@")
  check "$t: validate's condition is success() && exactly its clauses, nothing else" 'validate_shape "$_task" "${_clauses[@]}"'
}

none() { [ "$(yq "[$1] | length" "$f")" = 0 ]; }  # none <yq expression>: it selects nothing in $f (a yq error fails too)

MAY_CONTINUE=' controls-break-glass/image-scan controls-break-glass/policy-check controls-break-glass/ci-evidence controls-break-glass/clone-release-source controls-break-glass/secret-scan controls-break-glass/signature gate-jira/issue gate-jira/approval '
may_continue() {   # may_continue <file>: every step that has continueOnError, whatever its value, is named in $MAY_CONTINUE as <task>/<alias>; a yq error or an alias with other than letters, digits, . _ - fails
  local n bad='[.spec.steps[] | select(has("continueOnError")) | (.as // "?") | . as $a | select(($a | test("^[A-Za-z0-9._-]+$") | not) or (strenv(MAY) | contains(" " + strenv(n) + "/" + $a + " ") | not))] | length'
  n="$(basename "$1" .yaml)"
  [ "$(n="$n" MAY="$MAY_CONTINUE" yq "$bad" "$1")" = 0 ]
}

general_checks() { # the seven rules, for every task file in $C
  local f n err found=0
  local line='(.if | tostring | sub("\s+", " "))'
  local incomplete='.spec.steps[] | select((.uses // "") == "" or (.as // "") == "")'
  local repeated='.spec.steps | group_by(.as) | .[] | select(length > 1)'
  local empty_var='.spec.vars[] | select(has("value")) | select(.value == null or .value == "")'
  local derived_var='.spec.vars[] | select(.value | tostring | contains("vars."))'
  local no_success='.spec.steps[] | select(has("if") and .as != "audit-blocked") | '$line' | select(test("^[$][{][{] success[(][)] && ") | not)'
  local bad_blocked='.spec.steps[] | select(.as == "audit-blocked") | '$line' | select(. != "${{ failure() }}")'
  local no_retry='.spec.steps[] | select(.uses == "record-audit-event") | select(.retry.errorThreshold != 3)'
  local indirect='(... | select(anchor != "" or kind == "alias")), (... | select(tag == "!!map") | keys | select(any_c(. == "<<") or length != (unique | length)))'
  for f in "$C"/*.yaml; do
    [ -e "$f" ] || continue
    found=1; n="$(basename "$f" .yaml)"
    if ! err="$(yq '.' "$f" 2>&1 >/dev/null)"; then bad "$n.yaml can be read: $err"; continue; fi
    check "general 1: $n is a ClusterPromotionTask named after its file, with no namespace" \
      '[ "$(yq .kind "$f")" = ClusterPromotionTask ] && [ "$(yq .metadata.name "$f")" = "$n" ] && none ".metadata | select(has(\"namespace\"))"'
    check "general 2: $n has steps, each with uses and as, and no alias twice" \
      '[ "$(yq ".spec.steps | length" "$f")" -gt 0 ] && none "$incomplete" && none "$repeated"'
    check "general 3: $n has no empty var and no default that refers to another var" 'none "$empty_var" && none "$derived_var"'
    check "general 4: $n conditions start with success(), and audit-blocked is exactly failure()" 'none "$no_success" && none "$bad_blocked"'
    check "general 5: $n has retry.errorThreshold 3 on every audit event" 'none "$no_retry"'
    check "general 6: $n sets continueOnError only on a step that may report without blocking" 'may_continue "$f"'
    check "general 7: $n has no YAML merge key, anchor, alias or repeated key" 'none "$indirect"'
  done
  check "there are task files in $C" "[ $found = 1 ]"
}

section "General rules"
for tool in yq helm python3; do
  command -v "$tool" >/dev/null 2>&1 || bad "$tool is installed: not found on PATH"
done
[ "$fail" -eq 0 ] || finish
general_checks
[ "${SHARED_CONTROLS_SELFTEST:-}" = 1 ] && finish

section "Self-tests: the general checks catch faults"
TMP="$(mktemp -d)" || { bad "a temporary directory can be made"; finish; }
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/empty" "$TMP/bad"
cat >"$TMP/bad/broken.yaml" <<'YAML'
apiVersion: kargo.akuity.io/v1alpha1
kind: PromotionTask
metadata:
  name: other-name
  namespace: somewhere
spec:
  vars:
  - name: empty
    value: ""
  - name: derived
    value: ${{ vars.empty }}
  steps:
  - uses: fail
  - uses: fail
    as: twice
    if: ${{ vars.empty == 'on' }}
  - uses: record-audit-event
    as: twice
    continueOnError: true
    retry: &anchored {}
YAML
selftest() { SHARED_CONTROLS_SELFTEST=1 CONTROLS_DIR="$TMP/$1" "$BASH" "$ROOT/scripts/shared-controls/verify.sh"; }  # directory under $TMP
check "an empty controls directory fails" '! selftest empty >/dev/null'
check "a file that breaks all seven general rules gets a FAIL for each" \
  'out="$(selftest bad)"; miss=; for i in 1 2 3 4 5 6 7; do printf "%s\n" "$out" | grep -q "^  FAIL  general $i:" || miss="$miss $i"; done; [ -z "$miss" ] || { echo "        no FAIL for general$miss"; false; }'
mkdir "$TMP/coe-ok" "$TMP/coe-step" "$TMP/coe-file"
coe() {   # coe <directory> <task> <alias> <value>: a task whose one step has continueOnError
  printf 'apiVersion: kargo.akuity.io/v1alpha1\nkind: ClusterPromotionTask\nmetadata:\n  name: %s\nspec:\n  steps:\n  - uses: fail\n    as: %s\n    continueOnError: %s\n' "$2" "$3" "$4" >"$TMP/$1/$2.yaml"
}
coe coe-ok   gate-jira issue true
coe coe-step gate-jira change-approved false
coe coe-file gate-approval issue true
check "continueOnError on a listed step passes general 6" 'selftest coe-ok | grep -q "^  PASS  general 6: gate-jira "'
check "continueOnError on any other step fails general 6, even when false" 'selftest coe-step | grep -q "^  FAIL  general 6: gate-jira "'
check "a listed alias in another task fails general 6" 'selftest coe-file | grep -q "^  FAIL  general 6: gate-approval "'
mkdir "$TMP/coe-space" "$TMP/coe-merge" "$TMP/coe-anchor"
task() {   # task <directory> <task> <step lines>: a task file with the given text as its steps
  printf 'apiVersion: kargo.akuity.io/v1alpha1\nkind: ClusterPromotionTask\nmetadata:\n  name: %s\nspec:\n  steps:\n%b' "$2" "$3" >"$TMP/$1/$2.yaml"
}
task coe-space  gate-jira     '  - uses: fail\n    as: issue approval\n    continueOnError: true\n'
task coe-merge  gate-approval '  - uses: wait-for-approval\n    as: change-approval\n    <<: {continueOnError: true}\n'
task coe-anchor gate-approval '  - &step\n    uses: wait-for-approval\n    as: change-approval\n  - *step\n'
check "an alias with a space in it fails general 6" 'selftest coe-space | grep -q "^  FAIL  general 6: gate-jira "'
check "may_continue fails when yq cannot answer" '! may_continue "$TMP/coe-space/no-such-file.yaml" 2>/dev/null'
check "continueOnError brought in by a merge key on an approval step fails general 7" 'selftest coe-merge | grep -q "^  FAIL  general 7: gate-approval "'
check "a step repeated through an anchor and an alias fails general 7" 'selftest coe-anchor | grep -q "^  FAIL  general 7: gate-approval "'
mkdir "$TMP/coe-key" "$TMP/coe-twice"
task coe-key   gate-jira '  - uses: jira\n    as: issue\n    &k continueOnError: true\n  - uses: jira\n    as: change-approved\n    *k : true\n'
task coe-twice gate-jira '  - uses: jira\n    as: change-approved\n    continueOnError: true\n    as: issue\n'
check "continueOnError repeated through an anchor on the key fails general 7" 'selftest coe-key | grep -q "^  FAIL  general 7: gate-jira "'
check "a step with a key written twice fails general 7" 'selftest coe-twice | grep -q "^  FAIL  general 7: gate-jira "'

section "Self-tests: validates catches a condition that is switched off or widened"
mkdir "$TMP/shape"
A="vars.mode not in ['on', 'off']"; B="vars.mode == 'on' && vars.input == 'none'"
shape() { printf 'spec:\n  steps:\n  - uses: fail\n    as: validate\n    if: %s\n' "$2" >"$TMP/shape/$1.yaml"; }   # file name, condition
shape one       "\${{ success() && $A }}"
shape many      "\${{ success() && ($A || ($B)) }}"
shape reordered "\${{ success() && (($B) || $A) }}"
shape off       "\${{ success() && false && ($A || ($B)) }}"
shape trailing  "\${{ success() && ($A || ($B)) && vars.mode == 'never' }}"
shape unwrapped "\${{ success() && $A || ($B) }}"
shape extra     "\${{ success() && ($A || ($B) || vars.other == 'x') }}"
SHAPE_OUT="$(C=$TMP/shape; validates one "$A"; for f in many reordered off trailing unwrapped extra; do validates $f "$A" "$B"; done)"
for f in one many reordered; do check "validates accepts the $f condition" '! printf "%s\n" "$SHAPE_OUT" | grep -q "^  FAIL  $f: "'; done
for f in off trailing unwrapped extra; do check "validates rejects the $f condition" 'printf "%s\n" "$SHAPE_OUT" | grep -q "^  FAIL  $f: validate.s condition"'; done

section "Repo guards"
check "governed-teams suite still reports 74 passed, 0 failed" "bash $ROOT/governed-teams/tests/verify.sh | grep -q '^74 passed, 0 failed'"
ALLOWED=' controls-release-form.yaml controls-checks.yaml gate-approval.yaml gate-snow.yaml gate-jira.yaml controls-break-glass.yaml controls-record.yaml README.md '
for f in "$C"/*; do
  check "$(basename "$f") belongs in kargo-shared/controls" "case \"\$ALLOWED\" in *\" $(basename "$f") \"*) true ;; *) false ;; esac"
done
BASH4='declare -''A|map''file|read''array|[|]''&|,,[}]'
check "verify.sh uses no bash 4 construct" "! grep -qE \"\$BASH4\" $ROOT/scripts/shared-controls/verify.sh"

section "Conditions: every step of every task has exactly this if"
# One row for each step, in file order: task, alias and the whole `if` on one
# line, or (no if). A step that is not in the table, a row whose step is gone
# and any other text in an `if` all fail.
IFS= read -r -d '' CONDITIONS <<'TABLE' || true
controls-release-form release-type (no if)
controls-release-form output (no if)
controls-checks validate ${{ success() && (vars.imageScan not in ['on', 'off'] || vars.policyCheck not in ['on', 'off'] || vars.ciEvidence not in ['on', 'off'] || vars.secretScan not in ['on', 'off'] || vars.signature not in ['on', 'off'] || vars.releaseType not in ['normal', 'emergency'] || (vars.policyCheck == 'on' && (trim(string(vars.policy ?? 'none')) in ['', 'none'] || trim(string(vars.manifests ?? 'none')) in ['', 'none'])) || (vars.ciEvidence == 'on' && !(string(vars.sourceRepo ?? 'none') startsWith 'https://github.com/')) || (vars.secretScan == 'on' && trim(string(vars.sourceRepo ?? 'none')) in ['', 'none']) || (vars.signature == 'on' && trim(string(vars.signatureIdentity ?? 'none')) in ['', 'none']) || (vars.ciCheckName != 'none' && !(vars.ciCheckName matches '^[A-Za-z0-9._~-]+$'))) }}
controls-checks image-scan ${{ success() && vars.releaseType == 'normal' && vars.imageScan == 'on' }}
controls-checks policy-check ${{ success() && vars.releaseType == 'normal' && vars.policyCheck == 'on' }}
controls-checks ci-evidence ${{ success() && vars.releaseType == 'normal' && vars.ciEvidence == 'on' }}
controls-checks clone-release-source ${{ success() && vars.releaseType == 'normal' && vars.secretScan == 'on' }}
controls-checks secret-scan ${{ success() && vars.releaseType == 'normal' && vars.secretScan == 'on' }}
controls-checks signature ${{ success() && vars.releaseType == 'normal' && vars.signature == 'on' }}
controls-checks output ${{ success() && vars.releaseType == 'normal' }}
gate-approval validate ${{ success() && vars.releaseType not in ['normal', 'emergency'] }}
gate-approval change-approval ${{ success() && vars.releaseType == 'normal' }}
gate-approval audit-approved ${{ success() && vars.releaseType == 'normal' }}
gate-approval output ${{ success() && vars.releaseType == 'normal' }}
gate-snow validate ${{ success() && vars.releaseType not in ['normal', 'emergency'] }}
gate-snow change-request ${{ success() && vars.releaseType == 'normal' }}
gate-snow change-approved ${{ success() && vars.releaseType == 'normal' }}
gate-snow audit-approved ${{ success() && vars.releaseType == 'normal' }}
gate-snow output ${{ success() && vars.releaseType == 'normal' }}
gate-jira validate ${{ success() && vars.releaseType not in ['normal', 'emergency'] }}
gate-jira change-request ${{ success() && vars.releaseType == 'normal' }}
gate-jira change-approved ${{ success() && vars.releaseType == 'normal' }}
gate-jira issue ${{ success() && vars.releaseType == 'normal' }}
gate-jira approval ${{ success() && vars.releaseType == 'normal' }}
gate-jira audit-approved ${{ success() && vars.releaseType == 'normal' }}
gate-jira output ${{ success() && vars.releaseType == 'normal' }}
controls-break-glass validate ${{ success() && (vars.imageScan not in ['on', 'off'] || vars.policyCheck not in ['on', 'off'] || vars.ciEvidence not in ['on', 'off'] || vars.secretScan not in ['on', 'off'] || vars.signature not in ['on', 'off'] || vars.releaseType not in ['normal', 'emergency'] || vars.incident not in ['none', 'servicenow', 'jira'] || (vars.policyCheck == 'on' && (trim(string(vars.policy ?? 'none')) in ['', 'none'] || trim(string(vars.manifests ?? 'none')) in ['', 'none'])) || (vars.ciEvidence == 'on' && !(string(vars.sourceRepo ?? 'none') startsWith 'https://github.com/')) || (vars.secretScan == 'on' && trim(string(vars.sourceRepo ?? 'none')) in ['', 'none']) || (vars.signature == 'on' && trim(string(vars.signatureIdentity ?? 'none')) in ['', 'none']) || (vars.ciCheckName != 'none' && !(vars.ciCheckName matches '^[A-Za-z0-9._~-]+$'))) }}
controls-break-glass image-scan ${{ success() && vars.releaseType == 'emergency' && vars.imageScan == 'on' }}
controls-break-glass policy-check ${{ success() && vars.releaseType == 'emergency' && vars.policyCheck == 'on' }}
controls-break-glass ci-evidence ${{ success() && vars.releaseType == 'emergency' && vars.ciEvidence == 'on' }}
controls-break-glass clone-release-source ${{ success() && vars.releaseType == 'emergency' && vars.secretScan == 'on' }}
controls-break-glass secret-scan ${{ success() && vars.releaseType == 'emergency' && vars.secretScan == 'on' }}
controls-break-glass signature ${{ success() && vars.releaseType == 'emergency' && vars.signature == 'on' }}
controls-break-glass break-glass-approval ${{ success() && vars.releaseType == 'emergency' }}
controls-break-glass incident-snow ${{ success() && vars.releaseType == 'emergency' && vars.incident == 'servicenow' }}
controls-break-glass incident-jira ${{ success() && vars.releaseType == 'emergency' && vars.incident == 'jira' }}
controls-break-glass audit-break-glass ${{ success() && vars.releaseType == 'emergency' }}
controls-break-glass break-glass-record ${{ success() && vars.releaseType == 'emergency' }}
controls-break-glass incident-record ${{ success() && vars.releaseType == 'emergency' && vars.incident == 'servicenow' }}
controls-break-glass output ${{ success() && vars.releaseType == 'emergency' }}
controls-record require-approval ${{ success() && ((vars.releaseType == 'normal' && trim(string(vars.approvedBy ?? 'none')) in ['', 'none', 'null', '<nil>']) || (vars.releaseType == 'emergency' && trim(string(vars.authorizedBy ?? 'none')) in ['', 'none', 'null', '<nil>']) || vars.releaseType not in ['normal', 'emergency']) }}
controls-record evidence ${{ success() && vars.releaseType == 'normal' }}
controls-record evidence-change ${{ success() && vars.releaseType == 'normal' && trim(string(vars.change ?? 'none')) not in ['', 'none', 'null', '<nil>'] }}
controls-record evidence-ci ${{ success() && vars.releaseType == 'normal' && trim(string(vars.ciCheckRuns ?? 'none')) not in ['', 'none', 'null', '<nil>'] }}
controls-record audit-blocked ${{ failure() }}
TABLE
# The same steps: task, alias, the step's keys, the keys of its config and its
# retry settings (- for none). A step that gains continueOnError, a retry or a
# config key fails here.
IFS= read -r -d '' SHAPES <<'TABLE' || true
controls-release-form release-type as,config,uses display,responders,schema -
controls-release-form output as,config,uses note,requestedBy,type -
controls-checks validate as,config,if,uses message -
controls-checks image-scan as,config,if,uses image -
controls-checks policy-check as,config,if,uses policy,resource -
controls-checks ci-evidence as,config,if,retry,uses failureExpression,headers,method,outputs,successExpression,url timeout=10m
controls-checks clone-release-source as,config,if,uses checkout,repoURL -
controls-checks secret-scan as,config,if,uses path -
controls-checks signature as,config,if,uses identityRegexp,image,issuer -
controls-checks output as,config,if,uses ciCheckRuns,passed -
gate-approval validate as,config,if,uses message -
gate-approval change-approval as,config,if,uses approvers -
gate-approval audit-approved as,config,if,retry,uses actor,message,type errorThreshold=3
gate-approval output as,config,if,uses approvedBy,change -
gate-snow validate as,config,if,uses message -
gate-snow change-request as,config,if,uses credentials,parameters,tableName,template -
gate-snow change-approved as,config,if,retry,uses condition,credentials,tableName,ticketId errorThreshold=20
gate-snow audit-approved as,config,if,retry,uses message,type errorThreshold=3
gate-snow output as,config,if,uses approvedBy,change -
gate-jira validate as,config,if,uses message -
gate-jira change-request as,config,if,uses createIssue,credentials -
gate-jira change-approved as,config,if,retry,uses credentials,waitForStatus errorThreshold=20
gate-jira issue as,config,continueOnError,if,uses credentials,searchIssue -
gate-jira approval as,config,continueOnError,if,uses transition -
gate-jira audit-approved as,config,if,retry,uses data,message,type errorThreshold=3
gate-jira output as,config,if,uses approvedBy,change -
controls-break-glass validate as,config,if,uses message -
controls-break-glass image-scan as,config,continueOnError,if,uses image -
controls-break-glass policy-check as,config,continueOnError,if,uses policy,resource -
controls-break-glass ci-evidence as,config,continueOnError,if,retry,uses failureExpression,headers,method,outputs,successExpression,url timeout=1m
controls-break-glass clone-release-source as,config,continueOnError,if,uses checkout,repoURL -
controls-break-glass secret-scan as,config,continueOnError,if,uses path -
controls-break-glass signature as,config,continueOnError,if,uses identityRegexp,image,issuer -
controls-break-glass break-glass-approval as,config,if,uses approvers -
controls-break-glass incident-snow as,config,if,uses credentials,parameters,tableName -
controls-break-glass incident-jira as,config,if,uses createIssue,credentials -
controls-break-glass audit-break-glass as,config,if,retry,uses actor,message,type errorThreshold=3
controls-break-glass break-glass-record as,config,if,uses updates -
controls-break-glass incident-record as,config,if,uses updates -
controls-break-glass output as,config,if,uses authorizedBy,incident -
controls-record require-approval as,config,if,uses message -
controls-record evidence as,config,if,uses updates -
controls-record evidence-change as,config,if,uses updates -
controls-record evidence-ci as,config,if,uses updates -
controls-record audit-blocked as,config,if,retry,uses message,type errorThreshold=3
TABLE
rows() {   # rows <if|shape> <task>: one line for each step of the task; nothing when the file is missing
  local expr='.spec.steps[] | strenv(t) + " " + (.as // "?") + " " + (with(select(has("if") | not); .if = "(no if)") | .if | tostring | sub("\s+", " "))'
  [ "$1" = shape ] && expr='.spec.steps[] | strenv(t) + " " + (.as // "?") + " " + (keys | sort | join(",")) + " " + ((.config // {}) | keys | sort | join(",") | sub("^$", "-")) + " " + ((.retry // {}) | to_entries | map(.key + "=" + (.value | tostring)) | join(",") | sub("^$", "-"))'
  [ -f "$C/$2.yaml" ] || return 0
  t="$2" yq "$expr" "$C/$2.yaml"
}
pinned() {   # pinned <if|shape> <task>: the task's steps are exactly its rows in that table; prints the difference when not
  local want got
  want="$(printf '%s\n' "$CONDITIONS" | grep "^$2 ")"
  [ "$1" = shape ] && want="$(printf '%s\n' "$SHAPES" | grep "^$2 ")"
  got="$(rows "$1" "$2")"
  [ -n "$want" ] && [ "$got" = "$want" ] && return 0
  diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | sed 's/^/        /'
  return 1
}
TASK_ROW='^(controls-release-form|controls-checks|gate-approval|gate-snow|gate-jira|controls-break-glass|controls-record) [a-z-]+ '
for t in controls-release-form controls-checks gate-approval gate-snow gate-jira controls-break-glass controls-record; do
  check "$t: every step has exactly the condition in the table, and no step is missing or extra" "pinned if $t"
  check "$t: every step has exactly the keys, config keys and retry in the table" "pinned shape $t"
done
check "each table has 45 rows, and none for another task" '( for rows in "$CONDITIONS" "$SHAPES"; do [ "$(printf "%s\n" "$rows" | grep -c .)" = 45 ] && ! printf "%s\n" "$rows" | grep . | grep -vqE "$TASK_ROW" || exit 1; done )'
is "gate-jira: the wait has only the three settings of waitForStatus" gate-jira change-approved '.config.waitForStatus | keys | sort | join(" ")' 'expectedStatus issueKey pollInterval'

section "Self-tests: the tables catch a changed, missing or extra step"
changed() {   # changed <name> <task> <yq edit>: a copy of the real task under $TMP/<name>, with the edit made
  mkdir "$TMP/$1" && cp "$C/$2.yaml" "$TMP/$1/" && yq -i "$3" "$TMP/$1/$2.yaml"
}
narrowed() {   # narrowed <name> <task> <alias> <clause>: a copy whose step has one more && clause at the end of its if
  mkdir "$TMP/$1" && cp "$C/$2.yaml" "$TMP/$1/" && a="$3" c=" && $4 }}" yq -i '(.spec.steps[] | select(.as == strenv(a)) | .if) |= sub(" }}$", strenv(c))' "$TMP/$1/$2.yaml"
}
caught() { ! (C="$TMP/$2"; pinned "$1" "$3") >/dev/null 2>&1; }   # caught <if|shape> <name> <task>: pinned fails on that copy
narrowed narrow-snow     gate-snow     change-approved "vars.note != 'none'"
narrowed narrow-jira     gate-jira     change-approved "vars.note != 'none'"
narrowed narrow-approval gate-approval change-approval "vars.checksPassed != 'none'"
changed no-if      gate-jira     'del(.spec.steps[] | select(.as == "change-approved") | .if)'
changed no-step    gate-snow     'del(.spec.steps[] | select(.as == "change-approved"))'
changed extra-step gate-approval '.spec.steps += [{"uses": "fail", "as": "later"}]'
changed new-if     controls-release-form '(.spec.steps[] | select(.as == "release-type") | .if) = "${{ success() }}"'
changed retry      gate-approval '(.spec.steps[] | select(.as == "change-approval") | .retry.timeout) = "1s"'
changed config-key gate-snow     '(.spec.steps[] | select(.as == "change-approved") | .config.extra) = true'
changed continue   controls-record '(.spec.steps[] | select(.as == "require-approval") | .continueOnError) = true'
mkdir "$TMP/same" && cp "$C"/*.yaml "$TMP/same/"
check "the narrowed copies have the extra clause" 'grep -q "vars.note != .none. }}" "$TMP/narrow-snow/gate-snow.yaml" && grep -q "vars.note != .none. }}" "$TMP/narrow-jira/gate-jira.yaml" && grep -q "vars.checksPassed != .none. }}" "$TMP/narrow-approval/gate-approval.yaml"'
check "a wait in gate-snow with one more clause is caught" 'caught if narrow-snow gate-snow'
check "a wait in gate-jira with one more clause is caught" 'caught if narrow-jira gate-jira'
check "an approval in gate-approval with one more clause is caught" 'caught if narrow-approval gate-approval'
check "a wait that lost its if is caught" 'caught if no-if gate-jira'
check "a task that lost its wait step is caught" 'caught if no-step gate-snow'
check "a step that is not in the table is caught" 'caught if extra-step gate-approval'
check "an if on a step that has none is caught" 'caught if new-if controls-release-form'
check "a retry on an approval step is caught" 'caught shape retry gate-approval'
check "a config key more on a wait is caught" 'caught shape config-key gate-snow'
check "continueOnError on the step that stops an unapproved release is caught" 'caught shape continue controls-record'
check "a task that is not in the tables is caught" '! pinned if no-such-task >/dev/null 2>&1 && ! pinned shape no-such-task >/dev/null 2>&1'
check "unchanged copies of the three gates are not caught" '( for g in gate-snow gate-jira gate-approval; do ! caught if same $g && ! caught shape same $g || exit 1; done )'

section "controls-checks: steps and modes"
for a in validate image-scan policy-check ci-evidence clone-release-source secret-scan signature output; do
  check "controls-checks has $a" "[ -n \"\$(step controls-checks $a)\" ]"
done
for v in imageScan policyCheck ciEvidence secretScan signature; do
  check "$v has no default" "[ \"\$(yq '.spec.vars[] | select(.name==\"$v\") | has(\"value\")' $C/controls-checks.yaml)\" = false ]"
  check "validate rejects a bad $v" "step controls-checks validate | grep -q \"vars.$v not in \['on', 'off'\]\""
done
check "validate rejects a bad releaseType" "step controls-checks validate | grep -q \"vars.releaseType not in \['normal', 'emergency'\]\""
check "no blocking check continues on error" "! grep -q continueOnError $C/controls-checks.yaml"

section "controls-checks: interface (AC 9)"
required controls-checks imageRepo imageScan policyCheck ciEvidence secretScan signature
defaults controls-checks releaseType=normal policy=none manifests=none sourceRepo=none ciCheckName=none secretScanPath=. githubTokenSecret=github-pr-token signatureIdentity=none signatureIssuer=https://token.actions.githubusercontent.com
varcount controls-checks 15
order controls-checks 'validate image-scan policy-check ci-evidence clone-release-source secret-scan signature output'
uses controls-checks validate=fail image-scan=trivy-image policy-check=kyverno-policy-apply ci-evidence=http clone-release-source=git-clone secret-scan=gitleaks-scan signature=cosign-verify output=compose-output

section "controls-checks: validate (AC 1 to 4)"
validates controls-checks \
  "vars.imageScan not in ['on', 'off']" "vars.policyCheck not in ['on', 'off']" "vars.ciEvidence not in ['on', 'off']" \
  "vars.secretScan not in ['on', 'off']" "vars.signature not in ['on', 'off']" \
  "vars.releaseType not in ['normal', 'emergency']" \
  "vars.policyCheck == 'on' && (trim(string(vars.policy ?? 'none')) in ['', 'none'] || trim(string(vars.manifests ?? 'none')) in ['', 'none'])" \
  "vars.ciEvidence == 'on' && !(string(vars.sourceRepo ?? 'none') startsWith 'https://github.com/')" \
  "vars.secretScan == 'on' && trim(string(vars.sourceRepo ?? 'none')) in ['', 'none']" \
  "vars.signature == 'on' && trim(string(vars.signatureIdentity ?? 'none')) in ['', 'none']" \
  "vars.ciCheckName != 'none' && !(vars.ciCheckName matches '^[A-Za-z0-9._~-]+\$')"
for v in imageScan policyCheck ciEvidence secretScan signature releaseType policy manifests sourceRepo signatureIdentity ciCheckName; do
  check "controls-checks: validate message names $v" "step controls-checks validate | yq .config.message | grep -qw $v"
done
for t in controls-checks controls-break-glass; do
  check "$t: validate message says ciEvidence needs a GitHub sourceRepo" "step $t validate | yq .config.message | flat | grep -qF 'ciEvidence needs a sourceRepo that starts with https://github.com/'"
  check "$t: a comment says where the GitHub token may go" "grep -qE '^ *# .*token is only ever sent to api.github.com' $C/$t.yaml"
  check "$t: a comment says the source commit is an annotation on the manifest and the index" "grep -qE '^ *# .*revision annotation' $C/$t.yaml && grep -qE '^ *# .*manifest and (on )?the index' $C/$t.yaml && ! grep -q 'revision label' $C/$t.yaml"
done
check "controls-break-glass: the header counts five checks in six steps" "grep -qE '^# The five checks \\(six steps\\) are copies' $C/controls-break-glass.yaml && ! grep -q 'The six checks' $C/controls-break-glass.yaml"

section "controls-checks: when each check runs (AC 5, 6)"
for p in image-scan=imageScan policy-check=policyCheck ci-evidence=ciEvidence clone-release-source=secretScan secret-scan=secretScan signature=signature; do
  is "controls-checks: ${p%%=*} runs only for normal with ${p#*=} on" controls-checks "${p%%=*}" .if "\${{ success() && vars.releaseType == 'normal' && vars.${p#*=} == 'on' }}"
done
check "controls-checks: no step has continueOnError" "[ \"\$(yq '[.spec.steps[] | select(has(\"continueOnError\"))] | length' $C/controls-checks.yaml)\" = 0 ]"

section "controls-checks: what each check does (AC 8)"
IMG='${{ vars.imageRepo }}:${{ imageFrom(vars.imageRepo).Tag }}'
REV="imageFrom(vars.imageRepo).Annotations['org.opencontainers.image.revision']"
is "image-scan scans the released image" controls-checks image-scan .config.image "$IMG"
is "policy-check takes the policy from the caller" controls-checks policy-check .config.policy '${{ vars.policy }}'
is "policy-check takes the manifests from the caller" controls-checks policy-check .config.resource '${{ vars.manifests }}'
is "ci-evidence is a GET" controls-checks ci-evidence .config.method GET
has "ci-evidence builds the API URL from sourceRepo" controls-checks ci-evidence .config.url "replace(trimSuffix(vars.sourceRepo, '.git'), 'https://github.com/', 'https://api.github.com/repos/')"
has "ci-evidence asks for the check runs of the image's source commit" controls-checks ci-evidence .config.url "/commits/\${{ $REV }}/check-runs?per_page=100"
has "ci-evidence adds check_name only when ciCheckName is set" controls-checks ci-evidence .config.url "\${{ vars.ciCheckName == 'none' ? '' : '&check_name=' + vars.ciCheckName }}"
is "ci-evidence token secret comes from githubTokenSecret" controls-checks ci-evidence '.config.headers[] | select(.name == "Authorization") | .value' 'Bearer ${{ sharedSecret(vars.githubTokenSecret).token }}'
is "ci-evidence sends the GitHub Accept header" controls-checks ci-evidence '.config.headers[] | select(.name == "Accept") | .value' application/vnd.github+json
is "ci-evidence pins the GitHub API version" controls-checks ci-evidence '.config.headers[] | select(.name == "X-GitHub-Api-Version") | .value' 2022-11-28
is "ci-evidence succeeds only when every check run is on the page (at most 100) and passed" controls-checks ci-evidence .config.successExpression "response.status == 200 && response.body.total_count > 0 && response.body.total_count <= 100 && all(response.body.check_runs, {.status == 'completed' && .conclusion in ['success', 'neutral', 'skipped']})"
is "ci-evidence fails at once on more than 100 check runs" controls-checks ci-evidence .config.failureExpression "response.status != 200 || response.body.total_count == 0 || response.body.total_count > 100 || any(response.body.check_runs, {.conclusion in ['failure', 'cancelled', 'timed_out', 'action_required', 'stale']})"
check "controls-checks: a comment says more than 100 check runs blocks" "grep -qE '^ *# .*more than 100 check runs' $C/controls-checks.yaml"
is "ci-evidence outputs checkRuns" controls-checks ci-evidence '.config.outputs[] | select(.name == "checkRuns") | .fromExpression' response.body.total_count
is "ci-evidence waits up to 10m for running checks" controls-checks ci-evidence .retry.timeout 10m
is "clone-release-source clones sourceRepo" controls-checks clone-release-source .config.repoURL '${{ vars.sourceRepo }}'
is "clone-release-source checks out the image's source commit" controls-checks clone-release-source '.config.checkout[0].commit' "\${{ $REV }}"
is "clone-release-source clones into ./release-source" controls-checks clone-release-source '.config.checkout[0].path' ./release-source
is "secret-scan scans secretScanPath inside the clone" controls-checks secret-scan .config.path './release-source/${{ vars.secretScanPath }}'
is "signature verifies the released image" controls-checks signature .config.image "$IMG"
is "signature identity comes from signatureIdentity" controls-checks signature .config.identityRegexp '${{ vars.signatureIdentity }}'
is "signature issuer comes from signatureIssuer" controls-checks signature .config.issuer '${{ vars.signatureIssuer }}'

section "controls-checks: outputs (AC 7)"
is "output returns exactly passed and ciCheckRuns" controls-checks output '.config | keys | sort | join(" ")' 'ciCheckRuns passed'
for n in 'image scan=imageScan' 'policy check=policyCheck' 'CI evidence=ciEvidence' 'secret scan=secretScan' 'signature=signature'; do
  has "passed lists '${n%%=*}' when ${n#*=} is on" controls-checks output .config.passed "vars.${n#*=} == 'on' ? '${n%%=*}'"
done
has "passed joins the names with a comma and a space" controls-checks output .config.passed "', '"
has "passed falls back to none when no check is on" controls-checks output .config.passed "'none'"
is "ciCheckRuns is a string, or none when CI evidence did not run" controls-checks output .config.ciCheckRuns "\${{ quote(task.outputs['ci-evidence']?.checkRuns ?? 'none') }}"
is "output runs only for normal, so an emergency never reports checks as passed" controls-checks output .if "\${{ success() && vars.releaseType == 'normal' }}"

section "controls-checks: CI evidence URL"
# The helpers squeeze whitespace, so they can't see a space that folding put in the URL.
check "ci-evidence URL has no whitespace outside its expressions" \
  'url="$(step controls-checks ci-evidence | yq .config.url | sed "s/\${{[^}]*}}//g")"; [ "$url" = "/commits//check-runs?per_page=100" ]'

section "gates: plan checks"
for g in gate-approval gate-snow gate-jira; do
  check "$g outputs approvedBy and change" "step $g output | yq -e '.config | (has(\"approvedBy\") and has(\"change\"))' >/dev/null"
  check "$g rejects a bad releaseType" "step $g validate | grep -q \"not in \['normal', 'emergency'\]\""
  check "$g records type approved" "[ \"\$(step $g audit-approved | yq .config.type)\" = approved ]"
done
check "snow waits for Implement" "[ \"\$(step gate-snow change-approved | yq .config.condition)\" = state=-1 ]"
check "jira never reuses a ticket" "! grep -q freightMetadata $C/gate-jira.yaml"
check "jira wait tolerates 20 errors" "[ \"\$(step gate-jira change-approved | yq .retry.errorThreshold)\" = 20 ]"
check "jira approver lookup can't block" "[ \"\$(step gate-jira issue | yq .continueOnError)\" = true ] && [ \"\$(step gate-jira approval | yq .continueOnError)\" = true ]"
check "jira approver falls back to unknown" "step gate-jira output | grep -q \"?? 'unknown\""
check "jira approver isn't the audit actor" "[ \"\$(step gate-jira audit-approved | yq '.config | has(\"actor\")')\" = false ]"

section "gates: interface (AC 1)"
required gate-approval approverGroup
defaults gate-approval releaseType=normal checksPassed=none
varcount gate-approval 3
required gate-snow summary
defaults gate-snow releaseType=normal note=none checksPassed=none secretName=kargo-step-snow
varcount gate-snow 5
required gate-jira summary
defaults gate-jira releaseType=normal note=none checksPassed=none secretName=jira-access-secret project=CHANGE issueType=Task approvedStatus=Approved
varcount gate-jira 8
order gate-approval 'validate change-approval audit-approved output'
order gate-snow 'validate change-request change-approved audit-approved output'
order gate-jira 'validate change-request change-approved issue approval audit-approved output'
uses gate-approval change-approval=wait-for-approval audit-approved=record-audit-event output=compose-output
uses gate-snow change-request=snow-create change-approved=snow-wait-for-condition audit-approved=record-audit-event output=compose-output
uses gate-jira change-request=jira change-approved=jira issue=jira approval=compose-output audit-approved=record-audit-event output=compose-output

section "gates: release type, audit and outputs (AC 1, 2, 3)"
for g in gate-approval gate-snow gate-jira; do
  validates $g "vars.releaseType not in ['normal', 'emergency']"
  check "$g: validate message names releaseType" "step $g validate | yq .config.message | grep -qw releaseType"
  is "$g: audit-approved retries 3 errors" $g audit-approved .retry.errorThreshold 3
  is "$g: output returns exactly approvedBy and change" $g output '.config | keys | sort | join(" ")' 'approvedBy change'
  has "$g: the audit message carries checksPassed" $g audit-approved .config.message vars.checksPassed
done
only_for normal gate-approval change-approval audit-approved output
only_for normal gate-snow change-request change-approved audit-approved output
only_for normal gate-jira change-request change-approved issue approval audit-approved output

section "gate-approval (AC 4)"
APPROVER="task.outputs['change-approval'].responses[0].user"
is "gate-approval: exactly one approver entry" gate-approval change-approval '.config.approvers | length' 1
is "gate-approval: the approver group is required" gate-approval change-approval '.config.approvers[0] | .claim + " " + .value + " " + (.required | tostring)' 'groups ${{ vars.approverGroup }} true'
is "gate-approval: change is none" gate-approval output .config.change none
is "gate-approval: approvedBy is the approving user" gate-approval output .config.approvedBy "\${{ $APPROVER }}"
is "gate-approval: the audit actor is the approving user" gate-approval audit-approved .config.actor "\${{ $APPROVER }}"
has "gate-approval: the audit message names the approving user" gate-approval audit-approved .config.message "approved by \${{ $APPROVER }}"

section "gate-snow (AC 5)"
for a in change-request change-approved; do
  is "gate-snow: $a uses the caller's secret" gate-snow $a .config.credentials.sharedSecretName '${{ vars.secretName }}'
  is "gate-snow: $a uses basic credentials" gate-snow $a .config.credentials.type basic
  is "gate-snow: $a works on change_request" gate-snow $a .config.tableName change_request
done
is "gate-snow: raises a normal change" gate-snow change-request .config.template.type normal
is "gate-snow: the change is titled with the caller's summary" gate-snow change-request .config.parameters.short_description '${{ vars.summary }}'
has "gate-snow: the change description carries the note" gate-snow change-request .config.parameters.description vars.note
has "gate-snow: the change links back to the promotion" gate-snow change-request .config.parameters.implementation_plan '/promotion/${{ ctx.promotion }}'
is "gate-snow: the wait for approval tolerates 20 errors" gate-snow change-approved .retry.errorThreshold 20
is "gate-snow: waits on the change it raised" gate-snow change-approved .config.ticketId "\${{ task.outputs['change-request'].sys_id }}"
is "gate-snow: approvedBy is ServiceNow" gate-snow output .config.approvedBy ServiceNow
is "gate-snow: change is the change number" gate-snow output .config.change "\${{ task.outputs['change-request'].number }}"
has "gate-snow: the audit message names the change number" gate-snow audit-approved .config.message "approved through change \${{ task.outputs['change-request'].number }}"
is "gate-snow: the audit event has no actor" gate-snow audit-approved '.config | has("actor")' false
check "no task file says errors in a row" "! grep -qi 'in a row' $C/*.yaml"
for g in gate-snow gate-jira; do check "$g: a comment says its wait gives up after 20 errors in total" "grep -qE '^ *# .*errors in total' $C/$g.yaml"; done

section "gate-jira (AC 6 to 10)"
KEY="task.outputs['change-request'].key"
is "gate-jira: a ticket is opened on every normal promotion, with no other condition" gate-jira change-request .if "\${{ success() && vars.releaseType == 'normal' }}"
is "gate-jira: the ticket goes to the caller's project" gate-jira change-request .config.createIssue.projectKey '${{ vars.project }}'
is "gate-jira: the ticket has the caller's issue type" gate-jira change-request .config.createIssue.issueType '${{ vars.issueType }}'
is "gate-jira: the ticket is titled with the caller's summary" gate-jira change-request .config.createIssue.summary '${{ vars.summary }}'
for a in change-request change-approved issue; do
  is "gate-jira: $a uses the caller's secret" gate-jira $a .config.credentials.sharedSecretName '${{ vars.secretName }}'
done
is "gate-jira: the create step records the key as jira-issue-key (no issueAlias)" gate-jira change-request '.config.createIssue | has("issueAlias")' false
check "gate-jira: no set-metadata step" "[ \"\$(yq '[.spec.steps[] | select(.uses == \"set-metadata\")] | length' $C/gate-jira.yaml)\" = 0 ]"
check "gate-jira: a comment says the create step records the key" "grep -qE '^ *# .*create step.*jira-issue-key' $C/gate-jira.yaml"
is "gate-jira: waits on the ticket it opened" gate-jira change-approved .config.waitForStatus.issueKey "\${{ $KEY }}"
is "gate-jira: waits for the caller's approved status" gate-jira change-approved .config.waitForStatus.expectedStatus '${{ vars.approvedStatus }}'
is "gate-jira: polls every 30s" gate-jira change-approved .config.waitForStatus.pollInterval 30s
is "gate-jira: looks up the ticket it opened" gate-jira issue .config.searchIssue.jql "key = \${{ $KEY }}"
is "gate-jira: the lookup asks for the changelog" gate-jira issue '.config.searchIssue.expands | join(" ")' changelog
has "gate-jira: approval reads the issue itself, not .issue" gate-jira approval .config.transition 'task.outputs.issue.changelog.histories'
has "gate-jira: approval compares statuses with lower()" gate-jira approval .config.transition 'lower(.toString) == lower(vars.approvedStatus)'
has "gate-jira: approval takes the latest such move" gate-jira approval .config.transition 'last(sortBy('
is "gate-jira: approval sorts the moves by .created, oldest first, and takes the last" gate-jira approval .config.transition "\${{ last(sortBy(filter(task.outputs.issue.changelog.histories, any(.items, .field == 'status' && lower(.toString) == lower(vars.approvedStatus))), .created)) }}"
for k in jiraIssue jiraStatus jiraApprover jiraApproverAccountId approvedAt; do
  has "gate-jira: audit data $k is a string" gate-jira audit-approved ".config.data.$k" 'quote('
done
has "gate-jira: the audit message names the ticket" gate-jira audit-approved .config.message "\${{ $KEY }}"
has "gate-jira: the audit message names the approver" gate-jira audit-approved .config.message 'task.outputs.approval?.transition?.author?.displayName'
has "gate-jira: approvedBy is the Jira approver" gate-jira output .config.approvedBy 'task.outputs.approval?.transition?.author?.displayName'
is "gate-jira: change is the ticket key" gate-jira output .config.change "\${{ $KEY }}"

section "form and break glass: plan checks"
for a in image-scan policy-check ci-evidence clone-release-source secret-scan signature; do
  check "break glass: $a reports only" "[ \"\$(step controls-break-glass $a | yq .continueOnError)\" = true ]"
  check "break glass: $a matches controls-checks" "diff <(step controls-checks $a | yq .config) <(step controls-break-glass $a | yq .config)"
done
check "break glass needs the group" "step controls-break-glass break-glass-approval | yq -e '.config.approvers[0].required == true' >/dev/null"
check "break glass rejects a bad incident" "step controls-break-glass validate | grep -q \"not in \['none', 'servicenow', 'jira'\]\""
check "the note is kept as typed" "step controls-break-glass break-glass-record | grep -qF 'string(vars.note)' && step controls-release-form output | grep -qF \"string(task.outputs['release-type'].values.note)\""
check "form needs a note" "[ \"\$(step controls-release-form release-type | yq .config.schema.properties.note.minLength)\" = 3 ]"

section "controls-release-form (AC 1, 2)"
required controls-release-form imageRepo releaserGroup breakGlassGroup
varcount controls-release-form 3
order controls-release-form 'release-type output'
uses controls-release-form release-type=get-user-input output=compose-output
IFS= read -r DISPLAY <<'EOF'
Prod release of Freight ${{ ctx.targetFreight.alias }} (${{ imageFrom(vars.imageRepo).Tag }}). Choose "normal" for the usual checks and change approval. Choose "emergency" only to break glass: the checks still run but don't block, someone in the break-glass group must authorize it, and it is recorded for review.
EOF
is "form: only the releaser and break-glass groups may answer" controls-release-form release-type '[.config.responders[] | .claim + "=" + .value] | join(" ")' 'groups=${{ vars.releaserGroup }} groups=${{ vars.breakGlassGroup }}'
is "form: wording unchanged" controls-release-form release-type .config.display "$DISPLAY"
is "form: an object with no extra fields" controls-release-form release-type '.config.schema | .type + " " + (.additionalProperties | tostring)' 'object false'
is "form: type and note are both required" controls-release-form release-type '.config.schema.required | join(" ")' 'type note'
is "form: type is normal or emergency" controls-release-form release-type '.config.schema.properties.type.enum | join(" ")' 'normal emergency'
is "form: type defaults to normal" controls-release-form release-type .config.schema.properties.type.default normal
is "form: type title unchanged" controls-release-form release-type .config.schema.properties.type.title 'Release type'
is "form: note title unchanged" controls-release-form release-type .config.schema.properties.note.title Note
is "form: note description unchanged" controls-release-form release-type .config.schema.properties.note.description 'What this release changes, or for an emergency, why the controls must be bypassed.'
is "form output: exactly type, note and requestedBy" controls-release-form output '.config | keys | sort | join(" ")' 'note requestedBy type'
is "form output: type is the chosen type" controls-release-form output .config.type "\${{ task.outputs['release-type'].values.type }}"
is "form output: note is exactly what was typed" controls-release-form output .config.note "\${{ '\"' + string(task.outputs['release-type'].values.note) + '\"' }}"
is "form output: requestedBy is who answered" controls-release-form output .config.requestedBy "\${{ task.outputs['release-type'].respondedBy }}"

section "controls-break-glass: interface (AC 11)"
required controls-break-glass imageRepo imageScan policyCheck ciEvidence secretScan signature releaseType breakGlassGroup requestedBy note
defaults controls-break-glass policy=none manifests=none sourceRepo=none ciCheckName=none secretScanPath=. githubTokenSecret=github-pr-token signatureIdentity=none signatureIssuer=https://token.actions.githubusercontent.com incident=none snowSecret=kargo-step-snow jiraSecret=jira-access-secret jiraProject=CHANGE
varcount controls-break-glass 22
order controls-break-glass 'validate image-scan policy-check ci-evidence clone-release-source secret-scan signature break-glass-approval incident-snow incident-jira audit-break-glass break-glass-record incident-record output'
uses controls-break-glass break-glass-approval=wait-for-approval incident-snow=snow-create incident-jira=jira audit-break-glass=record-audit-event break-glass-record=set-metadata incident-record=set-metadata output=compose-output

section "controls-break-glass: validate (AC 5)"
validates controls-break-glass \
  "vars.imageScan not in ['on', 'off']" "vars.policyCheck not in ['on', 'off']" "vars.ciEvidence not in ['on', 'off']" \
  "vars.secretScan not in ['on', 'off']" "vars.signature not in ['on', 'off']" \
  "vars.releaseType not in ['normal', 'emergency']" \
  "vars.incident not in ['none', 'servicenow', 'jira']" \
  "vars.policyCheck == 'on' && (trim(string(vars.policy ?? 'none')) in ['', 'none'] || trim(string(vars.manifests ?? 'none')) in ['', 'none'])" \
  "vars.ciEvidence == 'on' && !(string(vars.sourceRepo ?? 'none') startsWith 'https://github.com/')" \
  "vars.secretScan == 'on' && trim(string(vars.sourceRepo ?? 'none')) in ['', 'none']" \
  "vars.signature == 'on' && trim(string(vars.signatureIdentity ?? 'none')) in ['', 'none']" \
  "vars.ciCheckName != 'none' && !(vars.ciCheckName matches '^[A-Za-z0-9._~-]+\$')"
for v in imageScan policyCheck ciEvidence secretScan signature releaseType incident policy manifests sourceRepo signatureIdentity ciCheckName; do
  check "break glass: validate message names $v" "step controls-break-glass validate | yq .config.message | grep -qw $v"
done

section "controls-break-glass: report-only checks (AC 3, 4)"
for p in image-scan=imageScan policy-check=policyCheck ci-evidence=ciEvidence clone-release-source=secretScan secret-scan=secretScan signature=signature; do
  a=${p%%=*}
  is "break glass: $a runs only for emergency with ${p#*=} on" controls-break-glass $a .if "\${{ success() && vars.releaseType == 'emergency' && vars.${p#*=} == 'on' }}"
  check "break glass: $a differs from controls-checks only in if, continueOnError and retry" "diff <(step controls-checks $a | yq 'del(.if) | del(.retry) | sort_keys(..)') <(step controls-break-glass $a | yq 'del(.if) | del(.retry) | del(.continueOnError) | sort_keys(..)')"
done
is "break glass: CI evidence waits 1m, not 10m" controls-break-glass ci-evidence .retry.timeout 1m
for a in image-scan policy-check clone-release-source secret-scan signature; do
  is "break glass: $a has no retry of its own" controls-break-glass $a 'has("retry")' false
done

section "controls-break-glass: authorization (AC 3, 6)"
AUTHORIZER="task.outputs['break-glass-approval'].responses[0].user"
EMERGENCY="\${{ success() && vars.releaseType == 'emergency' }}"
for a in break-glass-approval audit-break-glass break-glass-record output; do
  is "break glass: $a runs for every emergency and only then" controls-break-glass $a .if "$EMERGENCY"
done
is "break glass: exactly one approver entry" controls-break-glass break-glass-approval '.config.approvers | length' 1
is "break glass: the break-glass group is required" controls-break-glass break-glass-approval '.config.approvers[0] | .claim + " " + .value + " " + (.required | tostring)' 'groups ${{ vars.breakGlassGroup }} true'

section "controls-break-glass: incident (AC 7, 8)"
is "incident-snow runs only for an emergency with incident servicenow" controls-break-glass incident-snow .if "\${{ success() && vars.releaseType == 'emergency' && vars.incident == 'servicenow' }}"
is "incident-jira runs only for an emergency with incident jira" controls-break-glass incident-jira .if "\${{ success() && vars.releaseType == 'emergency' && vars.incident == 'jira' }}"
is "incident-record runs only for an emergency with incident servicenow" controls-break-glass incident-record .if "\${{ success() && vars.releaseType == 'emergency' && vars.incident == 'servicenow' }}"
is "incident-snow uses the caller's secret" controls-break-glass incident-snow .config.credentials.sharedSecretName '${{ vars.snowSecret }}'
is "incident-snow uses basic credentials" controls-break-glass incident-snow .config.credentials.type basic
is "incident-snow raises an incident" controls-break-glass incident-snow .config.tableName incident
is "incident-snow impact and urgency are 2" controls-break-glass incident-snow '.config.parameters | .impact + " " + .urgency' '2 2'
is "incident-jira uses the caller's secret" controls-break-glass incident-jira .config.credentials.sharedSecretName '${{ vars.jiraSecret }}'
is "incident-jira goes to the caller's project" controls-break-glass incident-jira .config.createIssue.projectKey '${{ vars.jiraProject }}'
is "incident-jira issue type is Task" controls-break-glass incident-jira .config.createIssue.issueType Task
is "incident-jira records its key as break-glass-incident" controls-break-glass incident-jira .config.createIssue.issueAlias break-glass-incident
check "break glass never writes jira-issue-key: every createIssue sets issueAlias" "[ \"\$(yq '[.spec.steps[] | select(.config.createIssue != null and .config.createIssue.issueAlias != \"break-glass-incident\")] | length' $C/controls-break-glass.yaml)\" = 0 ]"
check "break glass never mentions jira-issue-key" "[ -f $C/controls-break-glass.yaml ] && ! grep -q 'jira-issue-key' $C/controls-break-glass.yaml"
for a in incident-snow incident-jira; do
  f=.config.parameters; [ $a = incident-jira ] && f=.config.createIssue
  has "$a title says break glass" controls-break-glass $a "$f | (.short_description // .summary)" 'Break-glass prod release of'
  has "$a names the requester" controls-break-glass $a "$f.description" vars.requestedBy
  has "$a names the authorizer" controls-break-glass $a "$f.description" "$AUTHORIZER"
  has "$a gives the reason" controls-break-glass $a "$f.description" vars.note
  has "$a links the promotion" controls-break-glass $a "$f.description" ctx.promotion
done
is "incident-record writes only break-glass-incident" controls-break-glass incident-record '.config.updates[0].values | keys | join(" ")' break-glass-incident
is "incident-record writes the ServiceNow incident number" controls-break-glass incident-record '.config.updates[0].values["break-glass-incident"]' "\${{ task.outputs['incident-snow'].number }}"
is "incident-record writes to the Freight being released" controls-break-glass incident-record '.config.updates[0] | .kind + " " + .name' 'Freight ${{ ctx.targetFreight.name }}'

section "controls-break-glass: audit event, Freight record and outputs (AC 9, 10, 11)"
is "break glass: audit type is break-glass" controls-break-glass audit-break-glass .config.type break-glass
is "break glass: audit retries 3 errors" controls-break-glass audit-break-glass .retry.errorThreshold 3
is "break glass: the audit actor is the requester" controls-break-glass audit-break-glass .config.actor '${{ vars.requestedBy }}'
for t in 'EMERGENCY prod release of Freight ${{ ctx.targetFreight.alias }}' 'vars.requestedBy' "$AUTHORIZER" 'vars.note' "task.outputs['incident-snow']?.number" "task.outputs['incident-jira']?.key" 'ran in report-only mode; see promotion ${{ ctx.promotion }}. Needs review.'; do
  has "break glass: the audit message has: $t" controls-break-glass audit-break-glass .config.message "$t"
done
is "break-glass-record writes to the Freight being released" controls-break-glass break-glass-record '.config.updates[0] | .kind + " " + .name' 'Freight ${{ ctx.targetFreight.name }}'
is "break-glass-record writes exactly the six keys" controls-break-glass break-glass-record '.config.updates[0].values | keys | sort | join(" ")' 'break-glass-authorized-by break-glass-reason break-glass-requested-by break-glass-review prod-promotion prod-release'
is "break-glass-record: prod-release is emergency" controls-break-glass break-glass-record '.config.updates[0].values["prod-release"]' emergency
is "break-glass-record: prod-promotion is the promotion" controls-break-glass break-glass-record '.config.updates[0].values["prod-promotion"]' '${{ ctx.promotion }}'
has "break-glass-record: requested-by is the requester" controls-break-glass break-glass-record '.config.updates[0].values["break-glass-requested-by"]' vars.requestedBy
has "break-glass-record: authorized-by is the authorizer" controls-break-glass break-glass-record '.config.updates[0].values["break-glass-authorized-by"]' "$AUTHORIZER"
is "break-glass-record: the reason is the note, exactly as typed" controls-break-glass break-glass-record '.config.updates[0].values["break-glass-reason"]' "\${{ '\"' + string(vars.note) + '\"' }}"
check "typed text never goes through quote()" "! step controls-release-form output | yq .config.note | grep -q 'quote(' && ! step controls-break-glass break-glass-record | yq '.config.updates[0].values[\"break-glass-reason\"]' | grep -q 'quote('"
check "no comment still says quote() keeps the note or the reason" "! grep -q 'quote() keeps' $C/controls-release-form.yaml $C/controls-break-glass.yaml"
is "break-glass-record: review is pending" controls-break-glass break-glass-record '.config.updates[0].values["break-glass-review"]' pending
is "break glass output: exactly authorizedBy and incident" controls-break-glass output '.config | keys | sort | join(" ")' 'authorizedBy incident'
is "break glass output: authorizedBy is the authorizer" controls-break-glass output .config.authorizedBy "\${{ $AUTHORIZER }}"
is "break glass output: incident is the number, the key, or none" controls-break-glass output .config.incident "\${{ task.outputs['incident-snow']?.number ?? task.outputs['incident-jira']?.key ?? 'none' }}"

section "controls-record: steps"
check "record stops a release nobody approved" "step controls-record require-approval | yq .if | flat | grep -qF \"vars.releaseType == 'normal' && trim(string(vars.approvedBy ?? 'none')) in ['', 'none', 'null', '<nil>']\""
check "record stops an emergency nobody authorized" "step controls-record require-approval | yq .if | flat | grep -qF \"vars.releaseType == 'emergency' && trim(string(vars.authorizedBy ?? 'none')) in ['', 'none', 'null', '<nil>']\""
check "record never compares an approver with none alone" "! grep -qE \"vars\\.(approvedBy|authorizedBy) *[=!]= *'none'\" $C/controls-record.yaml"
check "record: a comment says why the texts null and <nil> count as nobody" "grep -qE '^ *# .*null and <nil>' $C/controls-record.yaml"
check "record: a comment says none, empty and missing all mean nobody" "[ \"\$(grep -cE '^ *# .*none, empty or missing' $C/controls-record.yaml)\" -ge 2 ]"
check "blocked audit runs on failure" "[ \"\$(step controls-record audit-blocked | yq .if)\" = '\${{ failure() }}' ]"
check "blocked audit is last" "[ \"\$(yq '.spec.steps[-1].as' $C/controls-record.yaml)\" = audit-blocked ]"
for k in prod-release prod-promotion prod-checks-passed prod-promoted-by prod-note prod-change prod-approved-by prod-ci-check-runs; do
  check "record writes $k" "grep -q \"$k:\" $C/controls-record.yaml"
done

section "controls-record: interface (AC 4)"
required controls-record releaseType approvedBy authorizedBy
defaults controls-record change=none checksPassed=none ciCheckRuns=none note=none
varcount controls-record 7
order controls-record 'require-approval evidence evidence-change evidence-ci audit-blocked'
uses controls-record require-approval=fail evidence=set-metadata evidence-change=set-metadata evidence-ci=set-metadata audit-blocked=record-audit-event

section "controls-record: require-approval (AC 1)"
is "require-approval fires for exactly three cases" controls-record require-approval .if "\${{ success() && ((vars.releaseType == 'normal' && trim(string(vars.approvedBy ?? 'none')) in ['', 'none', 'null', '<nil>']) || (vars.releaseType == 'emergency' && trim(string(vars.authorizedBy ?? 'none')) in ['', 'none', 'null', '<nil>']) || vars.releaseType not in ['normal', 'emergency']) }}"
for w in approved authorized releaseType; do
  check "require-approval message mentions $w" "step controls-record require-approval | yq .config.message | grep -q $w"
done

section "controls-record: evidence (AC 2)"
is "evidence runs for every normal release and only then" controls-record evidence .if "\${{ success() && vars.releaseType == 'normal' }}"
is "evidence-change runs only for a normal release with a change" controls-record evidence-change .if "\${{ success() && vars.releaseType == 'normal' && trim(string(vars.change ?? 'none')) not in ['', 'none', 'null', '<nil>'] }}"
is "evidence-ci runs only for a normal release with CI check runs" controls-record evidence-ci .if "\${{ success() && vars.releaseType == 'normal' && trim(string(vars.ciCheckRuns ?? 'none')) not in ['', 'none', 'null', '<nil>'] }}"
for a in evidence evidence-change evidence-ci; do
  is "$a writes to the Freight being released" controls-record $a '.config.updates | (length | tostring) + " " + .[0].kind + " " + .[0].name' '1 Freight ${{ ctx.targetFreight.name }}'
done
is "evidence writes exactly its six keys" controls-record evidence '.config.updates[0].values | keys | sort | join(" ")' 'prod-approved-by prod-checks-passed prod-note prod-promoted-by prod-promotion prod-release'
is "evidence: prod-release is normal" controls-record evidence '.config.updates[0].values["prod-release"]' normal
is "evidence: prod-promotion is the promotion" controls-record evidence '.config.updates[0].values["prod-promotion"]' '${{ ctx.promotion }}'
has "evidence: prod-checks-passed is checksPassed" controls-record evidence '.config.updates[0].values["prod-checks-passed"]' vars.checksPassed
is "evidence: prod-promoted-by is the promotion's actor" controls-record evidence '.config.updates[0].values["prod-promoted-by"]' '${{ ctx.meta.promotion.actor }}'
is "evidence: prod-note is the note, exactly as typed" controls-record evidence '.config.updates[0].values["prod-note"]' "\${{ '\"' + string(vars.note) + '\"' }}"
has "evidence: prod-approved-by is approvedBy" controls-record evidence '.config.updates[0].values["prod-approved-by"]' vars.approvedBy
is "evidence-change writes only prod-change" controls-record evidence-change '.config.updates[0].values | keys | join(" ")' prod-change
has "evidence-change: prod-change is change" controls-record evidence-change '.config.updates[0].values["prod-change"]' vars.change
is "evidence-ci writes only prod-ci-check-runs" controls-record evidence-ci '.config.updates[0].values | keys | join(" ")' prod-ci-check-runs
is "evidence-ci: prod-ci-check-runs is ciCheckRuns, quoted" controls-record evidence-ci '.config.updates[0].values["prod-ci-check-runs"]' '${{ quote(vars.ciCheckRuns) }}'
check "controls-record writes no break-glass key" "[ -f $C/controls-record.yaml ] && ! grep -q 'break-glass-' $C/controls-record.yaml"

section "controls-record: blocked release (AC 3)"
is "audit-blocked type is prod-release-blocked" controls-record audit-blocked .config.type prod-release-blocked
is "audit-blocked retries 3 errors" controls-record audit-blocked .retry.errorThreshold 3
is "audit-blocked message unchanged" controls-record audit-blocked .config.message 'Prod release of Freight ${{ ctx.targetFreight.alias }} was stopped: a prod control failed or an approval was rejected. See promotion ${{ ctx.promotion }} for the step that stopped it.'

section "the whole set and the caller guide (AC 4, 5, 6 to 9)"
check "kargo-shared/controls holds exactly the seven tasks" "[ \"\$(cd $C && ls *.yaml | tr '\n' ' ')\" = 'controls-break-glass.yaml controls-checks.yaml controls-record.yaml controls-release-form.yaml gate-approval.yaml gate-jira.yaml gate-snow.yaml ' ]"
R=$C/README.md
for t in controls-release-form controls-checks gate-approval gate-snow gate-jira controls-break-glass controls-record; do
  check "README table has a row for $t" "[ \"\$(grep -c \"^| \\\`$t\\\` |\" $R)\" = 1 ]"
done
check "README marks the prod-stage example" "[ \"\$(grep -c '^<!-- example: prod-stage -->\$' $R)\" = 1 ]"
check "README marks the gate-only example" "[ \"\$(grep -c '^<!-- example: gate-only -->\$' $R)\" = 1 ]"
says() { _t=$2; check "README: $1" 'grep -qF -- "$_t" "$R"'; }   # says <description> <text>: the guide has that literal text on one line
says "the rules have a heading without a count" '## Rules for callers'
check "README: the link to the rules works and no count is left" "grep -qF '(#rules-for-callers)' $R && ! grep -qi 'four rules' $R"
says "rule 5 is about an if of the caller's own" '### 5. Start every `if` of your own with `success() &&`'
says "rule 5 says when Kargo skips a step" 'only when the step has no `if`'
says "rule 5 says the caller's own condition goes in brackets" 'put your own condition in brackets'
says "rule 5 says why the brackets matter" 'reads `success() && a || b` as `(success() && a) || b`'
says "rule 5 says a condition without brackets can run the step" 'can run the step after a failure'
says "rule 5 shows the bracketed form" "if: \${{ success() && (vars.region == 'eu') }}"
check "README: no if is shown with an unbracketed condition after success()" "! grep -qE 'if: .*success\(\) && [^(]' $R"
says "rule 2 says a Stage-level releaseType can switch the checks off too" 'and `controls-checks` too'
says "rule 2 names both places where a Stage sets vars" "Don't set them in the Stage's \`spec.vars\` or in"
says "policyCheck is known to block only on a ClusterPolicy set to Enforce" 'Only a Kyverno `ClusterPolicy` set to `Enforce` is known to block'
says "needs: gate-snow relies on ServiceNow" 'a change that is already in the Implement state passes at once'
says "rule 6 says never to pass a fixed emergency to a gate or the checks" 'Never pass a fixed `releaseType: emergency`'
says "limit: a Kargo admin can answer, approve and authorize" 'A Kargo admin can answer the form, approve and authorize'
says "needs: gate-jira relies on the Jira workflow" 'a ticket that starts in that status passes at once'
says "limit: the scans go by tag" 'use tags that are never pushed again'
says "limit: nothing compares who asks with who approves" 'Keep the groups separate'
says "limit: a failed incident call stops an authorized emergency" 'stops an emergency that was already authorized'
says "needs: the Jira project for a break glass incident" 'opens a `Task` in `jiraProject`'
says "limit: names the approval keys that can stay" '`prod-approved-by`, `prod-note`'
says "rule 5 says the controls come before any step that changes something" 'before any step that changes something outside'
says "rule 6 ties the form's release type to break glass and the record" '### 6. Take the release type from the form only with break glass and the record'
says "rule 6 says the record's approver has no other text in the value" 'with no other text in the value'
says "rule 2 says a Stage-level releaseType can switch a gate off" 'would make a gate skip itself'
says "the gate-only example says why it passes releaseType" '`releaseType: normal` on the call'
says "Kargo only checks that a required var has some text" 'only checks that a required var has some text'
check "README: no longer says Kargo treats an empty var as missing" "! grep -q 'treats an empty var as missing' $R"
says "the source commit is an annotation on the manifest and the index" 'annotation on its manifest and on its'
says "points to Kargo's guide for the annotation" 'working-with-freight#oci-image-annotations'
check "README: no longer calls the revision a label" "! grep -q 'revision\` label' $R"
says "ciEvidence needs a github.com sourceRepo" 'must start with `https://github.com/`'
says "has a section on what is needed first" '## What you need first'
says "needs: the Argo CD Application allows the Stage" 'kargo.akuity.io/authorized-stage: <project>:<stage>'
says "needs: groups as in the groups claim" 'groups you pass must be spelled'
says "needs: the shared secrets" '`github-pr-token` (key `token`) for `ciEvidence`, `jira-access-secret` for'
says "needs: the Jira project, issue type and approved status" 'a status named as in `approvedStatus`'
says "needs: Git credentials for a private sourceRepo" 'the project needs Git credentials'
says "limit: a cancelled ServiceNow change doesn't end the wait" 'cancelled ServiceNow change'
says "limit: evidence keys of an earlier promotion can stay" 'only add or overwrite keys'
says "the form produces the release type" 'The form produces the release type'
says "an emergency also writes prod-release and prod-promotion" 'also writes `prod-release` (emergency) and `prod-promotion`'
check "README: required vars go on the task call itself" "grep -q 'on the task call itself' $R"
check "README: on and off must be quoted" "grep -q 'Quote \"on\" and \"off\"' $R"
check "README: CI check names must be URL-safe" "grep -q 'URL-safe' $R"
check "README: the declined-ticket limit" "grep -qi 'declined' $R && grep -q 'abort' $R"
check "README: an aborted promotion leaves its ticket open" "grep -q 'leaves its ticket open' $R"
check "README: a mode that is a real boolean stops with an unclear error" "grep -q 'real boolean' $R"
check "README: the note is passed on exactly as typed" "grep -q 'exactly as typed' $R && grep -qF \"string(outputs['form']?.note ?? 'none')\" $R"
check "README: more than 100 check runs stops the release" "grep -q 'more than 100 check runs' $R"
check "README: the gate waits stop after 20 errors in total" "grep -q '20 errors in total' $R && grep -q 'does not reset' $R"
check "README: var changes stay backward compatible" "grep -q 'backward compatible' $R"
check "README: one H1, on the first line" "[ \"\$(grep -c '^# ' <(awk '/^\`\`\`/{f=!f; next} !f' $R))\" = 1 ] && head -1 $R | grep -q '^# '"
check "README: every code fence names a language" "[ \$(( \$(grep -c '^\`\`\`' $R) % 2 )) = 0 ] && [ \"\$(grep -c '^\`\`\`[a-z]' $R)\" = \"\$(( \$(grep -c '^\`\`\`' $R) / 2 ))\" ]"
check "README: no trailing spaces or tabs" "! grep -qE '[[:blank:]]\$' $R && ! grep -q \"\$(printf '\\t')\" $R"
check "root README mentions the control tasks on its kargo-shared/ line" "( cd $ROOT && grep 'kargo-shared/' README.md | grep -q 'controls' )"
check "caller examples fit the task files (e2e)" "python3 $ROOT/scripts/shared-controls/callers_e2e_test.py"
E2E="$(python3 "$ROOT/scripts/shared-controls/callers_e2e_test.py")"
check "the e2e test breaks the examples in twenty-two ways and finds each" '[ "$(printf "%s\n" "$E2E" | grep -c "^  PASS  fault found: ")" = 22 ] && ! printf "%s\n" "$E2E" | grep -q "^  FAIL"'
check "the e2e test's reading of an if accepts five safe forms" '[ "$(printf "%s\n" "$E2E" | grep -c "^  PASS  check i accepts: ")" = 5 ]'
check "the e2e test's reading of an if refuses fourteen unsafe or unclear forms" '[ "$(printf "%s\n" "$E2E" | grep -c "^  PASS  check i refuses: ")" = 14 ]'
for d in "has every if of its own as success() or success() && ( ... )" "sets no Stage-level var that a task declares" "calls the controls before any step that isn't a preparing step" "has break glass and the record when the release type comes from the form" "gives the record its approver from the gate and its authorizer from break glass"; do
  for e in prod-stage gate-only; do check "e2e: $e $d" 'printf "%s\n" "$E2E" | grep -qF "  PASS  $e: $d"'; done
done

finish
