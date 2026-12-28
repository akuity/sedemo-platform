#!/usr/bin/env bash
# Checks for the air-gapped customer (Task 10).
#   test/airgap-checks.sh offline            the site and its workstation reach only
#                                            each other and the site registry
#   test/airgap-checks.sh release <version>  the release reached the site, signed,
#                                            through the workstation only; still offline
set -uo pipefail
T="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib.sh
source "${T}/../lib.sh"
# shellcheck source=checks.sh
source "${T}/checks.sh"
S="${AIRGAP_SITE}"; k() { kubectl --context "$(kctx "${S}")" "$@"; }
fail=0

reach() {  # reach <url>: HTTP code from inside the site, or UNREACHABLE
  local code
  code=$(k exec netcheck -- curl -s -o /dev/null -m 4 -w '%{http_code}' "$1" 2>/dev/null)
  [[ "${code}" =~ ^[1-5][0-9][0-9]$ ]] && echo "reachable" || echo "UNREACHABLE"
}
# from <container> <url>: reachable or UNREACHABLE, from a container's shell
from() { docker exec "$1" curl -s -o /dev/null -m 4 "$2" 2>/dev/null && echo reachable || echo UNREACHABLE; }
offline() {
  local node; node="$(knode "${S}")"
  assert_eq "cluster ${S} exists" yes "$(grep -qx "${S}" <<<"$(kind get clusters 2>/dev/null)" && echo yes)" || return 1
  assert_eq "outage rules on (site)" yes "$(grep -q AIR-GAPPED <<<"$(site_outage "${node}" status)" && echo yes)" || fail=1
  assert_eq "outage rules on (workstation)" yes "$(grep -q AIR-GAPPED <<<"$(site_outage "${AIRGAP_ADMIN}" status)" && echo yes)" || fail=1
  assert_eq "ghcr.io from the site" UNREACHABLE "$(reach https://ghcr.io)" || fail=1
  local host; host="$(agent_host)" || return 1
  assert_eq "Akuity agent server from the site" UNREACHABLE "$(reach "https://${host}")" || fail=1
  assert_eq "site registry from the site" reachable "$(reach "http://${AIRGAP_REGISTRY}:5000/v2/")" || fail=1
  assert_eq "vendor registry from the site" UNREACHABLE "$(from "${node}" "http://${REGISTRY_NAME}:5000/v2/")" || fail=1
  assert_eq "ghcr.io from the workstation" UNREACHABLE "$(from "${AIRGAP_ADMIN}" https://ghcr.io)" || fail=1
  assert_eq "vendor registry from the workstation" UNREACHABLE "$(from "${AIRGAP_ADMIN}" "http://${REGISTRY_NAME}:5000/v2/")" || fail=1
  assert_eq "site registry from the workstation" reachable "$(from "${AIRGAP_ADMIN}" "http://${AIRGAP_REGISTRY}:5000/v2/")" || fail=1
  assert_eq "site registry has no laptop port" "" "$(docker port "${AIRGAP_REGISTRY}" 2>/dev/null)" || fail=1
}
release() {
  local v="$1" s="" i
  for i in $(seq 1 48); do   # 4 min
    s=$(k -n akuity get applications.argoproj.io saas-airgap-hooli -o json 2>/dev/null \
      | jq -r '"\(.status.sync.status)/\(.status.health.status)/\(.status.sync.revision)"')
    [[ "${s}" == "Synced/Healthy/${v}" ]] && break; sleep 5
  done
  echo "  after $((i * 5))s"
  assert_eq "root Application Synced/Healthy at ${v}" "Synced/Healthy/${v}" "${s}" || fail=1
  assert_eq "saas-info CHART_VERSION" "${v}" "$(k -n saas-fleet get cm saas-info -o jsonpath='{.data.CHART_VERSION}' 2>/dev/null)" || fail=1
  assert_eq "saas-info TENANT" hooli "$(k -n saas-fleet get cm saas-info -o jsonpath='{.data.TENANT}' 2>/dev/null)" || fail=1
  assert_eq "saas-info TIER" byoc-airgap "$(k -n saas-fleet get cm saas-info -o jsonpath='{.data.TIER}' 2>/dev/null)" || fail=1
  local logs ws writers
  logs="$(docker logs "${AIRGAP_REGISTRY}" 2>&1)"
  assert_eq "pulled from the site registry" yes \
    "$(grep -q 'GET /v2/argoproj/rollouts-demo/manifests' <<<"${logs}" && echo yes)" || fail=1
  # Every write to the site registry came from the workstation (access log:
  # client address first, then the request).
  ws="$(kind_ip "${AIRGAP_ADMIN}" 4)"
  writers="$(grep -E '"(PUT|POST|PATCH) /v2/' <<<"${logs}" | awk '{print $1}' | sort -u | paste -sd' ' -)"
  assert_eq "registry writes only from the workstation (${ws})" "${ws}" "${writers}" || fail=1
  # The chart the site runs carries the vendor's signature, checked with the
  # key the site pinned.
  assert_eq "chart ${v} signed by the pinned vendor key" yes "$(admin cosign verify --key /etc/vendor/vendor.pub \
    --rekor-threshold=0 --allow-http-registry --allow-insecure-registry \
    "${AIRGAP_REGISTRY}:5000/charts/saas-airgap-hooli:${v}" >/dev/null 2>&1 && echo yes)" || fail=1
  offline
}

case "${1:-}" in
  offline) offline || fail=1 ;;
  release) release "${2:?version}" ;;
  *) echo "usage: $0 offline | release <version>" >&2; exit 2 ;;
esac
exit "${fail}"
