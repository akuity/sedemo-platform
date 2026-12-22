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

# appset_count <appset-file>: how many Applications the ApplicationSet would
# generate now. `argocd appset generate -o json` prints a bare object for one
# app and nothing for none, so slurp the stream before counting.
appset_count() {
  argocd --argocd-context "${ARGOCD_CONTEXT:-argo.akpdemoapps.link}" appset generate "$1" -o json 2>/dev/null \
    | jq -s '[.[] | if type == "array" then .[] else . end | select(. != null)] | length'
}

# tier_version <tier>: the bootstrap chart version a tier pins in Git, on the
# remote branch (Kargo pushes there; the local checkout may be behind).
tier_version() {
  git -C "${SF_DIR:?source lib.sh first}" fetch -q origin "${GIT_BRANCH}"
  git -C "${SF_DIR}" show "origin/${GIT_BRANCH}:demos/saas-fleet/tiers/$1/Chart.yaml" \
    | yq -r '.dependencies[] | select(.name == "saas-bootstrap") | .version'
}

# Kargo Freight history entries hold items keyed by origin
# ("Warehouse/bootstrap"), not a flat list.
# stage_json <stage>: the Stage as JSON.
stage_json() { kargo get stage "$1" --project "${PROJECT:-saas-fleet}" -o json 2>/dev/null; }
# stage_now <stage>: "<chart version> <verification phase> <freight name>" of the current Freight.
stage_now() {
  stage_json "$1" | jq -r '.status.freightHistory[0] as $h
    | ((($h.items) // {}) | to_entries[0].value // {}) as $f
    | "\([$f.charts[]?.version][0] // "-") \($h.verificationHistory[0].phase // "-") \($f.name // "-")"'
}
# wait_stage <stage> <version> <phase> <timeout s>: wait until the Stage's
# current Freight is <version> with verification <phase> ("-" = any).
wait_stage() {
  local s="$1" v="$2" ph="$3" t="$4" now i=0
  while (( i < t )); do
    now="$(stage_now "${s}")"
    read -r nv np _ <<<"${now}"
    [[ "${nv}" == "${v}" && ( "${ph}" == - || "${np}" == "${ph}" ) ]] && return 0
    sleep 5; i=$((i + 5))
  done
  echo "  ${s}: wanted ${v} ${ph}, have ${now} after ${t}s" >&2; return 1
}
# next_minor: the next unused x.Y.0 in the chart registry.
next_minor() {
  curl -s "http://localhost:${REGISTRY_HOST_PORT:-5001}/v2/saas-fleet/saas-bootstrap/tags/list" \
    | jq -r '.tags[]' | sort -V | tail -1 | awk -F. '{print $1 "." $2 + 1 ".0"}'
}
# history_phase <stage> <version>: latest verification phase recorded for
# <version> anywhere in the Stage's Freight history ("-" if never there).
history_phase() {
  stage_json "$1" | jq -r --arg v "$2" '[.status.freightHistory[]
    | select([.items[]?.charts[]?.version] | index($v)) | .verificationHistory[0].phase // "-"][0] // "-"'
}
