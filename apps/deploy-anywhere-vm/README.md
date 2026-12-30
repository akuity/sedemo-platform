# deploy-anywhere-vm

Kargo governing deployments to plain EC2 virtual machines, with the same
Freight, gates and audit trail it uses for Kubernetes. It tells the
[vm-demo](../vm-demo/README.md) story on AWS, and adds two things: one approval
releases to two production VMs at the same time, and the VMs sleep, so you start and
stop them from Kargo.

**Status:** dev and qa run live, and prod-approval, prod-east and prod-west have
been deployed live. The first release is done, so the next ones need none of its extra
steps ([Known limits](#known-limits), item 1), and this page gives no measured times.

## The story

Kargo does not replace the VM tooling a team already has. For each stage with a VM
it renders the exact config, commits it to branch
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
- Once qa is verified, promote the same Freight to prod-approval. It has no VM and
  deploys nothing: it asks for permission. Kargo opens one Jira CHANGE issue that
  compares what prod runs now with what is coming. Say: "One ticket, and it covers
  both production targets."
- Move the issue to Approved. Kargo sees it at its next check, which can take five
  minutes.
- prod-east and prod-west then promote the approved Freight on their own and deploy at
  the same time.
  Say: "One approval, two production releases, and no second click." For each kind of
  Freight (`app` and `base-image`), each prod follows the one prod-approval holds: the
  one approved last, even if it is older than what the prod runs.
- Each prod comments on the issue once it has deployed. A failed deploy adds no
  comment.
- The script bumps the config chart and does not publish an image. The page
  changes color only when the Freight carries a tag the stage does not run yet.

Kargo waits only for the status Approved, and by default checks every five
minutes. After a rejection the promotion keeps showing Running and nothing is
deployed: abort it in Kargo by hand. Kargo still remembers the rejected Freight, but
prod-approval does not let it go out with the next approval. If you then promote
Freight of the other kind (`app` or `base-image`), that promotion stops at its first
step, opens no Jira issue, and says what it held back. There are two ways to continue:

- To leave the rejected Freight out, promote an approved Freight of the same kind to
  prod-approval.
- To request it again, promote the same Freight to prod-approval again.

Kargo remembers the Freight it stopped and takes it along with either one, so the new
issue covers both. If one rejected issue brought new Freight of both kinds, promote
either of them again: that issue also covers both.

**2. A bad build fails in dev and rolls back.**

```bash
apps/deploy-anywhere-vm/scripts/new-freight.sh app --latency 10   # break it
apps/deploy-anywhere-vm/scripts/new-freight.sh app --latency 0    # restore it
```

- dev promotes the bad Freight and deploys it. Verification fails, because every
  `/color` request takes longer than its 2-second limit.
- Kargo promotes the last verified Freight again, with no human actor. qa never
  gets the bad one, so no prod can either. Say: "Nobody was paged, and nobody
  clicked."
- Restore only after dev is verified again. Newer Freight that arrives earlier
  can replace the bad one before the rollback shows.
- Promote the fix to dev by hand. qa then follows on its own.

**3. A new base image replaces both prod VMs.**

```bash
apps/deploy-anywhere-vm/scripts/new-freight.sh base
```

- This bakes an AMI with Packer. Start it well before you need it.
- The new AMI becomes its own Freight and takes the same path, with its own approval.
  The CHANGE issue shows the OS package changes.
- Each prod has one VM, and a new base image replaces it. Both prods do this at the
  same time, so both can be briefly down. Say: "OS patching is just another
  promotion."

## Pipeline

```text
Warehouse app         rollouts-app image + config chart (sedemo-monorepo)
Warehouse base-image  AMI record aws/images (sedemo-vm-infra)
        |
        v
                                               +----> prod-east   auto
  dev -------> qa -------> prod-approval ------+
  auto,        auto        manual,             +----> prod-west   auto
  rollback                 one Jira approval,
                           no VM

Warehouse power       the wake and sleep workflow files (sedemo-vm-infra)
        |
        +----> wake    manual, starts the VMs
        +----> sleep   manual, stops the VMs
```

`wake` and `sleep` connect to nothing in the pipeline. Every pipeline stage except
prod-approval has one VM and is verified after its deploy: `/env` must report the
promoted tag and the stage, and at most 20% of 20 `/color` requests may fail. qa
also checks that `/` serves the page.

## URLs

| VM | URL |
|---|---|
| dev | <https://deploy-anywhere-vm-dev.akpdemoapps.link> |
| qa | <https://deploy-anywhere-vm-qa.akpdemoapps.link> |
| prod-east | <https://deploy-anywhere-vm-prod-east.akpdemoapps.link> |
| prod-west | <https://deploy-anywhere-vm-prod-west.akpdemoapps.link> |

Both prod VMs run in us-west-2: east and west are names in the demo, not AWS
regions. The URLs do not load while the VMs sleep.

## Pre-demo checklist

1. Promote `wake` 15 minutes ahead, and check that it ends green.
2. Check that `latency: 0` is set in `vm-app/config-chart/values.yaml` on `main`
   of `sedemo-monorepo`. It was `10` when this page was written, which fails every
   verification. To fix it, run `new-freight.sh app --latency 0` and take the
   new Freight to the stages you will show.
3. Check that all the stages you will show are green.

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
   its job says "nothing to wake". A release creates its VM.
6. Aborting the promotion does not cancel the GitHub run.
7. `sleep` does not wait for a verification. Check first that no stage is
   verifying. Otherwise that verification fails. dev then also rolls back, and its VM
   starts again and stays up until the next sleep. Promote the release again to that
   stage after the next wake.
8. Destroy is in GitHub only: workflow `aws-destroy.yml` in `sedemo-vm-infra`,
   with `deploy-anywhere-vm` typed into the input `confirm`.

## Known limits

1. The first promotion into a stage stops at its first step and shows Failed: a
   stage needs both `app` and `base-image` Freight, and the first promotion brings
   only one. The message says so, for example "dev has no app Freight yet. Nothing
   is broken, and this promotion did nothing", and then what to do:
   - On prod-approval, promote the missing kind by hand. Kargo remembers the first
     Freight and takes it along. Only that second promotion opens an issue, which
     shows `(none)` for what prod runs now if prod-east has never deployed.
   - On the other stages, wait. Kargo normally promotes the missing kind on its own,
     and that promotion deploys both. If it does not come, promote the missing kind
     to that stage by hand. For a prod, it must first be approved in prod-approval.
     Take the Freight prod-approval holds: any other puts a hold on that prod (item 4).

   On a prod, the result comment is skipped when the promotion that deploys is not
   the one for the Freight that carries the issue key.
2. `app` and `base-image` Freight are approved separately when they change
   separately: two promotions to prod-approval and two issues. Each issue lists both
   kinds, because prod-approval always holds one of each. After a rejection, the other
   kind is stopped until you take one of the two ways out in the
   [talk track](#talk-track).
3. A failed prod promotion is not retried, even if you approve the same Freight again.
   Promote the same Freight to that prod again by hand; it needs no new approval. Do
   this before the next release, for two reasons:
   - The issue reads what prod runs now from the last render of prod-east only, even if
     that deploy failed or prod-west runs something else.
   - It puts no hold on that prod (item 4) only while prod-approval still holds that
     Freight.
4. After an auto-rollback, dev stays put until a person promotes. The prods never roll
   back on their own, but approving older Freight again rolls both back: promote it to
   prod-approval and approve its issue. A prod does not follow if its last promotion of
   that Freight failed or was aborted (item 3), or while it has a hold for that kind.

   A hold stops one prod from following approvals for one kind of Freight. Promoting
   Freight to a prod by hand puts a hold on it when prod-approval holds other Freight of
   that kind, or none. The hold comes even if that promotion fails, but not if you abort
   it. To lift it, promote the Freight prod-approval holds for that kind to that prod by
   hand, or choose "Resume auto-promotion" on the prod.
5. Re-verifying a stage while it sleeps fails. Wake first.
6. After a destroy, `wake` does not recreate anything. A new release recreates dev and
   qa, and both prods once it is approved. Without a new release, promote Freight to
   each stage by hand. The prods take Freight that is already approved, with no new
   issue. Give them the Freight prod-approval holds: any other puts a hold on that prod
   (item 4). The `delete_amis` option of the destroy removes every baked AMI, so
   existing base-image Freight points to nothing. Bake again, and take the new
   base-image Freight to each stage before any app Freight.
7. Use `--latency 10`, not `--error-rate`, for the bad build: the app inverts the
   error rate.
8. A stage stops by itself 3 to 4 hours after its last wake or deploy, or later if
   GitHub starts the run late. The backstop is a job in the cluster, and
   merging does not deploy it: someone must review the diff of the Argo CD
   Application `app-of-components` and sync it by hand. Once synced, the job runs
   daily at 05:17 UTC in dry-run: it only lists the demo VMs that have been running
   12 hours or more, and stops nothing. With dry-run turned off it stops them.
   The 12 hours count from the VM's last start: promoting `wake` while it runs does
   not restart them.
9. prod-approval stops rejected Freight from going out with the other kind, within
   these limits:
   - It does not read a rejection from Jira. Freight counts as rejected when it was
     requested and that promotion did not succeed, even if it failed after the
     approval. The Freight approved last stays approved, even if a later issue that
     lists it is rejected.
   - It remembers only the last request. Example: `app` Freight X is rejected, other
     `app` Freight is requested, and X is promoted again but fails or is stopped before
     its new issue. An approved `base-image` release then takes X along. Its issue lists
     X, so read both kinds before you approve.
   - Approving Freight for a prod by hand in Kargo, and then promoting it to that prod
     by hand, goes around prod-approval and this check. Unless prod-approval holds that
     Freight, the prod does not promote it on its own, and promoting it by hand puts a
     hold on that prod (item 4).
10. Each prod comments "Deployed" on the issue key stored on the Freight it promotes.
    prod-approval writes that key only on the Freight you promote to it, not on the kind
    it takes along. So Freight approved as the other kind comments on the last issue it
    opened itself, which can be an older or a rejected one, or leaves no comment if it
    never opened one. In the example of item 9, X deploys and comments on the issue that
    rejected it. The issue that approved the release gets a comment only for the kind
    that opened it.
11. Promoting Freight that prod-approval already holds opens another issue, which needs
    its own approval.

## Assumptions

- A private DNS zone, `deploy-anywhere-vm.internal`, holds one name per VM. The
  shared ingress and the verification use those names.
- The URLs are public, like the other demos.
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

- `jira-access-secret`, for the CHANGE issues.
- A GitHub credential for `https://github.com/akuity`. The promotions use it to
  push the rendered branches in `sedemo-platform`, and to run and watch workflows in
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
