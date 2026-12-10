#!/usr/bin/env bash
# Inside the site: load a carried-in bundle into the site registry. Nothing
# else: the site's root Application picks the new release up from there.
#   ./import.sh out/bundle-1.1.0.tar
set -euo pipefail
TAR="${1:?bundle tarball}"; REG="${REG:-localhost:5052}"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
tar -C "${W}" -xf "${TAR}"
while read -r item dst; do
  oras cp --from-oci-layout "${W}/bundle/layout:${item}" --to-plain-http "${REG}/${dst}" >/dev/null
  echo "  imported ${dst}"
done < "${W}/bundle/index.txt"
