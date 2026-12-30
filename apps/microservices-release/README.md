# microservices-release

**Story:** Release a group of services together, or one after another in a set order.

It uses Google's [Online Boutique](https://github.com/GoogleCloudPlatform/microservices-demo) store, which is 11 services in one repo. **This demo shows promotion patterns, so nothing runs:** every service is set to 0 replicas. To run the store, see [Run it for real](#run-it-for-real).

## Pipeline

```
backend (7 services)        one promotion moves all seven
  backend-dev → backend-prod

frontend (3 services)       one service at a time, in order
  adservice-dev → recommendationservice-dev → frontend-dev
    → adservice-prod → recommendationservice-prod → frontend-prod

loadgenerator (1 service)   its own schedule
  loadgenerator-dev → loadgenerator-prod
```

Every promotion is manual.

| Pattern | Use it when |
|---|---|
| Grouped (`backend`) | Services depend on each other and have to change together. |
| Ordered (`frontend`) | A service can only go out after the ones it calls. |
| Independent (`loadgenerator`) | Nothing else needs to wait for it. |

## Pre-demo checklist

1. In the [Kargo project](https://kargo.akpdemoapps.link/project/microservices-release), check that `backend` and `frontend` each have a Freight that has never been promoted. If not, [make one](#making-freight). A Freight that has already been through every stage can be promoted to any of them, so it won't show the order being enforced.
2. To show the ordered pattern part-way through, promote that Freight to `adservice-dev` only.

## Talk track

1. **One Freight, many services.** Open a `backend` Freight: seven images at the same version. Kargo waits until all seven are published before it creates one.
2. **Grouped.** Promote it to `backend-dev`. One promotion, one commit, seven services. Prod can only get the set that went through dev.
3. **Ordered.** Promote a `frontend` Freight to `adservice-dev`. It can't go to `recommendationservice-dev` until `adservice-dev` is healthy, and prod can't start until all of dev is done.
4. **Independent.** `loadgenerator` moves whenever it likes. A slow frontend release doesn't hold it up.
5. **What changed.** Open the commit in a promotion: each stage has its own branch with the final manifests, so the diff is exactly what was deployed.

## Making Freight

Kargo picks up new Google releases by itself, but they are not frequent. To make Freight from an older version, open the Warehouse in Kargo, create Freight, and pick the same tag for every image and the newest commit. `v0.10.6` is the oldest version available.

Kargo won't create the same Freight twice. If every version has been used, pick a combination that hasn't, such as an older tag for one image.

## Run it for real

Set `value` to `1` in [`components/replicas/kustomization.yaml`](components/replicas/kustomization.yaml), commit and push to `main`, then promote the new Freight through every stage. The store is then at `https://microservices-release-{dev,prod}.akpdemoapps.link`. Set it back to `0` afterwards and promote again.

## Updating to a new upstream version

Kargo updates the image tags. The manifests in `base/` are unchanged copies from Google's `kustomize/base` folder at `v0.10.8`, so copy newer ones over them if they change.

## URLs

- Kargo: <https://kargo.akpdemoapps.link/project/microservices-release>
- Argo CD: `https://argo.akpdemoapps.link/applications/argocd/microservices-release-{stage}`

## Known limitations

- At 0 replicas, Argo CD shows every service as healthy straight away and the store's URL returns an error. The order is real, but no app is being checked.
- Upstream's AI shopping assistant is left out, because it needs a Google Cloud database and API key.
- Argo CD shows an error for a stage until its first promotion creates its `rendered/microservices-release/{stage}` branch.
