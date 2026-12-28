# shellcheck shell=bash
# Shared by install.sh and import.sh. These ship on the drive and run on the
# site's admin workstation, inside the air gap: no network beyond the site's
# own registry and cluster. The workstation needs kubectl (with a kubeconfig
# for the site), oras, cosign and sha256sum.
# install.sh runs from the drive once and installs these scripts, with the
# vendor key, onto the workstation; every later drive is checked by those
# pinned copies, never by scripts the drive brings.
set -euo pipefail
: "${USB:=/media/usb}"                          # where the drive is mounted
: "${PINNED:=/opt/vendor-site}"                 # the installed, trusted scripts
: "${SITE_REGISTRY:=sf-airgap-registry:5000}"   # the site's registry (stands in for JFrog)
: "${VENDOR_KEY:=/etc/vendor/vendor.pub}"       # the vendor's public key, pinned at install
VERIFY=(cosign verify --rekor-threshold=0 --allow-http-registry --allow-insecure-registry)

# pin_key: first install only. Later drives are checked against this pinned
# copy, never against the key they carry themselves.
pin_key() {
  if [[ -f "${VENDOR_KEY}" ]]; then
    cmp -s "${VENDOR_KEY}" "${USB}/vendor.pub" && return 0
    echo "this drive's vendor.pub differs from the key pinned at ${VENDOR_KEY}: refusing" >&2
    exit 1
  fi
  mkdir -p "${VENDOR_KEY%/*}"; cp "${USB}/vendor.pub" "${VENDOR_KEY}"
  echo "  pinned the vendor key at ${VENDOR_KEY}"
  echo "  fingerprint sha256:$(sha256sum "${VENDOR_KEY}" | cut -d' ' -f1)"
  echo "  confirm it with the vendor through another channel before trusting this site"
}

# verify_drive: copy the drive to a local work directory (a drive could serve
# different bytes on a second read), then check that copy: SHA256SUMS signed
# by the pinned key, every file listed in it and matching it, nothing extra.
# Sets USB to the verified copy; use nothing from the drive itself after this.
verify_drive() {
  [[ -f "${VENDOR_KEY}" ]] || { echo "no pinned vendor key at ${VENDOR_KEY}: run install.sh first" >&2; exit 1; }
  WORK="$(mktemp -d)"; trap 'rm -rf "${WORK}"' EXIT
  cp -R "${USB}/." "${WORK}/"; USB="${WORK}"
  if ! cosign verify-blob --key "${VENDOR_KEY}" --rekor-threshold=0 \
       --bundle "${USB}/SHA256SUMS.sigstore.json" "${USB}/SHA256SUMS" >/dev/null 2>&1; then
    echo "SHA256SUMS is not signed by the pinned vendor key: refusing this drive" >&2; exit 1
  fi
  (cd "${USB}" && sha256sum --quiet --strict -c SHA256SUMS) \
    || { echo "files on the drive do not match SHA256SUMS: refusing this drive" >&2; exit 1; }
  local extra
  extra="$(cd "${USB}" && comm -13 <(cut -c67- SHA256SUMS | sort) \
    <(find . -type f ! -name SHA256SUMS ! -name SHA256SUMS.sigstore.json | sort))"
  [[ -z "${extra}" ]] || { echo "files on the drive not in SHA256SUMS: refusing this drive" >&2
    printf '  %s\n' "${extra}" >&2; exit 1; }
  echo "  drive verified: SHA256SUMS signed by the pinned vendor key, every file listed and matching"
}

# import_layout <oci layout dir> <index file>: index lines are
# "<layout tag> <repository:tag>". Everything lands in incoming/ first; each
# item is resolved to its digest once, its signature checked at that digest,
# and only when all pass is each digest copied to the path the cluster pulls
# from (so nothing can swap a tag between the check and the copy).
import_layout() {
  local layout="$1" index="$2" item dst d
  local -A digest=()
  while read -r item dst; do
    oras cp -r --from-oci-layout "${layout}:${item}" --to-plain-http "${SITE_REGISTRY}/incoming/${dst}" >/dev/null
    digest[${dst}]="$(oras resolve --plain-http "${SITE_REGISTRY}/incoming/${dst}")"
  done <"${index}"
  while read -r item dst; do
    d="${digest[${dst}]}"
    if ! "${VERIFY[@]}" --key "${VENDOR_KEY}" "${SITE_REGISTRY}/incoming/${dst%:*}@${d}" >/dev/null 2>&1; then
      echo "  signature check FAILED for ${dst}: nothing from this drive was imported" >&2; exit 1
    fi
    echo "  signature OK  ${dst} ${d:0:19}"
  done <"${index}"
  while read -r item dst; do
    oras cp -r --from-plain-http "${SITE_REGISTRY}/incoming/${dst%:*}@${digest[${dst}]}" \
      --to-plain-http "${SITE_REGISTRY}/${dst}" >/dev/null
    echo "  imported      ${dst}"
  done <"${index}"
}
