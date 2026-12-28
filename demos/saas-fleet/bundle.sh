#!/usr/bin/env bash
# Vendor side: put one approved, signed release on the drive.
#   ./bundle.sh 0.12.2   -> out/usb/releases/bundle-0.12.2.tar, drive resealed
# Ships exactly what Kargo approved and signed: byoc-airgap's promotion pinned
# airgap/hooli at <version> on the branch and signed the chart and its images
# into the release repo (index:<version> lists them by digest). Every
# signature is verified again here before anything is written to the drive.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
V="${1:?release version, e.g. 0.12.2}"
REF="origin/${GIT_BRANCH}"; REPO="$(git -C "${DIR}" rev-parse --show-toplevel)"
git -C "${REPO}" fetch -q origin "${GIT_BRANCH}"
approved="$(git -C "${REPO}" show "${REF}:demos/saas-fleet/airgap/hooli/Chart.yaml" | yq -r '.version')"
[[ "${approved}" == "${V}" ]] || {
  echo "byoc-airgap is at ${approved} on ${REF}, not ${V}: promote it in Kargo first." >&2; exit 1; }
rt oras resolve --plain-http "${RELEASE_REPO}/index:${V}" >/dev/null 2>&1 || {
  echo "${V} is approved but was never signed (no ${RELEASE_REPO}/index:${V}): ./airgap-sign.sh ${V}" >&2; exit 1; }
[[ -f "${USB_DIR}/install.sh" ]] || { echo "no install kit on the drive: run ./usb.sh first" >&2; exit 1; }

echo "== ${V}: verify every signature, export to the drive"
rm -rf "${DIR}/out/stage"
rt vendor.sh export "${RELEASE_REPO}" "index:${V}" /out/keys/vendor.pub /out/stage/bundle
mkdir -p "${USB_DIR}/releases"
rt tar -C /out/stage -cf /out/stage/bundle.tar bundle
# Unseal, put the release in place, seal: a failed seal leaves the drive
# unsealed (carry.sh refuses it), never sealed with an unlisted file on it.
[[ -f "${KEYS}/vendor.key" ]] || { echo "no vendor key: run ./signing.sh" >&2; exit 1; }
rm -f "${USB_DIR}"/SHA256SUMS*
mv "${DIR}/out/stage/bundle.tar" "${USB_DIR}/releases/bundle-${V}.tar"
rm -rf "${DIR}/out/stage"
echo "  out/usb/releases/bundle-${V}.tar ($(du -h "${USB_DIR}/releases/bundle-${V}.tar" | cut -f1))"
echo "== Seal the drive"
with_key rt vendor.sh seal /out/usb
