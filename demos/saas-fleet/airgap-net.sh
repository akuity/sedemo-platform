#!/usr/bin/env bash
# Air gap for the Hooli site: ./airgap-net.sh airgap|restore|status
# Two machines are inside the gap: the site cluster's node and the admin
# workstation. Each reaches only the other and the site registry (plus its own
# DNS); nothing else, the vendor's registry and the internet included.
# The rules live in the containers and a laptop reboot clears them: re-run
# `./airgap-net.sh airgap` first thing after any restart.
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
mode="${1:-status}"; node="$(knode "${AIRGAP_SITE}")"
if docker inspect "${AIRGAP_ADMIN}" >/dev/null 2>&1; then
  site_outage "${node}" "${mode}" "${AIRGAP_REGISTRY}" "${AIRGAP_ADMIN}"
  site_outage "${AIRGAP_ADMIN}" "${mode}" "${AIRGAP_REGISTRY}" "${node}"
else
  site_outage "${node}" "${mode}" "${AIRGAP_REGISTRY}"
  echo "${AIRGAP_ADMIN}: not created yet (airgap-setup.sh)"
fi
