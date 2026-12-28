#!/usr/bin/env bash
# The vendor's release signing, set up once (00-setup.sh calls it; safe to
# re-run):
#   - the release tools image, loaded into the shard host so Kargo's custom
#     step saas-fleet-airgap-release can run it,
#   - a cosign key pair in out/keys (gitignored), with a random password,
#   - Kargo generic credentials saas-fleet-signing-key holding the private
#     key and password, which the byoc-airgap promotion passes to the step.
# A real vendor keeps this key in a KMS (cosign --key awskms://...) and never
# on a laptop; the flow is the same.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

echo "== Release tools image ${RELEASE_TOOLS_IMAGE} (into ${SHARD_CLUSTER} for Kargo)"
docker build -q -t "${RELEASE_TOOLS_IMAGE}" "${DIR}/airgap/release-tools" >/dev/null
o="$(kind load docker-image "${RELEASE_TOOLS_IMAGE}" --name "${SHARD_CLUSTER}" 2>&1)" || { echo "${o}" >&2; exit 1; }
echo "  built and loaded"

echo "== Vendor signing key (${KEYS})"
mkdir -p "${KEYS}"; chmod 700 "${KEYS}"
if [[ ! -f "${KEYS}/vendor.key" ]]; then
  (umask 077; openssl rand -base64 24 > "${KEYS}/vendor.password")
  COSIGN_PASSWORD="$(<"${KEYS}/vendor.password")" rt vendor.sh keygen /out/keys
else
  echo "  exists, kept"
fi
fp="sha256:$(shasum -a 256 "${KEYS}/vendor.pub" | cut -d' ' -f1)"
echo "  public key fingerprint ${fp}"

echo "== Kargo generic credentials ${SIGNING_CREDS}"
# The description records the public key's fingerprint, so a key regenerated
# here (out/ deleted) is caught instead of Kargo signing with a stale one.
desc="Vendor release signing key (cosign), public key ${fp}"
if json="$(kargo get generic-credentials --project "${PROJECT}" "${SIGNING_CREDS}" -o json 2>/dev/null)"; then
  exists=1; have="$(jq -r '.metadata.annotations["kargo.akuity.io/description"] // empty' <<<"${json}")"
else
  exists=0; have=""
fi
if [[ "${have}" == "${desc}" ]]; then
  echo "  exists, matches the local key"
else
  if (( exists )); then echo "  replacing: they hold another key (${have:-no fingerprint recorded})"
    kargo delete generic-credentials --project "${PROJECT}" "${SIGNING_CREDS}" >/dev/null; fi
  # The key is passed in arguments to the local kargo CLI only; never echoed.
  kargo create generic-credentials --project "${PROJECT}" "${SIGNING_CREDS}" --description "${desc}" \
    --set key="$(<"${KEYS}/vendor.key")" --set password="$(<"${KEYS}/vendor.password")" >/dev/null
  echo "  created"
fi
