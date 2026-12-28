#!/usr/bin/env bash
# Log in to Akuity, Argo CD and Kargo for the demo. Run in a normal terminal:
# SSO opens a browser and the CLIs prompt.
#   ./login.sh                 all three
#   ./login.sh kargo argocd    only those
# Point at another platform, Argo CD or Kargo instance with environment
# variables (or make variables: make login KARGO_API=https://kargo.example.com):
#   AKUITY_SERVER   default https://akuity.cloud
#   ARGOCD_SERVER   default argo.akpdemoapps.link (scheme optional)
#   KARGO_API       default https://kargo.akpdemoapps.link (https:// added if missing)
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"

run() { echo "+ $*"; "$@"; }

# Each login_* returns non-zero when the login or its check fails; the loop
# reports it and carries on with the other targets.
login_akuity() {
  run akuity login --server "${AKUITY_SERVER}" || return 1
  akuity org list --server "${AKUITY_SERVER}" >/dev/null || return 1
  echo "  akuity: OK (${AKUITY_SERVER})"
}
login_argocd() {
  run argocd login "${ARGOCD_SERVER}" --sso --grpc-web --name "${ARGOCD_CONTEXT}" || return 1
  # get-user-info exits 0 even when logged out; check what it says.
  grep -q 'Logged In: true' <<<"$(argo account get-user-info 2>/dev/null)" || return 1
  echo "  argocd: OK (${ARGOCD_SERVER}, context ${ARGOCD_CONTEXT})"
}
login_kargo() {
  run kargo login "${KARGO_API}" --sso || return 1
  kargo get projects >/dev/null || return 1
  echo "  kargo: OK (${KARGO_API})"
}

targets=("$@")
(( ${#targets[@]} )) || targets=(akuity argocd kargo)
for t in "${targets[@]}"; do
  case "${t}" in akuity|argocd|kargo) ;; *)
    echo "unknown login target '${t}' (akuity, argocd or kargo)" >&2; exit 2 ;;
  esac
done
failed=()
for t in "${targets[@]}"; do
  "login_${t}" || { echo "  ${t}: FAILED" >&2; failed+=("${t}"); }
done
(( ${#failed[@]} == 0 )) || { echo "login failed: ${failed[*]}" >&2; exit 1; }
