# saas-fleet Demo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A rehearsable laptop demo in `demos/saas-fleet` where registering a labelled cluster is the only per-environment step, and one Kargo release moves a bootstrap chart through internal, multi-tenant, single-tenant and BYOC tiers with verification, automatic rollback and an air-gapped packaging gate.

**Architecture:** kind clusters on OrbStack register with the shared `se-demo-iac` Argo CD instance with `saas-fleet/*` labels. One ApplicationSet (clusters generator) renders a per-tier wrapper Helm chart from Git, `demos/saas-fleet/tiers/<tier>`, whose `Chart.yaml` pins the OCI bootstrap chart version. The Kargo project `saas-fleet` on `se-demo-iac-kargo` promotes by committing to that wrapper and verifies with a Job that waits on every Argo CD app carrying the tier label.

**Tech Stack:** kind, akuity CLI, argocd CLI, kargo CLI, Helm 3 (OCI charts on ghcr.io), oras, bash scripts (edge-offline conventions), Make.

**Spec:** the demo design note in the SE vault (customer-named, kept out of the repo). Read it with this plan.

## Global Constraints

- Everything lives under `demos/saas-fleet/`. Nothing under `apps/` (the shared bootstrap ApplicationSets must not discover it).
- Directory name = Kargo project name = Argo CD AppProject name = namespace prefix: `saas-fleet`.
- Instances: Argo CD `se-demo-iac` (`argo.akpdemoapps.link`, id `e96rrp7fide5qg83`), Kargo `se-demo-iac-kargo` (`kargo.akpdemoapps.link`, id `yz0qxt8l0dixl8rc`), org `demo`.
- All Kargo work runs on self-hosted shards (Ada, 2026-12-09): one self-hosted Kargo agent on `sf-internal-1`, shard name `sf-hub`, runs the Warehouse, every Stage, verification Jobs and air-gapped packaging. Nothing runs on `sedemo-primary`. Optional second shard `sf-byoc-globex` (satellite) only after Ada's written answer confirms egress-only promotions.
- Tier label values, exactly: `internal`, `multi-tenant`, `single-tenant`, `byoc-egress`. Labels: `saas-fleet/tier`, `saas-fleet/tenant`, `saas-fleet/region`.
- Clusters: `sf-internal-1` (internal, tenant `shared`), `sf-mt-shared-1` (multi-tenant, `shared`), `sf-st-acme` (single-tenant, `acme`), `sf-byoc-globex` (byoc-egress, `globex`); air-gapped, never registered with Akuity: `sf-airgap-hooli` (tenant `hooli`); live: `sf-st-initech` (single-tenant, `initech`). Made-up tenant names only.
- Labels are added only after the cluster agent reports healthy (second `--upsert` call).
- The ApplicationSet selector is an explicit `In` list of the four tier values; never `clusters: {}`.
- Git source branch for Argo CD and Kargo during the build: `feature/saas-fleet`. Kargo writes only under `demos/saas-fleet/tiers/`.
- OCI chart repo: `ghcr.io/akuity/saas-fleet` (bootstrap chart `saas-bootstrap`, bundles `saas-bundle`). Package visibility is not changed; pulls use existing credentials.
- Never `akuity kargo apply --prune` or `akuity argocd apply --prune`; teardown deletes only `saas-fleet` resources.
- Bash scripts follow edge-offline: `#!/usr/bin/env bash`, `set -euo pipefail`, source `lib.sh`, `DOCKER_CONTEXT=orbstack`, `retry` around `akuity ... apply`.
- Makefile invocations put variables after the target: `make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech`.
- No customer names anywhere in the repo.

## Review Focus

- A tier with zero clusters (for example `byoc-egress` before `sf-byoc-globex` exists): verification must fail with a clear message, not hang or pass. Owned by Task 3.
- First image pull on a fresh cluster is slow: verification timeout must not fail a good release on a new cluster. Owned by Task 3 (timeout 180s) and checked in Task 8.
- Re-running `00-setup.sh` on an existing setup changes nothing and exits 0. Owned by Task 5.
- Teardown removes only `saas-fleet` apps, AppProject, Kargo project and `sf-*` clusters, never other demos. Owned by Task 12.
- A Kargo push racing a human push to `feature/saas-fleet` (non-fast-forward): the promotion task pulls with rebase before pushing. Owned by Task 6.

## Design deltas from the spec (decided during planning, 2026-12-09)

1. Verification first checks Argo CD sync and health for every app in the tier (the bad release fails its readiness probe, so the app goes Degraded). Because Jobs now run on the laptop shard `sf-hub`, an error-rate check against a laptop Prometheus is added as a stretch (Task 7b) if the schedule allows.
2. Clusters register with `akuity argocd cluster create` (edge-offline pattern), not Terraform (not installed). README shows the equivalent `akp_cluster` resource.
3. Mirroring uses `oras cp`, not skopeo (not installed). The approval text shows the skopeo equivalent.
4. Verification authenticates with an AppProject role token (`saas-fleet` project, role `verify`); no instance-level config change.

## File Structure

```
demos/saas-fleet/
  README.md                       story, talk-track beats, diagram, pre-demo checklist, limitations
  Makefile                        thin targets over the scripts
  lib.sh                          shared settings + helpers (from edge-offline lib.sh)
  00-setup.sh                     clusters, agents, labels, AppProject, ApplicationSet, Kargo project
  99-teardown.sh                  remove everything saas-fleet, nothing else
  new-env.sh                      one new labelled environment (the live moment)
  release.sh                      package and push a bootstrap chart version (good or bad)
  state.sh                        one line per cluster: tier, tenant, version, sync, health, agent
  mirror.sh                       air-gapped: oras cp bundle into the local registry
  charts/
    saas-bootstrap/               umbrella chart; Chart.yaml pins api, worker, web
    api/ worker/ web/             child charts (rollouts-demo image, readiness probe)
  tiers/<tier>/                   Chart.yaml (dep on saas-bootstrap), values.yaml  -- Kargo writes here
  envs/<cluster>.yaml             per-environment overrides (optional per cluster)
  values/                         release values bundle the Warehouse subscribes to
  manifests/
    appproject.yaml               AppProject saas-fleet + role verify
    applicationset.yaml           clusters generator -> tiers/<tier>
    kargo-project.yaml            Project, ProjectConfig (promotion policies)
    kargo-warehouse.yaml          OCI chart + git values subscription
    kargo-tasks.yaml              PromotionTask promote-tier, package-airgap
    kargo-stages.yaml             internal, multi-tenant, single-tenant, byoc-egress, byoc-airgap
    kargo-verify.yaml             AnalysisTemplate tier-healthy
  test/
    checks.sh                     assertion helpers used by every task's verification
```

---

### Task 0: Scaffold and shared helpers

**Files:**
- Create: `demos/saas-fleet/lib.sh`, `demos/saas-fleet/test/checks.sh`, `demos/saas-fleet/Makefile`

**Interfaces:**
- Produces in `lib.sh`: `CD` and `KG` arrays (`--organization-name demo --instance-name ...`), `ARGOCD_CONTEXT=argo.akpdemoapps.link`, `kctx <cluster>`, `retry <n> <cmd...>`, `wait_healthy <label> <cmd...>` (copied from edge-offline), `TIERS=(internal multi-tenant single-tenant byoc-egress)`, `GIT_BRANCH=feature/saas-fleet`, `CHART_REPO=oci://ghcr.io/akuity/saas-fleet`.
- Produces in `test/checks.sh`: `assert_eq <desc> <expected> <actual>`, `app_field <app> <jq-path>` (via `argocd app get -o json`), `tier_version <tier>` (reads `tiers/<tier>/Chart.yaml` dependency version with `yq`), each printing `PASS`/`FAIL` and returning non-zero on FAIL.

- [x] **Step 1:** Copy the edge-offline helpers into `lib.sh` with the settings above; add `checks.sh` functions with those signatures.
- [x] **Step 2:** Verify: `bash -n demos/saas-fleet/*.sh demos/saas-fleet/test/*.sh` exits 0; `bash -c 'source demos/saas-fleet/test/checks.sh; assert_eq x 1 2'` prints `FAIL` and exits 1.
- [x] **Step 3:** Commit `saas-fleet: scaffold helpers`.

**Result (2026-12-09):** done in `3686baea` (with this plan).

### Task 1 (Day 1 spike): cluster labels reach the clusters generator

**Files:**
- Create: `demos/saas-fleet/manifests/appproject.yaml`, `demos/saas-fleet/manifests/applicationset.yaml`

**Interfaces:**
- Produces: cluster registration sequence used by Tasks 5 and 8: `akuity argocd cluster create <name> "${CD[@]}" --upsert` -> install agent -> `wait_healthy` -> `akuity argocd cluster create <name> "${CD[@]}" --upsert --label saas-fleet/tier=<t> --label saas-fleet/tenant=<n> --label saas-fleet/region=local`.
- Produces: generated Application name `saas-fleet-{{.name}}`, Application labels `saas-fleet/tier: '{{index .metadata.labels "saas-fleet/tier"}}'` and `saas-fleet/tenant`.

- [x] **Step 1: Failing check.** Create `sf-internal-1` (kind), register without labels, install agent, wait healthy. Apply `appproject.yaml` and `applicationset.yaml` (goTemplate true, `goTemplateOptions: [missingkey=error]`, selector `matchExpressions: [{key: saas-fleet/tier, operator: In, values: [internal, multi-tenant, single-tenant, byoc-egress]}]`). Run `argocd --argocd-context argo.akpdemoapps.link appset generate demos/saas-fleet/manifests/applicationset.yaml -o json | jq length`. Expected: `0`.
- [x] **Step 2:** Add the labels with the second `--upsert` call.
- [x] **Step 3: Passing check.** Same command, expected `1`, and the generated app has label `saas-fleet/tier=internal`. Record how long the label takes to appear (note for README).
- [x] **Step 4:** If labels do not reach the generator: stop and report to Ada; fallback is annotations or a per-cluster `envs/` git files generator (spec approach B).
- [x] **Step 5: Self-hosted shard.** `akuity kargo agent create sf-hub "${KG[@]}" --upsert --self-hosted=true --akuity-argocd-name se-demo-iac --label saas-fleet=true`, apply its manifests to `kind-sf-internal-1`, `wait_healthy "kargo agent sf-hub" akuity kargo agent get "${KG[@]}" sf-hub`. Check: `kargo` UI or `akuity kargo agent get` shows `sf-hub` healthy.
- [x] **Step 6:** Commit `saas-fleet: spike labels into clusters generator, sf-hub shard`.

**Result (2026-12-09):** passed; labels set by the second `--upsert` reach the clusters generator, and `sf-hub` is healthy. Commit `544a3153`. Every later task registers clusters this way.

### Task 2 (Day 1 spike): Helm dependency on the OCI bootstrap chart renders

**Files:**
- Create: `demos/saas-fleet/charts/saas-bootstrap/` (minimal: one ConfigMap, version `0.0.1`), `demos/saas-fleet/tiers/internal/Chart.yaml`, `demos/saas-fleet/tiers/internal/values.yaml`, `demos/saas-fleet/release.sh`

**Interfaces:**
- Produces: `release.sh <version> [--bad]`: sets `version` in `charts/saas-bootstrap/Chart.yaml` (and child charts in Task 4), `helm package`, `helm push` to `$CHART_REPO`; prints the pushed digest.
- Produces: wrapper chart `tiers/<tier>/Chart.yaml` with `dependencies: [{name: saas-bootstrap, version: <x>, repository: oci://ghcr.io/akuity/saas-fleet}]`.

- [x] **Step 1: Failing check.** `argocd repo list -o json | jq -r '.[].repo' | rg ghcr.io` shows whether ghcr credentials with OCI enabled exist. With no tier chart pushed, `argocd app get saas-fleet-sf-internal-1 -o json | jq -r .status.health.status` is not `Healthy` (ComparisonError or Missing).
- [x] **Step 2:** `helm registry login ghcr.io` with `gh auth token`, then `./release.sh 0.0.1`. Commit and push `tiers/internal` pinning `0.0.1`.
- [x] **Step 3: Passing check.** `argocd app wait saas-fleet-sf-internal-1 --sync --health --timeout 180` exits 0, and the ConfigMap exists on `kind-sf-internal-1`.
- [x] **Step 4:** If the repo-server cannot pull the dependency: add Argo CD repo credentials for `ghcr.io/akuity/saas-fleet` with `enableOCI` and `type: helm` (Kargo shared `gh-image-creds` covers the Warehouse). If that is not possible by midday, stop and report.
- [x] **Step 5:** Commit `saas-fleet: spike OCI dependency render`.

**Result (2026-12-09):** passed, with a deviation: charts live in the local plain-HTTP `sf-registry` (Ada: "use the local OCI registry"), not ghcr, so Steps 2 and 4 (ghcr login and credentials) did not apply. Commit `dc010159`; internal synced 0.0.1.

### Task 3 (Day 1 spike): the tier verification Job

**Files:**
- Create: `demos/saas-fleet/manifests/kargo-verify.yaml`, `demos/saas-fleet/manifests/kargo-project.yaml` (Project only for now)
- Modify: `demos/saas-fleet/manifests/appproject.yaml` (role `verify`, policies `get` and `sync` on `saas-fleet/*`)

**Interfaces:**
- Produces: `AnalysisTemplate tier-healthy` in namespace `saas-fleet`, arg `tier`, secret `argocd-verify` key `token`. Job image `quay.io/argoproj/argocd:v3.5.9`. Behaviour: list apps with `-l saas-fleet/tier=<tier>`; fail with message `no apps in tier <tier>` if empty; `argocd app get <each> --hard-refresh`; `argocd app wait -l saas-fleet/tier=<tier> --sync --health --timeout 180`; exit code is the verdict.
- Produces: token creation: `argocd proj role create-token saas-fleet verify` -> `kargo create generic-credentials` or `kubectl`-free equivalent storing `argocd-verify` in project `saas-fleet`.

- [x] **Step 1: Failing check.** With no template applied, `kargo verify stage` is not possible; instead apply the template and run an AnalysisRun for tier `byoc-egress` (no clusters). Expected: Failed, message contains `no apps in tier byoc-egress`.
- [x] **Step 2: Passing check.** AnalysisRun for tier `internal` (healthy from Task 2). Expected: Successful within 60s.
- [x] **Step 3: Failing release check.** Point `tiers/internal` at a chart version whose ConfigMap is replaced by a Deployment that never becomes Ready (temporary `0.0.2-bad`); AnalysisRun for `internal`. Expected: Failed within 180s. Restore `0.0.1`.
- [x] **Step 3b: Git push from the self-hosted shard.** A throwaway Stage on shard `sf-hub` with `git-clone` (branch `feature/saas-fleet`) -> write `demos/saas-fleet/tiers/.spike` -> `git-commit` -> `git-push`. Expected: Promotion Succeeded and the commit is on `origin/feature/saas-fleet` (shared `sedemo-kargo-bot-creds` reach the self-hosted agent). If not: create project-level git credentials with `kargo create credentials --project saas-fleet --git` from the same GitHub App or a PAT Ada supplies; never print the secret. Delete the throwaway Stage and file afterwards.
- [x] **Step 4: Decision gate (end of Day 1).** All outcomes as expected: keep the design. Otherwise switch to the fallback from the spec (one parent app per tier, `argocd-update` on four fixed names), tell Ada, and update Tasks 5 to 7.
- [x] **Step 5:** Commit `saas-fleet: spike tier verification job`.

**Result (2026-12-10):** all checks as expected; design kept. Kargo forbids hand-made AnalysisRuns, so Steps 1 to 3 ran the template Job spec directly on sf-internal-1/akuity; the Stage path is exercised in Task 6. The Warehouse on sf-hub also discovers charts from the plain-HTTP sf-registry. Token: argocd v3.6 prints it on stderr and has no --description flag.

### Task 4: Bootstrap and child charts

**Files:**
- Create: `demos/saas-fleet/charts/{api,worker,web}/` (Chart.yaml, `templates/deployment.yaml`, `templates/service.yaml`, `values.yaml`), update `charts/saas-bootstrap/Chart.yaml` to depend on them (local `file://` paths, packaged into the umbrella)
- Modify: `demos/saas-fleet/release.sh`

**Interfaces:**
- Consumes: `release.sh` from Task 2.
- Produces: child values `image.tag` (rollouts-demo: `blue` 0.1.x, `green` 0.2.x, `yellow` 0.3.x), `replicas: 1`, `resources.requests: {cpu: 10m, memory: 32Mi}`, `readinessPath: /`, Deployment `progressDeadlineSeconds: 30`. `release.sh <v> --bad` sets api `readinessPath: /not-there` in that version only.
- Produces: tenant and tier values visible in the app: env `TENANT`, `TIER`, rendered into a ConfigMap `saas-info`.

- [x] **Step 1: Failing check.** `helm template t demos/saas-fleet/charts/saas-bootstrap | rg -c 'kind: Deployment'` expected `3`; fails before the child charts exist.
- [x] **Step 2:** Write the three child charts and umbrella dependencies.
- [x] **Step 3: Passing checks.** Same command prints `3`; `helm template t ... --set api.readinessPath=/not-there | rg '/not-there'` matches; `./release.sh 0.1.0` and `./release.sh 0.2.0` push, `helm show chart oci://ghcr.io/akuity/saas-fleet/saas-bootstrap --version 0.2.0` shows `version: 0.2.0`.
- [x] **Step 4:** Commit `saas-fleet: bootstrap and child charts`.

**Result (2026-12-10):** one `svc` chart aliased as api, worker and web instead of three copies (same values keys). Charts are in the local `sf-registry` (`oci://localhost:5001/saas-fleet` from the laptop), not ghcr. 0.1.0 blue, 0.2.0 green, 0.3.0 yellow published (all good); internal runs 0.1.0, verified healthy in 21 s.

### Task 5: Tiers, environments and setup for four clusters

**Files:**
- Create: `demos/saas-fleet/tiers/{multi-tenant,single-tenant,byoc-egress}/Chart.yaml` and `values.yaml`, `demos/saas-fleet/envs/sf-st-acme.yaml`, `demos/saas-fleet/envs/sf-byoc-globex.yaml`, `demos/saas-fleet/00-setup.sh`, `demos/saas-fleet/state.sh`
- Modify: `demos/saas-fleet/manifests/applicationset.yaml` (helm `valueFiles: [values.yaml, ../../envs/{{.name}}.yaml]`, `ignoreMissingValueFiles: true`, `syncPolicy.automated {prune, selfHeal}`, `CreateNamespace=true`, destination namespace `saas-fleet`)

**Interfaces:**
- Consumes: registration sequence (Task 1), charts (Task 4).
- Produces: `00-setup.sh` idempotent: kind clusters (skip existing), register, agent, wait healthy, label, `retry 3 akuity argocd apply` of appproject + applicationset, `retry 3 akuity kargo apply` of all `kargo-*.yaml`, create the `argocd-verify` secret if missing.
- Produces: `state.sh [--brief]`: one line per `sf-*` cluster: tier, tenant, chart version from the app's `status.sync.revision` source, sync, health, agent version (`akuity argocd cluster get -o json | jq .agentState.version`).

- [x] **Step 1: Failing check.** `./state.sh --brief` lists 4 clusters, all `Synced Healthy 0.1.0`. Fails before setup.
- [x] **Step 2:** All four tiers pin `0.1.0`; write setup and state.
- [x] **Step 3: Passing checks.** `./00-setup.sh` then `./state.sh --brief` shows 4 lines `Synced Healthy 0.1.0`; `sf-st-acme` ConfigMap `saas-info` shows `TENANT=acme`; second `./00-setup.sh` run exits 0 and `git status` and app specs are unchanged (Review Focus: idempotent setup).
- [x] **Step 4:** Commit `saas-fleet: tiers, envs and four-cluster setup`.

**Result (2026-12-10):** four environments Synced/Healthy on 0.1.0; overrides visible (acme api 48Mi, multi-tenant web x2, globex worker 0). Second `00-setup.sh` run: exit 0 in 50 s, app specs unchanged. Capacity: the laptop VM (10 CPUs) saturated at load ~440 with the unrelated `waves` cluster thrashing disk; stopping it fixed it. Agent manifest apply now retries (an API server returned EOF while recovering).

### Task 6: Kargo project, release across tiers

**Files:**
- Create: `demos/saas-fleet/manifests/kargo-warehouse.yaml`, `kargo-tasks.yaml`, `kargo-stages.yaml`; `demos/saas-fleet/values/{common.yaml}`
- Modify: `demos/saas-fleet/manifests/kargo-project.yaml` (ProjectConfig)

**Interfaces:**
- Consumes: `tier-healthy` (Task 3), charts (Task 4), tiers (Task 5).
- Produces: Warehouse `bootstrap`: subscriptions `chart: {repoURL: oci://ghcr.io/akuity/saas-fleet/saas-bootstrap, semverConstraint: ">=0.1.0"}` and `git: {repoURL: https://github.com/akuity/sedemo-platform, branch: feature/saas-fleet, includePaths: [demos/saas-fleet/values]}`.
- Produces: PromotionTask `promote-tier` (var `tier`): `git-clone` branch `feature/saas-fleet` -> `yaml-update` `demos/saas-fleet/tiers/${{ vars.tier }}/Chart.yaml` key `dependencies.0.version` = `chartFrom(...).Version` -> `copy` `values/common.yaml` into `tiers/<tier>/values.yaml` keeping the tier block -> `git-commit` message `saas-fleet ${{ vars.tier }}: saas-bootstrap <version>` -> `git-push` (with pull-rebase; Review Focus: push race).
- Produces: Stages `internal` (direct), `multi-tenant` (from internal), `single-tenant` (from multi-tenant), `byoc-egress` (from single-tenant), each `shard: sf-hub` (Warehouse `bootstrap` also `shard: sf-hub`), verification `tier-healthy` arg `tier`. ProjectConfig: autoPromotion on internal, multi-tenant, single-tenant; off on byoc-egress; `autoRollback: {}` on internal, multi-tenant, single-tenant, byoc-egress.

- [x] **Step 1: Failing check.** `./release.sh 0.2.0` (already pushed in Task 4: run `kargo refresh warehouse bootstrap --project saas-fleet`), then within 8 minutes `./state.sh --brief` shows internal, multi-tenant and single-tenant at `0.2.0` and byoc-egress at `0.1.0`. Fails before Stages exist.
- [x] **Step 2:** Write warehouse, task, stages, policies; apply with setup.
- [x] **Step 3: Passing check.** As Step 1, and `git log --oneline -n 3 origin/feature/saas-fleet` shows three `saas-fleet <tier>: saas-bootstrap 0.2.0` commits. Record the time per tier for the README.
- [x] **Step 4:** Commit `saas-fleet: kargo release across tiers`.

**Result (2026-12-10):** Passed. `0.2.0` reached internal, multi-tenant and single-tenant 2m46s after the Warehouse refresh; byoc-egress held at `0.1.0` (manual). Kargo commits `4ccf6876`, `5ec8d179`, `9a08e4be`, about 50-60 s per tier (promote, commit, Argo CD sync, `tier-healthy` about 15 s). Deviations from the Interfaces above: chart repo is `oci://sf-registry:5000/saas-fleet` (local registry, Task 4); the values bundle is copied to `tiers/<tier>/release-values.yaml` rather than merged into `values.yaml`, so the tier block never needs preserving.
Gotcha: on a self-hosted shard, Kargo copies the verification Job's `secretKeyRef` secrets from the **Kargo project namespace** into the shard under a random-suffixed name. A secret created directly in the shard's `akuity` namespace is invisible to the Job. `00-setup.sh` now creates the token with `kargo create generic-credentials --project saas-fleet`.

### Task 7: Bad release stops at internal and rolls back

**Files:**
- Modify: `demos/saas-fleet/release.sh` (colors for 0.4.x, 0.5.x), `demos/saas-fleet/Makefile` (targets `release`, `release-bad`, `rollback`, `resume`)
- Create: `demos/saas-fleet/rollback.sh`, `demos/saas-fleet/resume.sh`

**Interfaces:**
- Consumes: Task 6.
- Produces: `make release-bad VERSION=0.3.0`; `make rollback STAGE=internal` (manual fallback: promotes the last verified Freight back); `make resume [STAGE=internal]` (clears the auto-promotion hold a rollback leaves).

- [x] **Step 1: Failing check.** `make release-bad VERSION=0.3.0`; within 5 minutes: internal Stage verification Failed, internal back at `0.2.0` via an automatic rollback promotion, multi-tenant never promoted `0.3.0` (`kargo get promotions --project saas-fleet --stage multi-tenant -o json` has no 0.3.0 Freight).
- [x] **Step 2:** Tune `progressDeadlineSeconds`, verification timeout and autoRollback until Step 1 passes three runs in a row.
- [x] **Step 3 (not needed):** If it cannot pass reliably by end of Day 4, keep `make rollback` as the on-screen path and note it in the README (spec fallback).
- [x] **Step 4:** Commit `saas-fleet: bad release and rollback`.

**Result (2026-12-10):** Passed three runs in a row with no tuning (`progressDeadlineSeconds: 30`, verification timeout 180 s, `autoRollback: {}`).

| Run | Bad Freight | Verification Failed | Back on 0.2.0, verified | multi-tenant touched |
|---|---|---|---|---|
| 1 | 0.3.0 (auto-promoted) | about 94 s | about 136 s | no |
| 2 | 0.3.2 (`make resume`) | 77 s | 121 s | no |
| 3 | 0.3.3 (`make resume`) | 121 s | 263 s | no |

Finding: **an automatic rollback sets an auto-promotion hold** on the Stage (`status.effectiveAutoPromotionHolds`, pinned to the rolled-back-to Freight). Later Freight (0.3.1, 0.3.2) did not flow until the hold was cleared. `kargo promote --warehouse bootstrap --stage internal` (`make resume`) promotes what auto-promotion would pick, the newest Freight, and clears the hold on success. So the demo order is: bad release rolls back, publish the fix, `make resume`. A good 0.4.0 then reached all three auto tiers in 114 s. A manual `make rollback` also sets a hold, so auto-promotion does not undo it. Talking point: after a bad release, a human decides when the train moves again.

### Task 7b (stretch, Monday if on schedule): error-rate verification

**Files:**
- Create: `demos/saas-fleet/manifests/monitoring.yaml` (Prometheus on `sf-internal-1`, scrape config for each tier cluster's api Service via the kind node address and a NodePort), `demos/saas-fleet/charts/loadgen/`
- Modify: `demos/saas-fleet/manifests/kargo-verify.yaml` (add metric `error-rate` to `tier-healthy`, Prometheus provider, same thresholds as kargo-wave-rollout-demo `ingress-error-rate`)

**Interfaces:**
- Consumes: `sf-hub` shard (Task 1), charts (Task 4).
- Produces: bad release variant `release.sh <v> --errors` using rollouts-demo `bad-red` (serves 5xx while Ready), so both failure modes exist: Degraded (`--bad`) and errors (`--errors`).

- [x] ~~**Step 1: Failing check.**~~ Skipped: a run would carry a broken release to three tiers. Evidence instead: `bad-red` answers `/` with 200 (Ready) and 171 of 200 `/color` requests with 500, and `tier-healthy` checks only Synced/Healthy. `make release-errors VERSION=0.4.0`: without the metric, internal verifies Successful (wrong). 
- [x] **Step 2:** Add Prometheus, load generator and the metric.
- [x] **Step 3: Passing check.** Same release: internal verification Failed on `error-rate`, automatic rollback to the last verified version; good release still verifies within 90s.
- [x] ~~**Step 4:**~~ not needed.** If not passing by end of Monday, drop it and keep health-only verification (no change to the talk track beyond not claiming metrics).
- [x] **Step 5:** Commit `saas-fleet: error-rate verification`.

**Result (2026-12-10):** Passed. Deviation (my call): no Prometheus. rollouts-demo exposes no request metrics, so Prometheus would also need an ingress controller on every tier cluster, on a VM already short of capacity. Instead `error-rate` is a second Job metric in `tier-healthy`: an init container waits until the tier is Synced/Healthy and lists its clusters, then a curl container sends 100 requests to each cluster's api on `<cluster>-control-plane:30080/color` (api Service is NodePort 30080 from 0.5.0) and fails at 5% or more non-2xx. That is the same threshold as `ingress-error-rate`; swapping in a Prometheus query is a one-block change. `make release-errors VERSION=<v>` publishes api `bad-red`.

- Good 0.5.0 re-verified: both metrics pass, 0/100 failed, 66 s end to end.
- `make release-errors VERSION=0.5.1`: `tier-healthy` PASS, `error-rate` FAIL (84/100 failed), Stage message `Metric "error-rate" assessed Failed`; automatic rollback to 0.5.0, verified 70 s after the Warehouse refresh; multi-tenant never promoted.
- Fixed 0.5.2 + `make resume`: all three auto tiers in 87 s; each verification 14-19 s.
- Not re-run: `--bad` (Degraded) with both metrics; `error-rate` then also fails after its 180 s wait, which does not change the outcome.

### Task 8: New environment, live

**Files:**
- Create: `demos/saas-fleet/new-env.sh`, `demos/saas-fleet/envs/sf-st-initech.yaml`
- Modify: `demos/saas-fleet/Makefile` (targets `new-env`, `del-env`)

**Interfaces:**
- Consumes: registration sequence (Task 1).
- Produces: `make new-env NAME=<cluster> TIER=<tier> TENANT=<tenant>`: kind create, register, agent, wait healthy, label, then `argocd app wait saas-fleet-<cluster> --sync --health --timeout 300`; prints elapsed seconds per phase.

- [x] **Step 1: Failing check.** `make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech` then `assert_eq` app version == `tier_version single-tenant` and `TENANT=initech` in `saas-info`. Fails before the script exists.
- [x] **Step 2:** Write `new-env.sh`.
- [x] **Step 3: Passing check.** Same; total elapsed under 8 minutes; record phase timings. Then delete `sf-st-initech` (cluster and registration) so the demo starts clean.
- [x] **Step 4:** Commit `saas-fleet: live new environment`.

**Result (2026-12-16):** Passed. `make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech`: 185 s and 201 s on two runs (under 8 min).

| Phase | Run 1 |
|---|---|
| kind cluster up | 29 s |
| registered, agent manifests applied | 6 s |
| agent healthy | 137 s |
| labelled (the only change that puts it in the fleet) | 1 s |
| ApplicationSet created the app | 8 s |
| Synced and Healthy | 4 s |

Assertions: version equals `tier_version single-tenant` (0.6.0), `TENANT=initech`, `TIER=single-tenant`, `FEATURE_FLAGS` includes `sso: true` from `envs/sf-st-initech.yaml` (the env file must be in Git first). For the live demo, pre-create the cluster (or start `make new-env` before the slide): the agent start is most of the wait, and the part worth showing is label, app, synced (about 13 s).

`make del-env NAME=sf-st-initech`: 18 s. Gotcha: `akuity argocd cluster create --upsert` keeps labels it is not given; clear them with `--label ''`. Without that the app survived until the cluster was deregistered (first run took 364 s). The registration disappears from `cluster list` shortly after `delete` returns.

### Task 9: BYOC egress-only approval

**Files:**
- Modify: `demos/saas-fleet/manifests/kargo-stages.yaml` (byoc-egress description, `errorRate: "false"`), `demos/saas-fleet/manifests/kargo-verify.yaml` (arg `errorRate`), `demos/saas-fleet/envs/sf-byoc-globex.yaml`, `demos/saas-fleet/00-setup.sh` (firewall on for byoc-egress)
- Create: `demos/saas-fleet/byoc-firewall.sh <cluster> on|off|status`

**Interfaces:**
- Produces: byoc-egress promoted by a person in the UI or `kargo promote --project saas-fleet --stage byoc-egress --freight-alias <alias>`.

- [x] **Step 1: Check.** Promote byoc-egress to `0.2.0`; `./state.sh --brief` shows `sf-byoc-globex Synced Healthy 0.2.0`; Akuity cluster view shows the agent healthy with no inbound connection configured. Record what status comes back (sync, health, resource tree, events) for the talk track.
- [x] **Step 2:** Commit `saas-fleet: byoc egress approval`.

**Result (2026-12-16):** Passed, with the agent-version check still open (the `akuity` CLI session had expired; rerun `./state.sh` after `akuity login` to fill the AGENT column).

- Egress-only is now real, not assumed: `byoc-firewall.sh sf-byoc-globex on` drops every new inbound connection to the node (mangle PREROUTING, after conntrack), except the API server port as the customer's own access. From the shard, `sf-byoc-globex-control-plane:30080` went from 200 to no answer.
- Behind the firewall Argo CD manages the cluster normally: hard refresh in 3 s, full resource tree, sync operation `Succeeded` in 1 s.
- `kargo promote --project saas-fleet --stage byoc-egress --freight-alias torrid-gopher` (0.6.0): Synced, Healthy and verified 38 s after the command. `tier-healthy` PASS; `error-rate` prints `SKIP: tier byoc-egress is egress-only; its api is not reachable from the vendor.` The env override held (worker 0 replicas).
- Consequence for the talk track: for BYOC the vendor's release gate is health reported over the agent's outbound link. Request-level checks need the customer's telemetry, pushed out, or a check run inside the customer's cluster.
- The firewall lives in the node container; a laptop reboot clears it (as it did the edge sites' outage rules on 2026-12-15). `00-setup.sh` turns it on; rerun `./byoc-firewall.sh sf-byoc-globex on` after a restart.

### Task 10: Air-gapped customer (sf-airgap-hooli): never-connected Akuity agent and release bundles

Revised 2026-12-10 after the edge-offline air-gapped first-boot test (branch `feature/edge-airgap-firstboot`, `demos/edge-offline/airgap-*` and `airgap-bundle/`). Replaces the earlier OSS Argo CD design: the site runs the Akuity agent with State Replication but never reaches the control plane. Reuse those scripts; do not rediscover. Takes priority over Task 7b.

**Files:**
- Create: `demos/saas-fleet/airgap/site-config.yaml` (the minimal config a never-connected site needs: `argocd-cm` with only `application.resourceTrackingMethod: annotation`, empty `argocd-tls-certs-cm`, `argocd-gpg-keys-cm`, `argocd-ssh-known-hosts-cm`, all labelled `app.kubernetes.io/part-of: argocd`; `argocd-secret` with a random `server.secretkey` is generated by the script, never committed), `demos/saas-fleet/airgap/site-install.yaml` (repository secret for `sf-airgap-registry:5000/charts`, AppProject, one root Application tracking the newest `saas-airgap-hooli` chart with `targetRevision: ">=0.0.0"`), `demos/saas-fleet/airgap/hooli/` (wrapper chart like `tiers/*`, pinning `saas-bootstrap`, tenant `hooli`), `demos/saas-fleet/airgap-setup.sh`, `demos/saas-fleet/bundle.sh`, `demos/saas-fleet/import.sh`
- Modify: `kargo-stages.yaml` (Stage `byoc-airgap` from byoc-egress, `shard: sf-hub`, manual promotion, no verification: it commits the Freight chart version into `airgap/hooli/Chart.yaml`), `lib.sh` (`offline`/`airgap` outage helper copied from edge-offline `outage.sh`, including the `airgap` DNS mode)

**Interfaces:**
- Produces: `airgap-setup.sh` (called by `00-setup.sh`): kind cluster `sf-airgap-hooli`; registry container `sf-airgap-registry` on the kind network (host port 5050) with containerd mirrors (`config_path` plus `hosts.toml`, as `airgap-bundle/site-registry.sh`); Akuity cluster record with `--state-replication=true` and **no** `saas-fleet/*` labels (so the ApplicationSet never targets it); agent manifests saved to `out/`; images pre-loaded with `docker save --platform <image platform> | ctr import` (not `kind load`); outage on in `airgap` mode **before** the agent is applied; then the agent manifests, `site-config.yaml`, a generated `argocd-secret`, and `site-install.yaml`.
- Produces: `bundle.sh <version>` (connected side, plays the vendor's export): packages `airgap/hooli` at the version Kargo committed as chart `saas-airgap-hooli:<version>`, plus `saas-bootstrap` and every image in its render, into `out/bundle-<version>.tar` (OCI layout via `oras`, plus `index.txt`). `import.sh out/bundle-<version>.tar` (plays the customer's transfer) loads it into `localhost:5050`.
- Talk track: the site appears in the Akuity cluster list as never connected; nothing reports back. Kargo's Freight history on `byoc-airgap` is the record of what was shipped. The local `argocd admin dashboard -n akuity --kube-context kind-sf-airgap-hooli` shows the site's own view.

- [x] **Step 1: Failing check (offline is real).** `netcheck`-style pod in `sf-airgap-hooli`: ghcr.io and the Akuity agent host unreachable, `sf-airgap-registry:5000` reachable. Fails before setup.
- [x] **Step 2: Failing check (release reaches the site).** After promoting byoc-airgap to `0.2.0`, `./bundle.sh 0.2.0` and `./import.sh out/bundle-0.2.0.tar`: the root Application in `sf-airgap-hooli` (namespace `akuity`) is `Synced Healthy` within 4 min with no further action, and ConfigMap `saas-info` shows `TENANT=hooli` and `CHART_VERSION=0.2.0`, while the outage is still on.
- [x] **Step 3:** Write setup, site config, install, wrapper chart, stage, bundle and import scripts. Check whether the empty volume ConfigMaps suffice (the test copied populated ones); if not, copy the three from a connected site once and commit them without secrets.
- [x] **Step 4: Passing checks.** Steps 1 and 2 pass; registry logs show image pulls from `sf-airgap-registry`; Kargo shows the `byoc-airgap` approval.
- [x] **Step 5:** Commit `saas-fleet: air-gapped customer with a never-connected agent`.

**Result (2026-12-17):** Passed, and an update was delivered as well as the first install.

- `test/airgap-checks.sh offline`: failed before setup (no cluster); after `airgap-setup.sh` (38 s), ghcr.io and the agent server UNREACHABLE from the site, `sf-airgap-registry:5000` reachable.
- **Empty volume ConfigMaps suffice.** `argocd-cm` (annotation tracking only), empty `argocd-tls-certs-cm`, `argocd-gpg-keys-cm` and `argocd-ssh-known-hosts-cm`, and a generated `argocd-secret`, all `part-of: argocd`: controller, repo-server and notifications up in about 50 s with zero restarts. Nothing copied from a connected site.
- Deviation: agent images go into the site registry with `oras cp` (mirror for `us-docker.pkg.dev` too), not `docker save | ctr import`. On OrbStack, `docker save --platform linux/arm64` refused a locally present arm64 image (`curlimages/curl:8.11.1`; a plain save gave an 8 KB tarball). The registry route is also what a real customer does.
- `bundle.sh` refuses a version Kargo has not approved (`byoc-airgap is at 0.0.0 ..., not 0.6.0`), then exports exactly the committed `airgap/hooli`.
- 0.6.0 (first install): `kargo promote --stage byoc-airgap` commit `48a97caf`; bundle 4 s, 5.5 MB (one image, one chart); import 0.7 s; root Application Synced/Healthy at 0.6.0 **120 s after import with no action at the site**; `TENANT=hooli`, `TIER=byoc-airgap`, `FEATURE_FLAGS={"newCheckout":false}`; registry log shows the image pull.
- 0.7.0 (update): release, auto through single-tenant in about 90 s; byoc-egress approved and verified in 15 s; byoc-airgap approved (`85ec6ed0`); bundle, import; Synced/Healthy at 0.7.0 **175 s after import**, still air-gapped (the normal 3-min poll; a local hard refresh would make it seconds).
- The control plane never heard from the site: Akuity health `UNKNOWN`, no agent version, no labels; no `hooli` app on the instance. Kargo's byoc-airgap Freight history (0.7.0, 0.6.0) is the record of what shipped.
- `akuity-agent` pods report Ready for the first ~35 s of each tunnel attempt ("connected for 10s and is considered healthy") until the dial times out. Not a leak (drop counter rising, control plane UNKNOWN), but don't read their Ready column on stage.
- Risk carried into the talk track: the air gap lives in the node container. After a laptop reboot run `./airgap-net.sh airgap` before anything else, or the agent connects and removes the site's own Applications (edge-offline finding, 2026-12-16). Task 11 teardown must also remove `sf-airgap-registry` and the cluster record.

### Task 11: Teardown, README and full run-through

**Files:**
- Create: `demos/saas-fleet/99-teardown.sh`, `demos/saas-fleet/README.md`

**Interfaces:**
- Produces: `99-teardown.sh`: guard on `kargo config view` apiAddress == `https://kargo.akpdemoapps.link`; delete Kargo project `saas-fleet` and wait until it is gone while `sf-hub` is still running (the agent clears finalizers on sharded Warehouse and Stages; deleting it first strands the project in Terminating, per edge-offline); then `akuity kargo agent delete "${KG[@]}" sf-hub`; `argocd appset delete saas-fleet`; `argocd app delete` remaining `saas-fleet-*` with `--cascade=false`; `akuity argocd cluster delete` and `kind delete cluster` for every `sf-*`; stop `sf-airgap-registry`. Never touches other names.
- Produces: README on the shared template: story, talk-track beats per minute from the spec, diagram, URLs, pre-demo checklist (logins, `00-setup.sh`, baseline `0.2.0` everywhere, initech absent), known limitations (air-gapped shows no live status; laptop clusters stand in for cloud accounts; health checks instead of metrics), the `akp_cluster` Terraform equivalent, open source vs Akuity paid per feature (marked CONFIRM where Ada has not confirmed).

- [x] **Step 1: Failing check (Review Focus: teardown scope).** Before teardown, record `argocd app list -o name | rg -v saas-fleet | sort` and `kargo get projects -o name | rg -v saas-fleet | sort`; after `./99-teardown.sh` both lists are identical and `kind get clusters | rg '^sf-'` is empty.
- [x] **Step 2:** Write teardown and README.
- [x] **Step 3: Passing check.** As Step 1. Then `./00-setup.sh` from scratch and one full scripted run: good release, bad release, new env, byoc-egress, air-gapped; record total time.
- [x] **Step 4:** Commit `saas-fleet: teardown and README`; push `feature/saas-fleet`.

**Result (2026-12-17):** Passed.

- Teardown (32 s): before/after lists of the other 220 Argo CD apps, 28 Kargo projects and 7 clusters identical; no `sf-*` cluster left in Akuity or kind. The `saas-fleet` AppProject stays (delete refused by RBAC, as for edge-offline); setup re-applies it. `sf-registry` is kept by default: the tier pins in Git point into it.
- Rebuild with `00-setup.sh`: about 15 min (agents dominate), then the new Kargo project took 0.7.0 through the three auto tiers in about 2 min.
- `test/run-through.sh` (new): first run 1141 s with two real defects, both fixed: the Warehouse took 3 min 15 s to list each release (`release.sh` now refreshes it), and `resume.sh` re-promoted the bad release because the refresh is asynchronous (now waits for the newest chart and promotes it by name). Second run 705 s; the air-gapped site needed 5.5 min to notice the bundle passively (poll plus repo-server revision cache), so `import.sh` now hard-refreshes the root Application. Third run **654 s, all PASS**: good 103 s, bad and rollback 108 s, fix and resume 115 s, new env 225 s, byoc-egress 66 s, air-gapped 37 s (live 10 s after import).
- Deviation: the checklist says "every environment on one version, no holds" instead of "baseline 0.2.0": versions only go up.
- Customer names removed from comments and this plan, and from the branch history (rewritten 2026-12-17).
- Edge-offline sites `edge-commissioned` and `edge-airgap` torn down (Ada, 2026-12-17); `airgap-test` AppProject left (RBAC).

### Task 12: Close out

- [x] **Step 1:** Run a code review on the branch, then a compliance check against the repo and team conventions.
- [x] **Step 2:** Update the vault design and project notes (design deltas, timings, status, next).

**Result (2026-12-21):** compliance check PASS (no customer names in tree, diffs or messages; trailers; no secrets; Makefile variables after targets). Code review: shellcheck clean; fixed
- `release.sh` refuses a version already in the registry (`FORCE=1` overrides): an overwritten tag changes running tiers without new Freight, so nothing verifies or rolls back.
- Colours cycle with the minor version: 0.6.x and up were all blue, so 0.11.x would have looked the same as the running 0.10.2. Now 0.11.x is green.
- `site_outage airgap` re-applies without a gap (new chain hooked in before the old one is removed). Verified on sf-airgap-hooli: 120 samples during two re-applies, never without a hook; offline checks pass.
- `00-setup.sh`: creates the shard host cluster before the registry (the kind network must exist), republishes any version Git pins that the registry lacks (after `teardown --registry`), and creates the verify token before the Stages.
- `bundle.sh` and `airgap-setup.sh` fail when the image list is empty or its producer fails; `99-teardown.sh` treats only NotFound as "project gone"; `resume.sh` reports an unreachable registry and picks the newest matching Freight; `new-env.sh` shows kind errors; `make check-syntax` checks every script.
- Not changed: `new-env.sh` does not refuse an existing fleet name; the site's `>=0.0.0` always takes the newest chart (an older bundle does not roll the site back; by design).
- Run-through after the fixes (2026-12-21, 0.11.x, green): **663 s, all PASS**. Good 137 s, bad and rollback 108 s, fix and resume 108 s, new env 233 s, byoc-egress 33 s, air-gapped 43 s (live 15 s after import). Agents v0.5.110 on all four tiers (closes the Task 9 open item). Kargo reports a missing project as `404 Not Found ... not found`, which the teardown check matches. Next demo versions: 0.12.0 / 0.12.1 / 0.12.2 (yellow).
- [x] **Step 3:** Ask Ada whether to open a PR now or keep the branch until after Jan 7. PR #290 opened from `feature/saas-fleet` (keep the branch on merge: Argo CD and Kargo track it).

**Addendum (2026-12-22 to 12-28), commit a0147e65:**
- `make login` with an overridable login URL; Stages fan out from `internal` (every BYOC tier follows internal verification).
- Setup is driven by `config.env` / env vars, with `preflight.sh` and secret instructions, so others can run it on their own instances.
- Air-gap delivery is a sealed drive: the `byoc-airgap` promotion runs the Kargo custom step `saas-fleet-airgap-release` (cosign signs chart, images and a release index); `make import VERSION=x` bundles onto `out/usb`, seals it (signed SHA256SUMS), carries it to the site workstation and imports there. The site pins the vendor key and its scripts on first install, verifies every drive, imports into `incoming/` and verifies by digest before publishing.
- Review fixes: unlisted drive files rejected, drive copied before verification, pinned install refuses drive code, 6443 reply rule limited to the node IP, re-sign on key change, single image-path mapping.
- Run-through after the fixes: **577 s, all PASS** (good 65, bad 92, fix 76, new env 259, byoc-egress 28, air-gapped 57; site live 10 s after import). Attacks refused: tampered file, rogue-key reseal, planted release, drive install.sh on an installed site, 6443 escape. airgap-checks 18/18. Compliance PASS. Tiers on 0.12.2 (yellow); next demo versions 0.13.0 / 0.13.1 / 0.13.2 (purple).
