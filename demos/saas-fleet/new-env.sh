#!/usr/bin/env bash
# Add a customer environment, live: a new cluster lands on whatever its tier
# runs now. Nothing is written per environment except the cluster's labels
# (and an optional envs/<cluster>.yaml); the ApplicationSet does the rest.
#   ./new-env.sh <cluster> <tier> <tenant>
#   ./new-env.sh --delete <cluster>       remove it again (cluster + registration)
# Prints elapsed seconds per phase.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

usage() { echo "usage: new-env.sh <cluster> <tier> <tenant> | --delete <cluster>" >&2; exit 2; }

if [[ "${1:-}" == --delete ]]; then
  name="${2:-}"; [[ -n "${name}" ]] || usage
  # Order matters: drop the labels so the ApplicationSet deletes the app while
  # the cluster is still registered (its cleanup needs the destination), then
  # deregister, then delete the cluster.
  if akuity argocd cluster get "${CD[@]}" "${name}" >/dev/null 2>&1; then
    # --upsert keeps labels it is not given; --label '' clears them.
    retry 3 akuity argocd cluster create "${name}" "${CD[@]}" --upsert --label '' >/dev/null
    for _ in $(seq 1 60); do argo app get "saas-fleet-${name}" >/dev/null 2>&1 || break; sleep 5; done
    if argo app get "saas-fleet-${name}" >/dev/null 2>&1; then
      echo "  saas-fleet-${name} still exists after 5 min; deregistering anyway" >&2
    fi
    retry 3 akuity argocd cluster delete "${CD[@]}" "${name}" >/dev/null
  fi
  kind delete cluster --name "${name}" >/dev/null 2>&1 || true
  echo "  ${name}: deregistered and deleted"
  exit 0
fi

name="${1:-}"; tier="${2:-}"; tenant="${3:-}"
[[ -n "${name}" && -n "${tier}" && -n "${tenant}" ]] || usage
[[ -d "${DIR}/tiers/${tier}" ]] || { echo "unknown tier ${tier} (see tiers/)" >&2; exit 2; }
[[ "${name}" =~ ^[a-z0-9-]+$ ]] || { echo "cluster name must be lowercase letters, digits and dashes" >&2; exit 2; }

t0=${SECONDS}; last=${t0}
phase() { echo "  [$((SECONDS - last))s, total $((SECONDS - t0))s] $1"; last=${SECONDS}; }

echo "== New environment ${name}: tier ${tier}, tenant ${tenant}"
grep -qx "${name}" <<<"$(kind get clusters 2>/dev/null)" \
  || kind create cluster --name "${name}" --wait 120s >/dev/null 2>&1
phase "cluster up"
retry 3 akuity argocd cluster create "${name}" "${CD[@]}" --upsert >/dev/null
retry 3 apply_agent "${name}"
phase "registered, agent manifests applied"
wait_healthy "argocd agent ${name}" akuity argocd cluster get "${CD[@]}" "${name}"
phase "agent healthy"
if [[ "${tier}" == byoc-egress ]]; then "${DIR}/byoc-firewall.sh" "${name}" on | sed 's/^/  /'; fi
# The labels are the whole change: they put the cluster in the fleet.
retry 3 akuity argocd cluster create "${name}" "${CD[@]}" --upsert \
  --label "saas-fleet/tier=${tier}" --label "saas-fleet/tenant=${tenant}" \
  --label "saas-fleet/region=local" >/dev/null
phase "labelled saas-fleet/tier=${tier} saas-fleet/tenant=${tenant}"
app="saas-fleet-${name}"
for _ in $(seq 1 60); do argo app get "${app}" >/dev/null 2>&1 && break; sleep 5; done
argo app get "${app}" >/dev/null 2>&1 || { echo "  ApplicationSet did not create ${app} in 5 min" >&2; exit 1; }
phase "ApplicationSet created ${app}"
argo app wait "${app}" --sync --health --timeout 300 >/dev/null
phase "${app} Synced and Healthy"
version="$(kubectl --context "$(kctx "${name}")" -n saas-fleet get cm saas-info -o jsonpath='{.data.CHART_VERSION}')"
echo "Done in $((SECONDS - t0))s: ${name} runs saas-bootstrap ${version}, the version tier ${tier} runs now."
