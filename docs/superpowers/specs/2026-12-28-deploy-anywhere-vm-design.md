# deploy-anywhere-vm: move the VM demo to AWS

Issue: #244 (parent #114). First of three parts; serverless and air gap get
their own designs.

## Why

`vm-demo` is the most used of the three demos #244 absorbs, and it only works
when one personal home lab is up. Any SE should be able to run it from shared
infrastructure, and it should cost close to nothing between demos.

## Goals

- The same story as today: dev, qa, sit, uat and prod, the same gates, automatic
  rollback in dev, two prod VMs replaced one at a time.
- Runs only on shared accounts, clusters and secrets.
- Asleep by default. An SE wakes it and puts it back to sleep from Kargo. Ready
  in about 10 minutes.
- One workflow destroys everything it created.

## Non-goals

- Serverless and air gap.
- New pipeline features other than the `wake` and `sleep` Stages, or autoscaling,
  load balancers and multi-region.
- Changing `vm-demo` before its replacement passes a full dry run.

## Approaches

1. **Port it: EC2 instances, Terraform and Ansible (chosen).** Keeps the story
   that Kargo governs the VM tools a team already has. Most code carries over.
2. Immutable images: bake the app into each AMI and swap instances. Simpler
   deploys, but every release takes a bake, and the Ansible part of the story
   goes away.
3. Auto Scaling groups with instance refresh. Closest to production AWS, but the
   one-VM-at-a-time prod rollout moves out of view, into AWS.

## Design

### AWS

| Piece | Choice |
|---|---|
| Account and region | The shared demo account, `us-west-2` |
| Network | Private subnets of the existing demo VPC. No public IPs |
| Instances | `t4g`, smallest size that passes the dry run. The app image has an arm64 build |
| Tags | `demo=deploy-anywhere-vm`, `stage=<stage>`, plus six of the shared cost tags. Never `owner`: its value is a staff email and sedemo-vm-infra is public |
| Terraform state | The existing state bucket, one key per stage, with locking |
| Access | Ansible and Packer over SSM. No SSH keys, no port 22 |
| Cost backstop | A Cloud Custodian job in the cluster stops demo VMs left running. See the demo VM backstop design in sedemo-infra-iac (`docs/superpowers/specs/2026-12-28-demo-vm-backstop-design.md`). No AWS budget |

SSM file transfer needs a small S3 bucket. Security groups allow the app port
from inside the VPC only.

### Who owns what

- **sedemo-infra-iac:** the GitHub role, instance profile, security group,
  transfer bucket, and the role of the Custodian job. A merge to its `main`
  applies straight away, so its PR needs review by that repo's owner. The
  pipeline role also needs new permissions first, for the transfer bucket.
- **sedemo-vm-infra:** AMI bake, per-stage Terraform, Ansible, and the workflows.
  New files sit beside the Proxmox ones, including a separate
  `images/aws-base.json`, so `vm-demo` never sees AWS images.
- **sedemo-platform:** `apps/deploy-anywhere-vm`.

The new GitHub role trusts only `sedemo-vm-infra` on `main`, and can only change
instances carrying the demo tag.

### Seeing the app

Terraform writes a DNS record for each VM's private address. The existing
cluster ingress serves each one under `akpdemoapps.link`, so a browser reaches
the VMs the same way it reaches the other demos.

### Verification

Stages run on the existing self-hosted `sedemo-primary` shard, which is inside
the same VPC. The verification job calls the VMs by DNS name.

This differs from the issue, which finds instances by tag through a read-only
IAM role. DNS names need no AWS credentials in the job. Terraform and Ansible
still find instances by tag.

### Wake, sleep, destroy

- **Wake (manual):** starts the instances, converges each stage at the head of
  its `rendered/deploy-anywhere-vm/<stage>` branch, and checks each one is
  healthy. Stages run in parallel. A stage with no rendered branch yet is
  skipped.
- **Sleep:** stops the instances. Runs every night at 03:00 UTC, including
  weekends, and on demand.
- **Destroy (manual):** asks for the demo name as confirmation, then removes
  every stage's instances and DNS records. AMIs stay unless asked for.

**From Kargo.** The project has two extra Stages, `wake` and `sleep`, outside the
dev-to-prod chain. Both are promoted by hand, never automatically.

- Promoting to `wake` runs the wake workflow and waits for it to succeed.
- Promoting to `sleep` stops all VMs at once and waits. A running deploy
  finishes first, because of the per-stage lock.
- Both take Freight from their own Warehouse, `power`, so an app release never
  shows as being in `wake` or `sleep`. The same Freight is promoted every time.
- Green on `wake` means the last wake worked, not that the VMs are awake now.
  Promote `wake` before every demo.
- If one is promoted while the other runs, the second waits, then takes effect.
  Both end green, so the later one tells the real state. Two promoted at nearly
  the same moment can leave stages mixed; promote the one you want again.
- An immediate sleep during a verification can fail it. In dev that rolls back
  the release and starts the dev VM again. Check that nothing is verifying first.

Destroy stays in GitHub only, with its typed confirmation.

**Releases that arrive while asleep.** dev and qa promote automatically, so a new
image would hit stopped VMs and fail. Converge therefore starts its own stage's
VMs first. The nightly sleep stops them again.

**Sleeping during a promotion.** Sleep and converge share a lock per stage, so
sleep waits for a running converge.

### Kargo

Copied from `vm-demo` with new names, plus the `wake` and `sleep` Stages and the
`power` Warehouse above. The prod Jira ticket keeps its richer
release summary for now instead of using the shared `gate-jira` task from #239.

## Risks

- The state bucket, VPC and account are shared. Destroy only touches resources
  in this demo's own state files.
- Scheduled GitHub workflows can run late or be skipped. The Custodian job is
  the backstop: two hours after the nightly sleep it stops any demo VM that has
  been running for three hours or more.
- arm64 is new for this demo. The bake and the app both need proving on it.

## Rollout

1. **sedemo-infra-iac PR:** role, network rules, bucket, Custodian role.
2. **sedemo-vm-infra PR:** bake, Terraform, Ansible, workflows. Prove one dev VM.
3. **sedemo-platform PR:** `apps/deploy-anywhere-vm`. Dry-run the whole story.
4. **Removal PR:** delete `apps/vm-demo` and the Proxmox files. Home-lab VMs are
   deleted by hand.

Steps that create AWS resources or merge to sedemo-infra-iac need the user's
go-ahead each time.

## Done when

- A full dry run passes: app release to prod, a bad build rolled back in dev,
  and a base-image release that replaces the prod VMs one at a time.
- An SE wakes the demo from fully asleep and stops it again, using only Kargo.
  Wake reaches healthy in about 10 minutes.
- A release that arrives while asleep reaches qa without help.
- Destroy leaves no instances, volumes or DNS records with the demo tag.
- The README has the story, talk track, pipeline diagram, URLs, pre-demo
  checklist and known limits.

## Left to the builder

Instance size, hostnames, workflow file names, and how Terraform code is split.
