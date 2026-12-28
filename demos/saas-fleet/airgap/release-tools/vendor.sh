#!/usr/bin/env bash
# The vendor's release tooling outside Kargo (the laptop runs it in the
# sf-release-tools container, on the kind network, through lib.sh's rt):
#   vendor.sh keygen <dir>                       vendor.key/.pub (COSIGN_PASSWORD)
#   vendor.sh images <repo> <index ref>          copy + sign images listed on stdin
#   vendor.sh export <repo> <index ref> <pub> <dir>
#                                                verify, then write an OCI layout
#                                                to <dir>/layout and <dir>/index.txt
#   vendor.sh seal <dir>                         SHA256SUMS of the drive, signed
# Signing needs COSIGN_KEY (PEM) and COSIGN_PASSWORD in the environment.
# shellcheck source=rt-lib.sh
source /usr/local/lib/rt-lib.sh

case "${1:-}" in
  keygen)
    d="${2:?dir}"; [[ ! -f "${d}/vendor.key" ]] || { echo "  ${d}/vendor.key exists, kept"; exit 0; }
    : "${COSIGN_PASSWORD:?password for the new key}"
    (cd "${d}" && quiet cosign generate-key-pair --output-key-prefix vendor)
    echo "  new vendor key pair in ${d}" ;;
  images)
    REL="${2:?repo}"; IDX="${3:?index ref}"; : "${COSIGN_KEY:?vendor signing key}"
    W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT; : > "${W}/index.txt"
    while read -r img; do
      [[ -n "${img}" ]] || continue
      dst="$(site_path "${img}")"
      quiet oras cp --platform "${PLAT}" "${img}" --to-plain-http "${REL}/${dst}"
      sign_into "${REL}" "${dst}" "${W}/index.txt"
    done
    [[ -s "${W}/index.txt" ]] || { echo "no images on stdin" >&2; exit 1; }
    push_index "${REL}" "${IDX}" "${W}/index.txt"
    echo "  ${IDX}: $(wc -l < "${W}/index.txt" | tr -d ' ') images signed" ;;
  export)
    # Nothing goes on the drive that the vendor key did not sign: the index
    # first, then every artifact, fetched by the digest the index pins.
    REL="${2:?repo}"; IDX="${3:?index ref}"; PUB="${4:?public key}"; D="${5:?output dir}"
    W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
    # Resolved once: the index that is verified is the one that is read.
    di="$(oras resolve --plain-http "${REL}/${IDX}")"
    quiet "${VERIFY[@]}" --key "${PUB}" "${REL}/${IDX%:*}@${di}" \
      || { echo "${REL}/${IDX} is not signed by the vendor key" >&2; exit 1; }
    quiet oras pull --plain-http -o "${W}" "${REL}/${IDX%:*}@${di}"
    rm -rf "${D}"; mkdir -p "${D}/layout"; : > "${D}/index.txt"; n=0
    while read -r ref d; do
      quiet "${VERIFY[@]}" --key "${PUB}" "${REL}/${ref%:*}@${d}" \
        || { echo "${ref} (${d}) is not signed by the vendor key" >&2; exit 1; }
      n=$((n + 1))
      quiet oras cp -r --from-plain-http "${REL}/${ref%:*}@${d}" --to-oci-layout "${D}/layout:item${n}"
      echo "item${n} ${ref}" >> "${D}/index.txt"
      echo "  verified, exported ${ref}"
    done < "${W}/index.txt"
    (( n > 0 )) || { echo "${IDX} lists nothing" >&2; exit 1; } ;;
  seal)
    D="${2:?drive dir}"; : "${COSIGN_KEY:?vendor signing key}"
    cd "${D}"; rm -f SHA256SUMS SHA256SUMS.sigstore.json
    find . -type f -print0 | sort -z | xargs -0 sha256sum > "${TMPDIR:-/tmp}/SHA256SUMS"
    mv "${TMPDIR:-/tmp}/SHA256SUMS" SHA256SUMS
    quiet cosign sign-blob --yes --key env://COSIGN_KEY --use-signing-config=false --tlog-upload=false \
      --bundle SHA256SUMS.sigstore.json SHA256SUMS
    echo "  sealed: $(wc -l < SHA256SUMS | tr -d ' ') files in SHA256SUMS, signed" ;;
  *) echo "usage: vendor.sh keygen|images|export|seal ..." >&2; exit 2 ;;
esac
