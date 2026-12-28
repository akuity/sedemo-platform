# Shared prod controls

These seven Kargo tasks add release controls to a prod Stage in any project.
Each one is a `ClusterPromotionTask`, so a Stage calls it by name and copies no
YAML.

To start, copy [the full prod Stage](#example-1-a-full-prod-stage) or
[the gate-only Stage](#example-2-only-a-gate), then read
[the rules for callers](#rules-for-callers). Check
[what you need first](#what-you-need-first).

## Call order

Call the tasks in this order, before the first deploy step:

1. `controls-release-form` asks whether the release is normal or an emergency,
   and why.
2. `controls-checks` runs the release checks. A failed check stops the release.
3. One gate waits for approval: `gate-approval` in Kargo, `gate-snow` in
   ServiceNow or `gate-jira` in Jira. They have the same outputs, so you can
   swap one for another.
4. `controls-break-glass` handles an emergency. The checks run but only report,
   and someone in the break-glass group must authorize the release.
5. `controls-record` stops a release nobody approved, and stores the evidence on
   the Freight.

Every release goes through all five calls. The form produces the release type.
Each later task takes it as its `releaseType` var and skips the work that isn't
for it: the checks and the gate do nothing for an emergency, and break glass
does nothing for a normal release.

`controls-record` comes before the deploy for two reasons. It can still stop a
release that has no approval. It also records a `prod-release-blocked` audit
event when anything before it failed, and a failed deploy is not a blocked
release.

## Tasks

A var without a default is required. Read only the outputs listed here:
`gate-jira` also exposes `transition`, which may change.

| Task | Required vars | Vars with defaults | Outputs |
|---|---|---|---|
| `controls-release-form` | imageRepo, releaserGroup, breakGlassGroup | | type, note, requestedBy |
| `controls-checks` | imageRepo, imageScan, policyCheck, ciEvidence, secretScan, signature | releaseType=normal, policy=none, manifests=none, sourceRepo=none, ciCheckName=none, secretScanPath=., githubTokenSecret=github-pr-token, signatureIdentity=none, signatureIssuer=`https://token.actions.githubusercontent.com` | passed, ciCheckRuns |
| `gate-approval` | approverGroup | releaseType=normal, checksPassed=none | approvedBy, change |
| `gate-snow` | summary | releaseType=normal, note=none, checksPassed=none, secretName=kargo-step-snow | approvedBy, change |
| `gate-jira` | summary | releaseType=normal, note=none, checksPassed=none, secretName=jira-access-secret, project=CHANGE, issueType=Task, approvedStatus=Approved | approvedBy, change |
| `controls-break-glass` | the controls-checks required vars, releaseType, breakGlassGroup, requestedBy, note | the other controls-checks defaults, incident=none, snowSecret=kargo-step-snow, jiraSecret=jira-access-secret, jiraProject=CHANGE | authorizedBy, incident |
| `controls-record` | releaseType, approvedBy, authorizedBy | change=none, checksPassed=none, ciCheckRuns=none, note=none | (none) |

Some check settings need another var. The promotion stops if it is missing:

- `policyCheck` needs `policy` and `manifests`: files that an earlier step has
  cloned and rendered.
  Only a Kyverno `ClusterPolicy` set to `Enforce` is known to block
  the release. A violation of a policy set to `Audit` is a warning, and the
  check still counts as passed.
- `ciEvidence` and `secretScan` need `sourceRepo`: the GitHub repo the image is
  built from. For `ciEvidence` it must start with `https://github.com/`, so the
  GitHub token is only ever sent to GitHub. `ciEvidence` counts a check run
  that ended `skipped` or `neutral` as passed.
- `signature` needs `signatureIdentity`: a regular expression for the workflow
  that signs the image.

Give `controls-break-glass` the same check settings as `controls-checks`. Set
its `incident` to `servicenow` or `jira` to open an incident for each emergency.

## What you need first

- The Argo CD Application that the Stage updates must allow it, with the
  annotation `kargo.akuity.io/authorized-stage: <project>:<stage>`.
- The groups you pass must be spelled as they appear in the users' groups
  claim.
- The shared secrets that your tasks read must exist in the Kargo instance:
  `github-pr-token` (key `token`) for `ciEvidence`, `jira-access-secret` for
  Jira and `kargo-step-snow` for ServiceNow. These are the default names, and
  each is a var. `gate-approval` needs none.
- For `gate-jira`, the Jira project (default `CHANGE`) must have the issue type
  (default `Task`) and a status named as in `approvedStatus` (default
  `Approved`).
  `gate-jira` relies on the Jira workflow. Whoever can move the ticket to that
  status approves the release, and
  a ticket that starts in that status passes at once.
  With `incident` set to `jira`, break glass
  opens a `Task` in `jiraProject` (default `CHANGE`), so that project needs
  the issue type `Task`.
- `gate-snow` relies on ServiceNow in the same way. Whoever can approve the
  change approves the release, and
  a change that is already in the Implement state passes at once.
- For `ciEvidence` and `secretScan`, the image must have the
  `org.opencontainers.image.revision` annotation on its manifest and on its
  index. A label in the image config isn't read. Kargo's guide
  [Working with Freight](https://docs.kargo.io/user-guide/how-to-guides/working-with-freight#oci-image-annotations)
  shows how to add it.
- For `secretScan` on a private `sourceRepo`, the project needs Git credentials
  for that repo.

## Example 1: a full prod Stage

This Stage has all five controls, with a Jira gate. Replace the project, image,
repo and group names with yours.

<!-- example: prod-stage -->
```yaml
apiVersion: kargo.akuity.io/v1alpha1
kind: Stage
metadata:
  name: prod
  namespace: my-app
spec:
  requestedFreight:
  - origin: {kind: Warehouse, name: my-app}
    sources: {stages: [staging]}
  promotionTemplate:
    spec:
      steps:
      # 1. Normal or emergency, and why.
      - task: {name: controls-release-form, kind: ClusterPromotionTask}
        as: form
        vars:
        - name: imageRepo
          value: ghcr.io/example/my-app
        - name: releaserGroup
          value: my-app-releasers
        - name: breakGlassGroup
          value: my-app-break-glass

      # 2. The checks. They block a normal release. To turn on policyCheck or
      # signature, set the vars it needs too (listed under Tasks).
      - task: {name: controls-checks, kind: ClusterPromotionTask}
        as: checks
        vars:
        - name: releaseType
          value: ${{ outputs['form']?.type ?? 'none' }}
        - name: imageRepo
          value: ghcr.io/example/my-app
        - name: imageScan
          value: "on"
        - name: policyCheck
          value: "off"
        - name: ciEvidence
          value: "on"
        - name: secretScan
          value: "on"
        - name: sourceRepo
          value: https://github.com/example/my-app
        - name: signature
          value: "off"

      # 3. One gate. This one waits for a Jira ticket.
      - task: {name: gate-jira, kind: ClusterPromotionTask}
        as: gate
        vars:
        - name: releaseType
          value: ${{ outputs['form']?.type ?? 'none' }}
        - name: summary
          value: Prod release of my-app ${{ imageFrom('ghcr.io/example/my-app').Tag }}
        - name: note
          value: ${{ '"' + string(outputs['form']?.note ?? 'none') + '"' }}
        - name: checksPassed
          value: ${{ outputs['checks']?.passed ?? 'none' }}

      # 4. Break glass, for an emergency. Same check settings as in 2.
      - task: {name: controls-break-glass, kind: ClusterPromotionTask}
        as: break-glass
        vars:
        - name: releaseType
          value: ${{ outputs['form']?.type ?? 'none' }}
        - name: requestedBy
          value: ${{ outputs['form']?.requestedBy ?? 'none' }}
        - name: note
          value: ${{ '"' + string(outputs['form']?.note ?? 'none') + '"' }}
        - name: breakGlassGroup
          value: my-app-break-glass
        - name: imageRepo
          value: ghcr.io/example/my-app
        - name: imageScan
          value: "on"
        - name: policyCheck
          value: "off"
        - name: ciEvidence
          value: "on"
        - name: secretScan
          value: "on"
        - name: sourceRepo
          value: https://github.com/example/my-app
        - name: signature
          value: "off"

      # 5. Stop a release nobody approved, and keep the evidence.
      - task: {name: controls-record, kind: ClusterPromotionTask}
        as: record
        vars:
        - name: releaseType
          value: ${{ outputs['form']?.type ?? 'none' }}
        - name: approvedBy
          value: ${{ outputs['gate']?.approvedBy ?? 'none' }}
        - name: authorizedBy
          value: ${{ outputs['break-glass']?.authorizedBy ?? 'none' }}
        - name: change
          value: ${{ outputs['gate']?.change ?? 'none' }}
        - name: checksPassed
          value: ${{ outputs['checks']?.passed ?? 'none' }}
        - name: ciCheckRuns
          value: ${{ outputs['checks']?.ciCheckRuns ?? 'none' }}
        - name: note
          value: ${{ '"' + string(outputs['form']?.note ?? 'none') + '"' }}

      # Deploy.
      - uses: argocd-update
        config:
          apps:
          - name: my-app-prod
            sources:
            - repoURL: https://github.com/example/my-app-config
              kustomize:
                images:
                - repoURL: ghcr.io/example/my-app
                  tag: ${{ imageFrom('ghcr.io/example/my-app').Tag }}
```

To use another gate, change the name of the task in step 3 and its vars.
`gate-approval` takes `approverGroup`, and has no `summary` or `note`. Keep the
alias `gate`, and `controls-record` needs no change.

A task's outputs are missing when its work was skipped. That is why each read of
another task has `?.` and ends in `?? 'none'`.

Kargo only checks that a required var has some text in the Stage. It doesn't
check what an expression turns out to be: a read without a fallback turns out
null, and one that ends in `?? ''` turns out empty. For an approver, and for an
input that a check needs (`policy`, `manifests`, `sourceRepo`,
`signatureIdentity`), the tasks treat null, empty and `none` alike as not given,
so `controls-record` stops a release whose approver is any of them. It reads
`change` and `ciCheckRuns` the same way, and then leaves them out of the
evidence. An empty `ciCheckName` stops the promotion. An empty `note` leaves
the note out of the ticket's description, where `none` puts "Prod release"
there.

## Example 2: only a gate

This Stage waits for one approval in Kargo and then deploys. It keeps no
evidence on the Freight and records no `prod-release-blocked` event. It passes
`releaseType: normal` on the call, so nothing else in the Stage can switch the
gate off.

<!-- example: gate-only -->
```yaml
apiVersion: kargo.akuity.io/v1alpha1
kind: Stage
metadata:
  name: prod
  namespace: my-app
spec:
  requestedFreight:
  - origin: {kind: Warehouse, name: my-app}
    sources: {stages: [staging]}
  promotionTemplate:
    spec:
      steps:
      - task: {name: gate-approval, kind: ClusterPromotionTask}
        as: gate
        vars:
        - name: approverGroup
          value: my-app-approvers
        - name: releaseType
          value: normal
      - uses: argocd-update
        config:
          apps:
          - name: my-app-prod
            sources:
            - repoURL: https://github.com/example/my-app-config
              kustomize:
                images:
                - repoURL: ghcr.io/example/my-app
                  tag: ${{ imageFrom('ghcr.io/example/my-app').Tag }}
```

## Rules for callers

### 1. Quote "on" and "off"

Write `value: "on"`, not `value: on`. Kubernetes reads a bare on, off, true or
false as a boolean, and a var must be text. The API server should refuse the
Stage when you apply it. Any other text, such as `"true"`, stops the promotion
with a clear message.

### 2. Pass required vars on the task call

Set every required var on the task call itself: under `vars` of the step that
has `task:`. A required var that is missing stops the promotion before any step
runs.

Don't set them in the Stage's `spec.vars` or in
its `promotionTemplate.spec.vars`. Kargo joins the two lists, and every task
call in the Stage shares those vars. They also replace the default of any task
var with the same name, such as `releaseType`, `note` or `approvedStatus`. A
Stage-level `releaseType` of `emergency` would make a gate skip itself,
and `controls-checks` too. A var on the task call wins, which is why the
gate-only example passes `releaseType: normal` there, and why the first example
passes the form's type to every task that takes `releaseType`.

### 3. Use a URL-safe CI check name

`ciCheckName` must be URL-safe: only letters, digits, `.`, `_`, `~` and `-`. The
name goes into the GitHub request URL as typed, because Kargo expressions can't
URL-encode. `controls-checks` and `controls-break-glass` stop the promotion on
any other name.

If your check has another kind of name, leave `ciCheckName` unset. Then every
check run on the commit must pass.

### 4. Pass the note on exactly as typed

Pass the form's note on exactly as typed, to every task that takes `note`, as
`${{ '"' + string(outputs['form']?.note ?? 'none') + '"' }}`.

Kargo takes the outer quote marks off and leaves the text between them alone.
The two shorter forms change the note:

- `${{ outputs['form']?.note ?? 'none' }}` lets Kargo parse the note again. 007
  becomes 7, and true becomes a boolean.
- `quote()` escapes quote marks, backslashes and line breaks, and the escapes
  stay in the note.

### 5. Start every `if` of your own with `success() &&`

Kargo skips a step after a failure only when the step has no `if`. A step with
its own `if` is still evaluated after a failed check or a rejected approval, so
a deploy step with a plain condition would deploy a release that was stopped.

Start the condition of every step of your own with `success() &&`, and
put your own condition in brackets:

```yaml
- uses: argocd-update
  if: ${{ success() && (vars.region == 'eu') }}
```

The brackets matter. Without them, a condition that has `||` or `? :` in it
can run the step after a failure. Kargo
reads `success() && a || b` as `(success() && a) || b`.

Call the controls before any step that changes something outside the
promotion's working directory, such as `argocd-update` or `git-push`. Steps that
only prepare files for the policy check, such as `git-clone` and
`helm-template`, may come first.

### 6. Take the release type from the form only with break glass and the record

A Stage that passes the form's `type` on as `releaseType` must also call
`controls-break-glass` and `controls-record`. A gate skips itself for an
emergency. Without break glass nobody authorizes the emergency, and without the
record nothing stops a release that nobody approved.
Never pass a fixed `releaseType: emergency` to a gate or to `controls-checks`.
It switches that control off for every release.

Pass `controls-record` its `approvedBy` and `authorizedBy` exactly as in the
first example: one read, of the gate's `approvedBy` or of break glass's
`authorizedBy`, that ends in `?? 'none'`, with no other text in the value. Any
other text counts as a name. With `by` in front, the value turns out "by none"
when nobody approved, and the release would pass.

## Limits

- Moving a Jira ticket to a declined status doesn't end the wait. Kargo only
  watches for the approved status, so someone has to abort the promotion.
- A cancelled ServiceNow change doesn't end the wait either. `gate-snow` only
  watches for the Implement state.
- An aborted promotion records no blocked event. It also leaves its ticket open,
  so close the ticket by hand. Every promotion opens a new one.
- A check mode that an expression turns into a real boolean, such as
  `${{ true }}`, stops the promotion with an unclear error, because `validate`
  can't compare a boolean with text. Pass the text "on" or "off".
- CI evidence stops the release when a commit has more than 100 check runs. Only
  the first 100 can be read in one request, and the task won't judge a part of
  them. Set `ciCheckName` to the one run that matters.
- The ServiceNow wait (`gate-snow`) and the Jira wait (`gate-jira`) each stop
  after 20 errors in total, not 20 in a row. A successful poll does not reset
  the count. Finding the change or ticket not yet approved is not an error.
- Evidence keys from an earlier prod promotion can stay on the same Freight.
  The tasks only add or overwrite keys. After an emergency that follows a
  normal release of the same Freight, the keys of the normal release are still
  there: `prod-approved-by`, `prod-note`, `prod-checks-passed`,
  `prod-promoted-by` and, when they were written, `prod-change`,
  `prod-ci-check-runs` and `jira-issue-key`. `prod-release` and
  `prod-promotion` say which promotion wrote last.
- The image scan and the signature check go by the image's tag, not its
  digest. A gate can wait for days, so
  use tags that are never pushed again.
- Nothing compares who asks with who approves. Someone in the break-glass group
  can answer the form with "emergency" and then authorize it, and someone in
  both the releaser group and the approver group can approve their own release.
  Keep the groups separate.
  A Kargo admin can answer the form, approve and authorize, whatever the groups
  say.
- With `incident` set to `servicenow` or `jira`, a failed call to open the
  incident
  stops an emergency that was already authorized. Set `incident` to `none` to
  release without one.

## Where the record is kept

The evidence is metadata on the Freight, shown in the Kargo UI:

- A normal release has the `prod-*` keys from `controls-record`, and
  `jira-issue-key` when it went through `gate-jira`.
- An emergency has the `break-glass-*` keys from `controls-break-glass`, which
  also writes `prod-release` (emergency) and `prod-promotion`. Its incident,
  from Jira or ServiceNow, is `break-glass-incident`.

## Changing a task

Changes to a task's vars must stay backward compatible. A merge to
`kargo-shared/` reaches every Stage that calls the task at once.

- Give a new var a default, so existing calls keep working.
- Don't rename or remove a var or an output, and don't change a default.

Before you open a pull request, run `scripts/shared-controls/verify.sh`. It works
offline, and also checks this guide's two examples against the task files.
