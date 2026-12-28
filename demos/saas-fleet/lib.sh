# shellcheck shell=bash
# shellcheck disable=SC2034 # variables here are used by the scripts that source this file
# Shared settings and helpers for the saas-fleet demo scripts.

# Clusters are kind (on OrbStack by default: DOCKER_CONTEXT, set with the
# other settings below). Pin the host architecture (an inherited
# DOCKER_DEFAULT_PLATFORM=linux/amd64 on Apple Silicon pulls an emulated
# kindest/node that times out in kubeadm).
DOCKER_DEFAULT_PLATFORM="linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"; export DOCKER_DEFAULT_PLATFORM

SF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Where the demo runs: your Akuity org, instances and Git fork ------------
# Settings come from, highest first: the environment (or make variables),
# config.env next to this file (gitignored; `make config` writes it, or copy
# config.env.example), then the defaults below (the Akuity SE demo org).
# SAAS_FLEET_CONFIG points at another file.
SF_CONFIG="${SAAS_FLEET_CONFIG:-${SF_DIR}/config.env}"
if [[ -f "${SF_CONFIG}" ]]; then
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Z_][A-Z0-9_]*)=(.*)$ ]] || continue
    k="${BASH_REMATCH[2]}"; v="${BASH_REMATCH[3]%$'\r'}"
    if [[ "${v}" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ || "${v}" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
      v="${BASH_REMATCH[1]}"
    else
      v="${v%%[[:space:]]#*}"; v="${v%"${v##*[![:space:]]}"}"
    fi
    [[ -n "${!k:-}" ]] || printf -v "${k}" '%s' "${v}"
  done < "${SF_CONFIG}"
  unset line k v
fi
: "${AKUITY_ORG:=demo}"                        # Akuity organization
: "${ARGOCD_INSTANCE:=se-demo-iac}"            # Akuity Argo CD instance name
: "${KARGO_INSTANCE:=se-demo-iac-kargo}"       # Akuity Kargo instance name
: "${REPO_URL:=https://github.com/akuity/sedemo-platform}"  # your fork: Kargo pushes to it
: "${GIT_BRANCH:=main}"                        # the branch Argo CD and Kargo track
# repo_https <url>: a Git URL as plain https://host/path, without any
# credentials, so it matches Kargo credentials and never leaks a token.
repo_https() {
  local u="$1"
  u="${u%$'\r'}"; u="${u%/}"; u="${u%.git}"
  if [[ "${u}" =~ ^[A-Za-z0-9._-]+@([^:/]+):(.+)$ ]]; then            # git@host:path
    u="https://${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
  elif [[ "${u}" =~ ^https?://([^@/]+@)?([^/]+)/(.+)$ ]]; then           # http(s)://[user@]host[:port]/path
    u="https://${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
  elif [[ "${u}" =~ ^[a-z+]+://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then  # ssh://[user@]host[:port]/path
    u="https://${BASH_REMATCH[2]}/${BASH_REMATCH[4]}"
  fi
  echo "${u%.git}"
}
REPO_URL="$(repo_https "${REPO_URL}")"
# Manifests under manifests/ are templates: render() fills these in.
export REPO_URL GIT_BRANCH
: "${DOCKER_CONTEXT:=orbstack}"; export DOCKER_CONTEXT   # kind only sees the active Docker context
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

CD=(--organization-name "${AKUITY_ORG}" --instance-name "${ARGOCD_INSTANCE}")
KG=(--organization-name "${AKUITY_ORG}" --instance-name "${KARGO_INSTANCE}")
# Endpoints of those instances (`make config` looks them up in Akuity).
: "${AKUITY_SERVER:=https://akuity.cloud}"
: "${ARGOCD_SERVER:=argo.akpdemoapps.link}"
ARGOCD_SERVER="${ARGOCD_SERVER#*://}"; ARGOCD_SERVER="${ARGOCD_SERVER%/}"
export ARGOCD_SERVER
: "${ARGOCD_CONTEXT:=${ARGOCD_SERVER}}"
: "${KARGO_API:=https://kargo.akpdemoapps.link}"
[[ "${KARGO_API}" == *://* ]] || KARGO_API="https://${KARGO_API}"
KARGO_API="${KARGO_API%/}"

# render <manifest>: a manifest with this checkout's settings filled in. Only
# these three are substituted, so Kargo expressions (${{ ... }}) pass through.
# shellcheck disable=SC2016 # literal variable names for envsubst
render() { envsubst '${REPO_URL} ${GIT_BRANCH} ${ARGOCD_SERVER}' <"$1"; }
# rendered <manifest>: render it into out/rendered/ and print that path.
rendered() {
  local f; f="${SF_DIR}/out/rendered/$(basename "$1")"
  mkdir -p "${f%/*}"; render "$1" >"${f}"; echo "${f}"
}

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
# Replication, and everything arrives on a "USB drive" (out/usb), copied onto
# the site's admin workstation (container sf-airgap-admin) and loaded from
# there into the site's own registry (sf-airgap-registry, standing in for the
# customer's JFrog). The laptop has no route into the site registry.
knode() { echo "$1-control-plane"; }   # node container of a kind cluster
AIRGAP_SITE="sf-airgap-hooli"
AIRGAP_REGISTRY="sf-airgap-registry"
AIRGAP_ADMIN="sf-airgap-admin"                 # the site's admin workstation
WORKSTATION_IMAGE="sf-airgap-admin:demo"
USB_DIR="${SF_DIR}/out/usb"                     # the drive, as the vendor writes it

# Vendor release signing. Kargo's byoc-airgap promotion signs each approved
# release into RELEASE_REPO (custom step saas-fleet-airgap-release); the
# laptop exports from there onto the drive. The key pair lives in out/keys
# (gitignored) and, for Kargo, in generic credentials SIGNING_CREDS.
RELEASE_REPO="${REGISTRY_NAME}:5000/airgap"
RELEASE_TOOLS_IMAGE="sf-release-tools:demo"
KEYS="${SF_DIR}/out/keys"
SIGNING_CREDS="saas-fleet-signing-key"
# rt <command...>: run the release tools on the kind network (where the
# registry is sf-registry:5000), with out/ mounted at /out.
rt() { docker run --rm -i --network kind -v "${SF_DIR}/out:/out" \
  -e COSIGN_KEY -e COSIGN_PASSWORD "${RELEASE_TOOLS_IMAGE}" "$@"; }
# with_key <command...>: run it with the vendor key in its environment only.
with_key() {
  [[ -f "${KEYS}/vendor.key" ]] || { echo "no vendor key in ${KEYS}: run ./signing.sh" >&2; return 1; }
  COSIGN_KEY="$(<"${KEYS}/vendor.key")" COSIGN_PASSWORD="$(<"${KEYS}/vendor.password")" "$@"
}
# admin <command...>: run a command on the site's admin workstation.
admin() { docker exec -i "${AIRGAP_ADMIN}" "$@"; }

# agent_host: what the Argo CD agent dials (<instance id>-agentsvr...). Uses
# ARGOCD_INSTANCE_ID (`make config` records it) or asks Akuity.
agent_host() {
  local id="${ARGOCD_INSTANCE_ID:-}"
  [[ -n "${id}" ]] || id=$(akuity argocd instance get "${ARGOCD_INSTANCE}" \
    --organization-name "${AKUITY_ORG}" -o json 2>/dev/null | jq -r '.id // empty')
  [[ -n "${id}" ]] || { echo "cannot look up the Argo CD instance id: akuity login, or set ARGOCD_INSTANCE_ID" >&2; return 1; }
  echo "${id}-agentsvr.cdsvcs.akuity.cloud"
}

# kind_ip <container> 4|6: the container's address on the kind network.
kind_ip() {
  local f='IPAddress'; [[ "$2" == 6 ]] && f='GlobalIPv6Address'
  docker inspect -f "{{(index .NetworkSettings.Networks \"kind\").${f}}}" "$1" 2>/dev/null
}

# site_outage <container> airgap|restore|status [peer container...]: cut a
# container (a kind node, or the admin workstation) off from everything but
# the listed peers on the kind network, keeping its own DNS (an air-gapped
# site resolves its registry by name). Without peers, the whole kind network
# stays reachable. Copied from edge-offline/outage.sh (airgap mode). Rules
# live in the container's raw table, hooked first into PREROUTING (pods) and
# OUTPUT (kubelet, containerd, tools), because CNI controllers rewrite the
# filter table. A container restart (laptop reboot) clears them: re-run
# `./airgap-net.sh airgap` before anything else, or the agent connects and
# removes the site's own Applications.
site_outage() {
  local node="$1" mode="$2"; shift 2
  local -a peers=("$@") ipt=(docker exec "${node}" iptables -t raw) ip6t=(docker exec "${node}" ip6tables -t raw)
  local c cidr ns proto p ip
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
  # allowed <4|6>: what stays reachable on the kind network.
  allowed() {
    if (( ${#peers[@]} == 0 )); then kind_subnet "$1"; return; fi
    for p in "${node}" "${peers[@]}"; do
      ip="$(kind_ip "${p}" "$1")"
      [[ -n "${ip}" ]] || { [[ "$1" == 6 ]] && continue; echo "site_outage: ${p} has no address on the kind network" >&2; return 1; }
      echo "${ip}"
    done
  }
  case "${mode}" in
    airgap)
      local v4 v6; v4="$(allowed 4)"; v6="$(allowed 6)"
      new_chain "${ipt[@]}"
      for cidr in 127.0.0.0/8 10.244.0.0/16 10.96.0.0/12 ${v4}; do
        "${ipt[@]}" -A SITE-OUTAGE-NEW -d "${cidr}" -j RETURN
      done
      # kubectl from the laptop: replies from a kind node's own API server only
      # (the raw table has no conntrack, so a bare --sport would let any
      # process on port 6443 out). Nothing for the workstation.
      [[ "${node}" != *-control-plane ]] \
        || "${ipt[@]}" -A SITE-OUTAGE-NEW -s "$(kind_ip "${node}" 4)" -p tcp --sport 6443 -j RETURN
      # DNS to the container's resolver only (OrbStack translates it to Docker's
      # DNS after the raw table). Outside names may resolve; connections still drop.
      for ns in $(docker exec "${node}" awk '/^nameserver/ {print $2}' /etc/resolv.conf | grep -v ':'); do
        for proto in udp tcp; do "${ipt[@]}" -A SITE-OUTAGE-NEW -d "${ns}" -p "${proto}" --dport 53 -j RETURN; done
      done
      "${ipt[@]}" -A SITE-OUTAGE-NEW -j DROP
      swap_in "${ipt[@]}"
      new_chain "${ip6t[@]}"
      for cidr in ::1/128 fe80::/10 ${v6}; do
        [[ -n "${cidr}" ]] && "${ip6t[@]}" -A SITE-OUTAGE-NEW -d "${cidr}" -j RETURN
      done
      ip="$(kind_ip "${node}" 6)"
      [[ "${node}" != *-control-plane || -z "${ip}" ]] \
        || "${ip6t[@]}" -A SITE-OUTAGE-NEW -s "${ip}" -p tcp --sport 6443 -j RETURN
      "${ip6t[@]}" -A SITE-OUTAGE-NEW -j DROP
      swap_in "${ip6t[@]}" ;;
    restore) remove_chain "${ipt[@]}"; remove_chain "${ip6t[@]}" ;;
    status) ;;
    *) echo "site_outage: unknown mode ${mode}" >&2; return 2 ;;
  esac
  if "${ipt[@]}" -S SITE-OUTAGE >/dev/null 2>&1; then
    echo "${node}: AIR-GAPPED (reaches only: $("${ipt[@]}" -S SITE-OUTAGE | awk '$3=="-d" && $5=="-j" {print $4}' | grep -v -e '^127\.' -e '^10\.' | sed 's|/32$||' | tr '\n' ' ')+ DNS)"
    for c in PREROUTING OUTPUT; do
      [[ "$("${ipt[@]}" -S "${c}" | sed -n 2p)" == "-A ${c} -j SITE-OUTAGE" ]] \
        || echo "  WARNING: SITE-OUTAGE is not first in raw/${c}; the outage may leak" >&2
    done
  else
    echo "${node}: ONLINE (no outage rules)"
  fi
}
