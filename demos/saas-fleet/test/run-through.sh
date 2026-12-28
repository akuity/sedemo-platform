#!/usr/bin/env bash
# The whole demo, scripted, timed and checked: one rehearsal end to end.
#   test/run-through.sh            run every beat
#   PAUSE=1 test/run-through.sh    wait for Enter before each beat (rehearsal)
# Beats: good release through the auto tiers; bad release stopped at internal
# and rolled back; next good release resumed; a new single-tenant environment
# created and removed; byoc-egress approved; the release approved and signed
# for the air-gapped site, exported to the drive and imported there. Versions are the next unused x.Y.0, x.Y.1, x.Y.2.
# Needs a built fleet (00-setup.sh) with no holds, and the air gap on.
set -uo pipefail
T="$(cd "$(dirname "$0")" && pwd)"; DIR="${T%/test}"
# shellcheck source=../lib.sh
source "${DIR}/lib.sh"
# shellcheck source=checks.sh
source "${T}/checks.sh"
require_kargo_demo || exit 1

START=$SECONDS; fail=0; declare -a times=()
beat() {  # beat <title>
  echo; echo "=== $1"
  if [[ -n "${PAUSE:-}" ]]; then read -r -p "  [Enter] " _; fi
  BEAT_START=$SECONDS; BEAT="$1"
}
done_beat() { times+=("$(printf '%4ss  %s' $((SECONDS - BEAT_START)) "${BEAT}")"); }
check() { "$@" || fail=1; }

base="$(next_minor)"; good="${base}"; bad="${base%.0}.1"; fix="${base%.0}.2"
grep -q AIR-GAPPED <<<"$(site_outage "$(knode "${AIRGAP_SITE}")" status)" \
  || { echo "${AIRGAP_SITE} is not air-gapped: ./airgap-net.sh airgap" >&2; exit 1; }
echo "Releases: ${good} good, ${bad} bad, ${fix} good"

beat "Good release ${good}: internal verifies, then multi-tenant and single-tenant together, nobody watching"
"${DIR}/release.sh" "${good}" | sed 's/^/  /'
check wait_stage multi-tenant "${good}" Successful 600
check wait_stage single-tenant "${good}" Successful 600
for s in internal multi-tenant single-tenant; do echo "  ${s}: $(stage_now "${s}" | cut -d' ' -f1-2)"; done
done_beat

beat "Bad release ${bad}: fails at internal, rolls back by itself"
"${DIR}/release.sh" "${bad}" --bad | sed 's/^/  /'
# The rollback can replace the failed Freight between two polls, so wait for
# internal to be back on ${good} after ${bad} shows up as Failed in its history.
for _ in $(seq 1 120); do [[ "$(history_phase internal "${bad}")" == Failed ]] && break; sleep 5; done
check assert_eq "internal: ${bad} failed verification" Failed "$(history_phase internal "${bad}")"
check wait_stage internal "${good}" Successful 600
echo "  internal: back on ${good}"
check assert_eq "multi-tenant never got ${bad}" "${good}" "$(stage_now multi-tenant | cut -d' ' -f1)"
check assert_eq "single-tenant never got ${bad}" "${good}" "$(stage_now single-tenant | cut -d' ' -f1)"
done_beat

beat "Fixed release ${fix}: lift the hold, it flows again"
"${DIR}/release.sh" "${fix}" | sed 's/^/  /'
"${DIR}/resume.sh" internal | sed 's/^/  /'
check wait_stage multi-tenant "${fix}" Successful 600
check wait_stage single-tenant "${fix}" Successful 600
done_beat

beat "New environment sf-st-initech lands on its tier's version"
"${DIR}/new-env.sh" sf-st-initech single-tenant initech | sed 's/^/  /'
check assert_eq "sf-st-initech runs single-tenant's version" "$(tier_version single-tenant)" \
  "$(kubectl --context "$(kctx sf-st-initech)" -n saas-fleet get cm saas-info -o jsonpath='{.data.CHART_VERSION}' 2>/dev/null)"
"${DIR}/new-env.sh" --delete sf-st-initech | sed 's/^/  /'
done_beat

beat "BYOC egress-only: a person approves ${fix}"
kargo promote --project "${PROJECT}" --stage byoc-egress \
  --freight "$(stage_now internal | cut -d' ' -f3)" >/dev/null
check wait_stage byoc-egress "${fix}" Successful 300
done_beat

beat "Air-gapped: approve ${fix} (Kargo signs it), export to a drive, carry it in"
kargo promote --project "${PROJECT}" --stage byoc-airgap \
  --freight "$(stage_now internal | cut -d' ' -f3)" >/dev/null
check wait_stage byoc-airgap "${fix}" - 600
msg=""
for _ in $(seq 1 30); do   # the promotion's commit, as bundle.sh reads it
  git -C "${DIR}" fetch -q origin "${GIT_BRANCH}"
  if [[ "$(git -C "${DIR}" show "origin/${GIT_BRANCH}:demos/saas-fleet/airgap/hooli/Chart.yaml" | yq -r .version)" == "${fix}" ]]; then
    msg="$(git -C "${DIR}" log -1 --format=%s "origin/${GIT_BRANCH}" -- airgap/hooli)"; break
  fi
  sleep 5
done
echo "  ${msg}"
check assert_eq "the promotion signed the release" yes "$(grep -q 'artifacts signed' <<<"${msg}" && echo yes)"
check "${DIR}/bundle.sh" "${fix}"
check "${DIR}/carry.sh"
check "${DIR}/site.sh" import "${fix}"
check "${T}/airgap-checks.sh" release "${fix}"
done_beat

echo; echo "=== Timings"
printf '  %s\n' "${times[@]}"
printf '  %4ss  total\n' $((SECONDS - START))
"${DIR}/state.sh"
exit "${fail}"
