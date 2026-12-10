#!/usr/bin/env bash
# The site's own registry (stand-in for the customer's JFrog) and the node's
# containerd mirror config, as the customer would have them. The registry is
# a registry:2 container on the kind network: reachable from inside the site
# during the outage (outage.sh lets the kind subnet through). The laptop
# imports into it through 127.0.0.1:5052, playing the in-site import station.
set -euo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../lib.sh
source "${DIR}/lib.sh"
SITE="${1:-edge-airgap}"; REG="${SITE}-registry"; NODE="$(knode "${SITE}")"
docker inspect "${REG}" >/dev/null 2>&1 \
  || docker run -d --restart=always --name "${REG}" --network kind -p 127.0.0.1:5052:5000 registry:2 >/dev/null
# Pull every public registry through the site registry (pull and resolve only).
for up in docker.io gcr.io quay.io registry.k8s.io ghcr.io; do
  server="https://${up}"; [[ "${up}" == docker.io ]] && server="https://registry-1.docker.io"
  docker exec "${NODE}" mkdir -p "/etc/containerd/certs.d/${up}"
  docker exec -i "${NODE}" tee "/etc/containerd/certs.d/${up}/hosts.toml" >/dev/null <<TOML
server = "${server}"
[host."http://${REG}:5000"]
  capabilities = ["pull", "resolve"]
TOML
done
if ! docker exec "${NODE}" grep -q 'config_path = "/etc/containerd/certs.d"' /etc/containerd/config.toml; then
  docker exec -i "${NODE}" tee -a /etc/containerd/config.toml >/dev/null <<'TOML'

[plugins."io.containerd.grpc.v1.cri".registry]
  config_path = "/etc/containerd/certs.d"
TOML
  docker exec "${NODE}" systemctl restart containerd
fi
code="$(docker exec "${NODE}" sh -c "curl -s -o /dev/null -w '%{http_code}' http://${REG}:5000/v2/")"
[[ "${code}" == 200 ]] || { echo "node cannot reach ${REG} (HTTP ${code})" >&2; exit 1; }
echo "${SITE}: registry ${REG} reachable from the node; containerd mirrors docker.io gcr.io quay.io registry.k8s.io ghcr.io"
