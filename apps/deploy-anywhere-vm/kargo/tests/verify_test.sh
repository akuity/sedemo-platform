#!/usr/bin/env bash
# Tests for apps/deploy-anywhere-vm/kargo/verify.sh (the vm-health
# verification script).
#
# Each case builds a fixture tree for a stub server that plays the
# rollouts-demo app on a VM (/env, /color, /), runs verify.sh against it with
# POSIX sh, and checks the exit code and output. Hosts are 127.0.0.1:<port>:
# a stub's port, or a closed one for a VM that does not answer.
#
# Requires: bash, python3, curl, jq, yq (mikefarah v4).
# VERIFY_SH selects the shell that runs verify.sh (default: sh).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
kargo_dir="$(dirname "$here")"
script="$kargo_dir/verify.sh"
template="$kargo_dir/analysis-template.yaml"

work="$(mktemp -d)"
server_pids=()
stop_servers() {
  local pid
  for pid in ${server_pids[@]+"${server_pids[@]}"}; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  server_pids=()
}
cleanup() {
  stop_servers
  rm -rf "$work"
}
trap cleanup EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   - $1"; }
not_ok() {
  fail=$((fail + 1))
  echo "FAIL - $1"
  if [ -n "${2:-}" ]; then printf '%s\n' "$2" | sed 's/^/       /'; fi
}

# ---- fixture helpers ------------------------------------------------------

# new_fixture <name>: fresh fixture root, exported as $fx
new_fixture() {
  fx="$work/$1"
  mkdir -p "$fx"
}

# app <color error %> <semver> <stage> [index body] [index status]
# The rollouts-demo app: /env reports namespace, semver and stage (same JSON
# shape as the real app), /color returns 500 for the given percent of
# requests (stub_server.py .error_rate), / serves the HTML page.
app() {
  echo '"blue"' > "$fx/color"
  echo "$1" > "$fx/color.error_rate"
  printf '{"namespace":"vm-%s","semver":"%s","stage":"%s"}' "$3" "$2" "$3" > "$fx/env"
  printf '%s\n' "${4:-<html><head><title>Argo Rollouts Demo</title></head><body></body></html>}" > "$fx/_root"
  if [ -n "${5:-}" ]; then echo "$5" > "$fx/_root.status"; fi
}

# start_server: serves $fx on a free port; sets $host
start_server() {
  local portfile="$fx.port"
  python3 "$here/stub_server.py" "$fx" "$portfile" &
  server_pids+=("$!")
  for _ in $(seq 1 50); do [ -s "$portfile" ] && break; sleep 0.1; done
  [ -s "$portfile" ] || { echo "stub server did not start"; exit 2; }
  host="127.0.0.1:$(cat "$portfile")"
}

# closed_port: prints a local port nothing listens on
closed_port() {
  python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# run_hosts <stage> <hosts> [smoke] [appVersion]: runs verify.sh, then stops
# all stubs; sets $rc, $out and $elapsed. READY_TIMEOUT is $ready_timeout.
ready_timeout=2
run_hosts() {
  local t0
  t0=$(date +%s)
  set +e
  out="$(
    STAGE="$1" HOSTS="$2" SMOKE="${3:-false}" APP_VERSION="${4:-}" \
    READY_TIMEOUT="$ready_timeout" READY_INTERVAL=1 HTTP_ATTEMPTS=2 HTTP_INTERVAL=0 \
    ${VERIFY_SH:-sh} "$script" 2>&1
  )"
  rc=$?
  set -e
  elapsed=$(( $(date +%s) - t0 ))
  stop_servers
}

# run_verify <stage> [smoke] [appVersion]: run_hosts against one stub on $fx
run_verify() {
  start_server
  run_hosts "$1" "$host" "${2:-false}" "${3:-}"
}

expect() { # <name> <want rc> [substring...]
  local name="$1" want="$2" s; shift 2
  if [ "$rc" -ne "$want" ]; then not_ok "$name (exit $rc, want $want)" "$out"; return; fi
  for s in "$@"; do
    case "$out" in *"$s"*) ;; *) not_ok "$name (output lacks '$s')" "$out"; return ;; esac
  done
  ok "$name"
}

# expect_not_failed <name> <host>: no FAIL line mentions the host
expect_not_failed() {
  local failed
  failed="$(printf '%s\n' "$out" | grep '^FAIL' || true)"
  case "$failed" in *"$2"*) not_ok "$1" "$out" ;; *) ok "$1" ;; esac
}

expect_at_least() { # <name> <seconds>
  if [ "$elapsed" -ge "$2" ]; then ok "$1 (${elapsed}s >= $2s)"; else not_ok "$1 (${elapsed}s < $2s)" "$out"; fi
}

expect_at_most() { # <name> <seconds>
  if [ "$elapsed" -le "$2" ]; then ok "$1 (${elapsed}s <= $2s)"; else not_ok "$1 (${elapsed}s > $2s)" "$out"; fi
}

[ -f "$script" ] || { echo "FAIL - $script does not exist"; exit 1; }

# ---- host list and readiness ----------------------------------------------

run_hosts dev ""
expect "HOSTS empty -> fail, not vacuous pass" 1 "no hosts"

run_hosts dev "  "
expect "HOSTS blank -> fail, not vacuous pass" 1 "no hosts"

ready_timeout=3
closed="127.0.0.1:$(closed_port)"
run_hosts dev "$closed"
expect "host refuses connections -> fail naming it" 1 "FAIL $closed"
expect_at_least "refusing host is retried until READY_TIMEOUT" 3

# A DNS label over 63 characters fails to resolve without a network query.
unresolvable="$(printf 'x%.0s' {1..64}).internal:8080"
run_hosts dev "$unresolvable"
expect "host does not resolve -> fail naming it" 1 "FAIL $unresolvable"
expect_at_least "unresolvable host is retried until READY_TIMEOUT" 3

ready_timeout=30
new_fixture late
app 0 50-blue dev
late_port="$(closed_port)"
( sleep 3; exec python3 "$here/stub_server.py" "$fx" "$fx.port" "$late_port" ) &
server_pids+=("$!")
run_hosts dev "127.0.0.1:$late_port" false 50-blue
expect "host refuses at first, then answers -> pass" 0 "waiting" "ok 127.0.0.1:$late_port"

new_fixture two-good
app 0 50-blue prod-east
start_server
good="$host"
new_fixture two-bad
app 100 50-blue prod-east
start_server
bad="$host"
run_hosts prod-east "$good $bad" false 50-blue
expect "two hosts, one failing its checks -> fail naming it" 1 "ok $good" "FAIL $bad" "/color"
expect_not_failed "two hosts, one failing its checks: the good host is not in a FAIL line" "$good"

ready_timeout=2
new_fixture two-one-down
app 0 50-blue prod-east
start_server
good="$host"
closed="127.0.0.1:$(closed_port)"
run_hosts prod-east "$good $closed" false 50-blue
expect "two hosts, one never answering -> fail naming it" 1 "FAIL $closed"
expect_not_failed "two hosts, one never answering: the good host is not in a FAIL line" "$good"

ready_timeout=30
new_fixture env-500
app 0 50-blue dev
echo 500 > "$fx/env.status"
run_verify dev false 50-blue
expect "/env answers 500 -> fail with the status" 1 "FAIL $host" "/env returned 500"
expect_at_most "/env 500 does not wait out READY_TIMEOUT" 10

# ---- cases kept from vm-demo ----------------------------------------------

new_fixture healthy
app 0 50-blue dev
run_verify dev false 50-blue
expect "1 VM healthy -> pass" 0 "ok $host" "0%"

new_fixture color-all-fail
app 100 50-blue dev
run_verify dev false 50-blue
expect "/color 100% errors -> fail fast after 5 samples, naming the VM and rate" 1 "FAIL $host" "/color" "100%" "5 of 5 sampled"

new_fixture color-25
app 25 50-blue dev
run_verify dev false 50-blue
expect "/color 25% errors (> 20%) -> fail with rate" 1 "FAIL $host" "/color error rate"

new_fixture color-20
app 20 50-blue dev
run_verify dev false 50-blue
expect "/color 20% errors (not > 20%) -> pass, rate printed" 0 "ok $host" "20%"

new_fixture color-slow
app 0 50-blue dev
echo 3 > "$fx/color.delay"
run_verify dev false 50-blue
expect "/color slower than the 2s sample timeout -> fail" 1 "FAIL $host" "/color" "5 of 5 sampled"
expect_at_most "slow /color fails fast" 20

new_fixture semver
app 0 50-blue dev
run_verify dev false 51-yellow
expect "/env semver differs from promoted tag -> fail" 1 "FAIL $host" "51-yellow"
expect_at_most "wrong semver does not wait out READY_TIMEOUT" 10

new_fixture stage
app 0 50-blue qa
run_verify dev false 50-blue
expect "/env stage differs from the Stage -> fail" 1 "FAIL $host" "stage"

new_fixture smoke-ok
app 0 50-blue qa
run_verify qa true 50-blue
expect "qa smoke: / is HTML -> pass" 0 "ok $host" "smoke ok"

new_fixture smoke-page
app 0 50-blue qa "Hello"
run_verify qa true 50-blue
expect "qa smoke: / lacks <html -> fail" 1 "FAIL $host" "<html"

new_fixture smoke-500
app 0 50-blue qa "" 500
run_verify qa true 50-blue
expect "qa smoke: / returns 500 -> fail" 1 "FAIL $host" "/ returned 500"

# ---- inline copy in the AnalysisTemplate ----------------------------------

if [ -f "$template" ]; then
  # Through files, not $(...), so a trailing newline counts too.
  yq -o=json 'select(.kind == "AnalysisTemplate")' "$template" |
    jq -j '.spec.metrics[0].provider.job.spec.template.spec.containers[0].args[0]' > "$work/inline.sh"
  if cmp -s "$work/inline.sh" "$script"; then
    ok "analysis-template.yaml inline script equals verify.sh"
  else
    not_ok "analysis-template.yaml inline script differs from verify.sh" \
      "$(diff "$work/inline.sh" "$script" | head -20)"
  fi
else
  not_ok "analysis-template.yaml does not exist"
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
