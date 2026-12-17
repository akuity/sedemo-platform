# Team Ada — Akkoma

Deploys [akkoma-helm](https://github.com/adamancini/akkoma-helm)'s
published chart (`oci://ghcr.io/adamancini/charts/akkoma`) directly to
`sedemo-primary` — nothing is vendored into this repo. Each environment's
`env/<stage>/release.yaml` pins what the stage runs -- the chart version and
the image tag, both set by Kargo -- and the other Helm values live in
[`env/values.yaml`](./env/values.yaml) (shared) and `env/<stage>/values.yaml`
(domain, secret names). Argo CD's `files` generator reads `release.yaml` to
build a multi-source Application: the chart with those two value files and
the image tag as a Helm parameter, plus this repo's own path for the stage's
`ExternalSecret`s. Chart version and image tag deliberately share that one
path, so a promotion is a single rollout.

## Pipeline

akkoma-helm's CI only builds and packages; Kargo decides what is released and
where it goes. There are two deploy lanes, one per Warehouse, plus an upstream
watch that feeds the first:

```text
akkoma-upstream →  akkoma-upstream (auto: check / open bump PR)
                       ┊ akkoma-helm akkoma-upstream.yml → PR → merge
akkoma-main     →  dev (auto, every main commit)  →  release-semver (manual: cuts chart X.Y.Z)
                                                           ┊ akkoma-helm release.yml
akkoma-release  →  staging (auto, Jira QA gate)   →  prod (manual, Jira VP gate)
```

- **`akkoma-main`** sees every commit on akkoma-helm `main`: a dev chart
  `0.0.0-main.<ts>.g<sha8>` and the image it pins, `main-<ts>-<sha8>`. Freight
  is only created when both come from the same commit.
- **`akkoma-release`** sees only chart releases `X.Y.Z` and the Akkoma-version
  image tag `vX.Y.Z` each one pins. That's the only Freight staging and prod
  can receive.
- **`akkoma-upstream`** sees upstream Akkoma release tags (`vX.Y.Z` on
  `akkoma.dev/AkkomaGang/akkoma`). See [Upstream Akkoma releases](#upstream-akkoma-releases).

## Stages

| Stage | Namespace | Auto-promote | Freight from |
| ------- | ----------- | -------------- | -------------- |
| `dev` | `team-ada-dev` | yes | `akkoma-main` |
| `release-semver` | none (deploys nothing) | no | `akkoma-main`, verified in `dev` |
| `staging` | `team-ada-staging` | yes (blocks until the Jira ticket reaches `UAT`) | `akkoma-release` |
| `prod` | `team-ada-prod` | no | `akkoma-release`, via `staging` |
| `pr-<N>` | `team-ada-pr-<N>` | yes | `akkoma-pr-<N>` (one per PR, see [PR previews](#pr-previews)) |
| `akkoma-upstream` | none (deploys nothing) | yes | `akkoma-upstream` |

## Upstream Akkoma releases

The `akkoma-upstream` Warehouse polls Akkoma's git tags hourly
(`>=3.20.0`). Each new tag becomes Freight, aliased `akkoma-vX.Y.Z`, and is
auto-promoted to the `akkoma-upstream` Stage. That Stage dispatches
akkoma-helm's `akkoma-upstream.yml` with the tag and its commit, because only
a workflow can download, hash and verify the release archives:

- **Newer than akkoma-helm's `appVersion`:** the workflow pins the archives
  and pushes `akkoma-upstream-<tag>`. The Stage opens the PR with its own PAT
  (so CI runs) and labels it `preview`, so the bump also gets a `pr-<N>`
  environment. Merging the PR sends it down the `akkoma-main` lane.
- **Same as `appVersion`:** the workflow re-checks the pinned archives
  against upstream and fails if they've been replaced. Upstream overwrote
  v3.20.1's only build on 2026-12-12. **To demo on demand, re-promote the
  current Freight.**
- **Older:** nothing to do.

The Freight carries `upstreamCheckRun` and `bumpPR` metadata, and the
promotion links to both. It uses the `team-ada-akkoma-helm-creds` PAT (Actions
and Pull requests: write); see SECRETS.md.

## PR previews

Add the **`preview`** label to an akkoma-helm PR to get a throwaway Akkoma
instance at `https://akkoma-pr-<N>.akpdemoapps.link/`. It follows the PR's
newest commit. When the PR closes or loses the label, its Stage, Warehouse
and workloads are deleted. The empty namespace stays; see the operating
notes.

```text
akkoma-helm PR #N labeled `preview`
  → ApplicationSet team-ada-preview-stages (PR generator: akkoma-helm PR webhook, 60s poll as fallback)
      → Warehouse akkoma-pr-<N>: PR branch commits + that branch's images
      → Stage pr-<N> (auto-promote):
          helm-template the PR's chart (from its commit) with env/values.yaml
          + env/preview/values.yaml → rendered/team-ada/pr-<N>
          → argocd-update → akkoma-smoke-test → comment on the PR
  → ApplicationSet team-ada-previews
      → Application team-ada-pr-<N>: rendered/team-ada/pr-<N> → team-ada-pr-<N>
```

- **No chart is published for PRs**, so the Warehouse subscribes to the
  PR branch's commits and to its image `<branch-slug>-<ts>-<sha8>`. Freight is only created when the
  image was built from the selected commit, so a preview never runs one
  commit's chart with another commit's image. The Warehouse computes the
  tag's branch slug the way CI does. If the two ever disagree, the result
  is no Freight, never wrong Freight.
- **One Warehouse per PR**, so no preview can pick up another PR's image.
  The image subscription picks the newest tag for the branch's slug. If two
  open branches share a slug (`feat/x`, `feat-x`), the newer one's image
  wins and the other PR gets no new Freight until it pushes again. The
  same happens after a force-push to a commit with an older committer
  date.
- **Fork PRs never deploy**: CI doesn't push their images. Neither do PRs
  that change none of `build-image.yml`'s trigger paths (`charts/`,
  `Dockerfile`, `ct.yaml`, `.github/scripts/`, or `build-image.yml`
  itself), since the workflow doesn't run for them.
- **Secrets**: previews reuse dev's AWS Secrets Manager entries (see
  [`SECRETS.md`](./SECRETS.md)), but each has its own emptyDir database.
- The Stage writes nothing to `main`. Its render is reviewable on the
  `rendered/team-ada/pr-<N>` branch.

Operating notes:

- **Capacity**: like every team-ada stage, each preview requests only 20m
  CPU and about 350Mi memory in total (Akkoma + Postgres). These requests
  sit at measured idle usage and are set once in
  [`env/values.yaml`](./env/values.yaml). Limits are unchanged, so pods
  can still burst, but they're among the first evicted under node memory
  pressure. This is a demo app; don't use any stage for load.
- **First deploy**: the `team-ada-pr-<N>` Application reports a comparison
  error until the Stage's first promotion creates its rendered branch. That
  needs the PR's image (CI takes a few minutes) and a Warehouse discovery.
  akkoma-helm's webhook triggers one as soon as the image is pushed; without
  it, discovery runs every 5 minutes.
- **Rendered branches and namespaces are not deleted** on PR close. Argo CD
  never deletes a namespace it made with `CreateNamespace`. Delete stale
  `rendered/team-ada/pr-*` branches and empty `team-ada-pr-*` namespaces
  by hand. Reopening a PR reuses both.
- **One PR comment per promotion**, so a busy PR gets one per push.
- Each preview gets its own Let's Encrypt certificate.

## Verification

After every promotion, Kargo runs [`akkoma-smoke-test`](./kargo/analysis-templates.yaml)
against the stage's public URL:

- `/api/v1/instance` answers and reports the stage's own host;
- nodeinfo reports software `akkoma`;
- on staging and prod, nodeinfo's version matches the Freight's `vX.Y.Z`
  image. Dev's `main-<ts>-<sha8>` tag doesn't carry the version, so dev skips
  this check.

A Freight that fails it isn't verified in that stage, so it can't move on:
dev → `release-semver`, staging → prod. Chart lint, render and install tests run in
akkoma-helm's CI on every PR.

## Cutting a release

1. In Kargo, promote the dev-verified Freight you want to release to
   **`release-semver`**.
2. The promotion pauses on a **get-user-input** form asking for the release
   version (`X.Y.Z` or `vX.Y.Z`; the form rejects anything else). Open the
   promotion in the Kargo UI and submit it. Any signed-in user who can see the
   promotion can respond. The promotion then:
   - dispatches akkoma-helm's `release.yml` with the Freight's commit and that
     version, and waits for the run to succeed;
   - records `releasedAs`, `releasedBy` (whoever submitted the form) and the
     run URL in the Freight's metadata, and links to the GitHub release.

   `release.yml` refuses versions that aren't newer than the last release, and
   commits without a dev chart. It re-tags the exact image dev ran and
   repackages the exact chart dev ran.
3. A few minutes later `akkoma-release` picks up chart `X.Y.Z`, and staging
   auto-promotes it. The promotion sets that Freight's **alias** to
   `vX.Y.Z`, so the release is easy to identify through staging and prod,
   then opens the release's Jira ticket. Dev Freight keeps its generated
   alias.

A promotion waiting on the form holds the `release-semver` Stage like any other
waiting step; abort it to back out.

Without Kargo, run the release by hand in akkoma-helm:
`gh workflow run release.yml -f sha=<commit> -f version=0.7.0`. The result
reaches staging the same way.

`get-user-input` is an Akuity Platform step (Kargo ≥ v1.12).

## URLs

Each stage is served at `https://akkoma-<stage>.akpdemoapps.link/`:
[dev](https://akkoma-dev.akpdemoapps.link/) ·
[staging](https://akkoma-staging.akpdemoapps.link/) ·
[prod](https://akkoma-prod.akpdemoapps.link/). The host comes from
`akkoma.domain` in `env/<stage>/values.yaml`. The `*.akpdemoapps.link`
wildcard record already points at `sedemo-primary`'s nginx ingress, and
cert-manager's `letsencrypt-prod` issuer provisions the TLS certificate.
Each Kargo stage card links to its instance via `stageLinks`.

## Jira approval gates

One Jira ticket follows each **release** from staging to prod, using the
`CHANGE` project's workflow on `eddiewebb.atlassian.net`
(Open → UAT → Approved, with Declined from any status). Dev deploys every
commit, so it opens no tickets. A release cut through Kargo has already passed
dev (QA); one dispatched by hand in akkoma-helm has not.

1. **staging (UAT)** auto-promotes each new release. Its promotion first
   creates the ticket (status Open); the `jira` step stores the issue key in
   the Freight's metadata (`jira-issue-key`). It then waits until QA moves
   the ticket to `UAT` ("Approve for Testing"), deploys, and comments on the
   ticket.
2. **prod** is promoted manually. Its promotion waits until the same ticket
   is `Approved` (the VP sign-off), deploys, and comments on the ticket.

Kargo checks the ticket's status every 30s and does not check who changed
it. The Jira workflow's transition permissions decide who can approve.
The `jira-access-secret` credentials come from the shared,
git-managed `ExternalSecret` in
[`secrets/kargo-sync-secrets.yaml`](../../secrets/kargo-sync-secrets.yaml).
The project key and status names are stage `vars` in
[`kargo/stages.yaml`](./kargo/stages.yaml).

### Audit events

Every human decision in the pipeline is recorded with
[`record-audit-event`](https://docs.kargo.io/user-guide/reference-docs/promotion-steps/record-audit-event)
(Akuity Platform, Kargo ≥ v1.12). These events show up in the Akuity
Platform's audit log and in the `team-ada` project's Events tab:

| Stage | Event `type` | When | Attributed to |
| ------- | -------------- | ------ | --------------- |
| `release-semver` | `release-requested` | the version form is submitted, before dispatch | whoever submitted the form |
| `release-semver` | `released` | `release.yml` succeeded | promotion's actor (requester in data) |
| `release-semver` | `release-failed` | any step failed | promotion's actor |
| `staging` | `approval-requested` | ticket and rendered diff are posted | promotion's actor |
| `staging` | `approved` | ticket reached `UAT` | promotion's actor (Jira approver in message/data) |
| `staging` | `deployed` | promote task finished | promotion's actor |
| `prod` | `approval-requested` | release notes are posted | whoever promoted to prod |
| `prod` | `approved` | ticket reached `Approved` | whoever promoted to prod (Jira approver in message/data) |
| `prod` | `deployed` | promote task finished | whoever promoted to prod |
| `staging`, `prod` | `promotion-failed` | any step failed | promotion's actor |

Jira's `waitForStatus` doesn't report who changed the status. To find the
approver, the [`audit-jira-approval`](./kargo/tasks.yaml) task reads the
ticket's changelog and takes the latest transition into the gate's status.
That lookup is best-effort. If it fails, the event is still recorded, with
the approver as "unknown". Aborted promotions record no event. Dev's
per-commit auto-promotions involve no human input and record none either.

### When verification runs

The ApplicationSet, not Kargo, writes `release.yaml` into each Application
(it polls every 30s), so Kargo's own sync can happen before the new chart
version arrives. The promote task's `argocd-update` therefore sets a
`desiredRevision` on the chart source: the step keeps re-syncing (up to 10
minutes) until the Application is synced to this release's chart version,
then the Stage's health check waits for that rollout to be Healthy before
the smoke test starts. Akkoma's DB migrations run in the `db-migrate` init
container, so Healthy (pods Ready) implies migrated. A promotion that seems
stuck at `argocd-update` with "sync result revisions ... do not match
desired revisions" is waiting on the ApplicationSet refresh.

### What reviewers see

- **Dev/QA, before UAT:** once staging opens the release ticket, it renders
  the release exactly as Argo CD will deploy it (the release chart with
  [`env/values.yaml`](./env/values.yaml) + `env/staging/values.yaml` and the
  image tag from `env/staging/release.yaml`) to the
  `rendered/team-ada/staging` branch, and comments a GitHub compare link on
  the ticket: every manifest and value that changes, from what's running in
  staging to this release. (The very first render has no deployed baseline
  yet, so its link shows the whole render.) The same link is on the staging promotion in
  Kargo. Review it, then Approve for Testing.
- **VP, before prod:** the prod promotion first posts the chart's GitHub
  release notes (the PRs merged since the last release), with links to the
  chart release and the upstream Akkoma release, then waits for Approved.

The rendered branch is for review only; nothing deploys from it. The diff
baseline is the render recorded when staging last deployed (Stage metadata
`renderedCommit`), so an aborted promotion's render never becomes the
baseline. The render uses `main` as of the moment staging's promotion
started: if `env/values.yaml` or `env/staging/values.yaml` change while the
ticket waits for UAT, what deploys will include those changes too --
re-promote to get a fresh diff.

### Operating notes

- **Move tickets through `UAT` before approving.** `Approved` is a global
  transition, so a ticket approved straight from Open (or approved while its
  staging promotion is still queued) never shows `UAT`, and the staging
  promotion waits indefinitely.
- **A waiting promotion holds its stage.** Promotions run one at a time per
  stage, so newer Freight queues behind a gate that is never satisfied. If a
  ticket is Declined or abandoned, abort its promotion in Kargo.
- **Mismatched release Freight fails fast.** `akkoma-release` discovers the
  chart and image separately, and a discovery in the middle of a release can
  pair the previous chart with the new image. Staging's first steps compare
  the chart's `appVersion` to the image tag and fail before opening a
  ticket; the matching Freight arrives on the next discovery.
- **The `release-semver` card's Akkoma link goes nowhere.** `stageLinks` applies to
  every Stage, and `release-semver` deploys nothing.
- **Re-promoting a release to staging reuses its ticket.** The ticket is only
  created when the Freight has no `jira-issue-key` yet, so aborting a waiting
  staging promotion and promoting again doesn't open a second one.

## Secrets

See [`SECRETS.md`](./SECRETS.md) — `ExternalSecret`s pull the Postgres
password and Phoenix secret-key-base/signing-salt/release-cookie from AWS
Secrets Manager via the repo's existing `aws-secretsmanager`
`ClusterSecretStore`. It also covers the GitHub PAT the `release-semver` Stage uses
to dispatch akkoma-helm's `release.yml` (`team-ada-akkoma-helm-creds`).
