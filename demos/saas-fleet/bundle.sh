#!/usr/bin/env bash
# Connected side (the vendor's export): build the release bundle for Hooli.
#   ./bundle.sh 0.6.0   -> out/bundle-0.6.0.tar
# Ships exactly what Kargo approved: airgap/hooli as committed on the branch,
# which must be at <version> (promote byoc-airgap first). The chart is packaged
# with saas-bootstrap vendored in, as saas-airgap-hooli:<version>, and the
# tarball holds it plus every image it renders, in an OCI layout, with
# index.txt (layout tag -> repository:tag in the site registry).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"; OUT="${DIR}/out"; mkdir -p "${OUT}"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
V="${1:?release version, e.g. 0.6.0}"
REPO="$(git -C "${DIR}" rev-parse --show-toplevel)"; REF="origin/${GIT_BRANCH}"
PLAT="linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
STAGE="localhost:${REGISTRY_HOST_PORT}/airgap-staging"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT

git -C "${REPO}" fetch -q origin "${GIT_BRANCH}"
git -C "${REPO}" archive "${REF}" demos/saas-fleet/airgap/hooli | tar -x -C "${W}"
C="${W}/demos/saas-fleet/airgap/hooli"
approved="$(yq -r '.version' "${C}/Chart.yaml")"
[[ "${approved}" == "${V}" ]] || {
  echo "byoc-airgap is at ${approved} on ${REF}, not ${V}: promote it in Kargo first." >&2; exit 1; }
dep="$(yq -r '.dependencies[0].version' "${C}/Chart.yaml")"

# Vendor saas-bootstrap and fold the release values into the chart's values
# (the site has no Git, so everything travels inside the chart).
mkdir -p "${C}/charts"
helm pull "${CHART_PUSH_REPO}/saas-bootstrap" --version "${dep}" --plain-http -d "${C}/charts" >/dev/null
yq eval-all '. as $f ireduce ({}; . * $f)' "${C}/release-values.yaml" "${C}/values.yaml" > "${W}/values.yaml"
mv "${W}/values.yaml" "${C}/values.yaml"; rm "${C}/release-values.yaml"
helm package "${C}" -d "${W}/pkg" >/dev/null
TGZ="${W}/pkg/saas-airgap-hooli-${V}.tgz"
helm push --plain-http "${TGZ}" "oci://${STAGE}/charts" >/dev/null 2>&1

L="${W}/bundle/layout"; mkdir -p "${L}"; : > "${W}/bundle/index.txt"; n=0
add() {  # add <source ref> <dest repo:tag> [oras cp flags...]
  local src="$1" dst="$2"; shift 2; n=$((n + 1))
  oras cp "$@" "${src}" --to-oci-layout "${L}:item${n}" >/dev/null
  echo "item${n} ${dst}" >> "${W}/bundle/index.txt"
}
# Listed first so a helm or yq failure stops the script (a process
# substitution would hide it and ship a bundle without images).
imgs="$(helm template saas "${TGZ}" | yq -N '.. | select(has("image")) | .image' | sort -u)"
[[ -n "${imgs}" ]] || { echo "no images found in saas-airgap-hooli ${V}" >&2; exit 1; }
while read -r img; do
  add "${img}" "${img#docker.io/}" --platform "${PLAT}"   # the site registry mirrors docker.io at its root
done <<<"${imgs}"
add "${STAGE}/charts/saas-airgap-hooli:${V}" "charts/saas-airgap-hooli:${V}" --from-plain-http
tar -C "${W}" -cf "${OUT}/bundle-${V}.tar" bundle
echo "out/bundle-${V}.tar: ${n} artifacts, $(du -h "${OUT}/bundle-${V}.tar" | cut -f1) (saas-bootstrap ${dep})"
sed 's/^/  /' "${W}/bundle/index.txt"
