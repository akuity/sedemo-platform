#!/usr/bin/env bash
# Manual rollback: promote the last Freight that passed verification in a
# Stage (other than what it runs now) back into it. Automatic rollback
# normally does this; this is the on-screen fallback.
#   ./rollback.sh <stage>
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

stage="${1:?usage: rollback.sh <stage>}"
freight="$(kargo get stage "${stage}" --project "${PROJECT}" -o json | jq -r '
  .status.freightHistory as $h
  | ($h[0].items | to_entries[0].value.name) as $cur
  | [ $h[1:][]
      | select(any(.verificationHistory[]?; .phase == "Successful"))
      | .items | to_entries[0].value.name
      | select(. != $cur) ][0] // empty')"
[[ -n "${freight}" ]] || { echo "no earlier verified Freight in ${stage}" >&2; exit 1; }
echo "  rolling ${stage} back to ${freight:0:7}"
kargo promote --project "${PROJECT}" --freight "${freight}" --stage "${stage}"
