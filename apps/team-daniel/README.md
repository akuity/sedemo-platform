# Team Daniel

Comprehensive demo pipeline showcasing advanced Kargo features: multiple warehouses (image, git config, feature flags), OPA policy enforcement, Trivy scanning, GitHub Actions integration, canary rollout, and Teams notifications.

## Pipeline

```
guestbook (image) ─┐          ┌→ staging-security (security gates)
features (git)    ─┴→ dev ────┤
                     (auto)   └→ staging (QE gate) → prod-canary (PR gate)
```

Only `dev` auto-promotes. If you manually promote older Freight to it, Kargo pauses auto-promotion for that Warehouse until you click **Resume**.

Each stage has its own config warehouse (`config-{stage}`) tracking per-environment config changes independently.

## Stages

| Stage | Color | Auto-promote | Key capabilities |
|-------|-------|-------------|-----------------|
| `dev` | gray | yes | OPA policy check (informational), Teams notification |
| `staging-security` | amber | no | OPA policy, Trivy CVE scan, GitHub Actions dispatch (integration tests), Teams notification |
| `staging` | blue | no | External QE suite gate (http trigger + poll), Kargo verification analysis, Teams notification |
| `prod-canary` | green | no | PR gate, canary rollout (20% → 100% over 1 min), Teams notification |

## Key Concepts

### Multiple warehouse subscriptions
Image changes, feature flag changes, and per-environment config changes are tracked as separate freight sources. A promotion can be triggered by any one of them independently. Each promotion pins the stage's Argo CD app to the commit it produced, so a config change on `main` deploys only when its Freight is promoted.

### OPA policy enforcement
The manifests are rendered with the incoming Freight and checked before anything is committed to git. `dev` only reports violations; `staging-security` blocks on them. The shared `opa-test` step downloads its policy from `jessesuen/kargo-custom-steps`; `policy/kubernetes.rego` is a reference copy, so editing it changes nothing.

### Trivy scanning
staging-security runs a Trivy CVE scan against the candidate image. A critical finding fails the promotion. `v0.0.2` has critical CVEs, so it is blocked here.

### GitHub Actions dispatch
staging-security triggers an integration test workflow in GitHub Actions and waits for the result before proceeding.

### External QE suite gate (beyond Kubernetes)
staging runs `qe-suite-gate` before anything is committed to git. One `http` step queues a job
on an external test runner; a second polls every 10 seconds until it finishes. A failed run fails
the promotion, so the Freight never reaches `prod-canary`. The trigger step links to the QE page
in the Kargo UI.

To use a real Jenkins, change `qeBaseURL` and `qeJob` in `kargo/tasks.yaml` and adapt the trigger:
Jenkins needs credentials and returns a queue URL rather than a build number.

The demo target is a mock runner in [`qe-mock/`](./qe-mock/) — a **stand-in, not a real Jenkins**.
It serves Jenkins-shaped endpoints and a small control page at
[qe.team-daniel.akpdemoapps.link](https://qe.team-daniel.akpdemoapps.link) where you can force the
next run to pass or fail and set how long it takes. It is fixed demo infrastructure, synced
straight from `main` by the `team-daniel-qe-mock` Application rather than promoted by Kargo.

### Canary rollout
prod-canary uses Argo Rollouts with a 20% canary weight, soaking for 1 minute before promoting to 100%. Requires a PR gate approval before the rollout starts.

## Namespaces

| Stage | Namespace |
|-------|-----------|
| dev | `team-daniel-dev` |
| staging-security | `team-daniel-staging-security` |
| staging | `team-daniel-staging` |
| qe-mock (support) | `team-daniel-qe` |
| prod-canary | `team-daniel-prod-canary` |

## Storytelling Points

- Trigger a promotion from a feature flag change (git freight) — show that Kargo tracks more than just images
- Open the QE control page, set the suite to **fail**, then promote to staging — watch the gate hold the freight and `prod-canary` stay unreachable. Flip it back to pass and re-promote.
- Point out that the gate is two plain `http` steps: Kargo orchestrates systems that have nothing to do with Kubernetes, so a Jenkins QE suite does not need a separate tool wrapped around Kargo
- Show the Trivy scan blocking a promotion for a vulnerable image at staging-security
- Show the OPA policy check rejecting a misconfigured manifest before it ever reaches git
- Open the PR gate at prod-canary and watch the canary rollout progress to 100%
- Show Teams notifications firing at each stage with dynamic freight metadata
