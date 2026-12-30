# Akuity Demo - Platform Setup

This repo represents the typical objects under control of a central platform team for organizations using Argo CD and Kargo on the Akuity Platform.

## Just want to run demos?

- [argo.akpdemoapps.link](//argo.akpdemoapps.link)
- [kargo.akpdemoapps.link](//kargo.akpdemoapps.link)

Use SSO sign-in. If you don't have access, bug [@eddiewebb](//github.com/eddiewebb)


## General Access and Change Management

This repo contains 3 layers of IaC

- AWS Infrastructure via Terraform
- K8s Platform Config via Terraform
- Application Layer Config via Argo CD

### Access to EKS Cluster

To make any AWS or EKS level changes you will need access to the AWS Account and roles as described in [Infra Demo - AWS Readme](https://github.com/akuity/sedemo-infra-iac/blob/main/core-env/aws/README.md)

### Making Argo or Kargo demo app changes

Because this demo environment is fully defined as IaC, you can open pull requests on this repo or the infra repo to add or change demos.

## Directory Structure

```
.
├── bootstrap/          # ApplicationSets that bootstrap all ArgoCD and Kargo apps
├── apps/               # One directory per demo app
│   └── <app-name>/
│       ├── argocd/     # AppProject + ApplicationSet for this app
│       ├── kargo/      # Kargo Project, Warehouse, Stages, and Tasks
│       └── ...         # App-specific manifests (base, stages, chart, etc.)
├── kargo-shared/       # Shared Kargo platform resources (CustomPromotionSteps, etc.)
├── components/         # Cluster add-ons (Argo Rollouts, Prometheus, ESO, cert-manager)
├── secrets/            # ExternalSecret and SecretStore resources (backed by AWS Secrets Manager)
├── governed-teams/     # Being replaced by apps/platform-golden-path
└── templated-teams/    # Being replaced by apps/platform-golden-path
```

### Bootstrap

`bootstrap/` contains two ApplicationSets managed by the top-level `app-of-apps` ArgoCD Application (defined in [`sedemo-infra-iac`](https://github.com/akuity/sedemo-infra-iac)):

- **`argocd-apps.yaml`** — discovers `apps/*/argocd/` and creates one ArgoCD Application per app using `project: default` (avoids chicken-and-egg with AppProjects living inside the synced path)
- **`kargo-apps.yaml`** — discovers `apps/*/kargo/` and creates one ArgoCD Application per app targeting the `kargo` cluster

### Apps

Each app under `apps/` is self-contained:

- `argocd/` holds the `AppProject` and an `ApplicationSet` (or individual `Application` manifests) for that app's stages
- `kargo/` holds all Kargo resources: `Project`, `Warehouse`, `Stage`, `PromotionTask`, etc.
- Additional directories (e.g. `base/`, `stages/`, `chart/`) hold the actual Kubernetes manifests promoted by Kargo

### Components

Cluster add-ons installed via ArgoCD, including:
- Argo Rollouts (with `ServerSideApply=true` due to CRD size)
- Prometheus
- External Secrets Operator
- cert-manager


## Use Cases Demonstrated

### PR Preview Environments + Traditional Pipeline

[`apps/demo-ephemeral`](/apps/demo-ephemeral/) demonstrates two complementary delivery patterns in a single Kargo project:

1. **PR Preview** — every open pull request in `akuity/sedemo-monorepo` labeled `preview` gets an isolated, auto-promoted preview environment with its own Warehouse, Stage, namespace, and PR comment. Environments tear down automatically when the PR closes.
2. **Traditional pipeline** — `dev → staging → prod` promotion driven by `kustomize-set-image` on the main branch, showing the graduation path from a validated preview to production.

Per-PR Warehouses scope image discovery to `^pr-<N>-.+$` tags, preventing any cross-PR freight bleed. ApplicationSets handle the full lifecycle — creating and pruning Argo CD Applications and Kargo resources as PRs open and close.

> To trigger a preview environment: open a pull request against `main` in [akuity/sedemo-monorepo](https://github.com/akuity/sedemo-monorepo) touching any file under `rollouts-app/`, then add the `preview` label to the PR.

**URLs:** `pr-{N}.ephemeral.akpdemoapps.link`

### Progressive Delivery: Canary, Auto-Rollback and Databases

[`apps/progressive-delivery`](/apps/progressive-delivery/) sends one release to three prod lanes that each handle a bad version differently: an Argo Rollouts canary that aborts, a Kargo automatic rollback, and the same rollback with a Flyway schema change in the release. The Flyway step is shared from [`kargo-shared/`](/kargo-shared/).

**URLs:** `progressive-delivery-{stage}.akpdemoapps.link` · `prometheus.akpdemoapps.link`

### Microservices: Grouped and Ordered Releases

[`apps/microservices-release`](/apps/microservices-release/) releases Google's Online Boutique three ways: seven backend services in one promotion, three frontend services one at a time in a fixed order, and a load generator on its own schedule. It shows promotion patterns only, so everything is set to 0 replicas.

### Active-Active Multi-Region Deployment

[`apps/active-active`](/apps/active-active/) demonstrates a high-availability multi-region pipeline with parallel dev regions, a convergence gate (both `dev-east` and `dev-west` must pass before staging advances), and a ServiceNow change management lifecycle split across `approve` and `close` stages.

**URLs:** `{stage}.ha.akpdemoapps.link`

### ServiceNow Change Management

[`apps/demo-snow`](/apps/demo-snow/) demonstrates ServiceNow integration with a simpler multi-region pipeline. The `prod` stage creates a change request, blocks until it reaches "Implement" state, then fans out to three regional stages automatically.

### Beyond Kubernetes (AWS Fargate + Lambda)

[`apps/beyond-k8s`](/apps/beyond-k8s/) demonstrates Kargo managing workloads outside of Kubernetes. A Fargate pipeline registers new ECS task definitions in AWS, while a parallel K8s pipeline handles standard cluster deployments — both in the same Kargo project.

### Platform Golden Path

[`apps/platform-golden-path`](/apps/platform-golden-path/) gives every app team a ready-made pipeline from one small file. Teams can add their own stages and checks before prod. Prod runs the same platform-owned checks and approval for everyone, and commits are signed. A [dashboard](https://kargo-dashboard-demo.akpdemoapps.link/d/golden-path) shows every team on one page. It replaces `governed-teams/` and `templated-teams/`.

**URLs:** `{stage}.{team}-golden.akpdemoapps.link`

### OCI Artifact-Based Air-Gap Deployment

[`apps/oci-airgap`](/apps/oci-airgap/) demonstrates packaging all rendered manifests as an OCI artifact at dev time. Downstream stages (including an air-gapped prod) sync from the OCI artifact rather than a git branch, enabling deployment into environments with no outbound git access. Requires Argo CD v3.1+.

### Akuity Intelligence

[`apps/demo-intelligence`](/apps/demo-intelligence/) demonstrates AI-powered incident response. An OOM or crashloop condition triggers an AI runbook that triages the incident, proposes remediation via Slack, waits for approval, applies the fix, and resolves the incident automatically.

### Vendor Helm Charts with Custom Values

[`components/`](/components/) uses multi-source ArgoCD Applications that pull vendor Helm charts and apply custom value files from `components/value-overrides/`.

### External Secrets

[`secrets/`](/secrets/) defines `ExternalSecret` and `SecretStore` resources connecting to AWS Secrets Manager via the External Secrets Operator.


## Kargo + ArgoCD Connection

This demo assumes Kargo and ArgoCD are connected bidirectionally via the Akuity Platform.

### Kargo has access to ArgoCD

Configured when registering the Kargo agent — select the ArgoCD instance under `Akuity Managed Argo CD Instance`.

1. Akuity UI → Kargo → `<Instance>` → Agents → Register Agent
2. Select your ArgoCD instance

### ArgoCD can manage the Kargo cluster

The Kargo cluster must be registered in ArgoCD as a cluster named `kargo` (this is what `kargo-apps.yaml` targets).

1. Akuity UI → ArgoCD → `<Instance>` → Clusters → Add Integration
2. Select your Kargo cluster and name it `kargo`