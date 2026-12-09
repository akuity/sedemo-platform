# shellcheck shell=bash
# Assertion helpers for the saas-fleet build checks. Source after lib.sh.

# assert_eq <description> <expected> <actual>
assert_eq() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS  %s (%s)\n' "$1" "$3"
  else
    printf 'FAIL  %s: expected %s, got %s\n' "$1" "$2" "${3:-<empty>}"
    return 1
  fi
}

# app_field <app> <jq-path>: one field of an Argo CD Application.
app_field() {
  argocd --argocd-context "${ARGOCD_CONTEXT:-argo.akpdemoapps.link}" app get "$1" -o json 2>/dev/null \
    | jq -r "$2 // empty"
}

# tier_version <tier>: the bootstrap chart version a tier pins in Git.
tier_version() {
  yq -r '.dependencies[] | select(.name == "saas-bootstrap") | .version' \
    "${SF_DIR:?source lib.sh first}/tiers/$1/Chart.yaml"
}
