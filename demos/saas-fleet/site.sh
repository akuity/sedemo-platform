#!/usr/bin/env bash
# Inside the air gap: run the site's own steps on its admin workstation.
#   ./site.sh install                 install (first time from the drive, pinning
#                                     the key; afterwards the pinned copy)
#   ./site.sh import <version> [--no-refresh]
#                                     import a release with the pinned scripts
#   ./site.sh shell                   a shell on the workstation
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
case "${1:-}" in
  # A FAT drive carries no exec bits, hence bash. Once installed, the pinned
  # install.sh runs, never the drive's.
  install) if admin test -f /opt/vendor-site/install.sh; then admin bash /opt/vendor-site/install.sh
           else admin bash /media/usb/install.sh; fi ;;
  import)  admin bash /opt/vendor-site/import.sh "${2:?version}" ${3:+"$3"} ;;
  shell)   docker exec -it "${AIRGAP_ADMIN}" bash ;;
  *) echo "usage: site.sh install | import <version> [--no-refresh] | shell" >&2; exit 2 ;;
esac
