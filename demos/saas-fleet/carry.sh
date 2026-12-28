#!/usr/bin/env bash
# The walk into the data center: copy the drive (out/usb) onto the site's
# admin workstation at /media/usb, replacing whatever the last drive left.
# This is the only way anything reaches the site: the laptop has no route to
# the site registry, and the workstation and cluster none to the outside.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
[[ -f "${USB_DIR}/SHA256SUMS.sigstore.json" ]] || { echo "the drive is not sealed: ./usb.sh" >&2; exit 1; }
admin rm -rf /media/usb
docker cp -q "${USB_DIR}" "${AIRGAP_ADMIN}:/media/usb"
echo "  drive at ${AIRGAP_ADMIN}:/media/usb: $(admin sh -c 'wc -l < /media/usb/SHA256SUMS') files," \
  "releases: $(admin sh -c 'ls /media/usb/releases 2>/dev/null | sed "s/^bundle-//; s/\.tar$//" | sort -V | tr "\n" " "')"
