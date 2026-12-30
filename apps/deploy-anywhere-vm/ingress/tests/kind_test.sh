#!/usr/bin/env bash
# Local proof that the shared ingress reaches a VM by private DNS name.
#
# Builds a throwaway kind cluster with this repo's ingress-nginx values, applies
# the manifests in the parent directory, and plays the dev and prod-east VMs with
# containers outside the cluster. Docker's DNS stands in for the private hosted zone, so
# this does not prove VPC DNS or security groups.
#
# Requires: docker (OrbStack), kind, kubectl, helm, jq, network access.
# MANIFEST_DIR overrides the manifests to apply (used to force a failure).
#
# Everything is deleted on exit. If the run is killed, clean up by hand:
#   DOCKER_CONTEXT=orbstack kind delete cluster --name dav-ingress-test
#   DOCKER_CONTEXT=orbstack docker rm -fv dav-vm-dev-1 dav-vm-dev-2 dav-vm-prod-east dav-ip-holder
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../../../.." && pwd)"
manifests="${MANIFEST_DIR:-$(dirname "$here")}"

cluster=dav-ingress-test
namespace=deploy-anywhere-vm-ingress
app_image=ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue
curl_image=curlimages/curl:8.11.1
controller=ingress-nginx-controller.ingress-nginx.svc.cluster.local

work="$(mktemp -d)"
export DOCKER_CONTEXT=orbstack
export KUBECONFIG="$work/kubeconfig"

cleanup() {
  kind delete cluster --name "$cluster" || true
  docker rm -fv dav-vm-dev-1 dav-vm-dev-2 dav-vm-prod-east dav-ip-holder >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

fail() {
  echo "FAIL - $1" >&2
  exit 1
}

# start_vm <container> <stage> <semver>: a VM, reachable by its private DNS name
start_vm() {
  docker run -d --name "$1" --network kind \
    --network-alias "$2.deploy-anywhere-vm.internal" \
    -e STAGE="$2" -e SEMVER="$3" \
    "$app_image" --listen-addr :8080 >/dev/null
}

ip_of() {
  docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' "$1"
}

# get_env <short>: sets $code and $body from https://<browser host>/env
get_env() {
  local out
  out="$(kubectl exec curl -- curl -sk --max-time 5 -w '\n%{http_code}' \
    --connect-to "::$controller:443" \
    "https://deploy-anywhere-vm-$1.akpdemoapps.link/env")" || true
  code="${out##*$'\n'}"
  body="${out%$'\n'*}"
}

# wait_for <stage> <semver>: polls up to 60 seconds for 200, that stage and semver
wait_for() {
  local start=$SECONDS
  while ((SECONDS - start < 60)); do
    get_env "$1"
    if [ "$code" = 200 ] && jq -e --arg stage "$1" --arg semver "$2" \
      '.stage == $stage and .semver == $semver' <<<"$body" >/dev/null 2>&1; then
      took=$((SECONDS - start))
      return 0
    fi
    sleep 1
  done
  return 1
}

kind create cluster --name "$cluster" --wait 120s
start_vm dav-vm-dev-1 dev one
start_vm dav-vm-prod-east prod-east one

helm upgrade --install ingress-nginx ingress-nginx \
  --repo https://kubernetes.github.io/ingress-nginx --version 4.15.1 \
  --kubeconfig "$KUBECONFIG" --namespace ingress-nginx --create-namespace \
  -f "$repo/components/value-overrides/ingress-nginx-values.yaml" \
  --set controller.service.type=ClusterIP \
  --set controller.service.internal.enabled=false \
  --wait --timeout 5m >/dev/null

kubectl create namespace "$namespace"
kubectl apply -f "$manifests"
kubectl run curl --image="$curl_image" --restart=Never --command -- sleep 3600
kubectl wait --for=condition=Ready pod/curl --timeout=120s

wait_for dev one || fail "up: dev /env gave $code: $body"
echo "ok   - up: dev /env is 200, stage dev, semver one"

wait_for prod-east one || fail "up: prod-east /env gave $code: $body"
echo "ok   - up: prod-east /env is 200, stage prod-east, semver one"

get_env qa
[ "$code" = 503 ] || fail "missing: qa /env gave $code, want 503: $body"
echo "ok   - missing: qa /env is 503"

old_ip="$(ip_of dav-vm-dev-1)"
docker rm -fv dav-vm-dev-1 >/dev/null
# Docker hands out the lowest free address, so take the old one first.
docker run -d --name dav-ip-holder --network kind "$app_image" >/dev/null
start_vm dav-vm-dev-2 dev two
new_ip="$(ip_of dav-vm-dev-2)"
if [ -z "$new_ip" ] || [ "$new_ip" = "$old_ip" ]; then
  fail "replaced: want a new IP, got '$new_ip' after '$old_ip'"
fi
wait_for dev two || fail "replaced: dev /env gave $code: $body"
echo "ok   - replaced: dev /env is semver two after ${took}s ($old_ip -> $new_ip)"
