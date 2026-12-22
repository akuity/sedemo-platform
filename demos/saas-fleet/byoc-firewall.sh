#!/usr/bin/env bash
# Make a BYOC cluster egress-only: drop every new inbound connection to its
# node, keep everything it starts itself (the Akuity agent dials out to the
# platform; replies are ESTABLISHED). One exception: the Kubernetes API port,
# standing in for the customer's own admin access (and this laptop's kubectl).
#   ./byoc-firewall.sh <cluster> on|off|status
# Rules sit in the mangle table's PREROUTING (after conntrack, before
# kube-proxy's NAT), in a chain of their own, so kube-proxy and kindnet never
# rewrite them. They live in the node container: a container restart clears
# them (rerun `on`).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

cluster="${1:?usage: byoc-firewall.sh <cluster> on|off|status}"
mode="${2:?usage: byoc-firewall.sh <cluster> on|off|status}"
node="${cluster}-control-plane"
CHAIN=BYOC-EGRESS-ONLY
ipt() { docker exec "${node}" iptables -t mangle "$@"; }

off() {
  while ipt -C PREROUTING -i eth0 -j "${CHAIN}" 2>/dev/null; do
    ipt -D PREROUTING -i eth0 -j "${CHAIN}"
  done
  ipt -F "${CHAIN}" 2>/dev/null || true
  ipt -X "${CHAIN}" 2>/dev/null || true
}

case "${mode}" in
  on)
    off
    ipt -N "${CHAIN}"
    ipt -A "${CHAIN}" -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    ipt -A "${CHAIN}" -p tcp --dport 6443 -j RETURN      # customer's own API access
    ipt -A "${CHAIN}" -m conntrack --ctstate NEW,INVALID -j DROP
    ipt -I PREROUTING 1 -i eth0 -j "${CHAIN}"
    echo "${cluster}: egress-only (inbound dropped except the API server)"
    ;;
  off)
    off
    echo "${cluster}: inbound open"
    ;;
  status)
    if ipt -C PREROUTING -i eth0 -j "${CHAIN}" 2>/dev/null; then
      drops="$(ipt -L "${CHAIN}" -v -n -x | awk '/DROP/ {print $1}')"
      echo "${cluster}: egress-only (${drops:-0} inbound packets dropped)"
    else
      echo "${cluster}: inbound open"
    fi
    ;;
  *) echo "mode must be on, off or status" >&2; exit 2 ;;
esac
