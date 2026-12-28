#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

# One-way initial export: Supabase public schema -> empty Neon public schema.
# Never place database URLs in this file or print them to logs.

: "${SUPABASE_DB_URL:?Set SUPABASE_DB_URL to the Supabase PostgreSQL connection URI}"
: "${NEON_DATABASE_URL:?Set NEON_DATABASE_URL to the Neon PostgreSQL connection URI}"

for cmd in pg_dump pg_restore psql; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Missing required command: $cmd" >&2; exit 1; }
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPAT_SQL="$ROOT_DIR/neon-compat/00_compat_supabase.sql"
[[ -f "$COMPAT_SQL" ]] || { echo "Missing compatibility SQL: $COMPAT_SQL" >&2; exit 1; }

echo "Checking destination: public schema must be empty."
TARGET_PUBLIC_OBJECTS="$(psql "$NEON_DATABASE_URL" -X -qAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','S','f');")"
if [[ "$TARGET_PUBLIC_OBJECTS" != "0" ]]; then
  echo "ABORTED: Neon public schema contains $TARGET_PUBLIC_OBJECTS relations. No destination data was changed." >&2
  exit 2
fi

DUMP_FILE="$(mktemp "${TMPDIR:-/tmp}/beda-alu-public-XXXXXX.dump")"
cleanup() { rm -f "$DUMP_FILE"; }
trap cleanup EXIT

echo "Creating a consistent Supabase public-schema dump..."
pg_dump --format=custom --schema=public --no-owner --no-acl --verbose \
  --file="$DUMP_FILE" "$SUPABASE_DB_URL"

echo "Preparing Supabase compatibility objects on Neon..."
psql "$NEON_DATABASE_URL" -X -v ON_ERROR_STOP=1 -f "$COMPAT_SQL"

echo "Restoring schema, data, indexes, sequences, functions, triggers and RLS policies..."
pg_restore --exit-on-error --single-transaction --no-owner --no-acl \
  --dbname="$NEON_DATABASE_URL" "$DUMP_FILE"

echo "Comparing public base-table counts..."
SOURCE_TABLES="$(psql "$SUPABASE_DB_URL" -X -qAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p');")"
TARGET_TABLES="$(psql "$NEON_DATABASE_URL" -X -qAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p');")"
if [[ "$SOURCE_TABLES" != "$TARGET_TABLES" ]]; then
  echo "WARNING: table-count mismatch (Supabase=$SOURCE_TABLES, Neon=$TARGET_TABLES)." >&2
  exit 3
fi

echo "Export/restore completed for public schema: $SOURCE_TABLES tables."
echo "IMPORTANT: Auth users/identities, Supabase Edge Functions, secrets, and application cutover are NOT migrated by this script."
echo "Keep Supabase active. Validate row counts, auth compatibility, functions and application workflows before any cutover."
