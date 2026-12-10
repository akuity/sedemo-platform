#!/usr/bin/env bash
# Resume the release train after an automatic rollback.
# A rollback leaves an auto-promotion hold on the Stage, so later Freight
# does not flow on its own. This promotes the Freight auto-promotion would
# pick (the newest) into the Stage; on success Kargo clears the hold.
# Publish the fixed release first, or the newest Freight is the bad one.
#   ./resume.sh [stage]       default: internal
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

stage="${1:-internal}"
held="$(kargo get stage "${stage}" --project "${PROJECT}" -o json \
  | jq -r '.status.effectiveAutoPromotionHolds // {} | length')"
[[ "${held}" != "0" ]] || echo "  ${stage}: no auto-promotion hold (promoting anyway)"
kargo refresh warehouse bootstrap --project "${PROJECT}" >/dev/null
kargo promote --project "${PROJECT}" --warehouse bootstrap --stage "${stage}"
