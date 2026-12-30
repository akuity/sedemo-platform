#!/usr/bin/env bash
# new-freight.sh - create fresh deploy-anywhere-vm Freight on demand, for a live demo.
#
# Usage:
#   apps/deploy-anywhere-vm/scripts/new-freight.sh app  [--latency SECONDS] [--error-rate PCT] [--dry-run]
#   apps/deploy-anywhere-vm/scripts/new-freight.sh base [--no-wait] [--dry-run]
#
# app   Commits to akuity/sedemo-monorepo vm-app/config-chart, which the
#       "app" Warehouse watches. With no flags it bumps the chart's
#       patch version: a clean app update, paired with the newest image tag.
#       --latency / --error-rate set the /color latency and error rate instead,
#       for the bad-build and auto-rollback beat; pass 0 for both to restore.
#       Verification (kargo/verify.sh) gives each /color request 2s and fails
#       above a 20% error rate, so --latency 10 or --error-rate 50 fails it.
#       It does NOT publish a new image tag: the rollouts-app image is shared
#       with other demos, so a new tag would create Freight in their projects.
#       WARNING: app also creates Freight in vm-demo until that demo is
#       removed, because its "app" Warehouse watches the same chart.
# base  Dispatches aws-bake-base-image in akuity/sedemo-vm-infra (Packer
#       builds an AMI). The bake commits aws/images/base.json, which the
#       "base-image" Warehouse turns into Freight.
#
# Both refresh the Warehouse with the kargo CLI (when it is logged in) so the
# Freight shows up at once instead of on the 5m poll.
#
# Requires: gh (logged in, write access to both repos), base64, awk.
# Optional: kargo CLI logged in to the Kargo instance.

set -euo pipefail

MONOREPO="akuity/sedemo-monorepo"
CHART_DIR="vm-app/config-chart"
INFRA_REPO="akuity/sedemo-vm-infra"
BAKE_WORKFLOW="aws-bake-base-image.yml"
PROJECT="deploy-anywhere-vm"

usage() {
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

die() {
  echo "error: $*" >&2
  exit 1
}

need() {
  command -v "$1" >/dev/null 2>&1 || die "$1 not found on PATH"
}

# fetch_file <path>: prints "<sha>" on line 1 and the decoded file after it.
fetch_file() {
  gh api "repos/${MONOREPO}/contents/$1?ref=main" --jq '.sha'
  gh api "repos/${MONOREPO}/contents/$1?ref=main" --jq '.content' | base64 --decode
}

# put_file <path> <sha> <new-content-file> <message>
put_file() {
  gh api --method PUT "repos/${MONOREPO}/contents/$1" \
    -f message="$4" \
    -f content="$(base64 <"$3" | tr -d '\n')" \
    -f sha="$2" \
    -f branch=main \
    --jq '.commit.sha'
}

refresh_warehouse() {
  if command -v kargo >/dev/null 2>&1 &&
    kargo refresh warehouse "$1" --project "$PROJECT" >/dev/null 2>&1; then
    echo "Refreshed Warehouse $1; the new Freight should appear within a minute."
  else
    echo "Could not refresh Warehouse $1 with the kargo CLI; it polls every 5m."
  fi
}

cmd_app() {
  local latency="" error_rate="" dry_run=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --latency) latency="${2:-}"; shift 2 ;;
      --error-rate) error_rate="${2:-}"; shift 2 ;;
      --dry-run) dry_run=true; shift ;;
      *) usage ;;
    esac
  done
  [[ -z "$latency" || "$latency" =~ ^[0-9]+$ ]] || die "--latency must be a whole number of seconds"
  if [[ -n "$error_rate" ]]; then
    [[ "$error_rate" =~ ^[0-9]+$ && "$error_rate" -le 100 ]] || die "--error-rate must be 0-100"
  fi

  local path sha msg
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT

  if [[ -z "$latency" && -z "$error_rate" ]]; then
    path="${CHART_DIR}/Chart.yaml"
    fetch_file "$path" >"$tmp/raw"
    sha="$(head -n 1 "$tmp/raw")"
    tail -n +2 "$tmp/raw" >"$tmp/old"
    awk '
      /^version: [0-9]+\.[0-9]+\.[0-9]+[[:space:]]*$/ {
        split($2, v, "."); printf "version: %d.%d.%d\n", v[1], v[2], v[3] + 1; found = 1; next
      }
      { print }
      END { if (!found) exit 3 }
    ' "$tmp/old" >"$tmp/new" || die "no semver 'version:' line in $path"
    msg="chore(vm-app): release config chart $(awk '/^version: /{print $2}' "$tmp/new")"
  else
    path="${CHART_DIR}/values.yaml"
    fetch_file "$path" >"$tmp/raw"
    sha="$(head -n 1 "$tmp/raw")"
    tail -n +2 "$tmp/raw" >"$tmp/old"
    awk -v lat="$latency" -v err="$error_rate" '
      lat != "" && /^latency:/ { print "latency: " lat; next }
      err != "" && /^errorRate:/ { print "errorRate: " err; next }
      { print }
    ' "$tmp/old" >"$tmp/new"
    msg="chore(vm-app): set${latency:+ latency=${latency}s}${error_rate:+ errorRate=${error_rate}%}"
  fi

  if cmp -s "$tmp/old" "$tmp/new"; then
    echo "No change to $path (values already set); no new Freight."
    return 0
  fi

  echo "Change to ${MONOREPO}/${path}:"
  diff -u "$tmp/old" "$tmp/new" | tail -n +3 || true
  if $dry_run; then
    echo "Dry run: not committing."
    return 0
  fi
  echo "Committed $(put_file "$path" "$sha" "$tmp/new" "$msg" | cut -c1-7): $msg"
  refresh_warehouse app
}

cmd_base() {
  local wait=true dry_run=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --no-wait) wait=false; shift ;;
      --dry-run) dry_run=true; shift ;;
      *) usage ;;
    esac
  done

  if $dry_run; then
    echo "Dry run: would dispatch ${BAKE_WORKFLOW} on ${INFRA_REPO}@main."
    return 0
  fi

  local before run_id
  before="$(gh run list -R "$INFRA_REPO" -w "$BAKE_WORKFLOW" -L 1 --json databaseId --jq '.[0].databaseId // 0')"
  gh workflow run "$BAKE_WORKFLOW" -R "$INFRA_REPO" --ref main
  for _ in $(seq 1 30); do
    run_id="$(gh run list -R "$INFRA_REPO" -w "$BAKE_WORKFLOW" -L 1 --json databaseId --jq '.[0].databaseId // 0')"
    [[ "$run_id" != "$before" ]] && break
    sleep 2
  done
  [[ "$run_id" != "$before" ]] || die "dispatched, but the new run did not show up; check: gh run list -R $INFRA_REPO -w $BAKE_WORKFLOW"
  echo "Bake run: https://github.com/${INFRA_REPO}/actions/runs/${run_id}"

  if ! $wait; then
    echo "Not waiting. When it finishes, the base-image Warehouse picks up aws/images/base.json."
    return 0
  fi
  gh run watch "$run_id" -R "$INFRA_REPO" --exit-status --interval 15 >/dev/null ||
    die "bake failed; see the run above"
  echo "Baked: $(gh api "repos/${INFRA_REPO}/contents/aws/images/base.json?ref=main" --jq '.content' | base64 --decode | tr -d '\n ')"
  refresh_warehouse base-image
}

need gh
need base64
need awk

case "${1:-}" in
  app) shift; cmd_app "$@" ;;
  base) shift; cmd_base "$@" ;;
  *) usage ;;
esac
