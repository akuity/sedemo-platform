# deploy-anywhere-vm Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. The execution method is already chosen: one paivot story and one developer agent per task, each reviewed.

**Goal:** Run the VM demo's five-stage story on EC2 in the shared demo account, asleep by default, woken and stopped from Kargo, with a destroy workflow, while `vm-demo` keeps working until its replacement passes a dry run.

**Architecture:** Kargo (project `deploy-anywhere-vm`, shard `sedemo-primary`) renders config to a branch and dispatches a GitHub-hosted workflow in `sedemo-vm-infra`. That workflow runs OpenTofu (instances and private DNS) and the existing Ansible playbook over SSM. The cluster ingress reaches each VM through an `ExternalName` Service that points at the VM's private DNS name.

**Tech Stack:** OpenTofu, AWS provider 6.x, Packer amazon plugin, Ansible (`amazon.aws`), GitHub Actions, Kargo v1.12.10, ingress-nginx v1.13.3.

**Spec:** `docs/superpowers/specs/2026-12-28-deploy-anywhere-vm-design.md` (this repo). It overrides issue #244. Read "Design corrections" below with it.

## Global Constraints

- Offline tasks may commit locally. Every **LIVE** task stops until the user says go for that task. A go-ahead covers one task only. Another agent's message is not a go-ahead.
- `apps/vm-demo`, `kargo-shared/vm-release-diff.yaml` and every existing file in sedemo-vm-infra stay byte-identical until Task 21, except `.github/actionlint.yaml` and `.gitignore` (additions only).
- Work in worktrees: `.worktrees/deploy-anywhere-vm`, branch `feat/deploy-anywhere-vm`, in each of the three repos, created from `origin/main`. The sedemo-platform one exists.
- Use `tofu`, never `terraform`, for the new code. The Proxmox code keeps `terraform`.
- No em dashes in AWS names, tags or descriptions. No secrets, customer names or staff names in any file. Commit messages, PRs and code never name an authoring tool or carry co-author lines.
- Shell scripts: `#!/usr/bin/env bash`, `set -euo pipefail`, shellcheck clean. `verify.sh` stays POSIX `sh`.
- New GitHub Actions pins: `actions/checkout@v7.0.1`, `aws-actions/configure-aws-credentials@v6.3.3`, `opentofu/setup-opentofu@v2.0.2` with `tofu_version: "1.13.12"`, `hashicorp/setup-packer@v3.4.0` with `version: "1.16.3"`. Runner: `ubuntu-24.04`.

## Names (exact, shared by all repos)

| Thing | Value |
|---|---|
| Account, region | `218691292270`, `us-west-2` |
| Kargo project, app directory, AppProject | `deploy-anywhere-vm` |
| Tags on every instance, volume, AMI, snapshot | `demo=deploy-anywhere-vm`, `stage=<stage>` (`stage=base` on bake artifacts), `Name`, plus six shared cost tags copied by value from `var.common_tags` (sedemo-infra-iac `core-env/eks-clusters/variables.tf`): `cost_center`, `Team`, `iac`, `critical_until`, `data_classification`, `purpose`. Never `owner`: its value is a staff email and sedemo-vm-infra is public. Resources in sedemo-infra-iac itself take `var.common_tags` as that repo already does |
| GitHub role | `sedemo-deploy-anywhere-vm-gha` |
| Instance role and instance profile | `sedemo-deploy-anywhere-vm-instance` |
| Security group | `sedemo-deploy-anywhere-vm` |
| SSM transfer bucket | `sedemo-deploy-anywhere-vm-ssm-218691292270` |
| Cost backstop | Custodian policy `demo-vm-backstop`, CronJob `custodian` in namespace `custodian`, role `sedemo-primary-irsa-role-custodian` |
| Private hosted zone | `deploy-anywhere-vm.internal` |
| State bucket and keys | `arad-tf-state-files`, `deploy-anywhere-vm/<stage>/terraform.tfstate`, `use_lockfile = true` |
| VM short names | `dev`, `qa`, `sit`, `uat`, `prod-1`, `prod-2` |
| EC2 `Name`, Ansible host | `deploy-anywhere-vm-<short>` |
| Private DNS name | `<short>.deploy-anywhere-vm.internal`, A record, TTL 30, app port 8080 |
| Browser URL | `https://deploy-anywhere-vm-<short>.akpdemoapps.link` |
| Rendered branches | `rendered/deploy-anywhere-vm/<stage>` |
| AWS image record (sedemo-vm-infra) | `aws/images/base.json`, `aws/images/packages.txt` |
| `base.json` keys | `template` (AMI name), `ami_id`, `region`, `arch`, `built`, `packer_commit` |
| AMI name | `ubuntu-2404-arm64-base-<YYYYMMDDhhmm>` |
| Workflows (sedemo-vm-infra) | `aws-bake-base-image.yml`, `aws-converge.yml` (inputs `stage`, `platform_ref`), `aws-converge-stage.yml` (reusable), `aws-wake.yml`, `aws-sleep.yml` (input `now`), `aws-destroy.yml` (inputs `confirm`, `delete_amis`) |
| Kargo Stages | `dev`, `qa`, `sit`, `uat`, `prod`, plus `wake` and `sleep` outside that chain |
| Kargo Warehouses | `app`, `base-image`, and `power` (feeds only `wake` and `sleep`) |
| Lock | concurrency group `deploy-anywhere-vm-<stage>`, `queue: max` |
| Bookkeeping tag | `last-converged=<unix seconds>` |
| In-cluster namespace for Ingress | `deploy-anywhere-vm-ingress` |

## Design corrections

Items marked **decide** need the user's yes before the task that uses them.

1. **`images/aws-base.json` would leak into `vm-demo`.** Its `base-image` Warehouse watches the whole `images` directory (`apps/vm-demo/kargo/warehouses.yaml`), so any AWS bake would make new Proxmox Freight, auto-promoted to dev and qa. The plan uses `aws/images/` instead. Kargo matches `includePaths` as base directories, so `images` does not match `aws/images`.
2. **The trust policy needs GitHub's immutable subject.** sedemo-vm-infra was created after July 15, 2026. Its API reports the prefix `repo:akuity@84434210/sedemo-vm-infra@1416285561`. The usual `repo:akuity/sedemo-vm-infra:...` form would never match.
3. **No AWS budget.** AWS Budgets can filter on `demo` only after that key is activated as a cost allocation tag in the organization's payer account, which this repo cannot do, and an alert stops nothing. A Cloud Custodian job replaces it: daily at 05:17 UTC it stops running demo VMs that have been up three hours or more. It has its own design, written for sedemo-infra-iac. Its role ships with Task 3's PR. Task 19's merge does not deploy its CronJob: the `app-of-components` Application has no sync policy, so someone reviews its diff and syncs it by hand. Once synced, the job starts in dry-run, which only lists VMs and stops nothing; turning dry-run off is a separate live step before Task 20.
4. **A plain lock drops runs.** By default a GitHub concurrency group holds one pending run and cancels it when another arrives. A dropped converge fails the Kargo promotion; a dropped sleep leaves VMs running. `queue: max` holds 100 in roughly first-in, first-out order. GitHub does not guarantee the order.
5. **The lock does not cover verification.** Kargo verifies after converge ends. A sleep in that gap stops the VM mid-check, and in dev that rolls back a good release. Sleep therefore waits, inside the lock, until 15 minutes after `last-converged` (the verification Job's limit is 10).
6. **"Prove one dev VM" cannot happen in the PR.** `workflow_dispatch` needs the file on the default branch and the role trusts only `main`. The proof (Task 15) follows the sedemo-vm-infra merge. That merge creates nothing in AWS.
7. **Destroy does not stay destroyed.** The next app or base-image Freight auto-promotes to dev and qa, and converge creates missing VMs. Promoting `wake` recreates nothing: the other stages come back only by promoting Freight to them again. The README says so.
8. **GitHub disables schedules in public repos after 60 days without activity**, and sedemo-vm-infra is public. Every converge re-enables `aws-sleep.yml`. **Decide:** the cron is `17 3 * * *`, not 03:00, because GitHub warns that runs at the top of the hour are the likeliest to be delayed or dropped.
9. **"No SSH keys, no port 22" holds for inbound access.** Packer still makes a temporary key pair and uses SSH inside the SSM tunnel, then deletes the key.
10. **Both demos share the config chart** (`sedemo-monorepo` `vm-app/config-chart`). A "bad build" for one also hits the other until Task 22. Its `latency` is `10` on `main` today, which fails verification. Task 18 resets it.
11. **Decide: private DNS uses a new private zone, `deploy-anywhere-vm.internal`** (about $0.50 a month). In the public zone a missing name would match the `*.akpdemoapps.link` wildcard, and negative answers are cached for 15 minutes. The new zone's SOA sets 60 seconds.
12. **Sleep from Kargo skips the grace in item 5.** It passes `now`, as approved, so it can stop a VM that Kargo is still verifying. In dev that fails the verification and rolls back a good release, and the rollback's converge starts the dev VM again. In qa the Freight stays unverified. This is a known limit, not prevented: preventing it means waiting up to 15 minutes, which is what `now` turns off. The nightly sleep keeps the grace.

## Builder decisions

- **Instance size: `t4g.micro`.** Its 1 GiB equals today's Proxmox VM; `t4g.nano` halves that. Packer builds on `t4g.small` for a faster `apt upgrade`.
- **Cost.** Expected cost asleep is about $5 a month (disks, snapshots, zone); six `t4g.micro` left on cost about $37. These come from remembered list prices, so check them in Task 5.
- **Hostnames:** one label under `akpdemoapps.link`, so the existing wildcard record covers them and no DNS change is needed.
- **Workflow files:** the `aws-` prefix separates them from the Proxmox ones and scopes the actionlint exception.
- **OpenTofu split:** one root module `terraform/aws-stage-vms`, one state per stage, mirrors `terraform/stage-vms`. Shared resources sit in one local module in sedemo-infra-iac.
- **`power` Warehouse: a git subscription to sedemo-vm-infra, limited to `aws-wake.yml` and `aws-sleep.yml`.** The Freight is then the version of the two workflows it runs. App, chart and bake commits do not touch those files. Editing one makes a second Freight; both do the same thing, because the dispatch always uses `main`.
- **Why the same Freight can be promoted again** (Kargo v1.12.10 source): the Warehouse creates Freight only from the newest matching commit, and an unchanged commit gives the same Freight name, reported as `AlreadyExists` (`pkg/controller/warehouses/warehouses.go`). It follows first parents, so a merge commit counts once (`pkg/controller/git/work_tree.go`). With `direct: true` the Freight is always available (`Stage.IsFreightAvailable`), and that is the only Freight check in the promote API, webhook and controller. The "already current" check applies to auto-promotion only (`regular_stages.go`).
- **Wait timeout: `120m` for wake, sleep and `vm-converge`.** A converge or wake job runs up to 45 minutes and a sleep job up to 30, so this covers one of each ahead in the lock plus the run's own 45. It is only a backstop: a failed or timed-out GitHub run ends the promotion at the next poll. The step has no default timeout.
- **`now` is sent as the string `"true"`.** `gha-dispatch-workflow` passes `inputs` to GitHub unchanged, and Kargo leaves a quoted value without an expression as a string. GitHub's API docs show only string values and do not say whether a JSON boolean is accepted. `${{ true }}` would send a boolean, so do not use it.
- **Ingress route: `ExternalName` Service with a trailing-dot private DNS name.** An EndpointSlice needs IPs in git, and they change when a VM is replaced. Argo CD also excludes EndpointSlices by default.

## How ingress, DNS and TLS work today

- ingress-nginx (chart 4.15.1, controller v1.13.3) sits behind an internet-facing ELB. external-dns watches Services only and points `*.akpdemoapps.link` at that ELB.
- TLS comes from cert-manager: ClusterIssuer `letsencrypt-prod`, HTTP-01 through class `nginx`. Certificates do not depend on the VMs being awake.
- The route depends on: `--disable-svc-external-name` staying unset (it is unset), `spec.ports[].targetPort` being numeric, and pods resolving VPC DNS through CoreDNS.
- **Checked while planning** in a local kind cluster with this repo's ingress values: an `ExternalName` Service reached the arm64 app image outside the cluster, a missing name gave 503, and a replacement with a new address answered on the first request. Still unproven: VPC DNS and security groups (Task 2).

## Local tools

| Installed | Missing |
|---|---|
| tofu 1.13.12, packer 1.16.3, ansible, ansible-lint 26.11.1, `amazon.aws` 12.1.0, actionlint 1.7.12, shellcheck, kubeconform, kustomize, helm, yq, jq, hcl2json, kind, docker (OrbStack), oras, kargo, aws | terraform, crane, session-manager-plugin, tflint, bats, Packer amazon plugin |

- Tests stub `crane` and `aws`. The hosted runner has session-manager-plugin.
- `packer validate` needs `packer init`, which downloads the amazon plugin into the user's Packer directory. Ask before the first run. Without it, use `packer validate -syntax-only`.
- actionlint 1.7.12 rejects `queue`; Task 11 adds a scoped ignore. It also reports one existing SC2337 warning in `bake-base-image.yml`. Leave that alone.
- **Kargo schemas:** for `stages`, `warehouses`, `projects`, `projectconfigs`, `promotiontasks`, run `git -C ~/src/github.com/akuity/kargo show v1.12.10:charts/kargo/resources/crds/kargo.akuity.io_<plural>.yaml | yq -o=json '.spec.versions[0].schema.openAPIV3Schema' > $SCHEMAS/<singular>_v1alpha1.json`, with `$SCHEMAS` a scratch directory. Then:

```bash
kubeconform -strict -summary -schema-location default \
  -schema-location "$SCHEMAS/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  <files>
```

This passes 13 of 13 resources on `apps/vm-demo` today. It does not check step `config` keys, so the structure test does.

## Review Focus

1. A release promoted while sleep is running or queued: converge waits, starts the VMs and succeeds. Task 10 (stub test), Task 20 (live).
2. Wake never deploys, and converge refuses an empty ref. Task 11.
3. A VM whose name resolves but does not answer (asleep, or just replaced): verification waits, then fails naming the host. It never passes with an empty host list. Task 16.
4. An app tag without an arm64 build: converge stops before touching any VM. Task 9.
5. Destroy run twice, or on a stage never created: exits 0. Task 10.
6. `wake` promoted while a sleep runs, or the reverse: the promotion shows Running, "still in progress", with the run link; the later request wins on each stage. Task 17 (config), Task 20 (live).

## Task order

| Task | Repo | Kind | Needs |
|---|---|---|---|
| 1 Ingress manifests and local proof | sedemo-platform | offline | none |
| 2 Route to one throwaway EC2 instance | AWS, cluster | **LIVE** | 1 |
| 3 Shared AWS resources | sedemo-infra-iac | offline | none |
| 4 Open the sedemo-infra-iac PR | sedemo-infra-iac | **LIVE** (push) | 2, 3 |
| 5 Merge and apply | sedemo-infra-iac | **LIVE** | 4 |
| 6 Per-stage OpenTofu | sedemo-vm-infra | offline | none |
| 7 AMI bake | sedemo-vm-infra | offline | none |
| 8 Ansible over SSM | sedemo-vm-infra | offline | none |
| 9 Converge script | sedemo-vm-infra | offline | 6, 8 |
| 10 Sleep, destroy and empty-check scripts | sedemo-vm-infra | offline | 6, 9 |
| 11 Workflows and locking | sedemo-vm-infra | offline | 7, 9, 10 |
| 12 Push and open the sedemo-vm-infra PR | sedemo-vm-infra | **LIVE** (push) | 11 |
| 13 Merge sedemo-vm-infra | sedemo-vm-infra | **LIVE** | 5, 12 |
| 14 First bake | sedemo-vm-infra | **LIVE** | 13 |
| 15 Prove one dev VM | sedemo-vm-infra | **LIVE** | 14 |
| 16 Verification | sedemo-platform | offline | none |
| 17 Kargo project and README | sedemo-platform | offline | 1, 16 |
| 18 Reset the shared chart | sedemo-monorepo | **LIVE** (push) | 15, 17 |
| 19 Push and merge sedemo-platform | sedemo-platform | **LIVE** | 15, 17, 18 |
| 20 Full dry run | all | **LIVE** | 19 |
| 21 Removal branches | platform, vm-infra | offline | 20 |
| 22 Merge the removal | platform, vm-infra | **LIVE** | 21 |

Offline tasks in different repos can run in parallel.

---

## Part A: ingress check

### Task 1: Ingress manifests and local proof (offline)

**Files (sedemo-platform):**
- Create: `apps/deploy-anywhere-vm/ingress/services.yaml`, `apps/deploy-anywhere-vm/ingress/ingress.yaml`
- Create: `apps/deploy-anywhere-vm/argocd/appproject.yaml`, `apps/deploy-anywhere-vm/argocd/application.yaml`
- Test: `apps/deploy-anywhere-vm/ingress/tests/kind_test.sh`

**Interfaces:** Produces the six browser URLs and Services named by VM short name in `deploy-anywhere-vm-ingress`.

- [ ] **Step 1: Write `kind_test.sh`.** It pins `DOCKER_CONTEXT=orbstack`, uses its own kubeconfig in `mktemp -d`, creates kind cluster `dav-ingress-test`, and deletes the cluster and containers on exit. It installs chart 4.15.1 with `components/value-overrides/ingress-nginx-values.yaml` plus `--set controller.service.type=ClusterIP --set controller.service.internal.enabled=false`, then applies `ingress/`. A "VM" is a container on Docker network `kind` running `ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue --listen-addr :8080` with `--network-alias dev.deploy-anywhere-vm.internal`. An in-cluster curl pod calls the controller over HTTPS (`-k`, `--connect-to`) with the browser hostname. Assertions:

```text
dev VM up            -> /env is 200, .stage == "dev", .semver == "one"
qa VM never created  -> /env is 503
dev VM removed, then replaced at a different IP with SEMVER=two
                     -> /env is 200 with .semver == "two" within 60 seconds
```

- [ ] **Step 2: Run it.** `bash apps/deploy-anywhere-vm/ingress/tests/kind_test.sh`. Expected: FAIL, manifests missing.
- [ ] **Step 3: Write the manifests.** One Service per VM; repeat this for all six short names:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: dev
  namespace: deploy-anywhere-vm-ingress
spec:
  type: ExternalName
  # The trailing dot skips the pod DNS search list.
  externalName: dev.deploy-anywhere-vm.internal.
  ports:
  - {name: http, port: 80, targetPort: 8080}
```

One Ingress `deploy-anywhere-vm`: class `nginx`, annotation `cert-manager.io/cluster-issuer: letsencrypt-prod`, one TLS entry with all six hosts and `secretName: tls-deploy-anywhere-vm`, one rule per host to Service port 80.

- [ ] **Step 4: Write the Argo CD files.** AppProject `deploy-anywhere-vm`: copy `apps/vm-demo/argocd/appproject.yaml` and add destination `{name: sedemo-primary, server: '*', namespace: deploy-anywhere-vm-ingress}`. Application `deploy-anywhere-vm-ingress`: path `apps/deploy-anywhere-vm/ingress`, revision `main`, `directory.include: '*.yaml'`, cluster `sedemo-primary`, automated sync with prune and self-heal, `CreateNamespace=true`.
- [ ] **Step 5: Run the test and kubeconform.** Expected: all assertions pass; `Invalid: 0`.
- [ ] **Step 6: Commit** `feat(deploy-anywhere-vm): route the shared ingress to VMs by private DNS name`.

### Task 2: Route to one throwaway EC2 instance (LIVE, user go-ahead)

Creates and deletes one instance and one security group. Needs an SSO session, and Twingate for `kubectl`. Run it after Task 1, whose local proof is the cheaper check; it uses none of Task 1's files. If it fails, stop: the design's "Seeing the app" and "Verification" sections need rework before anything merges.

- [ ] **Step 1: Record the VPC.** Find `sedemo-primary-vpc` and a subnet tagged `kubernetes.io/role/internal-elb=1`. Confirm `enableDnsSupport` and `enableDnsHostnames` are true.
- [ ] **Step 2: Create** security group `dav-ingress-check` (TCP 8080 from `10.0.0.0/16`) and one `t4g.nano`: Ubuntu 24.04 arm64, no public IP, both tagged `demo=dav-ingress-check`. User data writes `ok` to a file and serves it with `python3 -m http.server 8080`.
- [ ] **Step 3: Create** namespace `dav-ingress-check` with an `ExternalName` Service for the instance's `ip-10-0-x-y.us-west-2.compute.internal.` name, and an Ingress for `dav-ingress-check.akpdemoapps.link` without TLS.
- [ ] **Step 4: Check.** `curl -fsS http://dav-ingress-check.akpdemoapps.link/` from a laptop prints `ok`. A curl pod on `sedemo-primary` gets `ok` from the private name on port 8080 (the verification path).
- [ ] **Step 5: Delete** the namespace, instance and security group. Confirm no instance or volume tagged `demo=dav-ingress-check` remains. Record the results in the story.

---

## Part B: sedemo-infra-iac

### Task 3: Shared AWS resources (offline)

**Files:**
- Modify: `core-env/aws/templates/pipeline_policy.json.tpl`
- Create: `core-env/eks-clusters/deploy-anywhere-vm.tf` (module call only)
- Create: `core-env/eks-clusters/modules/deploy-anywhere-vm/{main,iam,variables,outputs,versions}.tf`
- Test: `core-env/eks-clusters/modules/deploy-anywhere-vm/tests/module.tftest.hcl`

It lives in `eks-clusters` because it needs the VPC. The `core_aws` job applies the new permissions before the `eks_primary` job uses them, so one PR is enough.

**Interfaces:**
- Module inputs: `account_id`, `vpc_id`, `vpc_cidr` (strings), `common_tags` (map).
- Outputs: `github_role_arn`, `security_group_id`, `bucket_name`, `zone_id`. sedemo-vm-infra looks resources up by the names above, not from this state.

- [ ] **Step 1: Write the module test** with `mock_provider "aws" {}` and `command = plan`. Assertions:

```text
role trust sub == "repo:akuity@84434210/sedemo-vm-infra@1416285561:ref:refs/heads/main" (StringEquals)
role trust aud == "sts.amazonaws.com"
security group has exactly one ingress rule: tcp 8080-8080 from var.vpc_cidr
bucket blocks all public access and expires objects after 1 day
SOA record's last field is 60 and its TTL is 60
every StartInstances/StopInstances/TerminateInstances statement has a demo tag condition
no statement allows ec2:CreateTags without ec2:CreateAction or aws:ResourceTag/demo
```

- [ ] **Step 2: Run** `tofu init -backend=false && tofu test` in the module. Expected: FAIL.
- [ ] **Step 3: Write the module.** Build policies with `jsonencode` in locals, so mocked tests can decode them.
  - Trust: federated principal `arn:aws:iam::<account_id>:oidc-provider/token.actions.githubusercontent.com`.
  - Security group: the one ingress rule, all egress (SSM and apt go through NAT).
  - Instance role: trusts EC2, has `AmazonSSMManagedInstanceCore` only.
  - Zone: private, associated with `vpc_id`. SOA record with `allow_overwrite = true`, TTL 60, value `<primary_name_server>. awsdns-hostmaster.amazon.com. 1 7200 900 1209600 60`.
  - Bucket: SSE-S3, versioning off, one-day expiry.
  - Tag everything `demo=deploy-anywhere-vm` plus `common_tags`.
  - GitHub role policy, a customer managed policy named after the role:

| Actions | Resources | Condition |
|---|---|---|
| `ec2:Describe*`, `ssm:DescribeInstanceInformation`, `route53:ListHostedZones`, `route53:ListHostedZonesByName` | `*` | none |
| `ec2:RunInstances` | `instance/*` | `aws:RequestTag/demo` is `deploy-anywhere-vm`; `ec2:InstanceType` like `t4g.*` |
| `ec2:RunInstances` | `volume/*` | `aws:RequestTag/demo` is `deploy-anywhere-vm` |
| `ec2:RunInstances` | `image/*`, `subnet/*`, `network-interface/*`, `key-pair/packer_*`, the demo security group | none |
| `ec2:StartInstances`, `StopInstances`, `TerminateInstances` | `instance/*` | `aws:ResourceTag/demo` |
| `ec2:CreateImage` | `instance/*` | `aws:ResourceTag/demo` |
| `ec2:CreateImage` | `image/*`, `snapshot/*` | `aws:RequestTag/demo` |
| `ec2:DeregisterImage`, `ec2:DeleteSnapshot` | `image/*`, `snapshot/*` | `aws:ResourceTag/demo` |
| `ec2:CreateTags` | `instance/*`, `volume/*`, `network-interface/*`, `image/*`, `snapshot/*`, `key-pair/*` | `ec2:CreateAction` in `RunInstances`, `CreateImage`, `CreateKeyPair` |
| `ec2:CreateTags` | `instance/*`, `volume/*`, `image/*`, `snapshot/*` | `aws:ResourceTag/demo` |
| `ec2:CreateKeyPair`, `ec2:DeleteKeyPair` | `key-pair/packer_*` | none |
| `iam:PassRole` | the instance role | `iam:PassedToService` is `ec2.amazonaws.com` |
| `iam:GetInstanceProfile` | the instance profile | none |
| `ssm:StartSession` | `instance/*` | `ssm:resourceTag/demo` |
| `ssm:StartSession` | documents `SSM-SessionManagerRunShell` (this account) and `AWS-StartPortForwardingSession` | none |
| `ssm:TerminateSession`, `ssm:ResumeSession`, `ssmmessages:OpenDataChannel` | `session/*` | `ssm:resourceTag/aws:ssmmessages:session-id` is `${aws:userid}` |
| `s3:GetObject`, `PutObject`, `DeleteObject` | transfer bucket objects; `arad-tf-state-files/deploy-anywhere-vm/*` | none |
| `s3:ListBucket`, `s3:GetBucketLocation` | transfer bucket, `arad-tf-state-files` | none |
| `route53:GetHostedZone`, `ListResourceRecordSets`, `ChangeResourceRecordSets`, `ListTagsForResource` | the private zone | none |
| `route53:GetChange` | `change/*` | none |

  `ListBucket` on the state bucket shows key names only. A prefix condition would break `tofu init`, which lists workspaces and must get 404, not 403, for a state that does not exist yet.

  The `CreateTags` conditions matter: without them the role could tag someone else's instance and then stop it.

- [ ] **Step 4: Extend the pipeline policy** with two statements. (a) `s3:*Bucket*`, `s3:GetEncryptionConfiguration`, `s3:PutEncryptionConfiguration`, `s3:GetLifecycleConfiguration`, `s3:PutLifecycleConfiguration`, `s3:GetAccelerateConfiguration`, `s3:GetReplicationConfiguration` on `arn:aws:s3:::sedemo-deploy-anywhere-vm-ssm-*`. (b) `iam:TagInstanceProfile`, `iam:UntagInstanceProfile` on `*`. The policy is 4,856 of 6,144 allowed characters today; check the result:

```bash
tr -d '[:space:]' < core-env/aws/templates/pipeline_policy.json.tpl | wc -c   # must be under 6100
```

- [ ] **Step 5: Verify.** `tofu test` passes in the module. `tofu fmt -check -recursive core-env` is clean. `tofu init -backend=false && tofu validate` passes in `core-env/aws` and `core-env/eks-clusters`.
- [ ] **Step 6: Commit** `feat: shared AWS resources for deploy-anywhere-vm`.

### Task 4: Open the sedemo-infra-iac PR (LIVE: push, user go-ahead)

- [ ] **Step 1:** Push and open the PR. State that a merge applies to the shared account at once and that the repo owner must review.
- [ ] **Step 2:** Read the plan comment. `core-env/aws` changes only the pipeline policy. `eks-clusters` only adds resources: nothing changed, replaced or destroyed. Anything else is drift; stop and report it.

### Task 5: Merge and apply (LIVE, user go-ahead and owner approval)

- [ ] **Step 1:** Merge, then watch the `AWS IAC` run. If `eks_primary` fails with AccessDenied, re-run that job once (IAM changes take time to spread).
- [ ] **Step 2:** Confirm the role, profile, security group, bucket and zone exist under the exact names.
- [ ] **Step 3:** Confirm the Custodian role `sedemo-primary-irsa-role-custodian` exists and trusts only service account `custodian/custodian`.

---

## Part C: sedemo-vm-infra

### Task 6: Per-stage OpenTofu (offline)

**Files:** Create `terraform/aws-stage-vms/{versions,variables,locals,main,outputs}.tf`, `.terraform.lock.hcl`, `tests/stage.tftest.hcl`.

**Interfaces:**
- Variables: `stage` (one of the five), `ami_id` (`^ami-[0-9a-f]{8,17}$`), `instance_type` (default `t4g.micro`).
- Addresses other tasks target: `aws_instance.vm["<short>"]`, `aws_route53_record.vm["<short>"]`.
- Output `vm_names`: short names in rollout order.
- Backend: `s3` with bucket, region and `use_lockfile`; the key comes from `-backend-config=key=deploy-anywhere-vm/<stage>/terraform.tfstate`.

- [ ] **Step 1: Write the test** with `mock_provider "aws" {}`; use `override_data` for the subnets lookup. Assertions:

```text
stage "bogus" and ami_id "9101" are rejected
prod: vm_names == ["prod-1", "prod-2"], and the two subnet_ids differ
dev: tags demo, stage, Name == "deploy-anywhere-vm-dev"; volume_tags has demo and stage
dev: instance_type "t4g.micro", associate_public_ip_address false, http_tokens "required"
dev: record name "dev.deploy-anywhere-vm.internal", type A, ttl 30
```

- [ ] **Step 2: Run** `tofu init -backend=false && tofu test`. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Look up by name: VPC `sedemo-primary-vpc`, its subnets tagged `kubernetes.io/role/internal-elb=1` (sorted, indexed by VM position), the security group, the instance profile name, and the zone (`private_zone = true`).
  - Provider: `default_tags`, and `ignore_tags { keys = ["last-converged"] }` so bookkeeping causes no drift.
  - Encrypted gp3 root disk of 8 GiB. Set tags through `volume_tags`: default tags do not reach volumes, and the role requires the tag at launch.
  - `lifecycle { ignore_changes = [subnet_id] }`. A changed `ami_id` replaces the instance natively.
  - Provider `~> 6.0`, locked for `linux_amd64` and `darwin_arm64`.
- [ ] **Step 4: Verify.** `tofu test`, `tofu validate`, `tofu fmt -check` all pass.
- [ ] **Step 5: Commit** `feat(aws): per-stage EC2 instances and private DNS`.

### Task 7: AMI bake (offline)

**Files:** Create `packer/aws-ubuntu-2404/{ubuntu-2404,variables}.pkr.hcl`, `packer/aws-ubuntu-2404/scripts/provision.sh`, `.github/workflows/aws-bake-base-image.yml`. Append `packer/aws-ubuntu-2404/packages.txt` and `packer/aws-ubuntu-2404/manifest.json` to `.gitignore`.

**Interfaces:** Produces `aws/images/base.json` and `aws/images/packages.txt`, first created by the first bake (Task 14), not in this PR.

- [ ] **Step 1: Write the template.** Source `amazon-ebs`, plugin `github.com/hashicorp/amazon` `= 1.8.4`.
  - Source image: newest `ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*` from owner `099720109477`.
  - `t4g.small`, a private subnet, the demo security group and instance profile, `associate_public_ip_address = false`, `imds_support = "v2.0"`, `ssh_username = "ubuntu"`, `ssh_interface = "session_manager"`.
  - Set `tags`, `run_tags` and `run_volume_tags`, each with `demo` and `stage=base`. The role denies untagged launches.
  - A `manifest` post-processor writes the AMI ID to `manifest.json`. Keep the package list steps from the Proxmox template.
- [ ] **Step 2: Write `provision.sh`** from the Proxmox one. Drop `qemu-guest-agent`; write `/etc/deploy-anywhere-vm-base`; fail unless `snap list amazon-ssm-agent` succeeds and `uname -m` is `aarch64`.
- [ ] **Step 3: Write the workflow.** `workflow_dispatch`, permissions `contents: write` and `id-token: write`, concurrency group `aws-bake`. Assume the role, `packer init`, `packer build`, write the six `base.json` keys with `jq`, copy the package list, commit both files as `chore(aws-images): bake <template>`, rebase and push as the Proxmox bake does. `git add` only `aws/images`.
- [ ] **Step 4: Verify.** `packer fmt -check`, `packer validate` with sample variables (or `-syntax-only`), shellcheck, actionlint. This prints nothing: `grep -nE '(^|[^s/])images/' .github/workflows/aws-bake-base-image.yml | grep -v aws/images`.
- [ ] **Step 5: Commit** `feat(aws): bake an arm64 base AMI over SSM`.

### Task 8: Ansible over SSM (offline)

**Files:** Create `ansible/aws.cfg`, `ansible/inventory/aws_ec2.yml`, `ansible/aws-requirements.yml`. Test: `ansible/tests/test_aws_inventory_offline.sh`.

**Interfaces:** Run with `ANSIBLE_CONFIG=ansible/aws.cfg`. `ansible/deploy.yml` is reused unchanged: it needs group `tag_stage_<stage>` and an IPv4 `ansible_host`, and this inventory gives both.

- [ ] **Step 1: Write the test,** modelled on `test_inventory_offline.sh`: feed the inventory's `keyed_groups` and `compose` through `ansible.builtin.constructed` with canned hosts. Assertions:

```text
tag_stage_dev hosts == ["deploy-anywhere-vm-dev"]
ansible_host == "192.0.2.10"; ansible_aws_ssm_instance_id == "i-0123456789abcdef0"
ansible_connection == "amazon.aws.aws_ssm"
ansible_aws_ssm_bucket_name == "sedemo-deploy-anywhere-vm-ssm-218691292270"; ansible_aws_ssm_region == "us-west-2"
the inventory file filters on tag:demo and instance-state-name [running]
```

- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Write the files.** Plugin `amazon.aws.aws_ec2`, `hostnames: [tag:Name]`, `keyed_groups` on `tags.stage` with prefix `tag_stage`. `aws.cfg` enables that inventory plugin only. Requirements: `amazon.aws` `12.1.0`.
- [ ] **Step 4: Verify.** The new test passes. `ansible-playbook --syntax-check ansible/deploy.yml` passes with `ANSIBLE_CONFIG=ansible/aws.cfg`. `ansible-lint ansible/inventory/aws_ec2.yml ansible/aws-requirements.yml` is clean. The four existing offline tests still pass: `ansible/tests/test_deploy_offline.sh`, `ansible/tests/test_inventory_offline.sh`, `scripts/test_converge_stub.sh`, `scripts/test_converge_lists.sh`.
- [ ] **Step 5: Commit** `feat(aws): reach VMs with Ansible over SSM`.

### Task 9: Converge script (offline)

**Files:** Create `scripts/aws-lib.sh`, `scripts/aws-converge.sh`. Test: `scripts/test_aws_converge_stub.sh`.

**Interfaces:**
- `scripts/aws-converge.sh <stage> <platform_dir>` reads `deploy.yaml` keys `app_version`, `artifact`, `ami_id`, `base_template`, `vm_count`, and `rollouts-demo.env`.
- `aws-lib.sh` provides `vms_for_stage <stage>` (short names in rollout order), `instance_ids <stage> <state,...>`, and `tf_init <stage>`. Task 10 uses all three.

- [ ] **Step 1: Write the stub test,** modelled on `test_converge_stub.sh`, with stubs for `tofu`, `aws`, `crane`, `file` and `ansible-playbook`. Assertions:

```text
crane export is called with --platform linux/arm64
artifact binary is not aarch64      -> exit 1, no tofu or aws call
ami_id missing or malformed         -> exit 1, no tofu or aws call
VMs stopped                         -> start-instances before the first tofu apply
VMs stopping                        -> wait instance-stopped, then start-instances
prod                                -> apply and deploy prod-1, then prod-2; prod-1 failure leaves prod-2 untouched
prod extra vars                     -> healthz_gate true, expected_count 2
all VMs ok                          -> create-tags last-converged=<digits> on every stage instance
deploy fails                        -> no last-converged tag
vms_for_stage equals local.vms in terraform/aws-stage-vms/locals.tf for all five stages
```

- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Implement,** following `scripts/converge.sh` (job summary, missing VMs first, then one VM at a time with `-target`). Differences: validate the pin and unpack the image first; start existing VMs; after each apply wait up to 5 minutes for `describe-instance-information` to report `Online`; run Ansible with `ANSIBLE_CONFIG`; tag at the end.
- [ ] **Step 4: Verify.** Stub test passes, shellcheck is clean, `scripts/test_converge_stub.sh` still passes.
- [ ] **Step 5: Commit** `feat(aws): converge one stage`.

### Task 10: Sleep, destroy and empty-check scripts (offline)

**Files:** Create `scripts/aws-sleep.sh`, `scripts/aws-destroy.sh`, `scripts/aws-delete-amis.sh`, `scripts/aws-verify-empty.sh`. Test: `scripts/test_aws_lifecycle_stub.sh`.

**Interfaces:**
- `aws-sleep.sh <stage>`; env `SLEEP_GRACE_SECONDS` (default 900), `SLEEP_NOW` (default `false`).
- `aws-destroy.sh <stage>`; `aws-delete-amis.sh`; `aws-verify-empty.sh`. The last two take no arguments.

- [ ] **Step 1: Write the stub test.** Assertions:

```text
sleep, last-converged 100s ago      -> sleeps about 800s (stubbed), then stop-instances
sleep, last-converged 1000s ago     -> stop-instances at once
sleep, tag missing                  -> stop-instances at once
sleep, SLEEP_NOW=true               -> stop-instances at once
sleep, no running VMs               -> exit 0, no stop-instances
sleep, prod                         -> both instances in one call
destroy                             -> tofu init with that stage's key, then tofu destroy; no aws ec2 terminate call
destroy, empty state                -> exit 0
delete-amis                         -> only images filtered by tag:demo and owner self, then their snapshots
verify-empty, instance, volume or A record left -> exit 1, listing it; terminated instances ignored
```

- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Implement.** The grace covers Kargo's verification, which runs after converge releases the lock. A converge that arrives during the wait queues, then starts the VMs again. Destroy passes a placeholder `ami_id` of `ami-00000000`.
- [ ] **Step 4: Verify.** Tests and shellcheck pass.
- [ ] **Step 5: Commit** `feat(aws): sleep and destroy`.

### Task 11: Workflows and locking (offline)

**Files:**
- Create: `.github/workflows/{aws-converge-stage,aws-converge,aws-wake,aws-sleep,aws-destroy}.yml`
- Modify: `.github/actionlint.yaml`
- Test: `scripts/test_aws_workflows.sh`

**Interfaces:** Kargo dispatches `aws-converge.yml` on `main` with `stage` and `platform_ref` (40-character SHA) and waits for `success`.

- [ ] **Step 1: Write the structural test** with yq. Assertions:

```text
jobs taking the lock: converge (aws-converge-stage), sleep (aws-sleep), destroy (aws-destroy)
each has group "deploy-anywhere-vm-" + its stage, queue == "max", and cancel-in-progress false or absent
no workflow-level concurrency in any of the five, and none on the jobs that call aws-converge-stage.yml
aws-sleep: cron "17 3 * * *" plus workflow_dispatch; input now is boolean, default false
aws-sleep: SLEEP_NOW is "${{ inputs.now || false }}", because a scheduled run has no inputs
aws-wake: workflow_dispatch with no inputs at all, and no call to aws-converge-stage.yml
sleep, wake, destroy matrices list all five stages with fail-fast false
aws-converge-stage validates a required platform_ref in a step of the locked job; only aws-converge.yml calls it
every workflow that assumes the role grants id-token: write
```

- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Write `aws-converge-stage.yml`** (`workflow_call`; inputs `stage`, `platform_ref`, both required, no default). One locked job, 45-minute timeout. The timeout does not count queue time.
  1. Validate the ref as `converge.yml` does (SHA format, ancestor of `rendered/deploy-anywhere-vm/<stage>`). An empty or malformed ref, a missing branch or a commit that is not on the branch fails the run.
  2. Check out both repos; the platform one without credentials.
  3. Assume `sedemo-deploy-anywhere-vm-gha`; set up OpenTofu; install crane as `converge.yml` does; install Ansible core `2.21.4`, `boto3` and the AWS requirements in a cached venv.
  4. Run `scripts/aws-converge.sh`. Then `gh workflow enable aws-sleep.yml` (needs `actions: write`), so GitHub's 60-day rule cannot leave VMs running.

  Put the lock on the job, because GitHub evaluates it before any step runs:

```yaml
concurrency:
  group: deploy-anywhere-vm-${{ inputs.stage }}
  queue: max
```

- [ ] **Step 4: Write the callers.**
  - `aws-converge.yml`: passes both inputs through.
  - `aws-wake.yml`: no inputs; matrix over stages, each its own locked job running `scripts/aws-wake.sh`. The health check is an Ansible ad hoc `uri` call to `/env` over SSM, because hosted runners cannot reach private addresses.
  - `aws-sleep.yml`: matrix; `now` (boolean, default `false`) sets `SLEEP_NOW`; 30-minute timeout. Kargo sends `now` as the string `"true"`.
  - `aws-destroy.yml`: a first job fails unless `confirm` equals `deploy-anywhere-vm`; then the stage matrix; then `aws-delete-amis.sh` when `delete_amis`; then `aws-verify-empty.sh`.
- [ ] **Step 5: Add the actionlint exception:**

```yaml
paths:
  .github/workflows/aws-*.yml:
    ignore:
      # GitHub added `queue` after actionlint 1.7.12.
      - 'unexpected key "queue" for "concurrency" section'
```

- [ ] **Step 6: Verify.** The structural test passes. `actionlint` reports only the existing SC2337 warning. Every script in `scripts/test_*.sh` and `ansible/tests/*_offline.sh` passes. `git diff --stat origin/main` shows no other existing file changed.
- [ ] **Step 7: Commit** `feat(aws): converge, wake, sleep and destroy workflows`.

### Task 12: Push and open the sedemo-vm-infra PR (LIVE: push, user go-ahead)

- [ ] **Step 1:** Push and open the PR. Note in it that nothing under `images/` changes.

### Task 13: Merge sedemo-vm-infra (LIVE, user go-ahead)

- [ ] **Step 1:** Merge after Task 5. This turns on the nightly sleep, which finds no VMs.
- [ ] **Step 2:** Dispatch `aws-sleep.yml`. Expected: five green jobs, "no running VMs". This proves the OIDC trust at no cost. A "Not authorized to perform sts:AssumeRoleWithWebIdentity" error means the subject is wrong.
- [ ] **Step 3:** Confirm `vm-demo` got no new `base-image` Freight from the merge.

### Task 14: First bake (LIVE, user go-ahead)

- [ ] **Step 1:** Dispatch `aws-bake-base-image.yml`. Expected: green, a commit touching only `aws/images/`, and an AMI and snapshot carrying the demo tag.
- [ ] **Step 2:** Confirm no leftover instance, volume or `packer_*` key pair, and no new `vm-demo` Freight.
- [ ] **Step 3:** On AccessDenied, fix the policy through a new sedemo-infra-iac PR, with its own go-aheads. Never widen it by hand.

### Task 15: Prove one dev VM (LIVE, user go-ahead)

Kargo has not rendered a branch yet, so push a hand-made one to sedemo-platform.

- [ ] **Step 1:** Build `rendered/deploy-anywhere-vm/dev` as an orphan branch in a temporary clone: `rollouts-demo.env` from `helm template` of the config chart (`color=blue`, `semver=50-blue`, `stage=dev`, `namespace=deploy-anywhere-vm-dev`, `latency=0`), and `deploy.yaml` with the Task 17 keys and the baked `ami_id`.
- [ ] **Step 2:** Dispatch `aws-converge.yml` for it. Expected: green. An AccessDenied on `volume/*` means the provider tags volumes after launch; drop only that row's condition, through a sedemo-infra-iac PR. Confirm the instance is `t4g.micro` with no public IP, and that a pod on `sedemo-primary` gets `/env` from `dev.deploy-anywhere-vm.internal:8080`.
- [ ] **Step 3:** Dispatch the same converge again. Expected: OpenTofu reports no changes.
- [ ] **Step 4: Test the lock.** Dispatch sleep (without `now`), converge, then sleep again within a minute. Expected: all three finish, none is cancelled, and the VM ends up stopped.
- [ ] **Step 5:** Dispatch wake and time it. Expected: dev healthy in under 10 minutes, four jobs say "nothing to wake".
- [ ] **Step 6:** Dispatch destroy with the confirmation, `delete_amis` off. Expected: the empty-check passes. Dispatch it again: still green.
- [ ] **Step 7:** Delete the hand-made branch. Record memory use and timings. If 1 GiB is too small, change the `instance_type` default to `t4g.small` and say so in the README.

---

## Part D: sedemo-platform

### Task 16: Verification (offline)

**Files:** Create `apps/deploy-anywhere-vm/kargo/{verify.sh,analysis-template.yaml}`, `apps/deploy-anywhere-vm/kargo/tests/{verify_test.sh,stub_server.py}`.

**Interfaces:** AnalysisTemplate `vm-health`, args `stage`, `hosts` (space-separated `host:port`), `smoke` (default `"false"`), `appVersion` (default `""`). No Secret, no AWS credentials.

- [ ] **Step 1: Copy and adapt the tests.** Drop the Proxmox fixtures. Keep every `/env`, `/color`, smoke and inline-copy case. Add:

```text
HOSTS empty or blank                      -> exit 1, "no hosts"
host does not resolve or refuses          -> exit 1 after READY_TIMEOUT, naming the host
host refuses at first, then answers       -> exit 0
two hosts, one failing                    -> exit 1, naming only that host
/env answers with the wrong semver        -> exit 1 at once, without waiting out READY_TIMEOUT
```

- [ ] **Step 2: Run it.** Expected: FAIL.
- [ ] **Step 3: Implement.** Replace Proxmox discovery with a wait: until every host answers `/env` with any HTTP status, up to `READY_TIMEOUT` (300s), every `READY_INTERVAL` (5s). Resolve on each try, so a replaced VM's new address is picked up. Keep the other checks. The Job copies vm-demo's limits (`backoffLimit: 0`, `activeDeadlineSeconds: 600`, `alpine:3.20`) and requests `10m` CPU and `32Mi`, because the shared nodes are tight on CPU.
- [ ] **Step 4: Verify.** The test passes with `sh` and with `VERIFY_SH=dash`; shellcheck and kubeconform are clean.
- [ ] **Step 5: Commit** `feat(deploy-anywhere-vm): verify VMs by DNS name`.

### Task 17: Kargo project and README (offline)

**Files (under `apps/deploy-anywhere-vm/`):** Create `kargo/{project,warehouses,tasks,stages}.yaml`, `kargo/release-diff.sh`, `kargo/tests/{structure,release_diff}_test.sh`, `env/<stage>/{values.yaml,deploy.yaml,deploy.auto.tfvars}`, `scripts/new-freight.sh`, `README.md`.

**Interfaces:** Consumes the Task 11 workflow names and inputs, the Task 7 `base.json` keys, the Task 16 args and the Task 1 URLs. Produces the Stages `wake` and `sleep`.

- [ ] **Step 1: Copy the two tests, then extend `structure_test.sh`:**

```text
no file under kargo/ (tests excluded) or env/ matches: vm-demo, proxmox, vmid, team-ada, homelab
every Stage has shard sedemo-primary
every pushed or PR target branch is rendered/deploy-anywhere-vm/<that stage>
vm-converge dispatches aws-converge.yml with exactly the inputs stage and platform_ref
base-image Warehouse includePaths == ["aws/images"]
hosts arg: prod lists prod-1 and prod-2; dev, qa, sit and uat list themselves; all on :8080
no Stage passes expectedCount
every deploy.yaml has ami_id and every other key that yaml-update sets
every deploy.auto.tfvars has ami_id, and hcl-update sets ami_id

power Warehouse: one git subscription, sedemo-vm-infra, branch main,
  includePaths == [".github/workflows/aws-wake.yml", ".github/workflows/aws-sleep.yml"]
wake and sleep each request exactly one origin, Warehouse power, with direct true
no other Stage requests power, and no Stage names wake or sleep as a source
promotion policies with autoPromotionEnabled true select exactly dev and qa, each by plain name
wake and sleep have no verification
wake steps == [gha-dispatch-workflow, gha-wait-for-workflow], workflowFile aws-wake.yml, no inputs
sleep steps == the same two, workflowFile aws-sleep.yml, inputs == {now: "true"}, and now's YAML tag is !!str
both dispatch steps: ref main, no retry
both wait steps: expectedConclusion success, retry timeout 120m, errorThreshold 3, pollInterval 15s
vm-converge wait step: retry timeout 120m
no manifest names aws-destroy.yml
README contains "Promote `wake` before every demo"
```

- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Copy the manifests from `apps/vm-demo` and change only this:**
  - Names, namespaces, branches, PR titles, commit messages, Jira label and VM names. Jira text names `deploy-anywhere-vm-prod-1` and `-2`. Keep the prod Jira release summary as it is.
  - `shard: sedemo-primary`. `env/<stage>/values.yaml` sets `namespace: deploy-anywhere-vm-<stage>`.
  - AMI pin. vm-demo has `base_vmid` in some of these files only, so:
    - Replace: `base_vmid: 0` with `ami_id: ""` in each `deploy.yaml`; the `vmid` output of `vm-render`'s `yaml-parse` step `base` with `ami_id`, read from `ami_id`; the `base_vmid` key in `yaml-update` with `ami_id`.
    - Add (no VMID exists there today): `ami_id = ""` in each `deploy.auto.tfvars`, and an `ami_id` entry in `hcl-update`.
  - Stage verification args: `expectedCount` becomes `hosts`, for example `dev.deploy-anywhere-vm.internal:8080`; prod lists both hosts, separated by a space. `stage`, `smoke` and `appVersion` stay.
  - Paths `images/...` become `aws/images/...`. The `fail` guard checks `ami_id` too.
  - `vm-converge`: delete the two Proxmox `http` steps and the VMID vars. `appLinks` becomes the stage's browser URLs. `gha-wait-for-workflow` timeout becomes `120m` (see Builder decisions).
  - `new-freight.sh`: project name and `aws-bake-base-image.yml`. Its help warns that `app` also creates Freight in `vm-demo` until that demo is removed.
  - Keep using `kargo-shared/vm-release-diff.yaml` unchanged. `release_diff_test.sh` checks this directory's `release-diff.sh` against it.
- [ ] **Step 4: Add the `power` Warehouse and the `wake` and `sleep` Stages.** `interval: 5m0s`, `discoveryLimit: 1`. This is `sleep`; `wake` differs only in its name, `aws-wake.yml`, and having no `inputs`:

```yaml
apiVersion: kargo.akuity.io/v1alpha1
kind: Stage
metadata:
  name: sleep
  namespace: deploy-anywhere-vm
spec:
  shard: sedemo-primary
  requestedFreight:
  - origin: {kind: Warehouse, name: power}
    sources: {direct: true}
  promotionTemplate:
    spec:
      steps:
      # No retry here: a retry could start a second run.
      - uses: gha-dispatch-workflow
        as: dispatch
        config:
          repoURL: https://github.com/akuity/sedemo-vm-infra
          workflowFile: aws-sleep.yml
          ref: main
          inputs:
            now: "true"   # keep it a string; Kargo sends it to GitHub unchanged
          timeout: 120
      - uses: gha-wait-for-workflow
        as: wait
        retry: {timeout: 120m, errorThreshold: 3}
        config:
          repoURL: https://github.com/akuity/sedemo-vm-infra
          runID: ${{ outputs.dispatch.runID }}
          expectedConclusion: success
          pollInterval: 15s
```

- [ ] **Step 5: Write the README** with story, talk track, pipeline diagram, URLs, pre-demo checklist (promote `wake` 15 minutes ahead, chart `latency: 0`, all stages green) and tests. Include a "Start and stop" section:
  - Promote `wake` before every demo. Promote `sleep` when done. Use the same `power` Freight each time.
  - Green on `wake` means the last wake worked, not that the VMs are awake now. The nightly sleep does not change it.
  - The promotion shows Running while it waits for a lock or the run. Open the run link for detail.
  - Promoting one while the other runs: the second waits per stage, then takes effect. Both end green, so the later one tells the real state. GitHub does not guarantee the order of two requests made close together, and stages can end up mixed. Promote the one you want again.
  - If one stage fails to wake, `wake` goes red but the other stages may be up. Promoting `wake` again is safe.
  - Aborting the promotion does not cancel the GitHub run.
  - `sleep` does not wait for a verification. Check that dev and qa are not verifying first. Otherwise dev rolls back and its VM starts again and stays up until the next sleep; promote the release again after the next wake.
  - Destroy is in GitHub only.

  Known limits to include:
  - The first promotion into each stage fails, because it has only one of the two Freight origins. Promoting the other origin then works. dev and qa do this on their own.
  - After an auto-rollback, dev stays put until a person promotes.
  - Re-verifying a stage while it sleeps fails. Wake first.
  - A release after a destroy recreates dev and qa. `wake` does not recreate anything: after a destroy, promote Freight to each stage again (prod through its PR and approval).
  - After `delete_amis`, bake before the next wake or promotion.
  - Use `--latency 10`, not `--error-rate`, for the bad build: the app inverts the error rate.
  - VMs sleep nightly at 03:17 UTC. As a backstop, a job in the cluster stops any demo VM that has been running three hours or more at 05:17 UTC.
  - The URLs are public, like the other demos.
- [ ] **Step 6: Verify.** All tests under `apps/deploy-anywhere-vm` and `apps/vm-demo` pass; kubeconform reports `Invalid: 0` for `kargo/`, `argocd/` and `ingress/`; shellcheck is clean; `git diff --stat origin/main -- apps/vm-demo kargo-shared` is empty.
- [ ] **Step 7: Commit** `feat(deploy-anywhere-vm): Kargo pipeline for EC2 VMs`.

### Task 18: Reset the shared chart (LIVE: push to sedemo-monorepo, user go-ahead)

- [ ] **Step 1:** Run `apps/deploy-anywhere-vm/scripts/new-freight.sh app --latency 0 --dry-run`, show the diff, then run it without `--dry-run`. Warn first: this creates `vm-demo` app Freight, which auto-promotes if the home lab is up.

### Task 19: Push and merge sedemo-platform (LIVE, user go-ahead)

**The merge creates AWS resources:** dev and qa auto-promote within minutes.

- [ ] **Step 1:** Push, open the PR, get it reviewed. Merge on the user's go-ahead.
- [ ] **Step 2:** Confirm `kargo-deploy-anywhere-vm` and `deploy-anywhere-vm-ingress` are Synced and the certificate is Ready.
- [ ] **Step 3:** Confirm the shared GitHub credential can dispatch in sedemo-vm-infra from the `sedemo-primary` shard. `vm-demo` only proves this from `team-ada`.
- [ ] **Step 4:** Confirm dev and qa reach Verified and their URLs load over HTTPS. Confirm `vm-demo`'s Applications are unchanged.
- [ ] **Step 5:** Confirm Warehouse `power` has exactly one Freight, and `wake` and `sleep` have no promotions.

### Task 20: Full dry run (LIVE, user go-ahead)

Record a time and a promotion or run link for each line in the story. Run the lines in order. Every wake and sleep except the nightly one is a promotion in Kargo, always with the same `power` Freight.

- [ ] Promote `wake`. It goes green; dev and qa are up, and the jobs of the stages not released to yet say "nothing to wake".
- [ ] An app release goes from dev to prod: uat PR, then prod PR and Jira approval.
- [ ] A bad build (`--latency 10`) fails in dev and rolls back with no human actor; qa never gets it. Restore `--latency 0` and promote the fix.
- [ ] A new bake replaces the prod VMs one at a time. `prod-2` serves its URL while `prod-1` is replaced.
- [ ] Promote `sleep`: all six VMs stop. A release that arrives then reaches qa without help.
- [ ] Promote `sleep` again, then `wake` from fully asleep: all stages healthy in about 10 minutes.
- [ ] Promote `sleep`, then `wake` as soon as the sleep run starts. Neither run is cancelled, both promotions end green, and all six VMs end up running.
- [ ] The nightly sleep runs unattended the next morning (check the run and the instance states).
- [ ] Destroy from GitHub, then the empty-check passes. Promote `wake`: it goes green and creates nothing, and the empty-check still passes.
- [ ] The Custodian backstop has run without dry-run and stopped only a forgotten demo VM.
- [ ] Promote `sleep`. It goes green and all six VMs are stopped.

The dry run passes only when every line is checked.

---

## Part E: later removal

### Task 21: Removal branches (offline, after Task 20 and the user's decision to retire `vm-demo`)

- [ ] **Step 1 (sedemo-platform, branch `chore/remove-vm-demo`):** Delete `apps/vm-demo`. In `kargo-shared/vm-release-diff.yaml` point the comments at `apps/deploy-anywhere-vm`. Drop the shared-Freight warning from `new-freight.sh` and the README.
- [ ] **Step 2 (sedemo-vm-infra, same branch name):** Delete `bake-base-image.yml`, `converge.yml`, `runner-probe.yml`, `ansible/ansible.cfg`, `ansible/inventory/proxmox.yml`, `ansible/requirements.yml`, `ansible/tests/test_inventory*.sh`, `images/`, `packer/ubuntu-2404`, `terraform/seed`, `terraform/stage-vms`, `scripts/converge.sh`, `scripts/test_converge_*.sh`, `scripts/demo` and the `homelab-vm-demo` label. Point `test_deploy_offline.sh` at `aws.cfg`. Replace `docs/runbook.md` with a link to the new README. Keep `noop.yml` unless a search of the org shows no user.
- [ ] **Step 3: Verify.** Every remaining test passes. `/usr/bin/grep -rniE 'proxmox|homelab|vmid' --exclude-dir=.git --exclude-dir=docs .` prints nothing in sedemo-vm-infra.

### Task 22: Merge the removal (LIVE, user go-ahead)

- [ ] **Step 1:** Push and merge both PRs. Confirm the ApplicationSets prune `kargo-vm-demo` and `argocd-vm-demo`, and `deploy-anywhere-vm` stays healthy.
- [ ] **Step 2:** With separate approval for each, delete: the `rendered/vm-demo/*` branches; the GitHub secrets `ANSIBLE_SSH_KEY`, `PROXMOX_TOKEN_ID`, `PROXMOX_TOKEN_SECRET`, `PROXMOX_VE_API_TOKEN` and variable `SSH_PUBLIC_KEY`; the Kargo credential `vm-demo-proxmox-verify`; the `homelab-vm-demo` runner registration.
- [ ] **Step 3:** The user deletes the home-lab VMs, templates and state Secrets by hand. In this repo only `vm-demo` uses the `team-ada` Kargo shard; the user decides whether to delete that agent.
- [ ] **Step 4:** The user updates the Capability Matrix (issue #244).
