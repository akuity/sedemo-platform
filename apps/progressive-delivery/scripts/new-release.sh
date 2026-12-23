#!/usr/bin/env bash
# Sets up the next demo release. Commit and push to main to create Freight.
#
#   ./new-release.sh good green   healthy
#   ./new-release.sh bad red      about half of requests to /color fail
set -euo pipefail

usage() { echo "usage: $0 good|bad red|orange|yellow|green|blue|purple" >&2; exit 1; }

case "${1:-}" in
  good) FAULTY=false ;;
  bad)  FAULTY=true ;;
  *)    usage ;;
esac
case "${2:-}" in
  red|orange|yellow|green|blue|purple) COLOR=$2 ;;
  *) usage ;;
esac

FILE="$(cd "$(dirname "$0")/.." && pwd)/release.yaml"
TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
sed -e "s/^  color: .*/  color: $COLOR/" -e "s/^  faulty: .*/  faulty: $FAULTY/" "$FILE" > "$TMP"
cat "$TMP" > "$FILE"
echo "release.yaml: $1 release, $COLOR"
