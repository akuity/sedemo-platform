# Demo Fintech

A regulated release pipeline. Developers keep their Git and PR workflow, and every prod release is ordered, tested, approved in GitHub, ticketed in ServiceNow and audited, without custom CI glue.

**Minimal resources:** dev and prod are a Deployment with `replicas: 0` plus a ConfigMap, so no pods run there. Stage runs **1 pod** through an Argo Rollouts canary (`app/overlays/stage/rollout.yaml`, `workloadRef` to the same Deployment).

## Pipeline

```
Warehouse (image + app config commit)
  → dev     auto-promote · render overlay · API test (verification)
  → stage   auto-promote · render overlay · Kyverno policies · Trivy CVE scan · QE suite gate
            → canary 50% → 30s → 100% · API test (verification)
  → prod    manual, QA/release group only · 5m soak in stage
            release form (normal | emergency)
            normal:    ServiceNow change → wait for Implement (CAB)
            emergency: break-glass approval in Kargo → emergency change → audit event
            → render → PR → human approval + merge → sync
            → close change → audit event + Freight evidence
            → API test (verification)
```

## What it shows

| Requirement | How |
|---|---|
| Enforced dev → stage → prod | Each Stage only requests Freight from the one before it. Freight that skipped a step isn't offered. The only bypass is an explicit Freight approval by someone with prod rights, which is recorded. |
| Proof it ran in lower envs | Freight history shows where and when each artifact was verified. |
| Promote config, not just images | One Freight = image + the config commit. Kargo renders the env's **Kustomize overlay** at that exact commit. |
| Existing Kustomize layout untouched | `app/base` + `app/overlays/{dev,stage,prod}` are only read. Kargo writes rendered manifests to `rendered/demo-fintech/<env>` branches. |
| Approvals stay in GitHub | prod opens a PR and waits for it to be merged (`git-wait-for-pr`). Who must approve is up to the repo's own branch protection; Kargo doesn't change it. |
| Security + policy gates | Before anything is written to Git in stage: **Kyverno** checks the rendered manifests against `policies/release-policies.yaml` (approved registries, no privileged containers, `purpose` label), read from `main` so a release can't weaken them. **Trivy** scans the image for CRITICAL CVEs: report-only by default (`enforceCveScan: "false"` on the stage Stage), blocking when set to `"true"`. |
| Automated gates | QE suite before stage (`http` steps, Jenkins-shaped). Simulated API test after every deploy (`api-verification`, same pattern as team-emily): Argo Rollouts `web` metric against PokeAPI, no pods. Freight is only verified, and can only move on, if it passes. Stage rolls out as a canary (1 replica), so prod only gets what survived it. |
| QA clicks the prod promotion | `roles.yaml`: `sedemo-dev` promotes dev only. `sedemo-qa` promotes stage and prod. |
| ServiceNow change on every prod deploy | `snow-create` → `snow-wait-for-condition` (Implement) → closed on success, set to Review/unsuccessful on failure. Standard vs Normal is picked in the release form. |
| ServiceNow configuration items | Set `ciName` on the prod Stage to look up a CMDB CI and link it to the change. Off by default. |
| Audit | `record-audit-event` to the Akuity audit log. CR number, PR URL and promoter are saved on the Freight. |
| Failure path | Release form has **Simulate deploy failure**. A `fail` step runs after the sync: the change goes to Review / unsuccessful and a `prod-release-failed` audit event is recorded. |
| Emergency releases (break glass) | Release type **emergency** skips the CAB wait. Someone in `sedemo-breakglass` must approve in Kargo (`wait-for-approval`), and it can't be the requester. An emergency change is raised and left in Review for post-incident review, a `break-glass` audit event is recorded, and the Freight is marked `break-glass-review: pending`. The GitHub PR approval still applies. |
| Notifications | Promotion events and "PR needs approval" go to #kargo-notifications. |

## Talk track

1. **Config change = new Freight.** Edit `app/overlays/*` or `app/base` on `main` (for example `FEATURE_NEW_LEDGER_VIEW=true`). New Freight appears and auto-promotes to dev. In Argo CD, the ConfigMap gets a new hash and the diff shows the changed value.
2. **Canary in stage.** When stage promotes, open the Rollout in Argo CD: a canary pod at 50%, a 30s pause, then 100%. The API check runs after.
3. **Security gates.** Open the stage promotion: Kyverno and Trivy ran on the rendered manifests and image before anything was committed. `guestbook:v0.0.2` has real CRITICAL CVEs, which the `cve-report` step lists without blocking. To show a block, set `enforceCveScan` to `"true"`, or remove the `purpose` label from `app/base/deployment.yaml` in a commit so Kyverno fails the stage promotion.
4. **Gate holds.** Open [the QE mock](https://qe.team-daniel.akpdemoapps.link) and set it to **FAILURE**. The stage promotion fails and nothing is written to Git. Flip it back to SUCCESS and promote again.
5. **Order is enforced.** Try promoting a Freight to prod that has never been in stage: it isn't offered. Prod also waits out the 5m soak.
6. **Who can promote.** Sign in as a `sedemo-dev` user and the prod promote button is denied. (SE accounts are admins and can promote everywhere.)
7. **Prod release.** Promote to prod and fill in the release form (Normal). A ServiceNow change is created. Move it to Implement in ServiceNow and Kargo continues.
8. **PR approval.** Kargo opens the PR with the change number in the description and waits. Merge it. Talk track: "Your existing branch protection decides who must approve. Kargo just waits for the merge."
9. **Sync + close.** Argo CD syncs the merged commit (show the ConfigMap diff). The change is closed as successful, and the audit event and Freight metadata show who, what and which CR.
10. **Emergency release.** Promote with release type **emergency**. A second person in `sedemo-breakglass` approves in Kargo, the CAB wait is skipped, and the PR still needs approval. Show the emergency change in Review and the `break-glass` audit event.
11. **Failure path.** Promote again with **Simulate deploy failure** ticked. Show the change marked unsuccessful in ServiceNow and the failed-release audit event.
12. **Rollback.** Promote the previous Freight to prod. It goes through the same controls.

## Setup (one time)

```bash
# The prod PR needs an existing target branch.
git switch --orphan rendered/demo-fintech/prod
git commit --allow-empty -m "init rendered/demo-fintech/prod"
git push origin rendered/demo-fintech/prod
git switch main
```

## Dependencies

| What | Where |
|---|---|
| ServiceNow credentials | Shared secret `kargo-step-snow` (same as demo-snow) |
| Standard change template | ID `563504cc47410200e90d87e8dee490e2` in the demo PDI |
| Argo Rollouts | `components/` (stage canary only) |
| Trivy, Kyverno steps | `kargo-shared/trivy-image.yaml`, `kargo-shared/kyverno-policy-check-apply.yaml` (CustomPromotionSteps; each runs a short-lived container) |
| QE mock runner | `apps/team-daniel/qe-mock` (job `demo-fintech-regression`). Its pass/fail toggle is shared with team-daniel. |
| API test endpoint | `https://pokeapi.co` (`kargo/analysis.yaml`). Point it at a real health or contract endpoint for a customer POC. |
| Slack | `ClusterMessageChannel/kargo-notification` (defined in demo-snow) |

## Known limitations

- `ghcr.io/akuity/guestbook` only has `v0.0.1` and `v0.0.2`, so live demos drive new Freight with config commits, not new images.
- The `sedemo-dev` group must exist in SSO to show a denied promotion.
- No branch protection on `rendered/demo-fintech/prod` in the demo repo, so you can merge the prod PR yourself. In a customer repo, their own rules apply.
- To show a failed API test, set the Stage's `pokemon` arg to `charizard` (240, over the 200 limit). Freight stays unverified and can't move on.
- Prod verification runs after the promotion, so the ServiceNow change is already closed by then.
- Emergency releases need two people in `sedemo-breakglass`/`sedemo-qa`: the requester can't approve their own break-glass request.
- Emergency releases still wait out the 5m soak. To skip it in a real incident, someone with prod rights approves the Freight for prod (`kargo approve`), which is recorded.
- `guestbook:v0.0.2` has CRITICAL CVEs (OpenSSL CVE-2025-15467, Go stdlib CVE-2025-68121), so Trivy runs report-only by default. Kyverno passes on the current manifests.
