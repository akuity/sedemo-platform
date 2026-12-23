#!/usr/bin/env bash
# Creates a new migration. Commit and push to main to create Freight.
#
#   ./new-migration.sh "note"   adds a release_notes row
#   ./new-migration.sh --bad    fails in dev
#   ./new-migration.sh --fix    repairs the --bad one
set -euo pipefail

MIGRATIONS_DIR="$(cd "$(dirname "$0")/../db/migrations" && pwd)"
VERSION=$(date -u +%Y%m%d%H%M%S)

case "${1:-}" in
  --bad)
    FILE="$MIGRATIONS_DIR/V${VERSION}__demo_bad_migration.sql"
    cat > "$FILE" <<EOF
-- Intentionally broken demo migration (generated $(date -u +%FT%TZ)).
-- Run ./new-migration.sh --fix after the failure beat, then commit.
INSERT INTO table_that_does_not_exist (note) VALUES ('this will fail');
EOF
    echo "created $FILE"
    ;;
  --fix)
    shopt -s nullglob
    FIXED=0
    for f in "$MIGRATIONS_DIR"/V*__demo_bad_migration.sql; do
      cat > "$f" <<EOF
-- Fixed forward (generated $(date -u +%FT%TZ)): the failed run was never
-- recorded in flyway_schema_history, so editing this file is safe.
INSERT INTO release_notes (note) VALUES ('fixed forward after failed migration demo');
EOF
      echo "fixed $f"
      FIXED=1
    done
    [ "$FIXED" = 1 ] || { echo "no bad migrations found"; exit 1; }
    ;;
  "")
    echo "usage: $0 \"release note text\" | --bad | --fix" >&2
    exit 1
    ;;
  *)
    NOTE=${1//\'/\'\'}
    FILE="$MIGRATIONS_DIR/V${VERSION}__demo_release_note.sql"
    cat > "$FILE" <<EOF
-- Demo migration (generated $(date -u +%FT%TZ)).
INSERT INTO release_notes (note) VALUES ('${NOTE}');
EOF
    echo "created $FILE"
    ;;
esac
