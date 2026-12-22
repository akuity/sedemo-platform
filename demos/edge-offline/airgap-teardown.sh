#!/usr/bin/env bash
# Remove the air-gapped first-boot test: its Argo CD app, project and cluster
# records on se-demo-iac, and the two kind clusters.
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
for site in edge-commissioned edge-airgap; do "${DIR}/outage.sh" "${site}" restore >/dev/null 2>&1; done
argocd --argocd-context "${ARGOCD_CONTEXT}" app delete commissioned-local --yes --wait --cascade=false 2>/dev/null
argocd --argocd-context "${ARGOCD_CONTEXT}" proj delete airgap-test 2>/dev/null
for site in edge-commissioned edge-airgap; do
  akuity argocd cluster delete "${CD[@]}" "${site}"
  kind delete cluster --name "${site}"
done
docker rm -f edge-airgap-registry >/dev/null 2>&1 || true
