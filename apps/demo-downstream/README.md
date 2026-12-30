# demo-downstream

One release train for many customers, without a config file for every combination.

**Story:** a SaaS vendor runs its product for five customers across two regions and four environments. Every customer gets the same release, with a few differences in config, timing or version.

**Main point:** adding a setting, a customer or an exception is a small change in one place, however many customers you have.

## Pipeline

```
dev-us ─┬→ staging → qa ─┬→ prod-us-east ─┬→ prod-eu-west
dev-eu ─┘    (approval)  │                ├→ prod-us-east-customer-b   change freeze
                         │                └→ prod-us-east-customer-d   change freeze
                         └→ uat-customer-c → prod-eu-west-customer-c   UAT, then change freeze

prod-eu-west-customer-e                                                pinned version
```

- **Automatic:** both dev stages, `staging`, `uat-customer-c`, `prod-us-east`, and `prod-eu-west` two to seven minutes after it.
- **By hand:** `qa` and every prod stage named after a customer.

Everything runs **0 replicas**, so there is no page to open. Show Kargo, Argo CD and Git.

## How it works

| Question | Where it lives |
|---|---|
| What does a customer run? | `config/`: base, then region, customer and environment. The last file wins. |
| Which stage is a customer in? | One small file per deployment in `config/instances/` |
| What is each stage running? | `releases/<stage>/`: the chart, config and image tag from its last promotion |

A promotion copies the chart, config and image tag from the Freight into `releases/<stage>/`. Argo CD applies that to every customer in the stage. Stages don't list their customers, so new ones need no pipeline changes.

## Pre-demo checklist

- [ ] All stages in the [Kargo project](https://kargo.akpdemoapps.link/project/demo-downstream) are healthy.
- [ ] `customer-f` doesn't exist (see Reset).
- [ ] You have pushed a config change, so there is new Freight to promote.

## Talk track

### 1. Add a setting once

Add a line under `featureFlags:` in `config/base/values.yaml`, then commit and push to `main`:

```yaml
featureFlags:
  newRiskEngine: false
```

Click **Refresh** on the `demo-downstream` Warehouse in Kargo, or wait up to five minutes. New Freight appears and goes to both dev regions and `staging`. In Argo CD, every customer's ConfigMap in those stages has the setting. Prod doesn't yet: config is promoted the same way as an image.

### 2. One approval, two regions

Promote the Freight to `qa`. `prod-us-east` follows by itself, and `uat-customer-c` starts at the same time. `prod-eu-west` waits at least two minutes, and can take up to seven because Kargo rechecks waiting stages every five. Click **Refresh** on the stage to skip that part of the wait.

### 3. Customers with their own timing

- **Change freeze:** customers B and D wait until someone promotes them, for example in a maintenance window.
- **Sign-off:** customer C has its own UAT stage and check, and its prod rolls out as a canary.

To freeze another customer, give it a stage like customer B's and change `stage:` in its instance file.

### 4. A customer on a pinned version

Customer E stays on `v0.0.1` while everyone else moves on. Its Warehouse, `customer-e-pinned`, only accepts that version. To move it, change `constraint` in `kargo/warehouse.yaml` and promote the new Freight.

Use this for a few important customers. Each one adds a Warehouse and a Stage.

### 5. Add a customer

Create two files, then commit and push:

```yaml
# config/customers/customer-f.yaml
config:
  customerId: crd-0006
  customerTier: standard
  maxConnections: 200
```

```yaml
# config/instances/customer-f-us-east-dev.yaml
customer: customer-f
region: us-east
env: dev
stage: dev-us
```

Argo CD creates the app, which shows an error until `dev-us` promotes the new config. That happens by itself. An existing customer in a new region only needs the instance file.

## Reset

Delete both `customer-f` files, remove any setting you added to `config/base/values.yaml`, then commit and push. Argo CD deletes the customer's resources. `dev-us` shows Unknown until it promotes the change.

## Known limitations

- **Promote only `qa` and the customer stages by hand.** Promoting any other Freight to an automatic stage pauses its automatic promotions. To resume them, promote the Freight Kargo would have picked: the one its upstream stage is running.
- Git shows config and version changes per stage, not the final manifests for each customer. Use the Argo CD diff for those.
- Changes in `config/instances/` apply straight away, without a promotion.
- Customer E's config changes skip `dev` and `staging`, so its stage is promoted by hand.
- For customer-owned clusters and air-gapped sites, see [saas-fleet](../../demos/saas-fleet/README.md), which runs on a laptop.
