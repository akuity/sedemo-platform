#!/usr/bin/env bash
# Vendor side: write the install kit onto the drive (out/usb) and seal it.
# Releases are added by ./bundle.sh <version>; this keeps any already there.
#   out/usb/README.txt, install.sh, import.sh, lib.sh   site scripts
#   out/usb/vendor.pub                                   the key the site pins
#   out/usb/install/  agent.yaml (Akuity agent, from get-agent-manifests),
#                     site-config.yaml, site-install.yaml, netcheck.yaml,
#                     images/ (agent images, signed, OCI layout + index.txt)
#   out/usb/releases/bundle-<version>.tar
#   out/usb/SHA256SUMS + SHA256SUMS.sigstore.json        every file, signed
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
S="${AIRGAP_SITE}"; A="${DIR}/out/agent-${S}.yaml"
[[ -f "${A}" ]] || { echo "no ${A}: run ./airgap-setup.sh (it saves the agent manifests)" >&2; exit 1; }
[[ -f "${KEYS}/vendor.pub" ]] || { echo "no vendor key: run ./signing.sh" >&2; exit 1; }
mkdir -p "${USB_DIR}/install" "${USB_DIR}/releases"
rm -f "${USB_DIR}"/SHA256SUMS*   # unsealed until the seal below succeeds
cp "${DIR}"/airgap/site/{README.txt,install.sh,import.sh,lib.sh} "${USB_DIR}/"
cp "${KEYS}/vendor.pub" "${USB_DIR}/"
cp "${A}" "${USB_DIR}/install/agent.yaml"
cp "${DIR}"/airgap/{site-config.yaml,site-install.yaml,netcheck.yaml} "${USB_DIR}/install/"

echo "== Agent images: copied to ${RELEASE_REPO}, signed, exported to the drive"
# Listed into a variable first so a yq failure stops the script instead of
# shipping a kit without agent images (seen only as ImagePullBackOff).
list="$( { yq -N '(select(.kind=="Deployment" or .kind=="StatefulSet") | .spec.template.spec | ((.initContainers // []) + .containers) | .[].image)' "${A}"
    yq -N '.. | select(has("image")) | .image' "${DIR}/airgap/netcheck.yaml"
  } | sort -u)"
(( $(wc -l <<<"${list}") > 1 )) || { echo "no agent images found in ${A}" >&2; exit 1; }
# Signed once per image set and key: an unchanged agent keeps its signed index.
have="$(rt sh -c "oras pull --plain-http -o /tmp/i '${RELEASE_REPO}/index:install-${S}' >/dev/null 2>&1 && cut -d' ' -f1 /tmp/i/index.txt" || true)"
want="$(rt bash -c 'source /usr/local/lib/rt-lib.sh; while read -r i; do site_path "$i"; done' <<<"${list}")"
if [[ "${have}" == "${want}" ]] && rt cosign verify --key /out/keys/vendor.pub --rekor-threshold=0 \
     --allow-http-registry --allow-insecure-registry "${RELEASE_REPO}/index:install-${S}" >/dev/null 2>&1; then
  echo "  index:install-${S} already signed for these images"
else
  with_key rt vendor.sh images "${RELEASE_REPO}" "index:install-${S}" <<<"${list}"
fi
rt vendor.sh export "${RELEASE_REPO}" "index:install-${S}" /out/keys/vendor.pub /out/usb/install/images

echo "== Seal the drive"
with_key rt vendor.sh seal /out/usb
