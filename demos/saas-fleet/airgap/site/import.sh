#!/usr/bin/env bash
# Import one release from the drive, on the site's admin workstation:
#   /opt/vendor-site/import.sh 0.12.2 [--no-refresh]
# (the copy install.sh pinned, not the one on the drive)
# Verifies the drive against the pinned vendor key, imports the chart and its
# images (each signature checked before anything reaches the paths the cluster
# uses), then hard-refreshes the root Application so it picks the release up
# now (--no-refresh leaves it to the next poll, 3 to 6 min).
# shellcheck source=lib.sh
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
V="${1:?usage: import.sh <version> [--no-refresh]}"
case "${2:-}" in ""|--no-refresh) ;; *) echo "usage: import.sh <version> [--no-refresh]" >&2; exit 2 ;; esac

echo "== Drive"
verify_drive   # from here on, USB is the verified local copy
TAR="${USB}/releases/bundle-${V}.tar"
[[ -f "${TAR}" ]] || { echo "no release ${V} on the drive" >&2; exit 1; }
echo "== ${TAR##*/} into ${SITE_REGISTRY}"
W="${WORK}/extract"; mkdir -p "${W}"
tar -C "${W}" -xf "${TAR}"
import_layout "${W}/bundle/layout" "${W}/bundle/index.txt"
if [[ "${2:-}" != --no-refresh ]]; then
  kubectl -n akuity annotate applications.argoproj.io saas-airgap-hooli \
    argocd.argoproj.io/refresh=hard --overwrite >/dev/null
  echo "  asked the site's Argo CD to refresh saas-airgap-hooli"
fi
