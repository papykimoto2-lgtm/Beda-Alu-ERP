#!/usr/bin/env bash
# Construit une base de test : compat Supabase + install complète + migrations + multi-tenant.
# Usage : DATABASE_URL=... scripts/build-multitenant-db.sh
set -euo pipefail
: "${DATABASE_URL:?DATABASE_URL requis}"
cd "$(dirname "$0")/.."
run() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f "$1"; }
run neon-compat/00_compat_supabase.sql
run sql/00_installation_complete.sql
for f in neon-compat/01*.sql; do run "$f"; done
# Migrations idempotentes sans ordre de dépendances déclaré : passes répétées jusqu'à stabilité.
mapfile -t todo < <(grep -v '^$' sql/multitenant/ordre_migrations.txt)
while [ "${#todo[@]}" -gt 0 ]; do
  next=()
  for f in "${todo[@]}"; do psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null 2>&1 || next+=("$f"); done
  [ "${#next[@]}" -eq "${#todo[@]}" ] && { echo "Migrations bloquées : ${next[*]}" >&2; exit 1; }
  todo=("${next[@]}")
done
run sql/multitenant/01_multitenant.sql
