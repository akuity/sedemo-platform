#!/usr/bin/env bash
# Hand-carry the config a State Replication site normally gets on first
# connect into the never-connected edge-airgap site: the instance ConfigMaps,
# argocd-secret, one AppProject and one Application, copied from
# edge-commissioned (laptop to laptop, nothing printed). Repository
# credentials and the cluster-data secret are left out on purpose: the in-site
# Gitea repo is public, and cluster-data only feeds agent upgrades.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
SRC=edge-commissioned; DST=edge-airgap
src() { kubectl --context "$(kctx "${SRC}")" -n akuity "$@"; }
dst() { kubectl --context "$(kctx "${DST}")" -n akuity "$@"; }
clean='del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp, .metadata.managedFields,
  .metadata.ownerReferences, .metadata.generation, .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"], .status)'

for o in cm/argocd-cm cm/argocd-gpg-keys-cm cm/argocd-ssh-known-hosts-cm cm/argocd-tls-certs-cm \
         cm/argocd-image-updater-config cm/argocd-image-updater-ssh-config secret/argocd-secret; do
  src get "${o}" -o json | jq "${clean}" | dst apply -f - >/dev/null
done
src get appprojects.argoproj.io airgap-test -o json | jq "${clean}" | dst apply -f - >/dev/null
src get applications.argoproj.io commissioned-local -o json \
  | jq "${clean} | .metadata.name = \"airgap-local\" | .metadata.labels.cluster = \"${DST}\"" | dst apply -f - >/dev/null
echo "$(date +%H:%M:%S)  seeded ${DST}: 6 ConfigMaps, argocd-secret, AppProject airgap-test, Application airgap-local" \
  | tee -a "${DIR}/out/airgap-${DST}.log"
