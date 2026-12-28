# Shared prod controls and Jira gate: design

Issue: #239 (parent #114). Unblocks #241 (regulated-release) and #245 (platform-golden-path).

## Why

The governed-teams prod controls are rendered into each tenant by its Helm
chart, so no other demo can use them, and the change gate is one platform-wide
setting with no Jira option. #241 needs a Jira Stage and a ServiceNow Stage
side by side.

## Goals

- Any Kargo project can call the controls with its own vars.
- Each Stage picks its own gate: Kargo approval, ServiceNow or Jira.
- `gov-*` tenants keep the same checks, approvals, audit events and Freight
  records.

## Non-goals

- Building regulated-release or changing other demos to use the tasks.
- New kinds of checks.
- Letting tenants choose or change prod controls.

## Approaches

1. **Several small ClusterPromotionTasks (chosen).** Stages combine what they
   need. They list a few more steps.
2. One large task with switches. Smallest change for `gov-*`, but every
   promotion shows skipped steps and a gate can't be used cleanly on its own.
3. A shared Helm template. Demos written as plain YAML can't call it.

## Kargo behavior this relies on

Read in Kargo source at v1.12.0 and v1.13.0-rc.6:

- A task can't call another task, and Kargo refuses a Stage that has an `if`
  on a step that calls a task. Conditions go inside the task and are driven by vars.
- `success()` and `failure()` cover the whole promotion, not only the task.
- A step with an `if` is evaluated even after an earlier step failed, and `&&`
  binds tighter than `||` and `? :`. A caller's own condition is therefore
  written `success() && ( ... )`, with brackets round the caller's part.
- A var with an empty value counts as missing. Optional vars need a non-empty
  default such as `none`.
- Vars are evaluated for every step in a task, even skipped ones. Vars that
  read another task's output use `?.` and `??` so they never error.
- `continueOnError` is fixed, not an expression. Blocking and report-only
  checks need separate steps.

Read at v1.12.10, and in kargo-enterprise at v1.12.7-ak.0 for the `jira` step:

- The `jira` step's `createIssue` writes the new ticket key onto the Freight
  itself, under `jira-issue-key`, or under `issueAlias` when that is set. No
  separate step is needed to record it.
- A required var that the caller leaves unset is refused before any step runs,
  so a `validate` step only sees values that are set.
- Expressions have no URL-encode function. The `matches` operator is available.

## Shared tasks

Plain YAML in `kargo-shared/`, kind `ClusterPromotionTask`, deployed by the
existing `kargo-shared` app.

| Task | Does | Outputs |
|---|---|---|
| `controls-release-form` | Asks normal or emergency, plus a note | `type`, `note`, `requestedBy` |
| `controls-checks` | Image scan, policy check, CI evidence, secret scan, signature. Any failure blocks | `passed` (names of the checks that ran), `ciCheckRuns` |
| `gate-approval` | Waits for a Kargo group to approve | `approvedBy`, `change` |
| `gate-snow` | Raises a ServiceNow change and waits for Implement | `approvedBy`, `change` |
| `gate-jira` | Opens a Jira ticket and waits for the approved status | `approvedBy`, `change` |
| `controls-break-glass` | Report-only checks, break-glass approval, optional incident, audit event, Freight record | `authorizedBy`, `incident` |
| `controls-record` | Writes the evidence to the Freight, or a `prod-release-blocked` event if anything failed | none |

A governed prod Stage calls, in order: form, checks, one gate, break glass,
record, then deploys. `controls-record` sits before the deploy so a deploy
failure isn't recorded as a blocked release. A Stage that only needs a gate,
like the change Stages in #241, calls one `gate-*` task.

- Each check is a var set to `"on"` or `"off"`, with no default. Any other value,
  or a check that is on without its inputs, stops the promotion.
- An unknown `releaseType` stops the promotion. `controls-record` also stops it
  when nobody approved, so an emergency release can't pass on a Stage that
  doesn't call `controls-break-glass`.
- Normal-path tasks take `releaseType` (default `normal`) and skip themselves
  for `emergency`. `controls-break-glass` runs only for `emergency`.
- Groups, secret names, repos and paths are vars. The policy file comes from
  the caller, because the caller has already cloned it.
- Each gate writes its own `approved` audit event.
- A CI check name goes into the GitHub URL as typed, so it must be URL-safe
  (letters, digits, `.`, `_`, `~`, `-`). Any other name stops the promotion.

## Jira gate

1. Open a ticket: project, summary and approved status are vars, defaulting to
   `CHANGE` and `Approved`.
2. Record the ticket on the Freight and link it on the promotion. The create
   step does both itself, so the gate has no separate step for either.
3. Wait for the approved status, giving up after 20 Jira errors in total.
4. Look up who approved it in the ticket's changelog. If the lookup fails, the
   approver is recorded as unknown and the release continues.
5. Write the audit event. The Jira name goes in the message and data, not the
   actor, because it isn't a Kargo identity.

The ticket, link and wait flow comes from `apps/team-namho`; the approver
lookup and error tolerance come from `apps/team-ada`.

**A new ticket per promotion**, as the ServiceNow gate does. Both existing
versions reuse one ticket per Freight, so a repeat release would pass on the old
approval. The cost is that an aborted promotion leaves an open ticket.

Break glass gets `incident: none | servicenow | jira`. A Jira incident is
created with `issueAlias: break-glass-incident`, so it is stored on the Freight
under that key and never under `jira-issue-key`, which belongs to the change
gate.

## governed-teams changes

- `platform-controls.yaml` stays the policy. The chart passes its values to the
  tasks as vars. `changeGate` accepts `approval`, `servicenow` or `jira`;
  `breakGlass.incident` accepts `audit`, `servicenow` or `jira`.
- The chart's own `prod-controls` task and `_prod-controls.tpl` are removed.
- Guardrails don't change: tenant steps still can't call any task.
- `tests/verify.sh` checks the calls in the prod Stage and the shared task
  files instead of the rendered task. Every current claim keeps a test.
- `cluster-policies/kargo-prod-stages.yaml` requires the new tasks by name.
- README and DEMO are updated.

**Visible difference for `gov-*`:** the promotion shows several task groups
instead of one. Checks, approvers, audit event types and Freight keys stay the
same.

## Known limit

Moving a Jira ticket to a declined status doesn't end the wait: Kargo only
watches for the approved status. Someone has to abort the promotion, and an
aborted promotion records no blocked event.

## Risk

A merge to `kargo-shared` reaches every caller at once. Mitigations: the tests
run against the shared files, and changes to a task's vars must stay backward
compatible.

## Rollout

1. **PR 1, additive:** the shared tasks and their tests. Prove `gate-jira` and
   `controls-checks` before merging, with a temporary `controls-smoke` Stage
   applied by hand in `team-ada`. It deploys nothing and never reaches `main`.
2. **PR 2, on hold:** move `gov-*` to the shared tasks. Doesn't start until the
   proposed changes have been shown to the team and agreed. Nothing under
   `governed-teams/` changes before then. Verify with one normal release on a
   `gov-*` tenant.

## Done when

- A non-governed Stage passes `controls-checks` and `gate-jira` end to end.
- A failed check and a rejected Kargo approval each record a blocked release.
- `governed-teams/tests/verify.sh` passes.
- A `gov-*` normal release leaves the same Freight keys and audit event types
  as before.

## Left to the builder

Var names, file layout in `kargo-shared/`, message wording, and how the tests
parse the shared files.
