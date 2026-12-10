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
# a cloud registry (ECR). Each cluster's Akuity agent renders manifests in-cluster, so
# Argo CD reaches it by container name; the laptop pushes through the host port.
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
