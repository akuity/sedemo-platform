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

# OCI tags can be overwritten. Re-pushing a version a tier already runs would
# swap its content without Kargo seeing new Freight (nothing verified, nothing
# rolled back), so refuse unless FORCE=1.
existing="$(curl -sf "http://localhost:${REGISTRY_HOST_PORT}/v2/saas-fleet/saas-bootstrap/tags/list" \
  | jq -r '.tags[]?' || true)"
if grep -qx "${version}" <<<"${existing}" && [[ "${FORCE:-}" != 1 ]]; then
  echo "saas-bootstrap ${version} is already published; pick the next version" >&2
  echo "(newest: $(sort -V <<<"${existing}" | tail -1)), or FORCE=1 to overwrite." >&2
  exit 1
fi

work="$(mktemp -d)"; trap 'rm -rf "${work}"' EXIT
cp -R "${DIR}/charts/." "${work}/"
yq -i ".version = \"${version}\"" "${work}/saas-bootstrap/Chart.yaml"
# The release picks the image (rollouts-demo tags), so each minor version
# looks different on screen from the one before it: the colour cycles with
# the minor version (0.11.x green, 0.12.x yellow, 0.13.x purple, 0.14.x
# orange, 0.15.x blue, ...). Patch releases (the bad one and its fix) keep it.
minor="$(cut -d. -f2 <<<"${version}")"
colors=(blue green yellow purple orange)
color="${colors[$((minor % 5))]}"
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
