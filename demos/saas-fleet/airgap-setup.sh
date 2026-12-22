#!/usr/bin/env bash
# The air-gapped customer, Hooli: one kind cluster that never reaches the
# control plane. Called by 00-setup.sh; safe to re-run.
#
#   1. Site registry sf-airgap-registry (the customer's JFrog) and containerd
#      mirrors, so manifests keep their public image names.
#   2. Connected side: an Akuity cluster record with State Replication and NO
#      saas-fleet labels (the ApplicationSet never targets it); its manifests
#      are saved to out/, the "installer download".
#   3. Agent images copied into the site registry (they arrive with the
#      installer); the node pulls them through the mirror.
#   4. The site goes air-gapped BEFORE the agent is applied: it never connects.
#   5. Agent manifests, site-config.yaml, a generated argocd-secret and
#      site-install.yaml (one root Application), applied inside the site.
# Releases then arrive with ./bundle.sh <version> and ./import.sh.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"; OUT="${DIR}/out"; mkdir -p "${OUT}"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
S="${AIRGAP_SITE}"; REG="${AIRGAP_REGISTRY}"; NODE="$(knode "${S}")"
k() { kubectl --context "$(kctx "${S}")" "$@"; }

grep -qx "${S}" <<<"$(kind get clusters 2>/dev/null)" || kind create cluster --name "${S}" --wait 120s

echo "== Site registry ${REG} and containerd mirrors"
docker inspect "${REG}" >/dev/null 2>&1 \
  || docker run -d --restart=always --name "${REG}" --network kind \
       -p "127.0.0.1:${AIRGAP_REGISTRY_HOST_PORT}:5000" registry:2 >/dev/null
for up in docker.io quay.io ghcr.io gcr.io registry.k8s.io us-docker.pkg.dev; do
  server="https://${up}"; [[ "${up}" == docker.io ]] && server="https://registry-1.docker.io"
  docker exec "${NODE}" mkdir -p "/etc/containerd/certs.d/${up}"
  docker exec -i "${NODE}" tee "/etc/containerd/certs.d/${up}/hosts.toml" >/dev/null <<TOML
server = "${server}"
[host."http://${REG}:5000"]
  capabilities = ["pull", "resolve"]
TOML
done
# kind's containerd has no config_path; a customer's nodes would.
if ! docker exec "${NODE}" grep -q 'config_path = "/etc/containerd/certs.d"' /etc/containerd/config.toml; then
  docker exec -i "${NODE}" tee -a /etc/containerd/config.toml >/dev/null <<'TOML'

[plugins."io.containerd.grpc.v1.cri".registry]
  config_path = "/etc/containerd/certs.d"
TOML
  docker exec "${NODE}" systemctl restart containerd
  k wait --for=condition=Ready node --all --timeout=120s >/dev/null
fi

echo "== Connected side: cluster record (State Replication, no labels) and manifests"
retry 3 akuity argocd cluster create "${S}" "${CD[@]}" --upsert --state-replication=true >/dev/null
akuity argocd cluster get-agent-manifests "${CD[@]}" "${S}" > "${OUT}/agent-${S}.yaml"

echo "== Agent images into the site registry (they arrive with the installer)"
# Listed into a variable first so a yq failure stops the script instead of
# leaving the site without agent images (seen only as ImagePullBackOff).
list="$( { yq -N '(select(.kind=="Deployment" or .kind=="StatefulSet") | .spec.template.spec | ((.initContainers // []) + .containers) | .[].image)' "${OUT}/agent-${S}.yaml"
    yq -N '.. | select(has("image")) | .image' "${DIR}/airgap/netcheck.yaml"
  } | sort -u)"
mapfile -t images <<<"${list}"
(( ${#images[@]} > 1 )) || { echo "no agent images found in ${OUT}/agent-${S}.yaml" >&2; exit 1; }
PLAT="linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
for img in "${images[@]}"; do
  # The mirror serves every upstream registry from the site registry's root:
  # quay.io/akuity/agent -> sf-airgap-registry:5000/akuity/agent.
  path="${img#*/}"
  oras cp --platform "${PLAT}" "${img}" --to-plain-http "localhost:${AIRGAP_REGISTRY_HOST_PORT}/${path}" >/dev/null
done
echo "  ${#images[@]} images"

echo "== Air gap on, before anything runs at the site"
site_outage "${S}" airgap | sed 's/^/  /'

echo "== Inside the site: agent, site config, root Application"
k apply -f "${DIR}/airgap/netcheck.yaml" >/dev/null
k apply -f "${OUT}/agent-${S}.yaml" >/dev/null
k apply -f "${DIR}/airgap/site-config.yaml" >/dev/null
if ! k -n akuity get secret argocd-secret >/dev/null 2>&1; then
  # Generated at the site, never printed or committed.
  k -n akuity create secret generic argocd-secret \
    --from-literal=server.secretkey="$(openssl rand -base64 32)" --dry-run=client -o yaml \
    | k label --local -f - app.kubernetes.io/part-of=argocd -o yaml | k apply -f - >/dev/null
fi
k apply -f "${DIR}/airgap/site-install.yaml" >/dev/null
k wait --for=condition=Ready pod/netcheck --timeout=180s >/dev/null
echo "  done. Akuity lists ${S} as never connected; nothing reports back."
echo "  Local view: argocd admin dashboard -n akuity --kube-context $(kctx "${S}")"
