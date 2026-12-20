#!/usr/bin/env bash
# Tests d'isolation multi-tenant. Usage : DATABASE_URL=postgres://owner@host/db scripts/test-multitenant.sh
# Exécuter sur une base de test (la migration doit être appliquée). Rôle propriétaire requis. Transaction annulée (ROLLBACK).
set -euo pipefail
: "${DATABASE_URL:?DATABASE_URL requis}"
cd "$(dirname "$0")/.."
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f sql/multitenant/tests/isolation.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -At -c "select count(*) from mt_audit()" | grep -qx 0 && echo "mt_audit: 0 erreur"
