#!/bin/sh
# vm-health verification for the deploy-anywhere-vm Kargo project.
#
# This file is the tested source. analysis-template.yaml carries an inline
# copy (tests/verify_test.sh asserts they are identical), so edit here and
# paste it there.
#
# Waits until every host in HOSTS answers GET /env with any HTTP status, then
# checks the rollouts-demo app on every host:
#   - GET /env: stage must equal STAGE, semver must equal APP_VERSION;
#   - GET /color COLOR_SAMPLES times: fails when more than
#     COLOR_MAX_ERROR_PCT percent are non-200 (the rate is printed);
#   - SMOKE=true: GET / must return 200 and an HTML page.
# Exits non-zero, naming the host and the reason, when a host does not answer
# within READY_TIMEOUT or any check fails. Never passes with zero hosts.
#
# Required env: STAGE, HOSTS (space-separated host:port).
# Optional env: SMOKE (false), APP_VERSION (empty skips the semver check),
#   COLOR_SAMPLES (20), COLOR_MAX_ERROR_PCT (20),
#   COLOR_TIMEOUT (2s per /color request),
#   READY_TIMEOUT (300s), READY_INTERVAL (5s), HTTP_ATTEMPTS (3),
#   HTTP_INTERVAL (5s).
set -u

: "${STAGE:?STAGE is required}"
HOSTS="${HOSTS:-}"
SMOKE="${SMOKE:-false}"
APP_VERSION="${APP_VERSION:-}"
COLOR_SAMPLES="${COLOR_SAMPLES:-20}"
COLOR_MAX_ERROR_PCT="${COLOR_MAX_ERROR_PCT:-20}"
COLOR_TIMEOUT="${COLOR_TIMEOUT:-2}"
READY_TIMEOUT="${READY_TIMEOUT:-300}"
READY_INTERVAL="${READY_INTERVAL:-5}"
HTTP_ATTEMPTS="${HTTP_ATTEMPTS:-3}"
HTTP_INTERVAL="${HTTP_INTERVAL:-5}"

count=0
for host in $HOSTS; do
  count=$((count + 1))
done
if [ "$count" -eq 0 ]; then
  echo "FAIL: no hosts to verify for stage $STAGE (HOSTS is empty)"
  exit 1
fi

if ! command -v curl >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  apk add --no-cache -q curl jq >/dev/null || {
    echo "FAIL: curl and jq are required and could not be installed"
    exit 1
  }
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# ---- readiness: wait until every host answers /env ------------------------
# A VM may be waking up, or just replaced at a new address. Each try is a new
# curl process, so the name is resolved again every time.
deadline=$(( $(date +%s) + READY_TIMEOUT ))
pending="$HOSTS"
while :; do
  waiting=""
  : > "$tmp/unready"
  for host in $pending; do
    code="$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "http://$host/env" 2>"$tmp/curl.err")"
    if [ "${code:-000}" = "000" ]; then
      waiting="$waiting $host"
      echo "FAIL $host: no HTTP answer from /env after ${READY_TIMEOUT}s: $(cat "$tmp/curl.err")" >> "$tmp/unready"
    fi
  done
  [ -n "$waiting" ] || break
  if [ "$(date +%s)" -ge "$deadline" ]; then
    cat "$tmp/unready"
    exit 1
  fi
  echo "waiting for an HTTP answer from:$waiting"
  pending="$waiting"
  sleep "$READY_INTERVAL"
done

# ---- checks ---------------------------------------------------------------

# fetch <url> <outfile>: GET with retries; succeeds on HTTP 200. Leaves the
# last status code in $code and the body in <outfile>.
fetch() {
  attempt=1
  while :; do
    code="$(curl -sS --max-time 5 -o "$2" -w '%{http_code}' "$1" 2>"$tmp/curl.err")" || code="000"
    [ "$code" = "200" ] && return 0
    [ "$attempt" -ge "$HTTP_ATTEMPTS" ] && break
    attempt=$((attempt + 1))
    sleep "$HTTP_INTERVAL"
  done
  [ "$code" != "000" ] || cat "$tmp/curl.err" > "$2"
  return 1
}

failures=0
fail_vm() {
  echo "FAIL $1: $2"
  failures=$((failures + 1))
}

for host in $HOSTS; do
  base="http://$host"

  # /env reports what the VM is actually running.
  if ! fetch "$base/env" "$tmp/env"; then
    fail_vm "$host" "/env returned $code: $(head -c 300 "$tmp/env")"
    continue
  fi
  semver="$(jq -r '.semver // ""' "$tmp/env" 2>/dev/null)"
  envstage="$(jq -r '.stage // ""' "$tmp/env" 2>/dev/null)"
  if [ "$envstage" != "$STAGE" ]; then
    fail_vm "$host" "/env reports stage '$envstage', expected $STAGE"
    continue
  fi
  if [ -n "$APP_VERSION" ] && [ "$semver" != "$APP_VERSION" ]; then
    fail_vm "$host" "/env reports semver '$semver', expected promoted $APP_VERSION"
    continue
  fi

  # /color is the app's real request path; ERROR_RATE makes it return 500s.
  # Stop as soon as the error budget for all COLOR_SAMPLES is exceeded: the
  # verdict can no longer change, and a slow bad config fails in seconds.
  errors=0
  i=0
  while [ "$i" -lt "$COLOR_SAMPLES" ]; do
    c="$(curl -s --max-time "$COLOR_TIMEOUT" -o /dev/null -w '%{http_code}' "$base/color")" || c="000"
    [ "$c" = "200" ] || errors=$((errors + 1))
    i=$((i + 1))
    [ $((errors * 100)) -gt $((COLOR_MAX_ERROR_PCT * COLOR_SAMPLES)) ] && break
  done
  rate=$((errors * 100 / i))
  if [ $((errors * 100)) -gt $((COLOR_MAX_ERROR_PCT * COLOR_SAMPLES)) ]; then
    fail_vm "$host" "/color error rate ${rate}% ($errors of $i sampled non-200, timeout ${COLOR_TIMEOUT}s), limit ${COLOR_MAX_ERROR_PCT}% of $COLOR_SAMPLES"
    continue
  fi

  smoked=""
  if [ "$SMOKE" = "true" ]; then
    if ! fetch "$base/" "$tmp/index"; then
      fail_vm "$host" "/ returned $code"
      continue
    fi
    if ! grep -qi "<html" "$tmp/index"; then
      fail_vm "$host" "/ does not return an HTML page (no <html)"
      continue
    fi
    smoked=", smoke ok"
  fi
  echo "ok $host: semver $semver, stage $envstage, /color error rate ${rate}% ($errors of $COLOR_SAMPLES)$smoked"
done

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures VM(s) failed verification for stage $STAGE"
  exit 1
fi
echo "PASS: $count VM(s) healthy for stage $STAGE"
