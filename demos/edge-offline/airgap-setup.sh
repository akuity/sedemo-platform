#!/usr/bin/env bash
# Air-gapped first boot: can an Akuity agent with State Replication work at a
# site that never reaches the control plane? Two sites, State Replication on:
#
#   ./airgap-setup.sh commission   edge-commissioned: connected once (agent
#                                  healthy, an app synced from in-site Gitea),
#                                  then cut off for good
#   ./airgap-setup.sh never        edge-airgap: all outbound traffic cut BEFORE
#                                  the agent is applied; it never connects
#
# Both sites get the same images pre-loaded into the node (the stand-in for a
# registry mirror; every manifest uses IfNotPresent), the same in-site Gitea
# with the edge-app repo, and the outage from outage.sh (offline mode).
# Observe with ./airgap-observe.sh <site>. Seed the never-connected site with
# ./airgap-seed.sh once edge-commissioned shows what the local copies look like.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"; OUT="${DIR}/out"; mkdir -p "${OUT}"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

case "${1:?commission|never}" in
  commission) SITE=edge-commissioned ;;
  never)      SITE=edge-airgap ;;
  *) echo "usage: $0 commission|never" >&2; exit 2 ;;
esac
MODE="$1"
k() { kubectl --context "$(kctx "${SITE}")" "$@"; }
log() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "${OUT}/airgap-${SITE}.log"; }

grep -qx "${SITE}" <<<"$(kind get clusters 2>/dev/null)" || kind create cluster --name "${SITE}" --wait 120s
log "cluster ${SITE} up (${MODE})"

# Control-plane side only: a cluster record and its manifests. This is the
# "download the installer on the connected side" step; nothing runs at the site.
akuity argocd cluster create "${SITE}" "${CD[@]}" --upsert --label airgap-test=true --state-replication=true >/dev/null
akuity argocd cluster get-agent-manifests "${CD[@]}" "${SITE}" > "${OUT}/agent-${SITE}.yaml"
log "registered with State Replication; manifests saved"

# Pre-load every image the site will need (stand-in for a mirror).
mapfile -t images < <(
  { yq -N '(select(.kind=="Deployment" or .kind=="StatefulSet") | .spec.template.spec | ((.initContainers // []) + .containers) | .[].image)' "${OUT}/agent-${SITE}.yaml"
    yq -N '.. | select(has("image")) | .image' "${DIR}/manifests/gitea.yaml" "${DIR}/manifests/netcheck.yaml" "${DIR}/edge-app/app.yaml"
  } | sort -u)
for img in "${images[@]}"; do
  docker image inspect "${img}" >/dev/null 2>&1 || docker pull -q "${img}" >/dev/null
  # Not `kind load`: it imports all platforms, and multi-arch images (gitea)
  # only have this platform's layers locally, so ctr fails with "not found".
  # Use the platform the image has (gb-frontend:v5 is amd64-only and runs emulated).
  plat="$(docker image inspect -f '{{.Os}}/{{.Architecture}}' "${img}")"
  docker save --platform "${plat}" "${img}" \
    | docker exec -i "$(knode "${SITE}")" ctr -n k8s.io images import --platform "${plat}" --snapshotter=overlayfs - >/dev/null
done
log "pre-loaded ${#images[@]} images into the node"

if [[ "${MODE}" == never ]]; then
  "${DIR}/outage.sh" "${SITE}" offline >/dev/null
  log "site OFFLINE before anything is installed"
fi

k apply -f "${DIR}/manifests/gitea.yaml" -f "${DIR}/manifests/netcheck.yaml" >/dev/null
k -n gitea rollout status deploy/gitea --timeout=300s >/dev/null
grep -qw demo <<<"$(k -n gitea exec deploy/gitea -- su git -c "gitea admin user list")" \
  || k -n gitea exec deploy/gitea -- su git -c "gitea admin user create --username demo \
       --password ${GITEA_AUTH#demo:} --email demo@example.com --admin --must-change-password=false" >/dev/null
k wait --for=condition=Ready pod/netcheck --timeout=180s >/dev/null
gitea_open "${SITE}"
if ! curl -sf -o /dev/null "${GITEA_API}/repos/demo/edge-app"; then
  R="${OUT}/edge-app-seed-${SITE}"; rm -rf "${R}"; mkdir -p "${R}"; cp "${DIR}/edge-app/app.yaml" "${R}/"
  git -C "${R}" init -q -b main && git -C "${R}" add . \
    && git -C "${R}" -c user.name=demo -c user.email=demo@example.com commit -q -m "edge-app v1"
  git -C "${R}" push -q "${GITEA_URL}" main
fi
gitea_close
log "in-site Gitea seeded"
"${DIR}/netcheck.sh" "${SITE}" | tee -a "${OUT}/airgap-${SITE}.log"

k apply -f "${OUT}/agent-${SITE}.yaml" >/dev/null
log "agent manifests applied"

if [[ "${MODE}" == commission ]]; then
  wait_healthy "argocd agent ${SITE}" akuity argocd cluster get "${CD[@]}" "${SITE}"
  log "agent healthy (connected)"
  retry 3 akuity argocd apply --organization-name demo --name se-demo-iac -f "${DIR}/manifests/airgap-apps.yaml"
  for _ in $(seq 1 60); do
    s=$(argocd --argocd-context "${ARGOCD_CONTEXT}" app get commissioned-local -o json 2>/dev/null \
      | jq -r '"\(.status.sync.status)/\(.status.health.status)"' || true)
    [[ "${s}" == Synced/Healthy ]] && break; sleep 5
  done
  log "commissioned-local: ${s:-unknown}"
  "${DIR}/outage.sh" "${SITE}" offline >/dev/null
  log "site OFFLINE for good"
fi
log "setup done; watch with ./airgap-observe.sh ${SITE}"
