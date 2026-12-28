#!/usr/bin/env bash
# Connected side: build the release bundle for one version, a single tarball
# holding an OCI image layout with every image and chart the release needs,
# plus index.txt (layout tag -> destination repository:tag in the site registry).
#   ./bundle.sh 1.1.0   -> out/bundle-1.1.0.tar
# Charts are staged through sf-registry (localhost:5001) because helm can only
# push to a registry; oras then copies everything into the layout.
set -euo pipefail
B="$(cd "$(dirname "$0")" && pwd)"; OUT="${B}/../out"; mkdir -p "${OUT}"
V="${1:?release version, e.g. 1.0.0}"; REL="${B}/releases/${V}.yaml"; [[ -f "${REL}" ]] || { echo "no ${REL}" >&2; exit 1; }
PLAT="linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
STAGE="localhost:5001/airgap-staging"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
L="${W}/bundle/layout"; mkdir -p "${L}"; : > "${W}/bundle/index.txt"
n=0
add() {  # add <source ref> <dest repo:tag> [oras cp flags...]
  local src="$1" dst="$2"; shift 2; n=$((n + 1))
  oras cp "$@" "${src}" --to-oci-layout "${L}:item${n}" >/dev/null
  echo "item${n} ${dst}" >> "${W}/bundle/index.txt"
}
while read -r img; do
  repo="${img#docker.io/}"   # the site registry mirrors docker.io at its root
  add "${img}" "${repo}" --platform "${PLAT}"
done < <(yq -r '.images[]' "${REL}")
cp -R "${B}/charts/." "${W}/charts/" 2>/dev/null || { mkdir -p "${W}/charts"; cp -R "${B}/charts/." "${W}/charts/"; }
yq -i ".version = \"${V}\"" "${W}/charts/fleet-release/Chart.yaml"
yq -i ".apps = load(\"${REL}\").apps" "${W}/charts/fleet-release/values.yaml"
for c in web worker fleet-release; do
  helm package "${W}/charts/${c}" -d "${W}/pkg" >/dev/null
done
for t in "${W}"/pkg/*.tgz; do
  base="$(basename "${t}" .tgz)"; c="${base%-*}"; cv="${base##*-}"
  helm push --plain-http "${t}" "oci://${STAGE}/charts" >/dev/null 2>&1
  add "${STAGE}/charts/${c}:${cv}" "charts/${c}:${cv}" --from-plain-http
done
tar -C "${W}" -cf "${OUT}/bundle-${V}.tar" bundle
echo "out/bundle-${V}.tar: $(wc -l < "${W}/bundle/index.txt" | tr -d ' ') artifacts, $(du -h "${OUT}/bundle-${V}.tar" | cut -f1)"
sed 's/^/  /' "${W}/bundle/index.txt"
