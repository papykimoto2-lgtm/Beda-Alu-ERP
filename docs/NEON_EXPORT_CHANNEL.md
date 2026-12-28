# Beda Alu — secure Supabase to Neon export channel

## Scope

`scripts/transfer-supabase-to-neon.sh` performs an initial, one-way PostgreSQL transfer of the **public schema** from Supabase to Neon:

- schema objects and table data
- views, indexes, sequences, functions, triggers and RLS policies present in `public`
- no database credentials are stored in Git

The script requires the Neon `public` schema to be empty. It aborts before writing if it finds public relations. It applies `neon-compat/00_compat_supabase.sql` first because application objects may depend on Supabase-compatible auth roles/functions.

## Run from a trusted workstation or CI runner

Requirements: PostgreSQL client tools (`pg_dump`, `pg_restore`, `psql`), version 17 recommended.

Set the two connection URIs in the shell environment or your CI secret manager. Do not paste them into chat, source code, terminal screenshots, or commit them.

```bash
export SUPABASE_DB_URL='postgresql://...'
export NEON_DATABASE_URL='postgresql://...'
bash scripts/transfer-supabase-to-neon.sh
```

Use the Supabase database connection URI from Project Settings → Database, and the Neon connection URI for project `beda-alu-erp`. Prefer SSL-enabled connections. If Supabase direct connectivity is unavailable on your network, use its session pooler URI.

## Safety and exclusions

- This is an initial import into an empty Neon destination, not a live replication channel.
- The source Supabase database is read only from the script's perspective; no source DDL or data is changed.
- The script does not drop or overwrite existing Neon public objects.
- It does **not** migrate Supabase Auth account data, Edge Function code/secrets, Storage, Realtime publications, project settings, or Vercel configuration. Auth data needs a separately validated migration because Neon uses the repository's compatibility layer.
- It does not switch the production frontend. Keep Supabase active until post-import validation and a separately approved cutover.
- A failed restore can leave compatibility objects in Neon; inspect/reset the destination deliberately before retrying. Do not run against a production database.

## After the transfer

1. Compare per-table row counts between Supabase and Neon.
2. Validate sequences, constraints, RLS policies, functions and triggers.
3. Migrate and test Auth users through a dedicated procedure.
4. Port and test the three Edge Functions (`connexion`, `gestion-utilisateurs`, `fne-proxy`).
5. Run end-to-end tests against a staging deployment before changing the production frontend URL.
