#!/usr/bin/env bash
# Resume the release train after an automatic rollback.
# A rollback leaves an auto-promotion hold on the Stage, so later Freight
# does not flow on its own. This promotes the newest release into the Stage;
# on success Kargo clears the hold. Publish the fixed release first.
#   ./resume.sh [stage]       default: internal
# The Warehouse refresh is asynchronous: wait until Kargo has the newest chart
# in the registry, or the newest Freight is still the bad release.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

stage="${1:-internal}"
held="$(kargo get stage "${stage}" --project "${PROJECT}" -o json \
  | jq -r '.status.effectiveAutoPromotionHolds // {} | length')"
[[ "${held}" != "0" ]] || echo "  ${stage}: no auto-promotion hold (promoting anyway)"
newest="$(curl -s "http://localhost:${REGISTRY_HOST_PORT}/v2/saas-fleet/saas-bootstrap/tags/list" \
  | jq -r '.tags[]?' | sort -V | tail -1 || true)"
[[ -n "${newest}" ]] || { echo "cannot list saas-bootstrap versions in ${REGISTRY_NAME} (is it running?)" >&2; exit 1; }
kargo refresh warehouse bootstrap --project "${PROJECT}" >/dev/null
freight=""
for _ in $(seq 1 36); do   # 3 min
  freight="$(kargo get freight --project "${PROJECT}" -o json 2>/dev/null | jq -r --arg v "${newest}" \
    '[.. | objects | select(.kind == "Freight") | select([.charts[]?.version] | index($v))] | sort_by(.metadata.creationTimestamp) | last | .metadata.name // empty')"
  [[ -n "${freight}" ]] && break; sleep 5
done
[[ -n "${freight}" ]] || { echo "Kargo has not discovered saas-bootstrap ${newest} after 3 min" >&2; exit 1; }
echo "  promoting saas-bootstrap ${newest} into ${stage}"
kargo promote --project "${PROJECT}" --freight "${freight}" --stage "${stage}"
