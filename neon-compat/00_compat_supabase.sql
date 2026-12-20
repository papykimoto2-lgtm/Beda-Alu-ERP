-- Couche de compatibilité Supabase sur Neon (Postgres nu).
-- Fournit : schémas auth/extensions, rôles anon/authenticated/service_role,
-- auth.uid()/role()/jwt(), auth.users + sessions + refresh_tokens.
-- Idempotent. À exécuter AVANT sql/00_installation_complete.sql.
create schema if not exists extensions;
create schema if not exists auth;
create extension if not exists pgcrypto with schema extensions;

do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin noinherit; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin noinherit; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin noinherit bypassrls; end if;
end $$;
-- Neon Data API crée déjà anon/authenticated ; l'appartenance au rôle n'est pas nécessaire ici.
do $$ begin
  begin execute 'grant anon, authenticated, service_role to current_user'; exception when others then null; end;
end $$;
-- Data API Neon : le rôle de connexion doit pouvoir basculer vers anon (créé ci-dessus).
do $$ begin
  if exists (select 1 from pg_roles where rolname='authenticator') then execute 'grant anon to authenticator'; end if;
end $$;
grant usage on schema extensions to anon, authenticated, service_role;
grant usage on schema auth to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;

create or replace function auth.jwt() returns jsonb language sql stable as
$$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create or replace function auth.uid() returns uuid language sql stable as
$$ select nullif(auth.jwt()->>'sub', '')::uuid $$;
create or replace function auth.role() returns text language sql stable as
$$ select coalesce(nullif(auth.jwt()->>'role', ''), nullif(current_setting('request.jwt.claim.role', true), ''), 'anon') $$;
create or replace function auth.email() returns text language sql stable as
$$ select nullif(auth.jwt()->>'email', '') $$;
grant execute on all functions in schema auth to anon, authenticated, service_role;

create table if not exists auth.users (
  id uuid primary key default gen_random_uuid(),
  email text unique,
  encrypted_password text,
  email_confirmed_at timestamptz,
  banned_until timestamptz,
  role text not null default 'authenticated',
  raw_app_meta_data jsonb not null default '{"provider":"email","providers":["email"]}',
  raw_user_meta_data jsonb not null default '{}',
  last_sign_in_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists users_email_lower_uq on auth.users (lower(email));
create table if not exists auth.sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  not_after timestamptz
);
create table if not exists auth.refresh_tokens (
  id bigserial primary key,
  token text not null unique,
  user_id uuid not null references auth.users(id) on delete cascade,
  session_id uuid references auth.sessions(id) on delete cascade,
  revoked boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists refresh_tokens_user_idx on auth.refresh_tokens(user_id);
-- Aucun accès client direct : seul le service (gateway) lit/écrit auth.*
revoke all on auth.users, auth.sessions, auth.refresh_tokens from anon, authenticated;
alter table auth.users enable row level security;
alter table auth.sessions enable row level security;
alter table auth.refresh_tokens enable row level security;
grant select, insert, update, delete on auth.users, auth.sessions, auth.refresh_tokens to service_role;
grant usage, select on all sequences in schema auth to service_role;

-- Droits par défaut sur le schéma public (équivalent Supabase)
alter default privileges in schema public grant all on tables to authenticated, service_role;
alter default privileges in schema public grant all on sequences to authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
