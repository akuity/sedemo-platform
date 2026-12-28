# Shared Prod Controls Implementation Plan (PR 1)

**Goal:** Add seven ClusterPromotionTasks that give any Kargo project the governed-teams prod controls, plus a Jira change gate.

**Architecture:** One plain YAML file per task in `kargo-shared/controls/`, deployed by the existing `kargo-shared` Argo CD app. Callers list the tasks in their Stage and pass vars; tasks hand results on through `compose-output`. A shell test checks the files offline, an offline end-to-end test checks the README's caller examples against the task files, and a hand-applied Stage proves them live.

**Tech Stack:** Kargo v1.12.10 (the SE demo instance), yq, bash (3.2-compatible), git, helm, python3 (standard library only), kubeconform.

**Spec:** `docs/superpowers/specs/2026-12-28-shared-controls-design.md`

## Global Constraints

- Nothing under `governed-teams/` changes. The `gov-*` move is on hold.
- Port step config from `governed-teams/kargo-chart/templates/_prod-controls.tpl` and `templates/kargo/prod-controls.yaml`; keep audit event types and Freight keys identical.
- Only YAML that should be deployed goes under `kargo-shared/` (Argo CD recurses into it). Tests and the smoke Stage go in `scripts/shared-controls/`.
- Every `if:` starts with `success() &&`, except the blocked-release audit, which is exactly `${{ failure() }}`. Conditions are written in the exact forms the tests compare against; a long one may be folded over several lines.
- Optional vars default to `none`, never empty. A var's default never refers to another var: defaults are evaluated before the caller's values.
- Refer to steps in the same task through `task.outputs`.
- Free text (notes, names, tags) goes through `quote()` wherever it is a whole value, so `42` or `true` stays a string. The typed note is the exception: it is wrapped in quote marks, as `'"' + string(vars.note) + '"'`, because `quote()` adds escapes that stay in the text.
- Every `record-audit-event` has `retry.errorThreshold: 3`.
- Commit messages, code and documents never name an AI assistant or its tooling. No customer or staff names in files or commits.
- Nothing is pushed and nothing is merged to `main` until the user says so: a merge to `main` makes the `kargo-shared` app deploy the tasks to the shared Kargo instance. When asked, push with `git push -u origin feat/shared-controls`.
- Work in a git worktree, never in the main checkout, which has unrelated uncommitted edits.
- Every acceptance criterion has a check in `scripts/shared-controls/verify.sh` that runs offline and fails when the criterion is broken. The test snippets in this plan are a floor; `verify.sh` carries the full structural checks, which parse the YAML and look at the named step. `kubeconform` is the one exception: it downloads the schema, so it needs network access and is always a separate command, never called from `verify.sh`.
- The `jira` step's `createIssue` writes the new ticket key onto the Freight itself, under `jira-issue-key`, or under `issueAlias` when that is set (kargo-enterprise v1.12.7-ak.0, `pkg/promotion/runner/jira/jira.go`, `runCreateIssue`). No `set-metadata` step records a ticket key. Break glass never writes `jira-issue-key`.
- A required var that the caller leaves unset is refused by Kargo before any step runs (`missing value for variable`), so `validate` steps only see values that are set.
- Kargo expressions have no URL-encode function, so a CI check name goes into the GitHub URL as typed. `validate` accepts only URL-safe names (letters, digits, `.`, `_`, `~`, `-`), using the `matches` operator.
- Callers write check modes in quotes (`"on"`, `"off"`): Kubernetes reads a bare `on` as a boolean.

## Review Focus

1. A check set to `true` or `On` instead of `on`: the promotion stops, not silently skips the check. (Task 1)
2. `releaseType` empty or misspelled: the promotion stops, not skips both paths. (Tasks 1, 2, 3)
3. Emergency chosen on a Stage without `controls-break-glass`: the promotion stops before deploying. (Task 4)
4. A note that is only `42` or contains quotes: recorded as text. (Tasks 3, 4)
5. The Jira approver lookup fails: the release continues with the approver recorded as unknown. (Task 2)
6. A break-glass Jira incident: stored on the Freight as `break-glass-incident`, never as `jira-issue-key`, which the change gate owns. (Task 3)
7. A README example with a bare `on`: the end-to-end test fails. (Task 4)

## Interfaces shared by all tasks

Outputs come from a `compose-output` step with alias `output`, so a caller reads `outputs['<alias>'].<field>`. Vars without a default are required.

| Task | Required vars | Vars with defaults | Outputs |
|---|---|---|---|
| `controls-release-form` | `imageRepo`, `releaserGroup`, `breakGlassGroup` | | `type`, `note`, `requestedBy` |
| `controls-checks` | `imageRepo`, `imageScan`, `policyCheck`, `ciEvidence`, `secretScan`, `signature` | `releaseType=normal`, `policy=none`, `manifests=none`, `sourceRepo=none`, `ciCheckName=none`, `secretScanPath=.`, `githubTokenSecret=github-pr-token`, `signatureIdentity=none`, `signatureIssuer=https://token.actions.githubusercontent.com` | `passed`, `ciCheckRuns` |
| `gate-approval` | `approverGroup` | `releaseType=normal`, `checksPassed=none` | `approvedBy`, `change` |
| `gate-snow` | `summary` | `releaseType=normal`, `note=none`, `checksPassed=none`, `secretName=kargo-step-snow` | `approvedBy`, `change` |
| `gate-jira` | `summary` | `releaseType=normal`, `note=none`, `checksPassed=none`, `secretName=jira-access-secret`, `project=CHANGE`, `issueType=Task`, `approvedStatus=Approved` | `approvedBy`, `change` |
| `controls-break-glass` | the `controls-checks` required vars, `releaseType`, `breakGlassGroup`, `requestedBy`, `note` | the other `controls-checks` defaults, `incident=none`, `snowSecret=kargo-step-snow`, `jiraSecret=jira-access-secret`, `jiraProject=CHANGE` | `authorizedBy`, `incident` |
| `controls-record` | `releaseType`, `approvedBy`, `authorizedBy` | `change=none`, `checksPassed=none`, `ciCheckRuns=none`, `note=none` | |

Callers pass another task's output as `${{ outputs['gate']?.approvedBy ?? 'none' }}`.

---

### Task 1: Checks and the test harness

**Files:**
- Create: `scripts/shared-controls/verify.sh`, `kargo-shared/controls/controls-checks.yaml`

**Interfaces:**
- Produces: `controls-checks`; helpers in `verify.sh`: `check "<description>" '<shell test>'`, and `step <task> <alias>`, which prints that step as YAML (nothing when it is absent); the structural-check helpers below; variables `$ROOT` (worktree root) and `$C` (the controls directory, `CONTROLS_DIR` when set).

- [ ] **Step 1: Write `verify.sh`** with general checks that loop over `kargo-shared/controls/*.yaml`:
  - kind is `ClusterPromotionTask`, `metadata.name` equals the file name, no `metadata.namespace`
  - every step has `uses` and `as`; aliases are unique within a file
  - no var has an empty-string value; no var default contains `vars.`
  - every `if`, squeezed to one line, starts with `${{ success() && `, except alias `audit-blocked`, whose `if` is exactly `${{ failure() }}`
  - every `record-audit-event` step has `retry.errorThreshold` 3

  The loop fails when the directory has no task files. A missing tool is a FAIL, never a skip. The script uses only bash 3.2 features and checks itself for bash 4 constructs.

  Repo guards, run on every task: `bash governed-teams/tests/verify.sh` still prints `74 passed, 0 failed`, and `kargo-shared/controls/` holds only the seven task files and `README.md`. Whether a branch changed anything else under `governed-teams/` or `kargo-shared/` is checked by hand with `git diff` before the pull request, not by `verify.sh`.

  Self-tests: with `SHARED_CONTROLS_SELFTEST=1` the script runs only the general checks against `$C`. A normal run calls itself that way against an empty temporary directory (must exit non-zero) and against one bad task file that breaks all seven general rules (must print a FAIL for each).

  Helpers for the structural checks:

```bash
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
validates() {   # validates <task> <clause>...: validate is a fail step, first, not limited by release type, and has each clause
  local t=$1 c; shift
  check "$t: validate is the first step and uses fail" "[ \"\$(yq '.spec.steps[0].as' $C/$t.yaml)\" = validate ] && [ \"\$(step $t validate | yq .uses)\" = fail ]"
  check "$t: validate runs for every releaseType" "cond $t validate | grep -qF 'success() &&' && ! cond $t validate | grep -qE 'releaseType *(==|!=)'"
  for c in "$@"; do has "$t: validate fires on: $c" "$t" validate .if "$c"; done
}
```

  Two tables in `verify.sh`, `CONDITIONS` and `SHAPES`, pin every step of the seven tasks: the whole `if`, the step's keys, the keys of its config and its retry settings. A step that is missing, extra or changed fails, and self-tests change copies of the gates to prove it.

  The structural checks for `controls-checks` (written out in `verify.sh`) cover: the 15 vars and their defaults; step order and `uses`; every `validate` clause, that `validate` is first and runs for every `releaseType`, and that its message names each setting; each check's exact condition; each check's config; `passed` falling back to `none`; `ciCheckRuns`; `check_name`; `githubTokenSecret`.

  And for `controls-checks`:

```bash
for a in validate image-scan policy-check ci-evidence clone-release-source secret-scan signature output; do
  check "controls-checks has $a" "[ -n \"\$(step controls-checks $a)\" ]"
done
for v in imageScan policyCheck ciEvidence secretScan signature; do
  check "$v has no default" "[ \"\$(yq '.spec.vars[] | select(.name==\"$v\") | has(\"value\")' $C/controls-checks.yaml)\" = false ]"
  check "validate rejects a bad $v" "step controls-checks validate | grep -q \"vars.$v not in \['on', 'off'\]\""
done
check "validate rejects a bad releaseType" "step controls-checks validate | grep -q \"vars.releaseType not in \['normal', 'emergency'\]\""
check "no blocking check continues on error" "! grep -q continueOnError $C/controls-checks.yaml"
```

- [ ] **Step 2: Run it.** `bash scripts/shared-controls/verify.sh` → FAIL, `controls-checks.yaml` missing.
- [ ] **Step 3: Write `controls-checks.yaml`.**
  - `validate` is `uses: fail`, first in the file, and runs for every `releaseType`. It fires on a bad mode, a bad `releaseType`, `policyCheck` on with `policy` or `manifests` not given, `ciEvidence` on with a `sourceRepo` that doesn't start with `https://github.com/`, `secretScan` on with `sourceRepo` not given, `signature` on with `signatureIdentity` not given (not given means `none`, empty, blank or null), or a `ciCheckName` that is not `none` and not URL-safe (`!(vars.ciCheckName matches '^[A-Za-z0-9._~-]+$')`). Its message names the settings to look at. An unset mode never reaches it: Kargo refuses the call first.
  - Each check's `if` is exactly `${{ success() && vars.releaseType == 'normal' && vars.<mode> == 'on' }}`. `clone-release-source` follows `secretScan`.
  - Build the CI URL inside the step: `${{ replace(trimSuffix(vars.sourceRepo, '.git'), 'https://github.com/', 'https://api.github.com/repos/') }}`, then the commit path, then `${{ vars.ciCheckName == 'none' ? '' : '&check_name=' + vars.ciCheckName }}`. The token is `sharedSecret(vars.githubTokenSecret).token`.
  - `passed` joins the names used today (`image scan`, `policy check`, `CI evidence`, `secret scan`, `signature`) for checks that are `on`, separated by `, `, and is `none` when no check is on.
  - `ciCheckRuns` is `${{ quote(task.outputs['ci-evidence']?.checkRuns ?? 'none') }}`.
- [ ] **Step 4: Run the test** → all pass. Then validate the schema (a separate command; it needs network access):

```bash
kubeconform -strict -summary -schema-location 'https://raw.githubusercontent.com/akuity/kargo/v1.12.10/ui/src/gen/schema/clusterpromotiontasks.kargo.akuity.io_v1alpha1.json' kargo-shared/controls/*.yaml
```

  Expected: 0 invalid, 0 errors.
- [ ] **Step 5: Commit** `feat(kargo-shared): shared release checks task (#239)`

### Task 2: Change gates

**Files:**
- Create: `kargo-shared/controls/gate-approval.yaml`, `gate-snow.yaml`, `gate-jira.yaml`
- Modify: `scripts/shared-controls/verify.sh`

**Interfaces:**
- Consumes: `check` and `step` from Task 1.
- Produces: three gates with the same outputs, so a Stage can swap one for another.

- [ ] **Step 1: Add failing tests**

```bash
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
```

  The structural checks for the gates (written out in `verify.sh`) cover: each gate's vars, defaults, step order and `uses`; `validate` running for every `releaseType`; every other step, `output` included, limited to `normal`; `gate-approval` `required: true`; `gate-snow` `approvedBy` `ServiceNow`; `gate-jira` `pollInterval: 30s`, `lower(`, no `issueAlias`, no `set-metadata` step, and the comment above the create step.

- [ ] **Step 2: Run** → the new checks FAIL.
- [ ] **Step 3: Write the gates.** Every step except `validate` runs only for `releaseType == 'normal'`, the `output` step included, so on an emergency a gate returns nothing.
  - `gate-approval`: aliases `validate`, `change-approval`, `audit-approved`, `output`. `change` is `none`.
  - `gate-snow`: aliases `validate`, `change-request`, `change-approved`, `audit-approved`, `output`. `approvedBy` is `ServiceNow`; `change` is the change number.
  - `gate-jira`: aliases `validate`, `change-request` (create), `change-approved` (wait, `pollInterval: 30s`), `issue` (search with changelog), `approval` (latest move into the approved status), `audit-approved`, `output`. There is no `ticket` step: the create step itself writes `jira-issue-key` on the Freight, and a YAML comment above it says so (`# The create step itself records the ticket key on the Freight as jira-issue-key.`). Compare statuses with `lower()`, because the wait ignores case. The create step also shows a link to the ticket. The search step's output is the issue itself, not `.issue`.
- [ ] **Step 4: Run the test and kubeconform** → all pass.
- [ ] **Step 5: Commit** `feat(kargo-shared): approval, ServiceNow and Jira change gates (#239)`

### Task 3: Release form and break glass

**Files:**
- Create: `kargo-shared/controls/controls-release-form.yaml`, `controls-break-glass.yaml`
- Modify: `scripts/shared-controls/verify.sh`

**Interfaces:**
- Consumes: the check steps from Task 1 and the Jira create step from Task 2, as the source to copy.
- Produces: `controls-release-form` and `controls-break-glass`, as in the interface table.

- [ ] **Step 1: Add failing tests**

```bash
for a in image-scan policy-check ci-evidence clone-release-source secret-scan signature; do
  check "break glass: $a reports only" "[ \"\$(step controls-break-glass $a | yq .continueOnError)\" = true ]"
  check "break glass: $a matches controls-checks" "diff <(step controls-checks $a | yq .config) <(step controls-break-glass $a | yq .config)"
done
check "break glass needs the group" "step controls-break-glass break-glass-approval | yq -e '.config.approvers[0].required == true' >/dev/null"
check "break glass rejects a bad incident" "step controls-break-glass validate | grep -q \"not in \['none', 'servicenow', 'jira'\]\""
check "the note is kept as typed" "step controls-break-glass break-glass-record | grep -qF 'string(vars.note)' && step controls-release-form output | grep -qF \"string(task.outputs['release-type'].values.note)\""
check "form needs a note" "[ \"\$(step controls-release-form release-type | yq .config.schema.properties.note.minLength)\" = 3 ]"
```

  The structural checks for the form and break glass (written out in `verify.sh`) cover: the form's responders, wording and schema; break glass's 22 vars, step order and `uses`; the mode and input rules in `validate`; each step's emergency-only condition; the incident step conditions; `issueAlias: break-glass-incident`; that `jira-issue-key` appears nowhere in the file; audit type `break-glass`; the six Freight keys of `break-glass-record`.

- [ ] **Step 2: Run** → the new checks FAIL.
- [ ] **Step 3: Write both files.**
  - Form: aliases `release-type`, `output`. Same wording and schema as today.
  - Break glass: every step except `validate` runs only for `releaseType == 'emergency'`. Aliases: `validate`, the six check steps, `break-glass-approval`, `incident-snow`, `incident-jira`, `audit-break-glass`, `break-glass-record`, `incident-record`, `output`. CI evidence waits 1m, not 10m. `validate` also applies the mode and input rules from Task 1, and rejects an `incident` that is not `none`, `servicenow` or `jira`.
  - `incident-jira` creates a ticket of type `Task` (hardcoded) with `issueAlias: break-glass-incident`, so the create step itself writes the key on the Freight under that name. Break glass never writes `jira-issue-key`.
  - `break-glass-record` writes six keys: `prod-release`, `prod-promotion`, `break-glass-requested-by`, `break-glass-authorized-by`, `break-glass-reason`, `break-glass-review`. `incident-record` runs only for `incident == 'servicenow'` and writes `break-glass-incident` with the incident number. With `incident` `none`, that key is absent.
- [ ] **Step 4: Run the test and kubeconform** → all pass.
- [ ] **Step 5: Commit** `feat(kargo-shared): release form and break glass tasks (#239)`

### Task 4: Record task and caller guide

**Files:**
- Create: `kargo-shared/controls/controls-record.yaml`, `kargo-shared/controls/README.md`, `scripts/shared-controls/callers_e2e_test.py`
- Modify: `scripts/shared-controls/verify.sh`, `README.md` (the `kargo-shared/` line)

**Interfaces:**
- Consumes: outputs of every earlier task.
- Produces: `controls-record`, always the last control before the deploy.

- [ ] **Step 1: Add failing tests**

```bash
check "record stops a release nobody approved" "step controls-record require-approval | yq .if | grep -q \"vars.approvedBy == 'none'\""
check "record stops an emergency nobody authorized" "step controls-record require-approval | yq .if | grep -q \"vars.authorizedBy == 'none'\""
check "blocked audit runs on failure" "[ \"\$(step controls-record audit-blocked | yq .if)\" = '\${{ failure() }}' ]"
check "blocked audit is last" "[ \"\$(yq '.spec.steps[-1].as' $C/controls-record.yaml)\" = audit-blocked ]"
for k in prod-release prod-promotion prod-checks-passed prod-promoted-by prod-note prod-change prod-approved-by prod-ci-check-runs; do
  check "record writes $k" "grep -q \"$k:\" $C/controls-record.yaml"
done
```

  The structural checks for the record task and the README (written out in `verify.sh`) cover: `require-approval`'s exact condition, with its `releaseType` clause so any other value fails; the conditions on `evidence-change` and `evidence-ci`, which treat `none`, empty, blank and null alike; the note as `'"' + string(vars.note) + '"'`; audit type `prod-release-blocked`; the README's table rows, example markers and caller rules.

- [ ] **Step 2: Run** → the new checks FAIL.
- [ ] **Step 3: Write `controls-record.yaml`.** Aliases in order: `require-approval` (`uses: fail`; normal needs `approvedBy`, emergency needs `authorizedBy`, anything else fails; `none`, empty, blank, null and the texts `null` and `<nil>` all count as nobody), `evidence`, `evidence-change` (only when `change` isn't `none`), `evidence-ci` (only when `ciCheckRuns` isn't `none`), `audit-blocked`. Evidence steps run for `normal` only.
- [ ] **Step 4: Write the README:** the interface table above, one full prod Stage example, one gate-only example, the declined-ticket limit, and the rule that var changes stay backward compatible. The examples are marked `<!-- example: prod-stage -->` and `<!-- example: gate-only -->` and write the check modes as `"on"` and `"off"`, in quotes. The README also tells callers to quote `"on"` and `"off"` (Kubernetes reads a bare `on` as a boolean), to pass every required var on the task call itself (a var on the Stage's promotionTemplate is shared by every task call and replaces task defaults of the same name), and that CI check names must be URL-safe.
- [ ] **Step 5: Write the end-to-end test** `scripts/shared-controls/callers_e2e_test.py` (python3 standard library, `yq -o=json` for parsing; `verify.sh` runs it last). For both README examples it checks that every called task exists, every required var is passed on the call, no unknown var is passed, every `outputs['<alias>']` read names a field the task produces and uses `?.` with a `??` fallback, and, on the raw example text, that no `value:` is a bare `on`, `off` or other YAML 1.1 boolean word. It also checks that every `if` of the caller's own is `success()` alone or `success() && ( ... )` with the bracket closing at the very end, that every task that takes `releaseType` gets it on the call (the form's type, or `normal` on a Stage without the form), that the Stage sets no var with the name of a task var in `spec.vars` or in `promotionTemplate.spec.vars`, that the controls come before any step that isn't a preparing step, that a gate takes the form's release type only when break glass and the record are called, and that the record gets its approver from the gate and its authorizer from break glass. It breaks the examples in memory in twenty-two ways and checks that each fault is reported.
- [ ] **Step 6: Run the test and kubeconform** → all pass.
- [ ] **Step 7: Commit** `feat(kargo-shared): release record task and caller guide (#239)`

### Task 5: Prove it live

Changes the shared Kargo instance and opens real Jira tickets. **Ask before Step 2.**

**Files:**
- Create: `scripts/shared-controls/smoke-stage.yaml`, as an uncommitted file (or on a local throwaway branch). The spec says the smoke Stage never reaches `main`, so it is never committed to the PR branch.

**Interfaces:**
- Consumes: all seven tasks.

- [ ] **Step 1: Write the smoke Stage:** `controls-smoke` in `team-ada`, manual, Freight direct from Warehouse `akkoma-release`, `imageRepo` `ghcr.io/adamancini/akkoma`. It calls form, checks, `gate-jira`, break glass and record, then stops. Only `ciEvidence` is `"on"`, with `sourceRepo` `https://github.com/adamancini/akkoma-helm`; the other four modes are passed as `"off"`, in quotes. The file stays uncommitted.
- [ ] **Step 2: Apply by hand** with `kargo apply -f kargo-shared/controls/ -f scripts/shared-controls/smoke-stage.yaml`. The tasks have new names, so no existing demo changes.
- [ ] **Step 3: Blocked run.** Set `ciCheckName` to `does-not-exist` and promote. Expected: `ci-evidence` fails, no Jira ticket opens, and a `prod-release-blocked` event is recorded.
- [ ] **Step 4: Good run.** Remove `ciCheckName`, promote, choose normal with note `42`, and move the ticket to Approved. Expected: the promotion succeeds; the Freight has `prod-note: "42"`, `prod-change`, `prod-approved-by` and `jira-issue-key` (written by the create step); the audit event names the approver. If the image has no source commit label, switch to `imageScan` and say so.
- [ ] **Step 5: Repeat run.** Promote the same Freight again. Expected: a second ticket opens and the promotion waits. Abort it and close the ticket.
- [ ] **Step 6: Rejected approval.** Swap in `gate-approval` and reject. Expected: a `prod-release-blocked` event.
- [ ] **Step 7: Clean up.** Delete the `controls-smoke` Stage. Leave the tasks only if the PR is about to merge. Delete the smoke Stage file, and the throwaway branch if one was used.
- [ ] **Step 8: Report.** Put the results in the PR description. Nothing is committed for this task: `git ls-files scripts/shared-controls/smoke-stage.yaml` prints nothing on the PR branch.

Not proven live: `gate-snow` (needs a working ServiceNow instance) and break glass (needs someone in `sedemo-breakglass`). The PR says so.

### Task 6: Review

- [ ] **Step 1:** Run `bash scripts/shared-controls/verify.sh` and `bash governed-teams/tests/verify.sh`. Expected: no failures; governed-teams still 74 passed.
- [ ] **Step 2:** `git diff --stat $(git merge-base origin/main HEAD) -- governed-teams` prints nothing.
- [ ] **Step 3:** Run a code review of the whole diff, then check the diff against the repository's standing instructions. Fix what they find, or record why a finding was left.
- [ ] **Step 4:** Stop. Don't merge to `main` and don't push until the user says so: a merge deploys the tasks to the shared Kargo instance.
