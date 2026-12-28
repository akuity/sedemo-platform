# shellcheck shell=bash
# shellcheck disable=SC2034 # used by the scripts that source this file
# Shared by airgap-release.sh and vendor.sh (installed as /usr/local/lib/rt-lib.sh).
# Signing is by key, without a transparency log: the site is offline and
# checks every signature against the vendor key it pinned at install.
set -euo pipefail
export HOME="${TMPDIR:-/tmp}"   # cosign and helm keep caches under HOME
PLAT="linux/$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
SIGN=(cosign sign --yes --key env://COSIGN_KEY --use-signing-config=false --tlog-upload=false
      --allow-http-registry --allow-insecure-registry)
VERIFY=(cosign verify --rekor-threshold=0 --allow-http-registry --allow-insecure-registry)

# site_path <image>: where the image lives in the release repo and at the site.
# The site's containerd mirror serves every upstream registry from the site
# registry's root, so the registry host goes: quay.io/akuity/agent:1 ->
# akuity/agent:1, nginx:1 -> library/nginx:1.
site_path() {
  local i="$1" first="${1%%/*}"
  if [[ "${i}" == */* && ( "${first}" == *.* || "${first}" == *:* || "${first}" == localhost ) ]]; then
    i="${i#*/}"
  fi
  [[ "${i}" == */* ]] || i="library/${i}"
  echo "${i}"
}

# quiet <command...>: run it silently, but print its output if it fails.
quiet() { local o; o="$("$@" 2>&1)" || { echo "FAILED: $*" >&2; echo "${o}" >&2; return 1; }; }

# sign_into <repo> <path:tag> <index file>: sign <repo>/<path> by digest and
# record "<path:tag> <digest>" in the index.
sign_into() {
  local d; d="$(oras resolve --plain-http "$1/$2")"
  quiet "${SIGN[@]}" "$1/${2%:*}@${d}"
  echo "$2 ${d}" >> "$3"; echo "  signed ${2} ${d:0:19}"
}

# push_index <repo> <path:tag> <index file>: push the index as an artifact and
# sign it. The index is what the export trusts: every entry's digest is pinned.
push_index() {
  local dir="${3%/*}" d
  (cd "${dir}" && quiet oras push --plain-http "$1/$2" "${3##*/}:text/plain")
  d="$(oras resolve --plain-http "$1/$2")"
  quiet "${SIGN[@]}" "$1/${2%:*}@${d}"
}
