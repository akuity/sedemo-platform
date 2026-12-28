#!/usr/bin/env bash
# Build the saas-fleet demo: the chart registry, four laptop clusters
# registered and labelled, the sf-hub Kargo shard, the Argo CD and Kargo
# resources on the shared instances, the vendor's release signing, and the
# air-gapped site with its admin workstation. Safe to re-run:
# existing clusters, agents, charts and the verify token are kept.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
require_kargo_demo
"${DIR}/preflight.sh"

echo "== Chart registry (${REGISTRY_NAME}) and the pinned releases"
# The registry joins the kind docker network, which the first kind cluster
# creates: bring up the shard host first (register_cluster below keeps it).
grep -qx "${SHARD_CLUSTER}" <<<"$(kind get clusters 2>/dev/null)" \
  || kind create cluster --name "${SHARD_CLUSTER}" --wait 120s
docker inspect "${REGISTRY_NAME}" >/dev/null 2>&1 \
  || docker run -d --restart=always --name "${REGISTRY_NAME}" --network kind \
       -e REGISTRY_STORAGE_DELETE_ENABLED=true \
       -p "127.0.0.1:${REGISTRY_HOST_PORT}:5000" registry:2 >/dev/null
for _ in $(seq 1 20); do curl -sf -o /dev/null "http://localhost:${REGISTRY_HOST_PORT}/v2/" && break; sleep 1; done
tags="$(curl -s "http://localhost:${REGISTRY_HOST_PORT}/v2/saas-fleet/saas-bootstrap/tags/list" | jq -r '.tags[]?' || true)"
# Every version Git pins must exist, or those apps fail to render. A fresh
# registry (first run, or teardown --registry) gets each pinned version
# republished as a good release.
pins="$(for f in "${DIR}"/tiers/*/Chart.yaml "${DIR}/airgap/hooli/Chart.yaml"; do
  yq '.dependencies[0].version' "${f}"; done | sort -uV)"
[[ -n "${pins}" ]] || { echo "  no pinned versions found in tiers/" >&2; exit 1; }
for v in ${pins}; do
  if grep -qx "${v}" <<<"${tags}"; then echo "  ${v} present"; else "${DIR}/release.sh" "${v}"; fi
done

echo "== Clusters (shard host first)"
for name in sf-internal-1 sf-mt-shared-1 sf-st-acme sf-byoc-globex; do
  read -r tier tenant <<<"${FLEET[${name}]}"
  register_cluster "${name}" "${tier}" "${tenant}"
  # BYOC: the customer's cluster takes no inbound connections; the agent
  # already dials out, so it keeps working.
  if [[ "${tier}" == byoc-egress ]]; then "${DIR}/byoc-firewall.sh" "${name}" on | sed 's/^/  /'; fi
done

echo "== Self-hosted Kargo shard ${SHARD} on ${SHARD_CLUSTER}"
retry 3 akuity kargo agent create "${SHARD}" "${KG[@]}" --upsert --self-hosted=true \
  --akuity-argocd-name "${ARGOCD_INSTANCE}" --label saas-fleet=true \
  --kustomization-path "${DIR}/manifests/shard-kustomization.yaml" >/dev/null
akuity kargo agent get-manifests "${KG[@]}" "${SHARD}" \
  | kubectl --context "$(kctx "${SHARD_CLUSTER}")" apply -f - >/dev/null
wait_healthy "kargo agent ${SHARD}" akuity kargo agent get "${KG[@]}" "${SHARD}"

echo "== Argo CD: project, chart repository, ApplicationSet"
for f in appproject chart-repo applicationset; do
  retry 3 akuity argocd apply --organization-name "${AKUITY_ORG}" --name "${ARGOCD_INSTANCE}" \
    -f "$(rendered "${DIR}/manifests/${f}.yaml")" >/dev/null
done

echo "== Kargo: project first, then everything else"
retry 3 kargo apply -f "$(rendered "${DIR}/manifests/kargo-project.yaml")" >/dev/null
for _ in $(seq 1 30); do
  [[ "$(kargo get project "${PROJECT}" -o json 2>/dev/null | jq -r '.status.conditions[]? | select(.type=="Ready") | .status')" == True ]] && break
  sleep 2
done

# Before the Stages: a Stage's first auto-promotion runs verification, which
# needs this token.
echo "== Verification token (Kargo generic credentials saas-fleet-argocd-verify)"
# Kargo copies a verification Job's secrets from the project namespace into the
# shard (with a random name suffix), so the token lives in the Kargo project.
if kargo get generic-credentials --project "${PROJECT}" saas-fleet-argocd-verify >/dev/null 2>&1; then
  echo "  exists, kept"
else
  # argocd prints the token on stderr: keep only the JWT, never echo it.
  tok="$(argo proj role create-token "${PROJECT}" verify --token-only 2>&1 \
    | grep -Eo '^eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$' | head -1 || true)"
  [[ -n "${tok}" ]] || { echo "  could not issue a verify token: your Argo CD user needs to manage the saas-fleet project (README: Run it yourself)" >&2; exit 1; }
  kargo create generic-credentials --project "${PROJECT}" saas-fleet-argocd-verify \
    --description "Argo CD token for the saas-fleet verify role (tier-healthy)" \
    --set token="${tok}" >/dev/null
  unset tok; echo "  created"
fi

# Before the Stages: byoc-airgap's promotion signs with this key, through a
# custom step whose image must already be on the shard host.
"${DIR}/signing.sh"

echo "== Kargo: custom step, Warehouse, verification template, Stages"
for f in "${DIR}"/manifests/kargo-*.yaml; do
  [[ "${f}" == */kargo-project.yaml ]] && continue
  retry 3 kargo apply -f "$(rendered "${f}")" >/dev/null
done

# Last: the site's setup exports a signed release, which needs the key and
# the release tools from signing.sh.
echo "== Air-gapped customer ${AIRGAP_SITE} (never connects)"
"${DIR}/airgap-setup.sh" | sed 's/^/  /'

echo; echo "Setup done. Apps take about a minute to go Synced/Healthy: ./state.sh"
