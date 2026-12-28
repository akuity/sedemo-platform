# shellcheck shell=bash
# shellcheck disable=SC2034 # variables here are used by the scripts that source this file
# Shared settings and helpers for the saas-fleet demo scripts.

# Clusters are kind on OrbStack. Pin the engine (kind only sees the active
# Docker context) and the host architecture (an inherited
# DOCKER_DEFAULT_PLATFORM=linux/amd64 on Apple Silicon pulls an emulated
# kindest/node that times out in kubeadm).
: "${DOCKER_CONTEXT:=orbstack}"; export DOCKER_CONTEXT
DOCKER_DEFAULT_PLATFORM="linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"; export DOCKER_DEFAULT_PLATFORM

SF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_URL="https://github.com/akuity/sedemo-platform"
: "${GIT_BRANCH:=feature/saas-fleet}"
# Chart registry: a registry:2 container on the kind network, standing in for
# a cloud registry (ECR). Each cluster's Akuity agent renders manifests
# in-cluster, so Argo CD reaches it by container name; the laptop pushes
# through the host port.
REGISTRY_NAME="sf-registry"
REGISTRY_HOST_PORT=5001
CHART_REPO="oci://${REGISTRY_NAME}:5000/saas-fleet"            # what clusters use
CHART_PUSH_REPO="oci://localhost:${REGISTRY_HOST_PORT}/saas-fleet"  # what the laptop pushes to
PROJECT="saas-fleet"
SHARD="sf-hub"            # self-hosted Kargo agent, runs on sf-internal-1
SHARD_CLUSTER="sf-internal-1"

CD=(--organization-name demo --instance-name se-demo-iac)
KG=(--organization-name demo --instance-name se-demo-iac-kargo)
: "${ARGOCD_CONTEXT:=argo.akpdemoapps.link}"
KARGO_API="https://kargo.akpdemoapps.link"

TIERS=(internal multi-tenant single-tenant byoc-egress)
# cluster -> "tier tenant"; the live environment (sf-st-initech) is added by new-env.sh.
declare -A FLEET=(
  [sf-internal-1]="internal shared"
  [sf-mt-shared-1]="multi-tenant shared"
  [sf-st-acme]="single-tenant acme"
  [sf-byoc-globex]="byoc-egress globex"
)

kctx() { echo "kind-$1"; }   # kube context of a cluster
argo() { argocd --argocd-context "${ARGOCD_CONTEXT}" "$@"; }

# retry <attempts> <command...>: re-run a command that can hit transient API errors.
retry() {
  local n="$1" i; shift
  for i in $(seq 1 "${n}"); do
    "$@" && return 0
    [[ "${i}" -lt "${n}" ]] && { echo "  retrying in 10s ($i/${n})" >&2; sleep 10; }
  done
  return 1
}

# wait_healthy <label> <command...>: poll a `... get -o json` command until
# healthStatus is HEALTHY (10 min max); exit non-zero otherwise.
wait_healthy() {
  local label="$1" h=""; shift
  for _ in $(seq 1 60); do
    h=$("$@" -o json 2>/dev/null | jq -r '.healthStatus.code // empty' || true)
    if [[ "${h}" == "STATUS_CODE_HEALTHY" ]]; then echo "  ${label}: healthy"; return 0; fi
    sleep 10
  done
  echo "  ${label}: not healthy after 10 min (last: ${h:-unknown})" >&2
  return 1
}

# require_kargo_demo: the kargo CLI config is shared across sessions; refuse to
# act if it points at another instance (projects would look "not found").
require_kargo_demo() {
  local addr
  addr=$(kargo config view 2>/dev/null | awk '/apiAddress/ {print $2}')
  if [[ "${addr}" != "${KARGO_API}" ]]; then
    echo "kargo CLI points at '${addr:-nothing}', not ${KARGO_API}." >&2
    echo "Run: kargo login ${KARGO_API} --sso" >&2
    return 1
  fi
  # The SSO token expires; catch it here, not halfway through a setup.
  if ! kargo get projects >/dev/null 2>&1; then
    echo "kargo login has expired. Run: kargo login ${KARGO_API} --sso" >&2
    return 1
  fi
}

# apply_agent <name>: fetch and apply the cluster's Argo CD agent manifests.
apply_agent() {
  akuity argocd cluster get-agent-manifests "${CD[@]}" "$1" \
    | kubectl --context "$(kctx "$1")" apply -f - >/dev/null
}

# register_cluster <name> <tier> <tenant>: kind cluster, Akuity Argo CD agent,
# then labels. Labels go on only after the agent is healthy, so the
# ApplicationSet never syncs into a half-installed agent. Safe to re-run.
register_cluster() {
  local name="$1" tier="$2" tenant="$3"
  grep -qx "${name}" <<<"$(kind get clusters 2>/dev/null)" \
    || kind create cluster --name "${name}" --wait 120s
  retry 3 akuity argocd cluster create "${name}" "${CD[@]}" --upsert >/dev/null
  retry 3 apply_agent "${name}"
  wait_healthy "argocd agent ${name}" akuity argocd cluster get "${CD[@]}" "${name}"
  retry 3 akuity argocd cluster create "${name}" "${CD[@]}" --upsert \
    --label "saas-fleet/tier=${tier}" --label "saas-fleet/tenant=${tenant}" \
    --label "saas-fleet/region=local" >/dev/null
  echo "  ${name}: labelled tier=${tier} tenant=${tenant}"
}

# --- Air-gapped customer (sf-airgap-hooli) -----------------------------------
# A site that never reaches the control plane: the Akuity agent runs with State
# Replication, and every release arrives as a carried-in bundle loaded into the
# site's own registry (sf-airgap-registry, standing in for the customer's JFrog).
knode() { echo "$1-control-plane"; }   # node container of a kind cluster
AIRGAP_SITE="sf-airgap-hooli"
AIRGAP_REGISTRY="sf-airgap-registry"
AIRGAP_REGISTRY_HOST_PORT=5050
: "${ARGOCD_INSTANCE_ID:=e96rrp7fide5qg83}"
AGENT_HOST="${ARGOCD_INSTANCE_ID}-agentsvr.cdsvcs.akuity.cloud"   # what the agent dials

# site_outage <cluster> airgap|restore|status: cut a cluster off from
# everything outside the kind network, keeping its own DNS (an air-gapped site
# resolves its registry by name). Copied from edge-offline/outage.sh (airgap
# mode). Rules live in the node container's raw table, hooked first into
# PREROUTING (pods) and OUTPUT (kubelet, containerd), because CNI controllers
# rewrite the filter table. A node container restart (laptop reboot) clears
# them: re-run `./airgap-net.sh airgap` before anything else, or the agent
# connects and removes the site's own Applications.
site_outage() {
  local node; node="$(knode "$1")"
  local -a ipt=(docker exec "${node}" iptables -t raw) ip6t=(docker exec "${node}" ip6tables -t raw)
  local c cidr ns proto
  # Re-applying must never leave a gap (an agent reconnecting in it removes the
  # site's Applications): rules are built in SITE-OUTAGE-NEW, hooked in ahead
  # of the old chain, and only then is the old chain removed and the new one
  # renamed (renaming keeps the jumps).
  new_chain() { "$@" -N SITE-OUTAGE-NEW 2>/dev/null || "$@" -F SITE-OUTAGE-NEW; }
  swap_in() {
    for c in PREROUTING OUTPUT; do
      "$@" -I "${c}" 1 -j SITE-OUTAGE-NEW
      while "$@" -D "${c}" -j SITE-OUTAGE 2>/dev/null; do :; done
    done
    "$@" -F SITE-OUTAGE 2>/dev/null || true; "$@" -X SITE-OUTAGE 2>/dev/null || true
    "$@" -E SITE-OUTAGE-NEW SITE-OUTAGE; }
  remove_chain() { for c in PREROUTING OUTPUT; do "$@" -D "${c}" -j SITE-OUTAGE 2>/dev/null || true; done
    "$@" -F SITE-OUTAGE 2>/dev/null || true; "$@" -X SITE-OUTAGE 2>/dev/null || true; }
  kind_subnet() { docker network inspect kind -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' \
    | if [[ "$1" == 6 ]]; then grep ':'; else grep -v ':'; fi | grep -v '^$' | head -1; }
  case "$2" in
    airgap)
      new_chain "${ipt[@]}"
      for cidr in 127.0.0.0/8 10.244.0.0/16 10.96.0.0/12 "$(kind_subnet 4)"; do
        "${ipt[@]}" -A SITE-OUTAGE-NEW -d "${cidr}" -j RETURN
      done
      "${ipt[@]}" -A SITE-OUTAGE-NEW -p tcp --sport 6443 -j RETURN   # kubectl from the laptop
      # DNS to the node resolver only (OrbStack translates it to Docker's DNS
      # after the raw table). Outside names may resolve; connections still drop.
      for ns in $(docker exec "${node}" awk '/^nameserver/ {print $2}' /etc/resolv.conf | grep -v ':'); do
        for proto in udp tcp; do "${ipt[@]}" -A SITE-OUTAGE-NEW -d "${ns}" -p "${proto}" --dport 53 -j RETURN; done
      done
      "${ipt[@]}" -A SITE-OUTAGE-NEW -j DROP
      swap_in "${ipt[@]}"
      new_chain "${ip6t[@]}"
      for cidr in ::1/128 fe80::/10 "$(kind_subnet 6)"; do
        [[ -n "${cidr}" ]] && "${ip6t[@]}" -A SITE-OUTAGE-NEW -d "${cidr}" -j RETURN
      done
      "${ip6t[@]}" -A SITE-OUTAGE-NEW -p tcp --sport 6443 -j RETURN
      "${ip6t[@]}" -A SITE-OUTAGE-NEW -j DROP
      swap_in "${ip6t[@]}" ;;
    restore) remove_chain "${ipt[@]}"; remove_chain "${ip6t[@]}" ;;
    status) ;;
    *) echo "site_outage: unknown mode $2" >&2; return 2 ;;
  esac
  if "${ipt[@]}" -S SITE-OUTAGE >/dev/null 2>&1; then
    echo "$1: AIR-GAPPED (only the kind network and DNS)"
    for c in PREROUTING OUTPUT; do
      [[ "$("${ipt[@]}" -S "${c}" | sed -n 2p)" == "-A ${c} -j SITE-OUTAGE" ]] \
        || echo "  WARNING: SITE-OUTAGE is not first in raw/${c}; the outage may leak" >&2
    done
  else
    echo "$1: ONLINE (no outage rules)"
  fi
}
