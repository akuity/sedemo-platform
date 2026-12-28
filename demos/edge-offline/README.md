# Edge sites offline: Argo CD State Replication off vs on, and Kargo

Two kind clusters (on OrbStack) stand in for on-prem sites with unreliable connectivity. They
are identical except for one install-time setting on the Akuity Argo CD agent:

| Site | State Replication |
|---|---|
| `edge-sr-off` | off (default) |
| `edge-sr-on` | on (`akuity argocd cluster create ... --state-replication=true`) |

Each site runs the same two apps from the `se-demo-iac` instance:

- `<site>-github`: guestbook from GitHub (a site pulling from cloud Git)
- `<site>-local`: a small app from a **Gitea server inside the site** (a site with
  a local Git mirror, so Git survives a full internet outage)

Kargo (`se-demo-iac-kargo`, project `edge-offline`) has:

- `central-sr-off`, `central-sr-on`: Stages run by the instance's **central
  (Akuity-managed) agent**, promoting GitHub commits into the `-github` apps
- `edge-sr-on-local`: a Warehouse + Stage on a **self-hosted Kargo agent running in
  `edge-sr-on`**; the Warehouse watches the site's own Gitea, so the whole pipeline
  is local to the site

`outage.sh` simulates two kinds of outage inside one site's kind node (iptables /
ip6tables `raw` table; nothing on the laptop changes, and `kubectl` keeps working):

| Mode | Blocks | Still reachable |
|---|---|---|
| `link-down` | Akuity control plane | GitHub, registries, in-site Gitea |
| `offline` | everything leaving the site | in-site traffic, in-site Gitea |

## Setup

```bash
akuity login
argocd login argo.akpdemoapps.link --sso --grpc-web
kargo login https://kargo.akpdemoapps.link --sso     # teardown and scripted promotions
./00-setup.sh        # ~5 min: 2 kind sites, agents, Gitea, apps, Kargo agent + project
./state.sh           # both views of each site: what Akuity says, what's really running
```

## Tools

| Script | Does |
|---|---|
| `outage.sh <site> link-down\|offline\|restore\|status` | start/stop an outage; `status` warns if the hook was displaced |
| `netcheck.sh <site>` | what the site can reach (Akuity, GitHub, in-site Gitea), seen from a policy-selected pod like the agents |
| `state.sh [site...]` | Akuity's view vs the site's reality, incl. SR local copies |
| `push.sh <site> <msg>` | commit a new `edge-config.message` to the site's Gitea (works while offline) |
| `experiment.sh [offline\|link-down] [min]` | the full scripted run below, one log line per minute, re-checking the outage is real on every line |

The in-site Gitea uses a fixed `demo` / `demo-pass-123` login: it exists only inside
the throwaway kind cluster and is reachable only through `kubectl port-forward`.

## Short demo (recommended): sites already offline

```bash
./stage-offline.sh       # 10+ min before: both sites offline; waits until the dashboard shows them down
./demo-offline.sh        # live, ~4 min: drift, new release in local Git, node reboot, recovery
PAUSE=1 ./demo-offline.sh   # same, waiting for Enter before each step
./state.sh --brief       # one line per site: running vs Git, at any time
```

`demo-offline.sh` prints each step, the point to make, and a one-line-per-site view
(green = matches Git, red = doesn't). It waits on real conditions, not fixed sleeps,
and leaves both sites online at the end. Talk track per step:

1. **Manual change**: "Nothing enforces Git at the site without State Replication; with it, the site puts it back on its own."
2. **New release in local Git**: "Argo CD polls Git every few minutes; to save time we ask each site to check now, locally. The SR site refreshes its local copy and deploys from its mirror, no control plane involved. The other site has no local copy to ask." (Unprompted pickup takes 2-6 min: poll interval plus repo-server revision cache.)
3. **Node reboot**: "Without SR the controller can't even load its config. With SR it starts from the local copy."
4. **Link back**: "SR off catches up in about a minute; SR on was already right; the dashboard turns green last."

Run `./stage-offline.sh` again before each rehearsal or call (each run of
`demo-offline.sh` ends with the sites online). It first resets the `-local` apps to
track Git HEAD: a Kargo promotion to `edge-sr-on-local` pins `sr-on-local` to a
commit (`updateTargetRevision`), and a pinned app correctly ignores new commits.

## Live demo, step by step (about 5 minutes)

```bash
./outage.sh edge-sr-off offline; ./outage.sh edge-sr-on offline
./netcheck.sh edge-sr-on                          # Akuity + GitHub unreachable, local Git fine
kubectl --context kind-edge-sr-off -n edge-app scale deploy edge-app --replicas=3
kubectl --context kind-edge-sr-on  -n edge-app scale deploy edge-app --replicas=3
sleep 20; ./state.sh                               # SR on: back to 1. SR off: still 3.
kubectl --context kind-edge-sr-off -n akuity delete pod -l app.kubernetes.io/name=argocd-application-controller
kubectl --context kind-edge-sr-on  -n akuity delete pod -l app.kubernetes.io/name=argocd-application-controller
sleep 60; ./state.sh                               # "node reboot": SR off controller 2/3, SR on 3/3
./outage.sh edge-sr-off restore; ./outage.sh edge-sr-on restore
sleep 45; ./state.sh                               # SR off catches up: drift reverted
```

Talk track: "Same agent, one install-time switch. With it off, the site keeps
running what it has, but nothing enforces Git until the link is back, and a reboot
during the outage leaves it without working GitOps. With it on, the site keeps
enforcing Git on its own, picks up new commits from a local mirror, and survives a
restart. When the link returns, the control plane's view wins."

## Results (Argo CD v3.5.5-ak, agent v0.5.10x, Kargo v1.12.4-ak, 2026-10-20)

Reproduced on k3d (Docker Desktop) and on kind (OrbStack). From `experiment.sh` runs on both sites at once (`offline` and `link-down`, with and
without the controller restart), with the outage verified on every logged line,
plus the targeted UI/CLI tests noted. Both outage modes gave the same results.

| During the outage | SR **off** | SR **on** |
|---|---|---|
| Running workloads | keep running | keep running |
| Manual drift (scale a Deployment) | **stays drifted**, while its controller still shows Ready | **reverted within 20 s** |
| App controller restarted mid-outage (node reboot) | comes back **not Ready (2/3)**: it reads Applications, settings and secrets from the control plane API and can't | comes back **Ready (3/3)** and keeps reverting drift from its local copy |
| New commit in reachable Git (in-site Gitea) | not applied | **applied within 2.7 min** (normal poll; verified with no controller restart) |
| Sync clicked in the UI / CLI | rejected immediately ("error resolving repo revision") | same |
| App edited in the UI / CLI | rejected (validation can't reach the cluster); `--validate=false` forces it | same; the site keeps its local copy until reconnect |
| On reconnect | catches up within 15-70 s: drift reverted, new commits applied | **control plane wins**: an edited spec replaces the local copy |
| Akuity cluster health | lagged the outage by **2.5 to 10 min** across runs (HEALTHY, then DEGRADED or UNKNOWN); PROGRESSING ~60 s after reconnect | same lag |

Kargo, both sites fully offline for 8 min (promotions requested from the Kargo
UI/API while offline; outage re-verified every minute):

| | Central (Akuity-managed) agent | Self-hosted agent in the site |
|---|---|---|
| Promotion requested while the site is offline | starts at once, `argocd-update` waits, then **Aborted: "step timed out after 5m0s"** | **not picked up** (no phase) until the link returns |
| On reconnect | nothing to resume; re-promote | picks it up and **Succeeds ~1.5 min after reconnect** |
| New commit in the site's Git during the outage | n/a (central can't see in-site Git) | **not discovered** until reconnect (~1 min after), because Freight lives in the control plane |

What State Replication changes in the cluster:

- The agent also installs the `applications.argoproj.io` and `appprojects.argoproj.io`
  CRDs (SR off installs **no** CRDs). On a site that still runs OSS Argo CD these
  replace the OSS CRDs (see `demos/oss-argocd-migration/README.md`).
- The site's own Applications are copied into the `akuity` namespace (2 of 198 on
  the instance), and **every AppProject on the instance** (38 of 38), plus the full
  `argocd-cm`, is copied too: other teams'/environments' project definitions live on
  every SR site.
- It can only be set when the cluster is first connected.

## Air-gapped first boot: a site that never reaches the control plane (2026-12-10)

Question: can a State Replication (SR) site work if it **never** connects, as a
software vendor shipping into air-gapped customer sites would need? Argo CD
v3.5.9-ak.113, agent 0.5.110, kind on OrbStack. Two sites, SR on, images
pre-loaded into the node (every agent image is `IfNotPresent`), the in-site
Gitea, and `outage.sh offline`:

| Site | How it started |
|---|---|
| `edge-commissioned` | agent connected, an app synced from in-site Gitea, then cut off for good |
| `edge-airgap` | cut off **before** the agent manifests were applied (checked with `netcheck.sh`); never connected |

```bash
./airgap-setup.sh commission     # edge-commissioned
./airgap-setup.sh never          # edge-airgap
./airgap-observe.sh edge-airgap  # pods, CRDs, local copies, config, workload, errors
./airgap-seed.sh                 # carry config from edge-commissioned into edge-airgap
./airgap-teardown.sh
```

Results:

| | Result |
|---|---|
| Never connected, nothing added | **Does not start.** The manifests include the Application and AppProject CRDs but not the settings SR normally copies on first connect. The application controller crash-loops (`configmap "argocd-cm" not found`); the repo-server and notifications controller can't mount `argocd-tls-certs-cm`, `argocd-gpg-keys-cm` or `argocd-ssh-known-hosts-cm`. No AppProjects or Applications exist. |
| Never connected, config carried in (`airgap-seed.sh`: the six instance ConfigMaps, `argocd-secret`, one AppProject, one Application created in the site) | **Works.** Synced and Healthy from in-site Gitea about 3 min after seeding. Drift reverted in 5 s; a new commit applied 6 s after a local hard refresh; a controller restart recovered in 46 s and reverted drift again in 7 s. The outage was confirmed afterwards. |
| Never connected, **minimal site-generated** config: `argocd-secret` with a random `server.secretkey`, `argocd-cm` with only `application.resourceTrackingMethod: annotation`, both labelled `app.kubernetes.io/part-of: argocd`; the three volume ConfigMaps as copied | **Works.** New commit applied in 5 s, drift reverted in 5 s. Without the `part-of` label Argo CD ignores the objects and the controller crash-loops the same way. |
| Connected once, then cut off | Works, as in the results above. |

Local UI at the never-connected site: `argocd admin dashboard --kube-context
kind-edge-airgap -n akuity` (CLI v3.6.4 against the v3.5.9-ak site) serves the
Argo CD UI on the laptop through the Kubernetes API, with no control plane. It
listed the locally created app as Synced/Healthy with its resource tree and
managed resources, ran a manual sync (Succeeded) and streamed pod logs, with
no errors. Creating an app from that UI was not tried.

The `akuity-agent` (tunnel) pods stay `0/1` forever at a never-connected site,
and the `syncer` container logs connection errors every few seconds; neither
stops reconciliation.

### Delivering updates to the never-connected site (`airgap-bundle/`)

One carried-in tarball per release delivers images, desired state and
Application changes together, through one in-site registry. No Git at the site.

```bash
./outage.sh edge-airgap airgap            # offline, but the site keeps its own DNS
airgap-bundle/site-registry.sh            # site registry + containerd mirrors (customer-side setup)
airgap-bundle/bundle.sh 1.1.0             # connected side: out/bundle-1.1.0.tar
airgap-bundle/import.sh out/bundle-1.1.0.tar   # inside: load it into the site registry
kubectl --context kind-edge-airgap apply -f airgap-bundle/install/site-install.yaml   # once
```

- **Images:** `edge-airgap-registry` (registry:2 on the kind network) stands in for
  the customer's JFrog. Containerd on the node mirrors docker.io, gcr.io, quay.io,
  registry.k8s.io and ghcr.io to it (`hosts.toml`; kind's containerd needed
  `config_path` set, which a customer's nodes would already have), so manifests
  keep their public image names. Registry logs confirm the pulls came from it.
- **Desired state:** a `fleet-release` Helm chart whose version is the release
  and whose values pin every app's chart version and values (the common
  bootstrap-chart pattern), stored as OCI in the same registry.
- **Application updates:** the only object created by hand is one root
  Application (`site-install.yaml`, with the chart repository and project),
  tracking `targetRevision: ">=1.0.0"`. It renders the app Applications, so a
  release can add, change or remove apps.

| Release | Change | Result |
|---|---|---|
| 1.0.0 | install: `web` on nginx 1.27.3 (not pre-loaded) | Synced/Healthy 5 s after the install manifest; import took 1 s |
| 1.1.0 | `web` to nginx 1.27.4, new app `worker` (busybox) | **no operator action:** everything live 174 s after import (the normal poll) |
| 1.2.0 | rollback: 1.0.0 content as a newer release, `worker` dropped | with one local hard refresh: `web` back on 1.27.3 in 5 s, `worker` pruned, all Synced/Healthy in 35 s |

Notes: the root Application always takes the newest version in the registry,
so rollback is a new release with old content, or pinning the root
Application to an older version at the site. `outage.sh` gained an `airgap`
mode: on OrbStack the node resolver (`0.250.250.254`) is translated to Docker's
DNS only after the raw table, so `offline` also blocks in-site name lookups.
Bundles are about 21 MB here; a real release with about 60 charts and their
images will be far larger, so expect `oras` time per artifact to dominate.

What a connected SR site receives (seen on `edge-commissioned`), worth knowing
before shipping SR to customer sites:

- `argocd-secret`, which holds only the instance's `server.secretkey`.
- Repository credentials defined elsewhere on the instance (here a GitHub token
  and a chart registry entry from other demos).
- Every AppProject on the instance (44) and the full `argocd-cm`.

### First connection wipes the site's local Applications (2026-12-16)

The laptop rebooted on 2026-12-15, which cleared `outage.sh`'s rules inside the
node containers, so both sites came back online. Nothing recorded the soak
before that, so there is no multi-day offline result.

What the reboot did show: once edge-airgap reached the control plane, it
received the instance's AppProjects (all of them, not only its own), and both
Applications created at the site (`airgap-local` and the bundle's root app)
were gone. Re-creating `airgap-local` on the now-connected site: **deleted by
the agent within 6 s.** The workload it managed was left running (the
original 6-day-old Deployment), but unmanaged.

So a never-connected site's own Applications last only until its first
connection: the agent makes the site match the control plane, and an
Application defined only at the site is removed. A site meant to stay
air-gapped that briefly gets a path out (a firewall change, a maintenance
laptop) loses its local definitions. Either define the site's Applications in
the control plane as well, so the first sync keeps them, or make sure the site
cannot reach the control plane at all. Agent pods restarted 155-387 times over
the six days (crash loop while unreachable); expected, not harmful.

Open (not tested): whether this is supported; which ConfigMap contents are
really required; agent upgrades at a never-connected site (the
`cluster-*.data` secret that feeds the upgrader was left out); behaviour over
days or months (the soak was cut short by the reboot); whether an Application
defined in the control plane *and* created locally survives first connection.

## What this suggests (to confirm with engineering)

- Sites that lose their uplink: connect with **State Replication on**, and give them a
  **local Git mirror** if they can lose all internet; without one, SR keeps enforcing
  the last state but can't deploy new commits.
- Kargo for those sites: keep promotion logic **central** and expect promotions to an
  offline site to fail after the step timeout (raise `timeout` on the `argocd-update`
  step, or re-promote after reconnect). A self-hosted Kargo agent at the site doesn't
  help during an outage: it can't see Promotions or publish Freight without the
  control plane.
- Don't rely on cluster health in the UI as an outage alarm; it lagged by minutes.

## Caveats

- Earlier runs (on k3d) used filter-table rules, which **kube-router silently bypassed**: it
  re-inserts its FORWARD jump above other rules and ACCEPTs traffic for pods that
  have any NetworkPolicy (all agent pods). Results from those runs were discarded or
  re-run; `outage.sh` now uses the `raw` table and checks its hook position.
- kind on a laptop, one node per site, one instance; not a scale or soak test.

## Teardown

```bash
./99-teardown.sh
```
