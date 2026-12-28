# saas-fleet: one release train for a SaaS vendor's whole fleet

A software vendor runs its product for customers in tiers: its own internal
environment, shared multi-tenant clusters, dedicated single-tenant clusters,
clusters inside customers' own accounts that accept no inbound connections
(BYOC egress-only), and customer sites with no network path to the vendor at
all (air-gapped). This demo releases one product version to all of them from
one control plane, on laptop clusters:

| Cluster | Tier | Tenant | Connects how |
|---|---|---|---|
| `sf-internal-1` | internal | shared | Akuity agent (outbound); also hosts the `sf-hub` Kargo agent |
| `sf-mt-shared-1` | multi-tenant | shared | Akuity agent |
| `sf-st-acme` | single-tenant | acme | Akuity agent |
| `sf-byoc-globex` | byoc-egress | globex | Akuity agent behind a firewall that drops every inbound connection (`byoc-firewall.sh`) |
| `sf-airgap-hooli` | byoc-airgap | hooli | never: Akuity agent with State Replication, cut off before it was installed; releases arrive as bundles |
| `sf-st-initech` | single-tenant | initech | created live with `make new-env` |

Tenant names are made up.

```mermaid
flowchart LR
  dev[release.sh: saas-bootstrap x.y.z] --> reg[(sf-registry<br/>OCI charts)]
  reg --> wh[Kargo Warehouse<br/>chart + values commit]
  wh --> i[internal<br/>auto, verified] --> m[multi-tenant<br/>auto, verified] --> s[single-tenant<br/>auto, verified] --> b[byoc-egress<br/>manual, health only] --> a[byoc-airgap<br/>manual, no verification]
  i & m & s & b -- commit tiers/&lt;tier&gt;/Chart.yaml --> git[(Git)]
  git --> as[ApplicationSet<br/>clusters generator on labels] --> clusters[one app per labelled cluster]
  a -- commit airgap/hooli --> bundle[bundle.sh: OCI tarball] -. carried in .-> site[(site registry)] --> root[root Application at the site]
```

## How it works

- **Inventory = cluster labels.** Registering a cluster with `saas-fleet/tier`,
  `saas-fleet/tenant` and `saas-fleet/region` is the only per-environment step.
  One ApplicationSet (clusters generator, explicit `In` list of tiers) makes
  one Application per labelled cluster. Labels go on only after the agent is
  healthy, so nothing syncs into a half-installed agent.
- **What a tier runs lives in Git.** `tiers/<tier>/` is a wrapper Helm chart
  whose `Chart.yaml` pins the `saas-bootstrap` version (the release unit,
  pinning `api`, `worker` and `web`). `release-values.yaml` (copied by Kargo
  from `values/common.yaml`), `values.yaml` (tier) and `envs/<cluster>.yaml`
  (optional per environment) layer on top. A new cluster therefore lands on
  the version its tier runs now, not on latest.
- **Kargo promotes by committing.** Project `saas-fleet`, every Stage on the
  self-hosted shard `sf-hub`. One Freight = a `saas-bootstrap` version plus
  the commit of `values/`. Promotion edits `tiers/<tier>/Chart.yaml` and
  copies the values in one commit, so image and config move and roll back
  together.
- **Verification does the waiting.** AnalysisTemplate `tier-healthy` runs a
  Job on `sf-hub`: hard-refresh every app with the tier label, wait for all
  of them Synced and Healthy (`tier-healthy`), then send 100 requests to each
  cluster's api and fail at 5% errors (`error-rate`). byoc-egress skips the
  error rate: the vendor cannot reach the api there.
- **Waves and rollback.** internal, multi-tenant and single-tenant
  auto-promote once the tier before has verified; byoc-egress and
  byoc-airgap wait for a person. Every tier rolls back to its last verified
  Freight when verification fails (`autoRollback` in the ProjectConfig).
- **Air-gapped.** Promoting `byoc-airgap` commits the version into
  `airgap/hooli`; `bundle.sh` exports exactly that commit (chart with
  `saas-bootstrap` vendored, plus every image) as one OCI-layout tarball;
  `import.sh` loads it into the site's registry; the site's one root
  Application takes the newest chart there. Nothing reports back.

## Setup

```bash
akuity login                                          # in a normal terminal
argocd login argo.akpdemoapps.link --sso --grpc-web
kargo login https://kargo.akpdemoapps.link --sso
make setup       # ./00-setup.sh: registry, 5 clusters, agents, sf-hub, Argo CD + Kargo resources
make state       # one line per environment: tier, tenant, chart, sync, health, agent
```

`00-setup.sh` is safe to re-run. Laptop footprint: about 1.1 to 1.4 GB per
kind cluster on OrbStack (10 CPU, 16 GB was enough for these plus two
others).

## Tools

| Command | Does |
|---|---|
| `make release VERSION=0.8.0` | package and push a good `saas-bootstrap` (colour cycles with the minor version: blue, green, yellow, purple, orange by minor mod 5; refuses a version already published unless `FORCE=1`) |
| `make release-bad VERSION=0.8.1` | api readiness can never pass: `tier-healthy` fails |
| `make release-errors VERSION=0.8.1` | api Ready but about 85% of `/color` requests fail: only `error-rate` catches it |
| `make resume STAGE=internal` | lift the hold a rollback leaves: waits until Kargo has the newest chart in the registry, then promotes exactly that |
| `make rollback STAGE=internal` | roll a Stage back to its previous verified Freight by hand (also sets a hold) |
| `make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech` | a new environment: kind cluster, registration, agent, labels; prints phase timings |
| `make del-env NAME=sf-st-initech` | remove it: labels first, then registration and cluster |
| `./byoc-firewall.sh sf-byoc-globex on\|off\|status` | egress-only: drop new inbound connections except the API server |
| `make airgap` | air gap on for `sf-airgap-hooli` (`./airgap-net.sh airgap\|restore\|status`) |
| `make bundle VERSION=x.y.z` | vendor side: export what Kargo approved for byoc-airgap |
| `make import VERSION=x.y.z` | customer side: load the bundle into the site registry and hard-refresh the site's root Application (`./import.sh <tar> --no-refresh` leaves it to the poll: 3 to 6 min) |
| `test/airgap-checks.sh offline\|release <v>` | the site reaches only its registry; the release arrived |
| `test/run-through.sh` | every beat below, scripted, checked and timed (`PAUSE=1` waits before each) |
| `make teardown` | remove everything saas-fleet; `./99-teardown.sh --registry` also drops the chart registry |

## Before the demo

1. Logins (above). The Argo CD SSO session expires within a day or so: log in
   the morning of the demo.
2. After any laptop restart, the firewall and the air gap are gone (they
   live in the node containers). **First thing:**
   `./byoc-firewall.sh sf-byoc-globex on` and `make airgap`. If
   `sf-airgap-hooli` reaches the control plane even once, its agent deletes
   the site's own Applications (see Limitations).
3. `make state`: every environment on the same version, Synced, Healthy.
   `kargo get stages --project saas-fleet`: every Stage verified, and no
   auto-promotion hold (`make resume STAGE=internal` if a rehearsal left one).
4. `sf-st-initech` absent (`make del-env NAME=sf-st-initech`).
5. Hooli on the byoc-airgap version: `test/airgap-checks.sh release <version>`.
6. Pick the next versions: if the registry's newest is 0.10.2, demo with
   0.11.0 (good), 0.11.1 (bad), 0.11.2 (fixed). Versions only go up.
   Publish the fixed release before `make resume`.
7. Optional, to keep the live new-environment beat short: create the kind
   cluster beforehand (`kind create cluster --name sf-st-initech`); then
   `make new-env` skips that phase.

URLs: Argo CD <https://argo.akpdemoapps.link> (project `saas-fleet`),
Kargo <https://kargo.akpdemoapps.link> (project `saas-fleet`), Akuity
Platform clusters list for `se-demo-iac`.

## Talk track (minutes 5 to 45)

Each beat says what is open source and what is Akuity. **CONFIRM** marks
claims not yet confirmed with product.

| Min | Beat | Do | Say |
|---|---|---|---|
| 5-10 | The sliding scale | Akuity clusters list; `make state` | Every cluster connects outbound through the agent: no inbound ports, no cluster credentials stored centrally. Internal to BYOC is one model; air-gapped is the honest exception. |
| 10-14 | Start a new environment | `make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech`; show `manifests/applicationset.yaml` and `tiers/` while it runs | The only per-environment step is registering a labelled cluster. The tier decides the version, Git decides the values, `envs/` holds the few differences. |
| 14-26 | One release, waves, go to lunch | `make release VERSION=<good>`; Kargo UI; then `make release-bad VERSION=<bad>` | Good release walks internal, multi-tenant, single-tenant on its own, each verified. The bad one fails at internal and rolls back by itself: no customer tier ever saw it. The hold stops the next release until someone looks (`make resume`). |
| 26-30 | The new environment lands | `make state` | `sf-st-initech` is on single-tenant's version, not latest, with its own `sso: true` override. |
| 30-36 | Egress-only | `./byoc-firewall.sh sf-byoc-globex status`; promote byoc-egress in the UI | Inbound is blocked, yet Argo CD manages it normally over the agent's outbound link. The vendor sees health and sync; request-level checks need the customer's telemetry (error rate shows SKIP). |
| 36-41 | Air-gapped | promote byoc-airgap; `make bundle`; `make import`; `argocd admin dashboard -n akuity --kube-context kind-sf-airgap-hooli` | Kargo records the decision; the bundle is exactly that commit; the site updates itself from its own registry. Nothing reports back: Akuity lists the site as never connected. |
| 41-45 | Running the fleet | Akuity clusters list (agent versions, health); `make state` | One control plane for every connected cluster, agent upgrades managed by Akuity. |

### Open source or Akuity

| Feature | Where |
|---|---|
| ApplicationSet clusters generator, Helm wrapper charts, value files | Argo CD open source |
| Outbound-only agent, no stored cluster credentials | Akuity (open source has the hub push model with stored credentials; the argocd-agent project offers a pull model, **CONFIRM** maturity) |
| Cluster labels set at registration (`akuity` CLI, `akp_cluster`) | Akuity |
| Agent version management and upgrades across clusters | Akuity |
| State Replication (the site keeps its own copy) | Akuity |
| Stages, Warehouse, PromotionTasks, verification with AnalysisTemplates | Kargo open source |
| Self-hosted Kargo agent (shard) with the control plane hosted by Akuity | Akuity (sharding itself is open source, **CONFIRM** wording) |
| Automatic rollback (`autoRollback`) and the hold it leaves | **CONFIRM** open source or Akuity |
| `argocd admin dashboard` at the site | Argo CD open source CLI |

### Registering with Terraform instead of the CLI

`new-env.sh` uses `akuity argocd cluster create`. The Terraform equivalent
(akuity/akp provider), in two applies because labels go on after the agent
is healthy:

```hcl
resource "akp_cluster" "st_initech" {
  instance_id = data.akp_instance.se_demo_iac.id
  name        = "sf-st-initech"
  namespace   = "akuity"
  labels = {                                  # empty on the first apply
    "saas-fleet/tier"   = "single-tenant"
    "saas-fleet/tenant" = "initech"
    "saas-fleet/region" = "local"
  }
  spec = {
    namespace_scoped = false
    data             = { size = "small" }
  }
  kube_config    = { config_path = "~/.kube/config", config_context = "kind-sf-st-initech" }
  ensure_healthy = true                       # apply blocks until the agent is healthy
}
```

## Rehearsal results (Argo CD v3.5.9-ak, agent 0.5.110, Kargo v1.12.5-ak, Dec 2026)

Full scripted run (`test/run-through.sh`, 2026-12-17, fleet rebuilt from
scratch by `00-setup.sh` in about 15 min): **654 s, every check PASS.**

| Beat | Time |
|---|---|
| Good release, internal to single-tenant | 103 s |
| Bad release fails at internal, rolled back, other tiers untouched | 108 s |
| Fixed release, `make resume`, through single-tenant | 115 s |
| New environment created (199 s to healthy, on its tier's version) and removed | 225 s |
| byoc-egress approved and verified | 66 s |
| byoc-airgap approved, bundled, imported; site live 10 s after import | 37 s |

Earlier results by beat:

| Beat | Result |
|---|---|
| Good release, internal to single-tenant | 2m46s (0.2.0); 87-114 s once images are cached; each verification 14-19 s |
| Bad release (`--bad`) | failed at internal in 77-121 s, back on the previous version 121-263 s after release; other tiers untouched |
| Bad release (`--errors`) | `tier-healthy` PASS, `error-rate` FAIL (84/100), rolled back within 70 s |
| New environment | 185-201 s: kind 29 s, register 6 s, agent healthy 137 s, labels 1 s, app 8 s, synced 4 s. `del-env` 18 s |
| byoc-egress approval | Synced, Healthy and verified 15-38 s after the command, behind the firewall |
| Air-gapped | bundle 4 s, import under 1 s; site Synced/Healthy 120 s (install) and 175 s (update) after import with no action at the site; the control plane never saw it |

## Limitations

- Laptop kind clusters stand in for cloud accounts; `sf-registry` stands in
  for a cloud registry and `sf-airgap-registry` for the customer's.
- Release gates use Argo CD health and an HTTP error-rate Job, not metrics
  from a monitoring stack.
- The air-gapped site shows no live status anywhere: Kargo's byoc-airgap
  history is the record of what was shipped, not of what is running.
- **A never-connected site's own Applications last only until its first
  connection.** If `sf-airgap-hooli` ever reaches the control plane (a
  restart clears the air gap), the agent makes the site match the control
  plane and deletes the root Application; the workload keeps running,
  unmanaged. Supportability of never-connected State Replication sites is
  **CONFIRM** with engineering.
- The air-gapped site's settings are created at the site (`airgap/site-config.yaml`
  and a generated `argocd-secret`), not received from the control plane.
  Empty TLS, GPG and SSH ConfigMaps are enough.
- `akuity-agent` pods at the air-gapped site show Ready for a few seconds
  per connection attempt; the control plane still reports the site
  unknown. Don't read that column on screen.
- No push webhook on the repo: verification hard-refreshes the apps, so
  timing does not depend on Git polling. The air-gapped site's import
  station refreshes its own Argo CD.

## Gotchas found while building

- Kargo copies a verification Job's `secretKeyRef` secrets into the shard
  under a suffixed name, so the Argo CD token lives in Kargo project
  credentials (`saas-fleet-argocd-verify`), not a namespace Secret.
- `argocd proj role create-token` prints the token on stderr.
- A rollback (automatic or `make rollback`) leaves an auto-promotion hold:
  newer Freight waits until `make resume`.
- `akuity argocd cluster create --upsert` keeps labels it is not given:
  `--label ''` clears them (`del-env` does this first, or the app lingers
  until deregistration, about 6 min).
- `docker save --platform` can refuse an image whose layers are present
  (OrbStack); agent images go into the site registry with `oras` instead.
- The Warehouse polls every minute but took about 3 min 15 s to list a new
  chart; `release.sh` refreshes it right after the push (305 s to 81-103 s
  for the good-release beat).
- `kargo refresh warehouse` is asynchronous: promoting "the newest Freight"
  straight after it re-promoted the bad release. `resume.sh` waits for the
  newest chart and promotes that Freight by name.
- At the air-gapped site, a new chart in the registry is seen on the next
  poll after the repo-server's 3-min revision cache expires: 3 to 6 min
  passively. `import.sh` hard-refreshes the root Application.
- `argocd app delete --wait` can hang on an app that is already gone (Argo CD
  answers "permission denied" for missing apps); the teardown does not wait.

## Teardown

```bash
make teardown            # Kargo project first (sf-hub must outlive it), then sf-hub,
                         # ApplicationSet, apps, AppProject, repository, sf-* clusters
./99-teardown.sh --registry   # also remove sf-registry and its release history
```

Only `saas-fleet` resources and `sf-*` clusters are touched. Tier pins in
Git stay at the last promoted version, which must still exist in
`sf-registry` for the next `make setup`.
