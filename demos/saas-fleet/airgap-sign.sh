#!/usr/bin/env bash
# ./airgap-sign.sh <version>: sign an approved air-gap release outside Kargo.
# Normally the byoc-airgap promotion does this (custom step
# saas-fleet-airgap-release); this runs the same tool on the laptop, for a
# release approved before signing was set up (00-setup.sh uses it for the
# version Git already pins). Reads airgap/hooli as committed on the branch.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
V="${1:?release version, e.g. 0.11.2}"
REPO="$(git -C "${DIR}" rev-parse --show-toplevel)"; REF="origin/${GIT_BRANCH}"
W="${SF_DIR}/out/sign-src"; rm -rf "${W}"; mkdir -p "${W}"; trap 'rm -rf "${W}"' EXIT
git -C "${REPO}" fetch -q origin "${GIT_BRANCH}"
git -C "${REPO}" archive "${REF}" demos/saas-fleet/airgap/hooli | tar -x -C "${W}"
approved="$(yq -r '.version' "${W}/demos/saas-fleet/airgap/hooli/Chart.yaml")"
[[ "${approved}" == "${V}" ]] || {
  echo "byoc-airgap is at ${approved} on ${REF}, not ${V}: promote it in Kargo first." >&2; exit 1; }
with_key rt airgap-release.sh /out/sign-src/demos/saas-fleet/airgap/hooli "${RELEASE_REPO}" "${CHART_REPO}"
