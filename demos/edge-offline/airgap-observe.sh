#!/usr/bin/env bash
# What is an air-gapped test site doing right now? Network state, agent pods,
# CRDs, local Application copies and their status, the workload, and recent
# controller errors. Works while the site is offline (kubectl only).
set -uo pipefail
SITE="${1:?edge-airgap|edge-commissioned}"
# shellcheck source=lib.sh
source "$(cd "$(dirname "$0")" && pwd)/lib.sh"
k() { kubectl --context "$(kctx "${SITE}")" --request-timeout=8s "$@"; }
echo "== ${SITE} at $(date +%H:%M:%S)"
"$(cd "$(dirname "$0")" && pwd)/outage.sh" "${SITE}" status | head -1
echo "-- agent pods"; k -n akuity get pods --no-headers 2>&1 | awk '{printf "  %-55s %s %s restarts=%s\n", $1, $2, $3, $4}'
echo "-- CRDs"; k get crd applications.argoproj.io appprojects.argoproj.io --no-headers 2>&1 | awk '{print "  "$1}'
echo "-- local AppProjects"; k -n akuity get appprojects.argoproj.io --no-headers 2>&1 | awk '{print "  "$1}' | head -5
echo "-- local Applications"; k -n akuity get applications.argoproj.io -o json 2>/dev/null \
  | jq -r '.items[] | "  \(.metadata.name)  sync=\(.status.sync.status // "-")  health=\(.status.health.status // "-")  rev=\(.status.sync.revision // "-" | .[0:8])  reconciledAt=\(.status.reconciledAt // "-")"'
echo "-- config the site has"; for o in cm/argocd-cm cm/argocd-rbac-cm secret/argocd-secret; do
  k -n akuity get "$o" >/dev/null 2>&1 && echo "  $o present" || echo "  $o MISSING"; done
echo "-- workload"; k -n edge-app get deploy,cm -o wide --no-headers 2>&1 | awk '{print "  "$1, $2, $3}'
echo "-- controller errors (last 5 min)"; k -n akuity logs deploy/argocd-application-controller --all-containers --since=5m 2>&1 \
  | grep -iE 'level=(error|fatal)|"level":"(error|fatal)"|panic' | sed -E 's/^(.{220}).*/\1.../' | tail -6 | sed 's/^/  /'
