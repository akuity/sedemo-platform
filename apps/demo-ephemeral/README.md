# demo-ephemeral

**Story:** Every PR gets an environment, and only builds that really exist get promoted.

## Pipeline

```
PR labeled "preview"
  → pr-<N>    auto    deploy · smoke test · comment on the PR with the link

Merge to main
  → dev       auto
  → staging   manual
  → prod      manual  deploy · smoke test
```

The app is `gatekeeper-app` in [sedemo-monorepo](https://github.com/akuity/sedemo-monorepo/tree/main/gatekeeper-app), a static page that shows the commit it was built from. Previews and prod run one replica. Dev and staging run none, so they have no page to open.

## How it works

- **Previews come from the PR.** Argo CD finds open PRs with the label and creates a Warehouse, a Stage and an app for each one, from `preview-stage/`. When the PR closes, all of it is deleted, including the namespace.
- **Both pipelines track the same two things:** the commit, and the image built from it. Freight only appears once that exact image exists, so nothing can be promoted without a build behind it.
- **Previews can't mix.** Each PR's Warehouse only follows its own branch and images.
- **Previews deploy like prod.** Every Stage uses the same `deploy` task in `kargo/tasks.yaml`.
- **CI builds a new image after the merge**, because `main` can include changes the PR didn't have.

## Pre-demo checklist

1. In the [Kargo project](https://kargo.akpdemoapps.link/project/demo-ephemeral), check that `prod` is healthy and [its page](https://demo-ephemeral-prod.akpdemoapps.link) opens.
2. Clone `sedemo-monorepo` and sign in to `gh`.

## Talk track

### 1. Open a PR

In `sedemo-monorepo`, change the color in `gatekeeper-app/index.html`:

```sh
git switch -c demo/new-color origin/main
sed -i '' 's/--color: [a-z]*;/--color: seagreen;/' gatekeeper-app/index.html
git commit -am "Try a new color" && git push -u origin HEAD
gh pr create --fill --label preview
```

A `pr-<N>` stage appears in Kargo within about three minutes. Once CI has built the image, click **Refresh** on the `pr-<N>` Warehouse, or wait up to five minutes. Kargo deploys it, waits for the page to answer, and comments on the PR with the link.

### 2. Push again

Pick another color and push. The same preview updates, and the page shows the new commit.

### 3. Merge it

Merge the PR. The preview, its Stage and its namespace disappear within about three minutes. Once CI has built the image, click **Refresh** on the `demo-ephemeral` Warehouse. The validated change becomes Freight, and `dev` promotes by itself.

### 4. Promote to prod

Promote the Freight to `staging`, then `prod`. The [prod page](https://demo-ephemeral-prod.akpdemoapps.link) now has the color and commit from the merge.

### 5. A commit with no image

Merge a change to `gatekeeper-app/` with `[skip ci]` in the merge commit's message, so CI doesn't build it. Click **Refresh** on the Warehouse: it finds the commit, but creates no Freight, so there's nothing to promote.

Then publish the image, before anything else is merged to `main`:

```sh
gh workflow run publish-gatekeeper-app.yml -R akuity/sedemo-monorepo
```

When it finishes, click **Refresh** again. The Freight appears and goes to `dev`.

## If several services share an image repo

The rule compares the newest commit with the newest image. It fits this demo, where the repo holds one app. If services share a repo, the newest image often belongs to another commit, and the rule rejects Freight that is fine. Give each service its own repo or tag prefix, or check for the exact tag in a Stage's verification instead.

## Known limitations

- **PRs from forks get no preview.** GitHub doesn't let them push images.
- **Only PRs that change `gatekeeper-app/` get an image**, so labeling any other PR creates a Stage with nothing to deploy.
- **A new preview's link can show a certificate warning for up to a minute**, until its certificate is issued.
- **A new preview's app shows an error in Argo CD** until its first promotion creates the branch it reads.
- **`rendered/demo-ephemeral/pr-<N>` branches stay** after a PR closes.
- **Only promote `staging` and `prod` by hand.** Promoting older Freight to an automatic stage pauses its automatic promotions until you promote the newest one.
