# Platform golden path

**Story:** The platform team builds the road. App teams get on it with one
file. Leadership sees every team on one screen.

| Beat | What it shows | Where |
| --- | --- | --- |
| 1. Onboard | One small file creates a team's pipeline, apps and access | **Create Golden Path Team** workflow in `sedemo-monorepo` |
| 2. Ship | New versions move dev → staging → prod, as signed commits | `golden-path-payments` in Kargo |
| 3. Flex | Teams add their own stages and checks before prod | `golden-path-checkout` |
| 4. Control | Every prod release passes the same checks and approval | `prod-controls` in any team's prod |
| 5. Guardrails | A team can't change prod from its own file | `demo/gauntlet.sh` |
| 6. Any deploy tool | A team without Argo CD gets the same prod checks | `golden-path-reports` |
| 7. Portfolio | Every team, every version, one page | The dashboard |

## Pipelines

```
payments:  dev ──► staging ──► prod
checkout:  dev ──► qa ──► staging ──► prod      (+ smoke-test after staging)
reports:   dev ──► staging ──► prod             (deploys with GitHub Actions)
                                └── prod checks are the same for all three
```

## URLs

| What | URL |
| --- | --- |
| Kargo | <https://kargo.akpdemoapps.link> (projects `golden-path-*`) |
| Argo CD | <https://argo.akpdemoapps.link> |
| Dashboard | <https://kargo-dashboard-demo.akpdemoapps.link/d/golden-path> |
| Apps | `https://<stage>.<team>-golden.akpdemoapps.link` |

## Before a demo

- [ ] `tests/verify.sh` passes.
- [ ] Each team has a release through staging, ready for prod.
- [ ] One normal prod release has worked end to end today.
- [ ] You have two logins: one in `sedemo-admin`, one in `sedemo-user`.
- [ ] New commits on `rendered/golden-path-payments/dev` show **Verified**.
- [ ] Showing break glass? Someone in `sedemo-breakglass` is on hand.

Afterwards, `demo/reset-tenants.sh <sedemo-monorepo clone>` puts the team files back.

## How it works

One folder in `sedemo-monorepo/golden-path/<team>/` becomes one team:

1. `argocd/appset.yaml` finds the folder.
2. `project-templates/` creates the team's Argo CD project and apps.
3. `kargo-chart/` checks the team's file, then creates its Kargo project.
4. `apps-chart/` is the app that gets deployed.

Everything is named `golden-path-<team>`: Kargo project, Argo CD project and namespaces.

### What a team can change

Only its own `platform/app-values.yaml`. [`kargo-chart/values.yaml`](kargo-chart/values.yaml)
lists every setting.

- **Settings:** image, URL prefix, replicas, S3 bucket, Slack.
- **Deploy method:** Argo CD, or its own GitHub Actions workflow.
- **Extra steps** in dev and staging, from an approved list.
- **Its own stages**, up to five, such as a `qa` environment.

### What a team can't change

Prod. Every release runs [`prod-controls`](kargo-chart/templates/kargo/prod-controls.yaml),
set up in [`platform-controls.yaml`](kargo-chart/platform-controls.yaml):

| Step | What it does |
| --- | --- |
| `release-type` | Someone picks normal or emergency and writes a note |
| `image-scan` | Trivy blocks critical CVEs |
| `policy-check` | Kyverno checks the prod manifests (skipped for GitHub Actions teams) |
| `ci-evidence` | CI passed on the image's source commit |
| `secret-scan` | gitleaks scans the app's source |
| `signature` | cosign checks the image signature (off until CI signs images, see [`ci/`](ci/README.md)) |
| Approval | Someone in `sedemo-admin` approves, or a ServiceNow change does |
| Break glass | Emergency: checks report but don't block, `sedemo-breakglass` approves, and it's recorded for review |

Change a line there, merge, and every team gets it.

If a team's file breaks a rule, `golden-path-<team>-kargo` in Argo CD shows
`GUARDRAIL [rule]: reason` and Kargo keeps the last good pipeline.
[`example-tenants/`](example-tenants/README.md) lists the rules, with a rejected file for each.

## Add a team

Run **Create Golden Path Team** in `sedemo-monorepo`. It checks the file, commits
it, and adds the team to the dashboard. **Delete Golden Path Team** undoes it.

To preview a file without deploying: `tests/render.sh path/to/app-values.yaml`.

### First promotions of a new team

Each team has two Warehouses: one for its image, one for the platform chart.
Promote the **image** Freight to each stage first. If chart Freight gets there
first, the promotion fails with an `imageFrom(...)` error. Promote the image
Freight and it clears.

New URLs take a minute or two to get a certificate. An `http` check fails with
`x509: certificate is valid for ingress.local` until then. Wait, then promote again.

## Setup

- **Verified commits** need the Akuity Demobot GitHub App and a throwaway key in Kargo. See [`SECRETS.md`](SECRETS.md). Until both exist, commits go through unverified.
- **Optional locks**, not applied by this repo: the [GitHub ruleset](github/README.md)
  on prod branches and the [Kyverno policies](cluster-policies/README.md) on the prod cluster.

## Known limitations

- Whoever starts a prod release can also approve it, if they're in `sedemo-admin`.
- Until the optional locks are on, a direct push to a prod branch or a `kubectl`
  into a prod namespace isn't blocked.
- `ci-evidence` looks at every check on the commit, so another app's failed
  workflow can block a release. Set `checks.ciEvidence.checkName` to narrow it.
- The `gitleaks-scan` and `cosign-verify` steps come from `kargo-shared/governed-*.yaml`.
- A new team shows on the dashboard only after the dashboard's image rebuilds.
