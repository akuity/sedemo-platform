#!/usr/bin/env bash
# shellcheck disable=SC2015 # pass, warn and fail always succeed, so A && pass || fail is safe
# Check that this checkout can build the demo on the configured Akuity org,
# instances and Git fork (lib.sh settings, config.env). 00-setup.sh runs it
# first; run it on its own any time. Never prints credentials.
#   FAIL  setup would break: fix it first (exit 1)
#   WARN  likely a problem; read the message
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib.sh
source "${DIR}/lib.sh"
fails=0
pass() { printf 'PASS  %s\n' "$1"; }
warn() { printf 'WARN  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

echo "Settings: org ${AKUITY_ORG}, Argo CD ${ARGOCD_INSTANCE} (${ARGOCD_SERVER}),"
echo "          Kargo ${KARGO_INSTANCE} (${KARGO_API}), repo ${REPO_URL} @ ${GIT_BRANCH}"
[[ -f "${SF_CONFIG}" ]] && echo "          from ${SF_CONFIG} and defaults" || echo "          (no ${SF_CONFIG##*/}: defaults and environment)"

missing=()
for t in docker kind kubectl helm oras yq jq curl envsubst openssl git akuity argocd kargo; do
  command -v "${t}" >/dev/null || missing+=("${t}")
done
(( ${#missing[@]} == 0 )) && pass "tools on PATH" || fail "missing tools: ${missing[*]}"

# Logins (make login).
akuity org list >/dev/null 2>&1 && pass "akuity logged in" || fail "akuity not logged in: make login ONLY=akuity"
grep -q 'Logged In: true' <<<"$(argo account get-user-info 2>/dev/null)" \
  && pass "argocd logged in (${ARGOCD_CONTEXT})" || fail "argocd not logged in: make login ONLY=argocd"
kargo get projects >/dev/null 2>&1 && pass "kargo logged in (${KARGO_API})" || fail "kargo not logged in: make login ONLY=kargo"

# Instances.
inst=$(akuity argocd instance get "${ARGOCD_INSTANCE}" --organization-name "${AKUITY_ORG}" -o json 2>/dev/null)
if [[ -n "${inst}" ]]; then
  pass "Argo CD instance ${ARGOCD_INSTANCE} found"
  # akuity argocd apply (AppProject, ApplicationSet, repo Secret) needs it.
  [[ "$(jq -r '.spec.declarativeManagementEnabled // false' <<<"${inst}")" == true ]] \
    && pass "Argo CD declarative management on" \
    || fail "Argo CD declarative management is off: turn it on in the instance settings"
  # ARGOCD_SERVER is also the argocd CLI's own variable: one exported for
  # another Argo CD would point the verification Job at the wrong server.
  host=$(jq -r '.hostname // empty' <<<"${inst}")
  [[ -z "${host}" || "${host}" == "${ARGOCD_SERVER}" ]] && pass "ARGOCD_SERVER matches the instance" \
    || fail "ARGOCD_SERVER is ${ARGOCD_SERVER} but ${ARGOCD_INSTANCE} is ${host} (unset ARGOCD_SERVER in your shell, or make config FORCE=1)"
  id=$(jq -r '.id // empty' <<<"${inst}")
  [[ -z "${ARGOCD_INSTANCE_ID:-}" || "${ARGOCD_INSTANCE_ID}" == "${id}" ]] \
    || fail "ARGOCD_INSTANCE_ID is ${ARGOCD_INSTANCE_ID} but ${ARGOCD_INSTANCE} is ${id}"
else
  fail "Argo CD instance ${ARGOCD_INSTANCE} not found in org ${AKUITY_ORG}"
fi
akuity kargo instance get "${KARGO_INSTANCE}" --organization-name "${AKUITY_ORG}" -o json >/dev/null 2>&1 \
  && pass "Kargo instance ${KARGO_INSTANCE} found" || fail "Kargo instance ${KARGO_INSTANCE} not found in org ${AKUITY_ORG}"

# Git: this checkout must push and fetch the same repo and branch the
# instances track (release.sh commits nothing, but bundle.sh and the tests
# read origin/${GIT_BRANCH}, where Kargo commits).
origin_https=$(repo_https "$(git -C "${DIR}" remote get-url origin 2>/dev/null)")
[[ "${origin_https}" == "${REPO_URL}" ]] && pass "origin is ${REPO_URL}" \
  || warn "origin is ${origin_https:-unset}, REPO_URL is ${REPO_URL}: clone your fork, or set REPO_URL to it"
git -C "${DIR}" ls-remote --exit-code --heads origin "${GIT_BRANCH}" >/dev/null 2>&1 \
  && pass "branch ${GIT_BRANCH} exists on origin" || fail "branch ${GIT_BRANCH} is not on origin: push it first"

# Kargo commits every promotion to REPO_URL: it needs credentials that can push.
covered=""
while IFS=$'\t' read -r name url regex; do
  [[ -n "${url}" ]] || continue
  if [[ "${regex}" == true ]]; then [[ "${REPO_URL}" =~ ${url} ]] && covered="${name}"
  else [[ "${url%.git}" == "${REPO_URL}" ]] && covered="${name}"; fi
  [[ -n "${covered}" ]] && break
done < <({ kargo get repo-credentials --shared -o json 2>/dev/null
           kargo get repo-credentials --project "${PROJECT}" -o json 2>/dev/null; } \
         | jq -r '.items[]? | select(.metadata.labels["kargo.akuity.io/cred-type"] == "git")
                  | [.metadata.name, (.stringData.repoURL // ""), (.stringData.repoURLIsRegex // "false")] | @tsv')
[[ -n "${covered}" ]] && pass "Kargo git credentials for ${REPO_URL} (${covered}; write access not checked)" \
  || fail "no Kargo git credentials match ${REPO_URL}: Kargo cannot push promotions (README: Run it yourself, step 3)"

# Argo CD reads REPO_URL: public, or credentials in the instance.
# Anonymous read: no credential helpers, no prompts.
argo_creds() {
  local p
  grep -qxF "${REPO_URL}" <<<"$(argo repo list -o url 2>/dev/null)" && return 0
  while read -r p; do [[ -n "${p}" && "${REPO_URL}" == "${p}"* ]] && return 0; done \
    <<<"$(argo repocreds list -o url 2>/dev/null)"
  return 1
}
if GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false git -c credential.helper= \
     ls-remote "${REPO_URL}" HEAD >/dev/null 2>&1; then
  pass "${REPO_URL} readable without credentials"
elif argo_creds; then
  pass "Argo CD has credentials for ${REPO_URL}"
else
  warn "cannot tell whether Argo CD can read ${REPO_URL}: if it is private, add it (README: Run it yourself, step 4)"
fi

echo
(( fails == 0 )) && echo "preflight OK" || { echo "preflight: ${fails} FAIL" >&2; exit 1; }
