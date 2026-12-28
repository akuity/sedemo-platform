#!/usr/bin/env bash
# airgap-release.sh <site chart dir> <release repo> <chart repo>
# Run by the Kargo custom step saas-fleet-airgap-release during a byoc-airgap
# promotion, after the version is pinned and before the commit:
#   1. package the site chart with saas-bootstrap vendored in and the release
#      values folded into its values (the site has no Git),
#   2. push the chart and copy every image it renders into the release repo,
#   3. cosign-sign each one by digest with the vendor key (COSIGN_KEY holds
#      the PEM, COSIGN_PASSWORD its password),
#   4. push and sign index:<version>, the release's contents by digest.
# Any failure fails the promotion, so nothing is approved unsigned.
# shellcheck source=rt-lib.sh
source /usr/local/lib/rt-lib.sh
C="${1:?site chart dir}"; REL="${2:?release repo, e.g. sf-registry:5000/airgap}"; CHARTS="${3:?chart repo}"
: "${COSIGN_KEY:?vendor signing key}"; export COSIGN_PASSWORD="${COSIGN_PASSWORD:-}"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
cp -R "${C}" "${W}/site"; C="${W}/site"   # never touch the promotion's checkout
V="$(yq -r '.version' "${C}/Chart.yaml")"; dep="$(yq -r '.dependencies[0].version' "${C}/Chart.yaml")"
name="$(yq -r '.name' "${C}/Chart.yaml")"

mkdir -p "${C}/charts"
quiet helm pull "${CHARTS}/saas-bootstrap" --version "${dep}" --plain-http -d "${C}/charts"
yq eval-all '. as $f ireduce ({}; . * $f)' "${C}/release-values.yaml" "${C}/values.yaml" > "${W}/values.yaml"
mv "${W}/values.yaml" "${C}/values.yaml"; rm -f "${C}/release-values.yaml"
quiet helm package "${C}" -d "${W}/pkg"
TGZ="${W}/pkg/${name}-${V}.tgz"
quiet helm push --plain-http "${TGZ}" "oci://${REL}/charts"

: > "${W}/index.txt"
sign_into "${REL}" "charts/${name}:${V}" "${W}/index.txt"
# Listed first so a helm or yq failure stops the script.
imgs="$(helm template saas "${TGZ}" | yq -N '.. | select(has("image")) | .image' | sort -u)"
[[ -n "${imgs}" ]] || { echo "no images in ${name} ${V}" >&2; exit 1; }
while read -r img; do
  dst="$(site_path "${img}")"
  quiet oras cp --platform "${PLAT}" "${img}" --to-plain-http "${REL}/${dst}"
  sign_into "${REL}" "${dst}" "${W}/index.txt"
done <<<"${imgs}"
push_index "${REL}" "index:${V}" "${W}/index.txt"
n="$(wc -l < "${W}/index.txt" | tr -d ' ')"
echo "release ${V}: ${n} artifacts signed, index ${REL}/index:${V} (saas-bootstrap ${dep})"
printf 'version=%s\nartifacts=%s\nindex=%s\n' "${V}" "${n}" "${REL}/index:${V}" > "${KARGO_OUTPUT:-/dev/null}"
