#!/usr/bin/env bash
# Air gap for sf-airgap-hooli: ./airgap-net.sh airgap|restore|status
# The rules live in the node container and a laptop reboot clears them:
# re-run `./airgap-net.sh airgap` first thing after any restart.
set -euo pipefail
# shellcheck source=lib.sh
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
site_outage "${AIRGAP_SITE}" "${1:-status}"
