# deploy-anywhere-vm

Kargo governing deployments to plain EC2 virtual machines, with the same
Freight, gates and audit trail it uses for Kubernetes. It tells the
[vm-demo](../vm-demo/README.md) story on AWS, and adds one thing: the VMs
sleep, and you start and stop them from Kargo.

**Status:** dev and qa run live. uat and prod have not been deployed yet, and this
page gives no measured times.

## The story

Kargo does not replace the VM tooling a team already has. For each stage it
renders the exact config, commits it to branch
`rendered/deploy-anywhere-vm/<stage>` and dispatches a GitHub Actions workflow
in `sedemo-vm-infra`. The workflow runs OpenTofu (VM lifecycle) and Ansible (app
deploy).

The app is the rollouts demo (`ghcr.io/akuity/sedemo-monorepo-rollouts-app`, tags
like `50-blue`), run natively under systemd. The tag suffix is the color the page
paints.

### Talk track

Open the [Kargo project](https://kargo.akpdemoapps.link/project/deploy-anywhere-vm)
and the URLs of the stages you will show.

Kargo gives new Freight a random alias, so rename `app` Freight by hand. Good
Freight is `<n>-<color>` (`1-blue`, `1-purple`), and Freight meant to fail
verification is `bad-<n>-<color>` (`bad-1-purple`). The color is the one in the
image tag. The number only counts up per name and is not the image's build number:
`1-blue` runs image `55-blue`.

```bash
kargo update freight --project deploy-anywhere-vm --old-alias <current> --new-alias 2-blue
```

**1. An app release walks from dev to prod.**

```bash
apps/deploy-anywhere-vm/scripts/new-freight.sh app
```

- dev and qa promote on their own. Say: "Same Freight, same checks, no cluster."
- Once dev is verified, promote the same Freight to uat. Do not wait for qa: its
  checks run at the same time. Open the PR that Kargo made for uat. Say: "The
  diff is exactly what lands on the VM." Merge it.
- prod opens only for Freight that is verified in both qa and uat. Say: "One green
  stage is not enough."
- Promote to prod. Kargo opens a PR and a Jira CHANGE issue that compares what
  prod runs now with what is coming. Move the issue to Approved and merge the PR.
- Kargo deploys the prod VM and comments the result on the issue.
- The script bumps the config chart and does not publish an image. The page
  changes color only when the Freight carries a tag the stage does not run yet.

Kargo waits only for the status Approved, and by default checks every five
minutes. After a rejection the promotion keeps showing Running and nothing is
deployed: abort it in Kargo by hand, and close its PR. When an earlier step really
fails, for example because the call to Jira errors out, the PR steps in uat and
prod do not run.

**2. A bad build fails in dev and rolls back.**

```bash
apps/deploy-anywhere-vm/scripts/new-freight.sh app --latency 10   # break it
apps/deploy-anywhere-vm/scripts/new-freight.sh app --latency 0    # restore it
```

- dev promotes the bad Freight and deploys it. Verification fails, because every
  `/color` request takes longer than its 2-second limit.
- Kargo promotes the last verified Freight again, with no human actor. qa never
  gets the bad one, and uat is not offered it. Say: "Nobody was paged,
  and nobody clicked."
- Restore only after dev is verified again. Newer Freight that arrives earlier
  can replace the bad one before the rollback shows.
- Promote the fix to dev by hand. qa then follows on its own.

**3. A new base image replaces the prod VM.**

```bash
apps/deploy-anywhere-vm/scripts/new-freight.sh base
```

- This bakes an AMI with Packer. Start it well before you need it.
- The new AMI becomes its own Freight and takes the same path. The uat and prod
  PRs show the OS package changes.
- prod has one VM, and a new base image replaces it, so prod is briefly down.
  Say: "OS patching is just another promotion."

## Pipeline

```text
Warehouse app         rollouts-app image + config chart (sedemo-monorepo)
Warehouse base-image  AMI record aws/images (sedemo-vm-infra)
        |
        v
             +----> qa    auto ---------+
  dev -------+                          +----> prod   manual
  auto       +----> uat   manual, PR ---+      Jira approval + PR
  rollback                                     needs Freight verified
                                               in qa and in uat

Warehouse power       the wake and sleep workflow files (sedemo-vm-infra)
        |
        +----> wake    manual, starts the VMs
        +----> sleep   manual, stops the VMs
```

`wake` and `sleep` connect to nothing in the pipeline. Every pipeline stage has
one VM and is verified after its deploy: `/env` must report the promoted tag and
the stage, and at most 20% of 20 `/color` requests may fail. qa also checks that
`/` serves the page.

## URLs

| VM | URL |
|---|---|
| dev | <https://deploy-anywhere-vm-dev.akpdemoapps.link> |
| qa | <https://deploy-anywhere-vm-qa.akpdemoapps.link> |
| uat | <https://deploy-anywhere-vm-uat.akpdemoapps.link> |
| prod | <https://deploy-anywhere-vm-prod.akpdemoapps.link> |

They do not load while the VMs sleep.

## Pre-demo checklist

1. Promote `wake` 15 minutes ahead, and check that it ends green.
2. Check that `latency: 0` is set in `vm-app/config-chart/values.yaml` on `main`
   of `sedemo-monorepo`. It was `10` when this page was written, which fails every
   verification. To fix it, run `new-freight.sh app --latency 0` and promote the
   new Freight to the stages you will show.
3. Check that all stages are green.

## Start and stop

1. Promote `wake` before every demo. Promote `sleep` when done. Use the same
   `power` Freight each time. Waking never deploys: it starts the VMs that exist
   and waits until they answer. Only a promotion deploys.
2. Green on `wake` means the last wake worked, not that the VMs are awake now.
   The automatic sleep does not change it. A stage stops by itself 3 to 4
   hours after its last wake or deploy. For a longer demo, promote `wake` again:
   that restarts the clock.
3. The promotion shows Running while it waits for a lock or the run. Open the run
   link for detail.
4. If you promote one while the other runs, the second waits per stage, then
   takes effect. Both end green, so the later one tells the real state. GitHub
   does not guarantee the order of two requests made close together, and stages
   can end up mixed. Promote the one you want again.
5. If one stage fails to wake, `wake` goes red but the other stages may be up.
   Promoting `wake` again is safe. A stage that has no VMs yet is not a failure:
   its job says "nothing to wake". Promote Freight to that stage.
6. Aborting the promotion does not cancel the GitHub run.
7. `sleep` does not wait for a verification. Check that dev and qa are not
   verifying first. Otherwise dev rolls back, and its VM starts again and stays
   up until the next sleep. Promote the release again after the next wake.
8. Destroy is in GitHub only: workflow `aws-destroy.yml` in `sedemo-vm-infra`,
   with `deploy-anywhere-vm` typed into the input `confirm`.

## Known limits

1. The first promotion into dev, qa, uat and prod can error: each needs both `app`
   and `base-image` Freight, and the first promotion brings only one. Promoting the
   other then works. dev and qa recover on their own. For prod, both must also be
   verified in both qa and uat.
2. After an auto-rollback, dev stays put until a person promotes.
3. Re-verifying a stage while it sleeps fails. Wake first.
4. A release after a destroy recreates dev and qa. `wake` does not recreate
   anything: after a destroy, promote Freight to each stage again (prod through
   its PR and approval).
5. The `delete_amis` option of the destroy removes every baked AMI, so existing
   base-image Freight points to nothing. Bake again, and promote the new
   base-image Freight to each stage before any app Freight.
6. Use `--latency 10`, not `--error-rate`, for the bad build: the app inverts the
   error rate.
7. A stage stops by itself 3 to 4 hours after its last wake or deploy, or later if
   GitHub starts the run late. The backstop is a job in the cluster, and
   merging does not deploy it: someone must review the diff of the Argo CD
   Application `app-of-components` and sync it by hand. Once synced, the job runs
   daily at 05:17 UTC in dry-run: it only lists the demo VMs that have been running
   12 hours or more, and stops nothing. With dry-run turned off it stops them.
   The 12 hours count from the VM's last start: promoting `wake` while it runs does
   not restart them.
8. The URLs are public, like the other demos.

## Assumptions

- A private DNS zone, `deploy-anywhere-vm.internal`, holds one name per VM. The
  shared ingress and the verification use those names.
- The automatic sleep runs hourly, at minute 17, and stops stages that have been
  awake 3 hours or more. GitHub can start a scheduled run late or skip it.
- At one or two demos a week, the demo costs about $47 to $52 a year.

**Shared Freight:** both demos read the same config chart. Every `app` Freight you
make here, the bad build included, also appears in `vm-demo` until that demo is
removed, and `vm-demo` promotes it to its own dev stage without asking.

## Prerequisites

Set these up in this order:

1. The AWS resources from `sedemo-infra-iac` are applied: the GitHub role, the
   instance role, the security group, the private DNS zone and the transfer
   bucket.
2. The `aws-*` workflows are merged to `main` of `sedemo-vm-infra`.
3. The first image is baked with `aws-bake-base-image.yml`. Until then there is no
   AMI to deploy.
4. This project is merged. Argo CD then creates it in Kargo, and dev and qa start
   to promote on their own.

Kargo also needs these shared credentials, defined in
`secrets/kargo-sync-secrets.yaml`. No values are committed here.

- `jira-access-secret`, for the prod CHANGE issues.
- A GitHub credential for `https://github.com/akuity`. The promotions use it to
  push and open PRs in `sedemo-platform`, and to run and watch workflows in
  `sedemo-vm-infra`. The manifests do not show what it is allowed to do, so check
  that first.

## Tests

Run from the repository root. None of these tests calls AWS, Kargo or GitHub's
API.

| Command | Needs |
|---|---|
| `bash apps/deploy-anywhere-vm/kargo/tests/structure_test.sh` | yq, jq, hcl2json |
| `bash apps/deploy-anywhere-vm/kargo/tests/release_diff_test.sh` | git, yq |
| `bash apps/deploy-anywhere-vm/kargo/tests/verify_test.sh` | python3, curl, jq, yq |
| `bash apps/deploy-anywhere-vm/ingress/tests/kind_test.sh` | network, Docker (OrbStack), kind, kubectl, helm, jq |
| `bash components/custodian/tests/custodian_test.sh` | yq, jq, python3; Docker and c7n for two checks |

- `kind_test.sh` creates the kind cluster `dav-ingress-test` and deletes it at the
  end. It fails, and does not skip, when Docker or the network is missing.
- `custodian_test.sh` prints SKIPPED for a check whose tool is not on the machine:
  the Python package `c7n` (point `CUSTODIAN_PYTHON` at a Python that has it), or
  the pinned Custodian image. It installs and pulls nothing. SKIPPED means not
  checked. It does not mean passed.
