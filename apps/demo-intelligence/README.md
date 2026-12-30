# demo-intelligence

**Story:** a production workload breaks, and Akuity Intelligence finds the cause, proposes a fix, and applies it once you approve.

## Pipeline

```
dev → staging ─┬→ prod                    the healthy app
               ├→ prod-oom
               ├→ prod-crashloop
               ├→ progressing-resources
               ├→ missing-storageclass
               ├→ network-issues
               └→ bad-config-value
```

`dev`, `staging` and `prod` promote the guestbook image. `dev` and `staging` run **0 replicas**, so only [prod](https://smart.akpdemoapps.link) has a page to open. All promotions are manual.

## Scenarios

Each scenario is its own Argo CD app and Kargo Stage, so you can run them in any order.

| Stage | What's wrong | How it starts | Fix |
|---|---|---|---|
| `prod-oom` | The container needs about 143Mi, but its limit is 128Mi | Incident opens | Raise memory to 178Mi |
| `prod-crashloop` | The probes check port 30000, but the app listens on 3000 | Incident opens | Point both probes at 3000 |
| `progressing-resources` | The pod asks for 32000Mi, more than any node has | Incident opens | Lower memory to 32Mi |
| `missing-storageclass` | The volume claim names a storage class that doesn't exist | Incident opens | Diagnosis only (see Known limitations) |
| `network-issues` | The Service selector matches no pods | You ask | Match the pod label |
| `bad-config-value` | Production config points at the staging payments host | You ask | Use the production host |

`prod-oom` and `prod-crashloop` have their own runbooks and post to the `incidents` Slack channel. Start with those.

The last two stay **Healthy** in Argo CD, so no incident opens. They show the agent finding a problem that health checks miss.

## Pre-demo checklist

- [ ] No incident is open for the scenario you plan to run. While one is open, a new failure is added to it instead of starting a new investigation.
- [ ] `prod-oom` and `prod-crashloop` are Healthy. Breaking an app that is already broken may not open an incident.
- [ ] Practice once, then reset.

## Talk track

### An incident opens by itself (`prod-oom`)

1. **Break it.** In Kargo, promote Freight that has been through `staging` to `prod-oom`. This syncs the app from Git, which holds the broken version. The app goes Degraded after about 30 seconds and an incident opens.
2. **Show the investigation.** Open the incident from Slack or Argo CD. The agent reports the OOMKilled pod and its 128Mi limit.
3. **Approve the fix.** The agent proposes 178Mi and waits for you. Approve it, and the app becomes Healthy and OutOfSync.
4. **Close it.** The agent checks again after 60 seconds. If it doesn't resolve the incident by itself, ask it to.

`prod-crashloop` runs the same way, and the fix is the probe port.

### Everything looks healthy (`network-issues`, `bad-config-value`)

1. Promote Freight to the Stage, then show that the app is Healthy in Argo CD.
2. Open Akuity Intelligence on the app and ask:
   - `network-issues`: "Requests to the mismatch-selector Service fail. Why?"
   - `bad-config-value`: "Payment captures keep getting deferred. Why?"
3. Ask it to fix the cause. For `bad-config-value`, the pod must restart to read the new value.

## Reset

Resolve the incident first. Then promote Freight to the Stage again, or sync the app, to restore the broken version from Git. For `bad-config-value`, also restart the Deployment.

Leave `prod-oom` and `prod-crashloop` **fixed** between demos (Healthy and OutOfSync), so they don't restart for days.

## Rules that keep it repeatable

- **Git always holds the broken version.** Don't merge fixes for these manifests, including PRs the agent opens.
- **Keep automated sync and self-heal off** for the scenario apps, or Argo CD undoes the fix during the demo.

## AI setup

Runbooks and the incident trigger are managed in [`akuity/sedemo-infra-iac`](https://github.com/akuity/sedemo-infra-iac), in `akuity-bootstrap/main.tf` and `akuity-bootstrap/runbooks/`. Don't edit them in the Akuity UI, because the next Terraform apply overwrites UI changes.

They match on app name:

- **Trigger:** `demo-intelligence-*`, as soon as an app is Degraded.
- **Runbooks:** `pod-oom` on `demo-intelligence-prod-oom` and `pod-crashloop` on `demo-intelligence-prod-crashloop`.
- **Grouping:** empty, so each app gets its own incident.

## Known limitations

- `missing-storageclass` is for diagnosis. Kubernetes doesn't allow changing the storage class of an existing volume claim, so the agent can't patch it. The app stays Degraded, so an incident is always open. To start a new one, resolve the open one.
- Freight only starts the sync. The scenarios don't deploy the image it contains.
