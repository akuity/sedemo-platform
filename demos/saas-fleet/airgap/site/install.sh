#!/usr/bin/env bash
# Install at the air-gapped site, on the site's admin workstation:
#   first time:  bash /media/usb/install.sh          (trust on first use)
#   afterwards:  bash /opt/vendor-site/install.sh    (the pinned copy, e.g. an
#                agent upgrade from a newer drive; the drive's own copy refuses)
# Pins the vendor key, verifies the drive, installs the site scripts onto the
# workstation (later drives are checked by these pinned copies), imports the
# agent images (signature checked), then applies the Akuity agent, the config
# the control plane would normally push, a site-generated argocd-secret and
# the root Application. Safe to re-run with a newer drive (agent upgrade).
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${HERE}/lib.sh"
if [[ -f "${PINNED}/install.sh" && "${HERE}" != "${PINNED}" ]]; then
  echo "this site is installed: run ${PINNED}/install.sh, not the drive's copy" >&2; exit 1
fi

echo "== Vendor key and drive"
pin_key
verify_drive
I="${USB}/install"
mkdir -p "${PINNED}"
cp "${USB}"/{lib.sh,install.sh,import.sh,README.txt} "${PINNED}/"
echo "  site scripts installed in ${PINNED}"
echo "== Agent images into ${SITE_REGISTRY}"
import_layout "${I}/images/layout" "${I}/images/index.txt"
echo "== Akuity agent (State Replication, never connects) and site config"
kubectl apply -f "${I}/agent.yaml" >/dev/null
kubectl apply -f "${I}/site-config.yaml" >/dev/null
if ! kubectl -n akuity get secret argocd-secret >/dev/null 2>&1; then
  # The session signing key is made here and never leaves the site.
  kubectl -n akuity create secret generic argocd-secret \
    --from-literal=server.secretkey="$(head -c 32 /dev/urandom | base64)" --dry-run=client -o yaml \
    | kubectl label --local -f - app.kubernetes.io/part-of=argocd -o yaml | kubectl apply -f - >/dev/null
  echo "  argocd-secret generated at the site"
fi
kubectl apply -f "${I}/site-install.yaml" >/dev/null
[[ ! -f "${I}/netcheck.yaml" ]] || kubectl apply -f "${I}/netcheck.yaml" >/dev/null
echo "  applied. Each release: bash ${PINNED}/import.sh <version>"
