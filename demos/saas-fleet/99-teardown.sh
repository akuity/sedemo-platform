#!/usr/bin/env bash
# Remove the saas-fleet demo, and nothing else on the shared instances:
# the Kargo project and the sf-hub agent, the ApplicationSet and every app in
# the saas-fleet AppProject, the AppProject and its chart repository entry,
# every sf-* cluster record and kind cluster, the air-gapped site registry and
# workstation, the custom promotion step, and out/ (the drive among it).
#
#   ./99-teardown.sh              keep sf-registry (the product's release history;
#                                 the tier pins in Git point into it) and the
#                                 vendor key in out/keys that signed its releases
#   ./99-teardown.sh --registry   remove sf-registry and the vendor key too
#
# Needs: akuity login, argocd login (SSO), kargo login to the demo instance.
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
case "${1:-}" in ""|--registry) ;; *) echo "usage: $0 [--registry]" >&2; exit 2 ;; esac

# Against another Kargo instance the project looks "not found", the delete is
# skipped, and removing sf-hub then strands the project in Terminating.
require_kargo_demo || exit 1
grep -q 'Logged In: true' <<<"$(argo account get-user-info 2>/dev/null)" || {
  echo "argocd is not logged in: argocd login ${ARGOCD_CONTEXT} --sso --grpc-web" >&2; exit 1; }

echo "== Kargo project ${PROJECT} (sf-hub must run until it is gone)"
# Only a NotFound counts as gone: any other error (API hiccup, expired login)
# must not lead to deleting sf-hub under a project that still exists.
project_state() {
  local out
  if out="$(kargo get project "${PROJECT}" 2>&1)"; then echo present
  elif grep -qiE 'not.?found' <<<"${out}"; then echo gone
  else echo "  kargo get project failed: ${out}" >&2; echo error; fi
}
state="$(project_state)"
[[ "${state}" != error ]] || exit 1
if [[ "${state}" == present ]]; then
  kargo delete project "${PROJECT}" >/dev/null
  for _ in $(seq 1 60); do
    state="$(project_state)"; [[ "${state}" == present ]] || break; sleep 5
  done
  if [[ "${state}" != gone ]]; then
    echo "  still terminating after 5 min; leaving sf-hub and the clusters in place." >&2
    echo "  Check the Kargo UI, then re-run." >&2
    exit 1
  fi
fi
echo "  gone (with it, the signing and verify credentials)"
kargo delete -f "${DIR}/manifests/kargo-airgap-step.yaml" >/dev/null 2>&1 && echo "  custom step saas-fleet-airgap-release deleted"
akuity kargo agent delete "${KG[@]}" "${SHARD}" >/dev/null 2>&1 && echo "  agent ${SHARD} deleted"

echo "== Argo CD: ApplicationSet, apps, project, chart repository"
argo appset delete "${PROJECT}" -y >/dev/null 2>&1 && echo "  ApplicationSet deleted"
# Leftovers (apps the ApplicationSet no longer owned). Never cascade: the
# clusters are deleted below anyway, and cascading waits on unreachable sites.
mapfile -t apps < <(argo app list -p "${PROJECT}" -o name 2>/dev/null)
for app in "${apps[@]}"; do argo app delete "${app}" --cascade=false -y >/dev/null 2>&1; done
for _ in $(seq 1 40); do [[ -z "$(argo app list -p "${PROJECT}" -o name 2>/dev/null)" ]] && break; sleep 3; done
echo "  apps left in ${PROJECT}: $(argo app list -p "${PROJECT}" -o name 2>/dev/null | wc -l | tr -d ' ')"
argo repo rm "${CHART_REPO#oci://}" >/dev/null 2>&1 && echo "  repository ${CHART_REPO#oci://} removed"
argo proj delete "${PROJECT}" >/dev/null 2>&1 && echo "  AppProject deleted" \
  || echo "  AppProject ${PROJECT} not deleted (missing or no RBAC); harmless, setup re-applies it"

echo "== Clusters (sf-* only)"
mapfile -t registered < <(akuity argocd cluster list "${CD[@]}" -o json 2>/dev/null | jq -r '.[].name | select(startswith("sf-"))')
for name in "${registered[@]}"; do
  akuity argocd cluster delete "${CD[@]}" "${name}" >/dev/null 2>&1 && echo "  ${name}: deregistered"
done
mapfile -t local_clusters < <(kind get clusters 2>/dev/null | grep '^sf-')
for name in "${local_clusters[@]}"; do kind delete cluster --name "${name}" >/dev/null 2>&1 && echo "  ${name}: kind cluster deleted"; done

echo "== Registries and the site workstation"
docker rm -f "${AIRGAP_ADMIN}" >/dev/null 2>&1 && echo "  ${AIRGAP_ADMIN} removed"
docker rm -f "${AIRGAP_REGISTRY}" >/dev/null 2>&1 && echo "  ${AIRGAP_REGISTRY} removed"
docker rmi "${WORKSTATION_IMAGE}" "${RELEASE_TOOLS_IMAGE}" >/dev/null 2>&1 && echo "  images ${WORKSTATION_IMAGE}, ${RELEASE_TOOLS_IMAGE} removed"
if [[ "${1:-}" == --registry ]]; then
  docker rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 && echo "  ${REGISTRY_NAME} removed"
else
  echo "  ${REGISTRY_NAME} kept (--registry removes it)"
fi
if [[ "${1:-}" == --registry ]]; then
  rm -rf "${DIR}/out"
else   # the key that signed the releases kept in sf-registry stays with them
  find "${DIR}/out" -mindepth 1 -maxdepth 1 ! -name keys -exec rm -rf {} + 2>/dev/null
fi
echo "Teardown done."
