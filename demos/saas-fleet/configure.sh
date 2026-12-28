#!/usr/bin/env bash
# Write config.env for your own Akuity org, Argo CD and Kargo instances and
# Git fork. Looks up the instance hostnames and id in Akuity, so log in first
# (make login ONLY=akuity). Then: make login, make preflight, make setup.
#   make config AKUITY_ORG=my-org ARGOCD_INSTANCE=my-cd KARGO_INSTANCE=my-kargo
#   (REPO_URL and GIT_BRANCH default to this checkout's origin and branch)
# Refuses to overwrite an existing config.env unless FORCE=1.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${SAAS_FLEET_CONFIG:-${DIR}/config.env}"
if [[ -f "${OUT}" && "${FORCE:-}" != 1 ]]; then
  echo "${OUT} exists; FORCE=1 to replace it" >&2; exit 1
fi
for v in AKUITY_ORG ARGOCD_INSTANCE KARGO_INSTANCE; do
  [[ -n "${!v:-}" ]] || { echo "set ${v} (make config AKUITY_ORG=... ARGOCD_INSTANCE=... KARGO_INSTANCE=...)" >&2; exit 2; }
done
REPO_URL="${REPO_URL:-$(git -C "${DIR}" remote get-url origin)}"
GIT_BRANCH="${GIT_BRANCH:-$(git -C "${DIR}" rev-parse --abbrev-ref HEAD)}"
AKUITY_SERVER="${AKUITY_SERVER:-https://akuity.cloud}"
# lib.sh keeps the values set above and normalizes REPO_URL (https, no
# credentials). It skips config.env here: we are about to write it.
SAAS_FLEET_CONFIG=/dev/null
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

cd_json="$(akuity argocd instance get "${ARGOCD_INSTANCE}" --organization-name "${AKUITY_ORG}" \
  --server "${AKUITY_SERVER}" -o json)" \
  || { echo "Argo CD instance ${ARGOCD_INSTANCE} not found in ${AKUITY_ORG} (logged in? make login ONLY=akuity)" >&2; exit 1; }
kg_json="$(akuity kargo instance get "${KARGO_INSTANCE}" --organization-name "${AKUITY_ORG}" \
  --server "${AKUITY_SERVER}" -o json)" \
  || { echo "Kargo instance ${KARGO_INSTANCE} not found in ${AKUITY_ORG}" >&2; exit 1; }
cd_host="$(jq -r '.hostname // empty' <<<"${cd_json}")"
cd_id="$(jq -r '.id // empty' <<<"${cd_json}")"
kg_host="$(jq -r '.hostname // empty' <<<"${kg_json}")"
[[ -n "${cd_host}" && -n "${cd_id}" && -n "${kg_host}" ]] || { echo "could not read instance hostnames from Akuity" >&2; exit 1; }

cat >"${OUT}" <<EOF
# saas-fleet settings, written by make config on $(date +%F). Gitignored.
# The environment and make variables override these. Holds no secrets.
AKUITY_SERVER=${AKUITY_SERVER}
AKUITY_ORG=${AKUITY_ORG}
ARGOCD_INSTANCE=${ARGOCD_INSTANCE}
ARGOCD_INSTANCE_ID=${cd_id}
ARGOCD_SERVER=${cd_host}
KARGO_INSTANCE=${KARGO_INSTANCE}
KARGO_API=https://${kg_host}
REPO_URL=${REPO_URL}
GIT_BRANCH=${GIT_BRANCH}
EOF
echo "wrote ${OUT}:"; sed 's/^/  /' "${OUT}"
echo "next: make login, then make preflight"
