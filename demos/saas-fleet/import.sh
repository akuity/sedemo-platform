#!/usr/bin/env bash
# Inside the site (the customer's transfer): load a carried-in bundle into the
# site registry. Nothing else: the root Application picks the release up on
# its next poll (about 3 min), or at once after a local hard refresh.
#   ./import.sh out/bundle-0.6.0.tar
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
TAR="${1:?bundle tarball}"; REG="localhost:${AIRGAP_REGISTRY_HOST_PORT}"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
tar -C "${W}" -xf "${TAR}"
while read -r item dst; do
  oras cp --from-oci-layout "${W}/bundle/layout:${item}" --to-plain-http "${REG}/${dst}" >/dev/null
  echo "  imported ${dst}"
done < "${W}/bundle/index.txt"
