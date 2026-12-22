#!/usr/bin/env bash
# Inside the site (the customer's transfer): load a carried-in bundle into the
# site registry, then ask the site's Argo CD to look now (a hard refresh of the
# root Application, from the same in-site import station).
#   ./import.sh out/bundle-0.6.0.tar              load + refresh: live in seconds
#   ./import.sh out/bundle-0.6.0.tar --no-refresh load only: picked up on the
#                                                 next poll, 3 to 6 min (poll
#                                                 plus the repo-server's cache)
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
TAR="${1:?bundle tarball}"; REG="localhost:${AIRGAP_REGISTRY_HOST_PORT}"
case "${2:-}" in ""|--no-refresh) ;; *) echo "usage: $0 <bundle.tar> [--no-refresh]" >&2; exit 2 ;; esac
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
tar -C "${W}" -xf "${TAR}"
while read -r item dst; do
  oras cp --from-oci-layout "${W}/bundle/layout:${item}" --to-plain-http "${REG}/${dst}" >/dev/null
  echo "  imported ${dst}"
done < "${W}/bundle/index.txt"
if [[ "${2:-}" != --no-refresh ]]; then
  kubectl --context "$(kctx "${AIRGAP_SITE}")" -n akuity annotate applications.argoproj.io saas-airgap-hooli \
    argocd.argoproj.io/refresh=hard --overwrite >/dev/null
  echo "  asked the site's Argo CD to refresh saas-airgap-hooli"
fi
