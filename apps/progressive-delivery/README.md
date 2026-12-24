# progressive-delivery

**Story:** Ship gradually, catch bad versions automatically, roll back safely, even with a database.

The same release goes to three prod lanes, and each lane handles a bad version its own way. Run one lane or all three.

## Pipeline

```
Warehouse (image + chart + migrations, one Freight)
  → dev       auto    Flyway · deploy · smoke test
  → staging   manual  Flyway · deploy · smoke test
      ├→ prod-canary         manual  Argo Rollouts: 20% → 50% → 100%, aborts on errors
      ├→ prod-auto-rollback  manual  full deploy · error-rate check · Kargo rolls back
      └→ prod-database       manual  Flyway · full deploy · same check and rollback
```

| Lane | What the prospect sees |
|---|---|
| `prod-canary` | A bad version only reaches some of the traffic before it's stopped. |
| `prod-auto-rollback` | A bad version is live, and Kargo puts the last good one back with no one stepping in. |
| `prod-database` | The bad release included a schema change, and rolling back is still safe. |

Dev and staging only run functional checks. A bad image passes them and breaks under prod traffic, which is why the lanes exist.

## Pre-demo checklist

1. In the [Kargo project](https://kargo.akpdemoapps.link/project/progressive-delivery), find one Freight with a good image (such as `51-yellow`) and one with a `-bad` image, both verified in staging. If one is missing, [make one](#making-releases).
2. Promote the good Freight to each lane you plan to show, and wait for it to be healthy (and verified, for the two rollback lanes). A rollback needs a last good version to return to.
3. For `prod-database`, check that the database still has its tables (see [Browse the database](#browse-the-database)). If they're gone, promote the current Freight again.

## Talk track

1. **One Freight.** Open a Freight: the image, the chart and the migrations move together.
2. **Staging.** Promote to staging. The smoke test confirms the new release is the one answering, and only then can the Freight go to prod.
3. **Canary.** Promote the bad Freight to `prod-canary`. Open the Rollout in Argo CD and the app next to it: 20% of requests go to the new color, some of them fail, and the rollout aborts. The old version never stopped serving.
4. **Automatic rollback.** Promote the bad Freight to `prod-auto-rollback`. The whole app changes color, the error rate jumps, verification fails, and a new promotion of the last good Freight appears on its own.
5. **Rollback with a database.** Promote a bad Freight that carries a new migration to `prod-database`. The migration runs, the release fails verification, and Kargo rolls back. Open the Flyway step in the rollback promotion: it had nothing to do. The new row is still in the database, and the old version runs fine against it.

**After the canary beat**, the app stays Degraded until you promote the good Freight again. The other lanes are unaffected.

### Optional: a migration that fails

Run `scripts/new-migration.sh --bad`, commit and push. The Flyway step fails the dev promotion, so nothing goes further. Fix it with `scripts/new-migration.sh --fix`, then commit and push.

## Making releases

The image decides the color and whether the release is bad. The tag says which: `50-blue` is good, `55-green-bad` is bad.

**Use an image that already exists.** In Kargo, open the Warehouse, create Freight from the image tag you want and the newest commit, then promote it to dev and staging.

**Build a new one.** Run [Publish new image](https://github.com/akuity/sedemo-monorepo/actions/workflows/publish-rollouts-app.yml) in `sedemo-monorepo` and pick a color and good or bad:

```bash
gh workflow run publish-rollouts-app.yml -R akuity/sedemo-monorepo -f color=green -f bad=true
```

Once the image is pushed, Freight appears within a few minutes and deploys to dev. Kargo gives it a random name, so look for the image tag. Promote it to staging to make it available to the lanes.

**Add a schema change, for `prod-database`.** Run `./scripts/new-migration.sh "Shipped loyalty tiers"`, commit and push to `main`, then create Freight from that commit and a `-bad` image. A push on its own creates Freight with the newest image.

Do this before the call, not during it. Finish on a good image so the newest Freight is healthy.

## Why the rollback is safe with a database

- Migrations only add things, so the previous app version still works on the newer schema.
- Kargo takes the migrations from the Freight's own commit. On a rollback the older set is already applied, and the shared `flyway-migrate` step ignores the newer ones it finds in the database.
- To undo a schema change, ship a new migration through the same pipeline.

## Browse the database

`{stage}` is `dev`, `staging` or `prod-database`:

```sh
kubectl -n progressive-delivery-{stage} exec -it deploy/db -- sh -c \
  'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT * FROM release_notes ORDER BY id"'
```

## URLs

- App: `https://progressive-delivery-{stage}.akpdemoapps.link`
- Kargo: <https://kargo.akpdemoapps.link/project/progressive-delivery>
- Error rate: use the **Error Rate** link on each prod stage in Kargo

## Known limitations

- Postgres has no persistent storage, so a pod restart wipes it. Promote the stage's current Freight again and Flyway rebuilds it.
- The sample app doesn't read the database. The lane shows the migration and the rollback, not a query.
- The error slider in the app only affects requests from that browser tab, but those count toward the error rate. Leave it at 0.
- Argo CD shows an error for a stage until its first promotion creates its `rendered/progressive-delivery/{stage}` branch.
- Each `rollouts-app` build deletes all but the newest five image tags. Keep a mix of good and bad: if a Freight's image has been deleted, a rollback to it can fail.
- The `-bad` images numbered 53 to 56 fail only about 15% of requests, which `prod-canary` may not catch at 20% traffic. Build a new bad image for that lane.
