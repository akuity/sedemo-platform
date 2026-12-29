#!/usr/bin/env bash
# Put the demo tenants back to a known state in your sedemo-monorepo clone:
# copies example-tenants/<tenant>/platform/app-values.yaml to
# golden-path/<tenant>/platform/app-values.yaml. Doesn't commit or push.
#
# Usage:
#   apps/platform-golden-path/demo/reset-tenants.sh <sedemo-monorepo-clone> [tenant ...]
#   apps/platform-golden-path/demo/reset-tenants.sh ~/Documents/sedemo-monorepo            # all example tenants
#   apps/platform-golden-path/demo/reset-tenants.sh ~/Documents/sedemo-monorepo payments   # just one
set -eu
DIR="$(cd "$(dirname "$0")/.." && pwd)"
clone="${1:?usage: reset-tenants.sh <sedemo-monorepo-clone> [tenant ...]}"
shift
[ -d "$clone/.git" ] || { echo "$clone isn't a git clone of sedemo-monorepo"; exit 1; }
if [ "$#" -eq 0 ]; then
  set -- $(cd "$DIR/example-tenants" && for d in */platform/app-values.yaml; do echo "${d%%/*}"; done)
fi
for t in "$@"; do
  src="$DIR/example-tenants/$t/platform/app-values.yaml"
  [ -f "$src" ] || { echo "No example tenant named $t"; exit 1; }
  mkdir -p "$clone/golden-path/$t/platform"
  cp "$src" "$clone/golden-path/$t/platform/app-values.yaml"
  echo "reset golden-path/$t"
done
echo
git -C "$clone" status --short golden-path/ || true
echo
echo "Review, then: git -C '$clone' add golden-path && git -C '$clone' commit -m 'demo: reset golden path tenants' && git -C '$clone' push"
echo
echo "New pipelines: promote image Freight before chart Freight, and wait for each"
echo "new environment's certificate before its http checks run. See"
echo "apps/platform-golden-path/README.md, 'First promotions of a new pipeline'."
