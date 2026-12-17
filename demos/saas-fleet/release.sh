#!/usr/bin/env bash
# Package and push one version of the bootstrap chart: the stand-in for
# publishing a product release.
#   ./release.sh <version>          a good release
#   ./release.sh <version> --bad    api never becomes Ready (health check fails)
#   ./release.sh <version> --errors api is Ready but most requests return 500
#                                   (only the error-rate check catches it)
# Needs: the sf-registry container (00-setup.sh starts it).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

version="${1:?usage: release.sh <version> [--bad|--errors]}"
bad="${2:-}"
work="$(mktemp -d)"; trap 'rm -rf "${work}"' EXIT

cp -R "${DIR}/charts/." "${work}/"
yq -i ".version = \"${version}\"" "${work}/saas-bootstrap/Chart.yaml"
# The release picks the image, so each version looks different on screen:
# 0.1.x blue, 0.2.x green, 0.3.x yellow, 0.4.x purple, 0.5.x orange
# (rollouts-demo tags).
minor="$(cut -d. -f2 <<<"${version}")"
case "${minor}" in 1) color=blue ;; 2) color=green ;; 3) color=yellow ;; 4) color=purple ;; 5) color=orange ;; *) color=blue ;; esac
for s in api worker web; do
  yq -i ".${s}.image.tag = \"${color}\"" "${work}/saas-bootstrap/values.yaml"
done
if [[ "${bad}" == "--bad" ]]; then
  # Only in this packaged version: the api readiness probe can never pass.
  yq -i '.api.readinessPath = "/not-there"' "${work}/saas-bootstrap/values.yaml"
elif [[ "${bad}" == "--errors" ]]; then
  # rollouts-demo bad-red: / answers 200 (so Ready), /color mostly 500.
  yq -i '.api.image.tag = "bad-red"' "${work}/saas-bootstrap/values.yaml"
elif [[ -n "${bad}" ]]; then
  echo "unknown option ${bad}" >&2; exit 2
fi
# Child charts are local file:// dependencies, vendored into the package.
if yq -e '.dependencies' "${work}/saas-bootstrap/Chart.yaml" >/dev/null 2>&1; then
  helm dependency update "${work}/saas-bootstrap" >/dev/null
fi
helm package "${work}/saas-bootstrap" -d "${work}" >/dev/null
helm push --plain-http "${work}/saas-bootstrap-${version}.tgz" "${CHART_PUSH_REPO}" 2>&1 \
  | awk '/Pushed|Digest/'
# Kargo's Warehouse polls every minute but took about 3 min to list a new
# chart in rehearsal; ask it to look now (needs kargo login; harmless without).
kargo refresh warehouse bootstrap --project "${PROJECT}" >/dev/null 2>&1 \
  && echo "Kargo Warehouse refreshed" || true
