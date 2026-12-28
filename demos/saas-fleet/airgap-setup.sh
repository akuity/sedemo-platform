#!/usr/bin/env bash
# The air-gapped customer, Hooli: one kind cluster that never reaches the
# control plane, and an admin workstation beside it. Called by 00-setup.sh
# (after signing.sh); safe to re-run.
#
#   1. Site registry sf-airgap-registry (the customer's JFrog), with no port
#      on the laptop, and containerd mirrors so manifests keep their public
#      image names.
#   2. Connected side: an Akuity cluster record with State Replication and NO
#      saas-fleet labels (the ApplicationSet never targets it); its manifests
#      are saved to out/, the "installer download".
#   3. The admin workstation sf-airgap-admin (kubectl, oras, cosign; a
#      kubeconfig for the site), then the air gap on for it and the site.
#   4. Vendor side: the drive (out/usb) gets the install kit and the release
#      Git currently approves, signed (usb.sh, bundle.sh).
#   5. The drive is carried in (carry.sh) and the site installs and imports
#      from it on the workstation (site.sh), never from the laptop.
# Later releases: make import VERSION=x.y.z (bundle.sh, carry.sh, site.sh).
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"; OUT="${DIR}/out"; mkdir -p "${OUT}"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
S="${AIRGAP_SITE}"; REG="${AIRGAP_REGISTRY}"; NODE="$(knode "${S}")"
k() { kubectl --context "$(kctx "${S}")" "$@"; }

grep -qx "${S}" <<<"$(kind get clusters 2>/dev/null)" || kind create cluster --name "${S}" --wait 120s

echo "== Site registry ${REG} (no laptop port) and containerd mirrors"
# An older setup published it on the laptop: recreate it without the port.
if [[ "$(docker inspect -f '{{len .HostConfig.PortBindings}}' "${REG}" 2>/dev/null || echo none)" =~ ^[1-9] ]]; then
  docker rm -f "${REG}" >/dev/null; echo "  removed the old registry (it had a laptop port)"
fi
docker inspect "${REG}" >/dev/null 2>&1 \
  || docker run -d --restart=always --name "${REG}" --network kind registry:2 >/dev/null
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

echo "== Admin workstation ${AIRGAP_ADMIN}"
docker build -q -t "${WORKSTATION_IMAGE}" "${DIR}/airgap/workstation" >/dev/null
# A rebuilt image means a new workstation: it pins the key again at install.
if [[ "$(docker inspect -f '{{.Image}}' "${AIRGAP_ADMIN}" 2>/dev/null || true)" \
      != "$(docker image inspect -f '{{.Id}}' "${WORKSTATION_IMAGE}")" ]]; then
  docker rm -f "${AIRGAP_ADMIN}" >/dev/null 2>&1 || true
fi
docker inspect "${AIRGAP_ADMIN}" >/dev/null 2>&1 \
  || docker run -d --restart=always --name "${AIRGAP_ADMIN}" --hostname hooli-admin \
       --network kind --cap-add NET_ADMIN "${WORKSTATION_IMAGE}" >/dev/null
kind get kubeconfig --internal --name "${S}" | admin sh -c 'mkdir -p /root/.kube && cat > /root/.kube/config'
echo "  kubectl, oras, cosign; kubeconfig for ${S}"

echo "== Air gap on (site and workstation), before anything runs at the site"
"${DIR}/airgap-net.sh" airgap | sed 's/^/  /'

echo "== Vendor side: install kit and the approved release on the drive"
git -C "${DIR}" fetch -q origin "${GIT_BRANCH}"
V="$(git -C "${DIR}" show "origin/${GIT_BRANCH}:demos/saas-fleet/airgap/hooli/Chart.yaml" | yq -r '.version')"
"${DIR}/usb.sh" | sed 's/^/  /'
# Approved before signing existed, or signed with another key: sign it now.
rt cosign verify --key /out/keys/vendor.pub --rekor-threshold=0 --allow-http-registry \
  --allow-insecure-registry "${RELEASE_REPO}/index:${V}" >/dev/null 2>&1 \
  || "${DIR}/airgap-sign.sh" "${V}" | sed 's/^/  /'
"${DIR}/bundle.sh" "${V}" | sed 's/^/  /'

echo "== Carried in; installed and imported on the workstation"
"${DIR}/carry.sh" | sed 's/^/  /'
"${DIR}/site.sh" install | sed 's/^/  /'
"${DIR}/site.sh" import "${V}" | sed 's/^/  /'
admin kubectl wait --for=condition=Ready pod/netcheck --timeout=180s >/dev/null
echo "  done: ${S} runs ${V}. Akuity lists it as never connected; nothing reports back."
echo "  Local view: argocd admin dashboard -n akuity --kube-context $(kctx "${S}")"
