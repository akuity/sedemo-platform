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
| `sf-airgap-hooli` | byoc-airgap | hooli | never: Akuity agent with State Replication, cut off before it was installed; releases arrive signed, on a drive, through the site's admin workstation (`sf-airgap-admin`) |
| `sf-st-initech` | single-tenant | initech | created live with `make new-env` |

Tenant names are made up.

```mermaid
flowchart LR
  dev[release.sh: saas-bootstrap x.y.z] --> reg[(sf-registry<br/>OCI charts)]
  reg --> wh[Kargo Warehouse<br/>chart + values commit]
  wh --> i[internal<br/>auto, verified: the gate]
  i --> m[multi-tenant<br/>auto, verified]
  i --> s[single-tenant<br/>auto, verified]
  i --> b[byoc-egress<br/>manual, health only]
  i --> a[byoc-airgap<br/>manual, no verification]
  i & m & s & b -- commit tiers/&lt;tier&gt;/Chart.yaml --> git[(Git)]
  git --> as[ApplicationSet<br/>clusters generator on labels] --> clusters[one app per labelled cluster]
  a -- commit airgap/hooli,<br/>sign chart + images --> rel[(sf-registry airgap/<br/>signed release)]
  rel --> usb[bundle.sh: drive,<br/>signatures checked, sealed] -. carried in .-> ws[site workstation:<br/>verify, then import] --> site[(site registry)] --> root[root Application at the site]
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
- **Gate, fan-out and rollback.** Every release goes through internal
  first. Once internal has verified it, it fans out: multi-tenant and
  single-tenant auto-promote in parallel, and byoc-egress and byoc-airgap can
  take it straight away but wait for a person (the only difference is who
  owns the hardware). Need a later gate in front of BYOC? Point its
  `sources` at another Stage. Every tier rolls back to its last verified
  Freight when verification fails (`autoRollback` in the ProjectConfig).
- **Air-gapped, signed, on a drive.** Promoting `byoc-airgap` pins the
  version in `airgap/hooli` and, before committing, runs an Akuity Kargo
  custom promotion step (`saas-fleet-airgap-release`, image
  `sf-release-tools`): it packages the site chart with `saas-bootstrap`
  vendored in, copies the chart and every image it renders into the release
  repo (`sf-registry:5000/airgap/`), cosign-signs each one by digest with the
  vendor key, and signs an index of the release. If signing fails, the
  promotion fails and nothing is approved. `bundle.sh` then checks every
  signature again and writes the release onto the "drive" (`out/usb`), which
  is sealed: `SHA256SUMS` of every file, signed. `carry.sh` copies the drive
  onto the site's admin workstation; nothing else crosses the gap (the
  laptop has no route to the site registry; the workstation and the site
  reach only each other and the site registry). On the workstation, the
  scripts and key pinned at install verify the drive, push everything into
  the registry's `incoming/` path, check each signature there, and only then
  copy it to the paths the cluster pulls from. The site's one root
  Application takes the newest chart. Nothing reports back.

## Setup

```bash
make login       # in a normal terminal: akuity, then argocd and kargo via SSO
make setup       # ./00-setup.sh: registry, 5 clusters, agents, sf-hub, Argo CD + Kargo resources
make state       # one line per environment: tier, tenant, chart, sync, health, agent
```

`make login ONLY="kargo argocd"` logs in to just those. With no
`config.env`, everything targets the Akuity SE demo org (`demo`,
`se-demo-iac`, `se-demo-iac-kargo`). To use your own, see the next section.

`00-setup.sh` is safe to re-run. Laptop footprint: about 1.1 to 1.4 GB per
kind cluster on OrbStack (10 CPU, 16 GB was enough for these plus two
others).

## Run it yourself

Everything that names an org, an instance or a repo comes from settings,
read in this order: environment or make variables, then `config.env` in
this directory (gitignored), then the SE demo defaults in `lib.sh`. The
manifests under `manifests/` are templates; setup renders them into
`out/rendered/` with your repo, branch and Argo CD server.

| Setting | What it is |
|---|---|
| `AKUITY_ORG`, `AKUITY_SERVER` | your Akuity organization (and platform URL, default `https://akuity.cloud`) |
| `ARGOCD_INSTANCE`, `ARGOCD_INSTANCE_ID`, `ARGOCD_SERVER` | your Akuity Argo CD instance: name, id, hostname |
| `KARGO_INSTANCE`, `KARGO_API` | your Akuity Kargo instance: name, URL |
| `REPO_URL`, `GIT_BRANCH` | your fork of this repo and the branch Argo CD watches and Kargo commits to |
| `DOCKER_CONTEXT` | Docker engine for kind (default `orbstack`; for example `desktop-linux` for Docker Desktop, untested) |

**You need:**

- macOS or Linux with Docker (tested on macOS with OrbStack; give it about
  10 CPUs and 16 GB) and these on your `PATH`: `docker`, `kind`, `kubectl`,
  `helm`, `oras`, `yq`, `jq`, `curl`, `envsubst` (gettext), `openssl`, `git`,
  and the `akuity`, `argocd` and `kargo` CLIs.
- An Akuity organization with an Argo CD instance and a Kargo instance in
  it. On the Argo CD instance, turn on **declarative management** (setup
  applies the AppProject, ApplicationSet and chart repository with
  `akuity argocd apply`). Your user must be able to register clusters, create
  Kargo agents, and create tokens for an Argo CD project (setup issues one for
  the verification Job). The Kargo instance needs the promotion controller
  enabled (custom promotion steps run on the self-hosted shard).
- Your own fork of this repo. Kargo commits every promotion to
  `GIT_BRANCH`, so it must be a repo you can push to.

**Steps:**

1. Fork the repo and clone your fork. Work from `demos/saas-fleet`. Kargo
   commits promotions to `main` by default; set `GIT_BRANCH` to use another
   branch (it must exist on your fork).
2. Write your settings (this asks Akuity for the instance hostnames and id;
   `REPO_URL` defaults to your clone's origin, `GIT_BRANCH` to `main`):

   ```bash
   make login ONLY=akuity
   make config AKUITY_ORG=my-org ARGOCD_INSTANCE=my-argocd KARGO_INSTANCE=my-kargo
   make login                    # argocd and kargo now go to your instances
   ```

3. **Secret: Git credentials for Kargo** (it pushes a commit for every
   promotion). Create a GitHub fine-grained token for your fork only, with
   **Contents: Read and write**. Add it as shared Kargo credentials, either
   in the Kargo UI (Settings, Shared credentials, a Git credential for your
   repo URL) or with the CLI. Read the token without echoing it, and keep it
   out of your shell history:

   ```bash
   read -rs GITHUB_TOKEN          # paste the token, press Enter
   kargo create repo-credentials --shared saas-fleet-git --git \
     --repo-url "<REPO_URL from config.env>" --username <your-github-user> --password "${GITHUB_TOKEN}"
   unset GITHUB_TOKEN
   ```

   The CLI passes the token as an argument, so other users of the same
   machine could see it in the process list for a moment; the UI avoids that.

4. **Secret, only if your fork is private: read access for Argo CD.** A
   public fork needs nothing. For a private one, add the repository to the
   Argo CD instance with a token that can read it (Contents: Read is enough),
   in the Argo CD UI (Settings, Repositories) or:

   ```bash
   read -rs GITHUB_TOKEN
   argocd --argocd-context "<ARGOCD_SERVER from config.env>" repo add "<REPO_URL>" \
     --username <your-github-user> --password "${GITHUB_TOKEN}"
   unset GITHUB_TOKEN
   ```

5. `make preflight` checks the tools, the logins, both instances,
   declarative management, your fork and branch, and the Kargo credentials.
   Fix every FAIL. Then `make setup` (it runs the preflight again first).

Setup creates the other secrets itself, and never prints them: a token for
the `saas-fleet` project's `verify` role (Kargo generic credentials
`saas-fleet-argocd-verify`), and the vendor's release signing key, a cosign
key pair with a random password in `out/keys` (gitignored), with the
private key and password also in Kargo generic credentials
`saas-fleet-signing-key` for the byoc-airgap promotion. The chart registry
and the air-gapped site's registry are local containers with no
credentials.
`make teardown` removes the demo from your instances the same way.

## Tools

| Command | Does |
|---|---|
| `make config AKUITY_ORG=... ARGOCD_INSTANCE=... KARGO_INSTANCE=...` | write `config.env` for your own org, instances and fork (see Run it yourself) |
| `make preflight` | check tools, logins, instances, fork, branch and Kargo credentials before setup |
| `make release VERSION=0.8.0` | package and push a good `saas-bootstrap` (colour cycles with the minor version: blue, green, yellow, purple, orange by minor mod 5; refuses a version already published unless `FORCE=1`) |
| `make release-bad VERSION=0.8.1` | api readiness can never pass: `tier-healthy` fails |
| `make release-errors VERSION=0.8.1` | api Ready but about 85% of `/color` requests fail: only `error-rate` catches it |
| `make resume STAGE=internal` | lift the hold a rollback leaves: waits until Kargo has the newest chart in the registry, then promotes exactly that |
| `make rollback STAGE=internal` | roll a Stage back to its previous verified Freight by hand (also sets a hold) |
| `make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech` | a new environment: kind cluster, registration, agent, labels; prints phase timings |
| `make del-env NAME=sf-st-initech` | remove it: labels first, then registration and cluster |
| `./byoc-firewall.sh sf-byoc-globex on\|off\|status` | egress-only: drop new inbound connections except the API server |
| `make airgap` | air gap on for the site and its workstation (`./airgap-net.sh airgap\|restore\|status`) |
| `make signing` | vendor signing key, Kargo credentials, release tools image (setup runs it) |
| `make usb` | vendor side: the drive's install kit (site scripts, key, agent manifests and signed agent images), sealed |
| `make bundle VERSION=x.y.z` | vendor side: check the signatures of what Kargo approved and signed, add it to the drive, reseal |
| `make carry` | copy the drive onto the site's admin workstation (`/media/usb`) |
| `make site-import VERSION=x.y.z` | at the site, on the workstation: verify the drive and each signature, import, hard-refresh the root Application (`NO_REFRESH=1` leaves it to the poll: 3 to 6 min) |
| `make import VERSION=x.y.z` | all three: `bundle`, `carry`, `site-import` |
| `./airgap-sign.sh x.y.z` | sign an approved release outside Kargo (one approved before signing existed) |
| `./site.sh shell` | a shell on the site's workstation (`/media/usb`, `/opt/vendor-site`, `/etc/vendor/vendor.pub`) |
| `test/airgap-checks.sh offline\|release <v>` | the site and workstation reach only each other and the site registry; the release arrived, signed, written only by the workstation |
| `test/run-through.sh` | every beat below, scripted, checked and timed (`PAUSE=1` waits before each) |
| `make teardown` | remove everything saas-fleet; `./99-teardown.sh --registry` also drops the chart registry |

## Before the demo

1. `make login` (above). The Argo CD SSO session expires within a day or so: log in
   the morning of the demo.
2. After any laptop restart, the firewall and the air gap are gone (they
   live in the node and workstation containers). **First thing:**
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
| 14-26 | One release, one gate, go to lunch | `make release VERSION=<good>`; Kargo UI; then `make release-bad VERSION=<bad>` | Good release verifies at internal, then fans out to multi-tenant and single-tenant together, each verified, and becomes available to BYOC. The bad one fails at internal and rolls back by itself: no customer tier, BYOC included, was ever offered it. The hold stops the next release until someone looks (`make resume`). |
| 26-30 | The new environment lands | `make state` | `sf-st-initech` is on single-tenant's version, not latest, with its own `sso: true` override. |
| 30-36 | Egress-only | `./byoc-firewall.sh sf-byoc-globex status`; promote byoc-egress in the UI | Inbound is blocked, yet Argo CD manages it normally over the agent's outbound link. The vendor sees health and sync; request-level checks need the customer's telemetry (error rate shows SKIP). |
| 36-41 | Air-gapped | promote byoc-airgap (show the `saas-fleet-airgap-release` step in the promotion); `make import VERSION=<fix>` (or `bundle`, `carry`, `site-import` one at a time); `./site.sh shell` then `ls /media/usb`; `argocd admin dashboard -n akuity --kube-context kind-sf-airgap-hooli` | Approving the release signs it: Kargo packages the chart and images and signs each one with the vendor key before it commits the approval, so nothing unsigned is ever approved. The drive is checked and sealed; at the site, the workstation trusts only the key it pinned at install, checks the drive and every signature, and loads nothing that fails. The site updates itself from its own registry. Nothing reports back: Akuity lists the site as never connected. |
| 41-45 | Running the fleet | Akuity clusters list (agent versions, health); `make state` | One control plane for every connected cluster, agent upgrades managed by Akuity. |

### Open source or Akuity

| Feature | Where |
|---|---|
| ApplicationSet clusters generator, Helm wrapper charts, value files | Argo CD open source |
| Outbound-only agent, no stored cluster credentials | Akuity (open source has the hub push model with stored credentials; the argocd-agent project offers a pull model, **CONFIRM** maturity) |
| Cluster labels set at registration (`akuity` CLI, `akp_cluster`) | Akuity |
| Agent version management and upgrades across clusters | Akuity |
| State Replication (the site keeps its own copy) | Akuity |
| Custom promotion steps (signing inside the byoc-airgap promotion, in your own image) | Akuity Kargo |
| cosign signatures, OCI layouts (`oras`) | open source tools |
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

Full scripted run (`test/run-through.sh`, 2026-12-22, fan-out pipeline,
signed USB delivery, on the existing fleet): **577 s, every check PASS.**

| Beat | Time |
|---|---|
| Good release 0.12.0: internal, then multi-tenant and single-tenant together | 65 s |
| Bad release 0.12.1 fails at internal, rolled back, other tiers untouched | 92 s |
| Fixed release 0.12.2, `make resume`, through both auto tiers | 76 s |
| New environment created (on its tier's version) and removed | 259 s |
| byoc-egress approved and verified | 28 s |
| byoc-airgap approved and signed by Kargo (2 artifacts), exported to the drive, carried in, verified and imported; site live 10 s after import | 57 s |

Air-gap setup from an empty workstation (install kit and current release
on the drive, carried in, key pinned, installed, imported): 28 s.

Earlier full run (2026-12-17, chained pipeline: internal, then
multi-tenant, then single-tenant, then BYOC; fleet rebuilt from scratch by
`00-setup.sh` in about 15 min, unsigned bundle): **654 s, every check PASS.**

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
- The vendor key is a file (`out/keys`) and a Kargo credential. A real
  vendor keeps it in a KMS or HSM (`cosign --key awskms://...`) and the step
  signs through it; the flow is the same. Signatures carry no transparency
  log entry, because the site cannot reach one: the site trusts the key it
  pinned at first install, so that fingerprint must be confirmed with the
  vendor through another channel (install prints it).
- The drive is a directory copied with `docker cp`; the workstation and the
  site are containers on the laptop, cut off with iptables rules.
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

- Kargo v1.12.10 stopped falling back to plain HTTP for OCI chart registries
  unless the host is loopback or listed in the controller's
  `PLAIN_HTTP_CHART_REGISTRIES` (chart value `plainHTTPChartRegistries`). The
  Warehouse then fails with "server gave HTTP response to HTTPS client".
  `manifests/shard-kustomization.yaml` sets it to `sf-registry:5000` on the
  self-hosted shard, through the Akuity agent kustomization.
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
- cosign 3 refuses `--tlog-upload=false` while a signing config is in use:
  signing needs `--use-signing-config=false` too, and verifying needs
  `--rekor-threshold=0` (`--insecure-ignore-tlog` and `--offline` are
  deprecated).
- `cosign verify --local-image` cannot verify an artifact in an OCI layout
  that `oras` wrote, so the site pushes into `incoming/` and verifies there,
  then copies to the real paths. `oras cp -r` carries the signatures along.
- A FAT drive has no exec bits: the site runs the scripts with `bash`.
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
