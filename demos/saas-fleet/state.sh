#!/usr/bin/env bash
# One line per saas-fleet environment: tier, tenant, the chart version the
# cluster is really running (saas-info ConfigMap), Argo CD sync and health,
# and the Akuity agent version.
#   ./state.sh            table with a header
#   ./state.sh --brief    the same lines, no header
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
[[ "${1:-}" == --brief ]] || printf '%-16s %-14s %-8s %-8s %-9s %-9s %s\n' CLUSTER TIER TENANT CHART SYNC HEALTH AGENT
argo app list -p "${PROJECT}" -o json 2>/dev/null \
  | jq -r '.[] | [.spec.destination.name, (.metadata.labels["saas-fleet/tier"] // "-"), (.metadata.labels["saas-fleet/tenant"] // "-"), (.status.sync.status // "-"), (.status.health.status // "-")] | @tsv' \
  | sort | while IFS=$'\t' read -r cluster tier tenant sync health; do
      chart=$(kubectl --context "$(kctx "${cluster}")" --request-timeout=5s -n saas-fleet get cm saas-info \
        -o jsonpath='{.data.CHART_VERSION}' 2>/dev/null || true)
      agent=$(akuity argocd cluster get "${CD[@]}" "${cluster}" -o json 2>/dev/null | jq -r '.agentState.version // "-"')
      printf '%-16s %-14s %-8s %-8s %-9s %-9s %s\n' "${cluster}" "${tier}" "${tenant}" "${chart:--}" "${sync}" "${health}" "${agent}"
    done
