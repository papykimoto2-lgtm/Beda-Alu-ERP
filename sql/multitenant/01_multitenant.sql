-- ============================================================================
-- AluExpert — Multi-tenant (une base, plusieurs entreprises)            v1
-- ----------------------------------------------------------------------------
-- Modèle : tables partagées + colonne tenant_id + RLS.
--   * Chaque table métier reçoit tenant_id (FK tenants, NOT NULL, défaut = tenant de l'appelant).
--   * Une politique RESTRICTIVE « mt_isolation » s'ajoute (ET logique) aux politiques existantes :
--     les 171 politiques d'origine restent valables, l'isolation est imposée en plus.
--   * Les unicités (code, numero, ref…) deviennent uniques PAR tenant.
--   * Les vues passent en security_invoker (sinon elles contournent la RLS).
-- Prérequis : sql/00_installation_complete.sql + migrations. PostgreSQL >= 15.
-- Idempotent : relançable. Les données existantes vont dans le tenant « defaut ».
-- À exécuter avec le rôle propriétaire (neondb_owner / postgres), jamais en API.
-- ============================================================================
begin;

do $$ begin
  if current_setting('server_version_num')::int < 150000 then
    raise exception 'PostgreSQL >= 15 requis (security_invoker, SET NULL (colonnes))';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1. Tenants
-- ---------------------------------------------------------------------------
create table if not exists public.tenants (
  id         uuid primary key default gen_random_uuid(),
  nom        text not null,
  slug       text not null unique check (slug ~ '^[a-z0-9][a-z0-9-]{1,39}$'),
  plan       text not null default 'standard',
  actif      boolean not null default true,
  expire_le  date,
  created_at timestamptz not null default now()
);
alter table public.tenants enable row level security;

insert into public.tenants (nom, slug)
select 'Entreprise par défaut', 'defaut'
where not exists (select 1 from public.tenants);

-- Rôle d'exécution des fonctions SECURITY DEFINER : membre de authenticated, sans BYPASSRLS,
-- et NON propriétaire des tables => ces fonctions sont soumises à la RLS (donc au tenant de
-- l'appelant), contrairement au propriétaire qui la contourne.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'mt_def') then
    create role mt_def nologin nobypassrls;
  end if;
end $$;
-- Neon : le propriétaire n'a pas l'option ADMIN sur authenticated (rôle créé par la plateforme) → meilleur effort.
-- mt_def garde ses propres droits (grants ci-dessous) et sa politique mt_def_acces.
do $$ begin
  begin execute 'grant authenticated to mt_def'; exception when insufficient_privilege then
    raise notice 'grant authenticated to mt_def refusé (droits insuffisants) : poursuite sans appartenance';
  end;
end $$;
grant usage on schema public to mt_def;
grant usage on schema auth to mt_def;
grant usage on schema extensions to mt_def;
grant select, insert, update, delete on all tables in schema public to mt_def;
grant usage, select, update on all sequences in schema public to mt_def;
alter default privileges in schema public grant select, insert, update, delete on tables to mt_def;
alter default privileges in schema public grant usage, select, update on sequences to mt_def;
do $$ begin execute format('grant mt_def to %I', current_user); exception when others then null; end $$;

-- Tenant « source » des données existantes (le plus ancien)
create or replace function public.mt_tenant_initial() returns uuid
language sql stable as $$ select id from public.tenants order by created_at, id limit 1 $$;

-- ---------------------------------------------------------------------------
-- 2. profiles.tenant_id + fonctions de contexte
-- ---------------------------------------------------------------------------
alter table public.profiles add column if not exists tenant_id uuid references public.tenants(id);
update public.profiles set tenant_id = public.mt_tenant_initial() where tenant_id is null;
alter table public.profiles alter column tenant_id set not null;
create index if not exists mt_profiles_tenant_idx on public.profiles (tenant_id);

-- Tenant de l'utilisateur connecté. NULL si inconnu, suspendu ou expiré => aucun accès.
-- SECURITY DEFINER : lit profiles sans passer par la RLS (pas de récursion).
create or replace function public.current_tenant_id() returns uuid
language sql stable security definer set search_path = public as $$
  select p.tenant_id
  from public.profiles p join public.tenants t on t.id = p.tenant_id
  where p.id = auth.uid() and t.actif and (t.expire_le is null or t.expire_le >= current_date)
$$;
revoke all on function public.current_tenant_id() from public;
grant execute on function public.current_tenant_id() to anon, authenticated, service_role;

-- Valeur par défaut de tenant_id à l'écriture.
--  * Appelant API : son tenant.
--  * Session propriétaire (migrations, seeds, scripts) : seul tenant existant, sinon NULL
--    (=> erreur NOT NULL : il faut alors préciser tenant_id explicitement).
create or replace function public.mt_tenant_ecriture() returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    public.current_tenant_id(),
    case when session_user not in ('authenticated','anon','authenticator')
          and current_setting('request.jwt.claims', true) is null
         then (select id from public.tenants where (select count(*) from public.tenants) = 1)
    end)
$$;
revoke all on function public.mt_tenant_ecriture() from public;
grant execute on function public.mt_tenant_ecriture() to anon, authenticated, service_role;

drop policy if exists tenants_select on public.tenants;
create policy tenants_select on public.tenants for select to authenticated
  using (id = (select public.current_tenant_id()));
revoke all on public.tenants from anon, authenticated;
grant select on public.tenants to authenticated;
grant all on public.tenants to service_role;

-- ---------------------------------------------------------------------------
-- 3. Activation d'une table : colonne, backfill, FK, index, RLS restrictive
-- ---------------------------------------------------------------------------
create or replace function public.mt_activer_table(p_table regclass, p_nullable boolean default false)
returns void language plpgsql as $$
declare
  v_nom text := (select relname from pg_class where oid = p_table);
  v_fk  text := left('mt_' || (select relname from pg_class where oid = p_table), 50) || '_tenant_fk';
  v_idx text := left('mt_' || (select relname from pg_class where oid = p_table), 50) || '_tenant_idx';
begin
  execute format('alter table %s add column if not exists tenant_id uuid', p_table);
  if exists (select 1 from public.tenants) then
    execute format('alter table %s disable trigger user', p_table);   -- pas d'audit/immutabilité sur le backfill
    execute format('update %s set tenant_id = public.mt_tenant_initial() where tenant_id is null', p_table);
    execute format('alter table %s enable trigger user', p_table);
  end if;
  execute format('alter table %s alter column tenant_id set default public.mt_tenant_ecriture()', p_table);
  if not p_nullable then
    execute format('alter table %s alter column tenant_id set not null', p_table);
  end if;
  if not exists (select 1 from pg_constraint where conrelid = p_table and conname = v_fk) then
    execute format('alter table %s add constraint %I foreign key (tenant_id) references public.tenants(id) on delete restrict', p_table, v_fk);
  end if;
  execute format('create index if not exists %I on %s (tenant_id)', v_idx, p_table);
  execute format('alter table %s enable row level security', p_table);
  execute format('drop policy if exists mt_isolation on %s', p_table);
  execute format($p$create policy mt_isolation on %s as restrictive for all
                    using (tenant_id = (select public.current_tenant_id()))
                    with check (tenant_id = (select public.current_tenant_id()))$p$, p_table);
  -- Les fonctions mt_def ont accès à tout, mais seulement à travers mt_isolation (restrictive)
  execute format('drop policy if exists mt_def_acces on %s', p_table);
  execute format('create policy mt_def_acces on %s as permissive for all to mt_def using (true) with check (true)', p_table);
end $$;

-- Tables NON scopées : tenants (catalogue), roles + role_permissions (catalogue global
-- de rôles, modifiable uniquement par la plateforme — voir §8).
-- Tables scopées avec tenant_id nullable : logs_connexion (renseigné par trigger depuis user_id).
do $$
declare t record;
begin
  for t in
    select c.oid::regclass as reg, c.relname
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r','p')
      and c.relname not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus')
      and not c.relispartition
  loop
    perform public.mt_activer_table(t.reg, t.relname = 'logs_connexion');
  end loop;
end $$;

-- logs_connexion : tenant déduit de l'utilisateur quand il n'est pas fourni
create or replace function public.mt_log_tenant() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.tenant_id is null and new.user_id is not null then
    select tenant_id into new.tenant_id from public.profiles where id = new.user_id;
  end if;
  return new;
end $$;
do $$ begin
  if exists (select 1 from information_schema.columns where table_schema='public' and table_name='logs_connexion' and column_name='user_id') then
    drop trigger if exists mt_log_tenant on public.logs_connexion;
    create trigger mt_log_tenant before insert on public.logs_connexion
      for each row execute function public.mt_log_tenant();
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4. Unicités par tenant
-- ---------------------------------------------------------------------------
-- 4a. Clés primaires « naturelles » (code…) référencées par des FK : PK (tenant_id, …)
--     et FK recréées en composite (tenant_id, colonnes).
create or replace function public.mt_rekey_pk(p_table regclass) returns void
language plpgsql as $$
declare
  v_pk record; v_cols text[]; r record; v_fk_sql text[] := '{}';
  v_fkcols text; v_refcols text; v_del text; v_upd text; v_cols_set text;
begin
  select conname, conkey into v_pk from pg_constraint where conrelid = p_table and contype = 'p';
  if not found then return; end if;
  select array_agg(a.attname order by u.ord) into v_cols
  from unnest(v_pk.conkey) with ordinality u(k, ord)
  join pg_attribute a on a.attrelid = p_table and a.attnum = u.k;
  if 'tenant_id' = any(v_cols) then return; end if;

  for r in select c.oid, c.conname, c.conrelid::regclass as rel, c.conkey, c.confkey, c.confdeltype, c.confupdtype
           from pg_constraint c where c.contype = 'f' and c.confrelid = p_table
  loop
    if not exists (select 1 from pg_attribute where attrelid = r.rel and attname = 'tenant_id' and not attisdropped) then
      raise exception 'FK % : la table % n''a pas de tenant_id', r.conname, r.rel;
    end if;
    select string_agg(quote_ident(a.attname), ', ' order by u.ord) into v_fkcols
      from unnest(r.conkey) with ordinality u(k, ord) join pg_attribute a on a.attrelid = r.rel and a.attnum = u.k;
    select string_agg(quote_ident(a.attname), ', ' order by u.ord) into v_refcols
      from unnest(r.confkey) with ordinality u(k, ord) join pg_attribute a on a.attrelid = p_table and a.attnum = u.k;
    v_cols_set := '(' || v_fkcols || ')';
    v_del := case r.confdeltype when 'a' then 'no action' when 'r' then 'restrict' when 'c' then 'cascade'
                                when 'n' then 'set null ' || v_cols_set when 'd' then 'set default ' || v_cols_set end;
    v_upd := case r.confupdtype when 'a' then 'no action' when 'r' then 'restrict' when 'c' then 'cascade'
                                when 'n' then 'set null ' || v_cols_set when 'd' then 'set default ' || v_cols_set end;
    execute format('alter table %s drop constraint %I', r.rel, r.conname);
    v_fk_sql := v_fk_sql || format(
      'alter table %s add constraint %I foreign key (tenant_id, %s) references %s (tenant_id, %s) on update %s on delete %s',
      r.rel, r.conname, v_fkcols, p_table, v_refcols, v_upd, v_del);
  end loop;

  execute format('alter table %s drop constraint %I', p_table, v_pk.conname);
  execute format('alter table %s add constraint %I primary key (tenant_id, %s)', p_table, v_pk.conname,
                 (select string_agg(quote_ident(x), ', ') from unnest(v_cols) x));
  foreach v_fkcols in array v_fk_sql loop execute v_fkcols; end loop;
end $$;

select public.mt_rekey_pk(x::regclass) from (values
  ('public.compta_comptes'), ('public.compta_journaux'), ('public.unites_mesure'), ('public.photos_articles')
) v(x) where to_regclass(x) is not null;

-- 4b. Contraintes UNIQUE et index uniques : préfixés par tenant_id.
--     Exceptions volontaires (identité globale) : profiles.login, invitations.email.
create or replace function public.mt_rekey_uniques() returns void
language plpgsql as $$
declare r record; v_def text; v_cols text;
begin
  for r in
    select c.conrelid::regclass as rel, c.conname, c.conkey, c.conrelid as relid
    from pg_constraint c join pg_class t on t.oid = c.conrelid
    where c.contype = 'u' and c.connamespace = 'public'::regnamespace
      and t.relname not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus','invitations','profiles')
      and not exists (select 1 from pg_attribute a where a.attrelid = c.conrelid and a.attnum = any(c.conkey) and a.attname = 'tenant_id')
      and not exists (select 1 from pg_constraint f where f.contype = 'f' and f.confrelid = c.conrelid and f.conindid = c.conindid)
  loop
    select string_agg(quote_ident(a.attname), ', ' order by u.ord) into v_cols
      from unnest(r.conkey) with ordinality u(k, ord) join pg_attribute a on a.attrelid = r.relid and a.attnum = u.k;
    execute format('alter table %s drop constraint %I', r.rel, r.conname);
    execute format('alter table %s add constraint %I unique (tenant_id, %s)', r.rel, r.conname, v_cols);
  end loop;

  for r in
    select i.schemaname, i.tablename, i.indexname, i.indexdef
    from pg_indexes i
    where i.schemaname = 'public' and i.indexdef like 'CREATE UNIQUE INDEX%'
      and i.tablename not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus','invitations','profiles')
      and i.indexdef not like '%tenant_id%'
      and i.indexname not in (select conname from pg_constraint where connamespace = 'public'::regnamespace)
  loop
    v_def := regexp_replace(r.indexdef, 'USING (\w+) \(', 'USING \1 (tenant_id, ');
    execute format('drop index public.%I', r.indexname);
    execute v_def;
  end loop;
end $$;
select public.mt_rekey_uniques();

-- 4c. Les INSERT … ON CONFLICT (code) des fonctions ciblent désormais (tenant_id, code)
do $$
declare f record; v_def text;
begin
  for f in select p.oid from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
             and p.prosrc ~* 'on\s+conflict\s*\(\s*code\s*\)'
  loop
    v_def := regexp_replace(pg_get_functiondef(f.oid), 'on\s+conflict\s*\(\s*code\s*\)', 'on conflict (tenant_id, code)', 'gi');
    execute v_def;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 5. Vues : security_invoker => la RLS de l'appelant s'applique
-- ---------------------------------------------------------------------------
do $$
declare v record;
begin
  for v in select c.oid::regclass as reg from pg_class c
           where c.relnamespace = 'public'::regnamespace and c.relkind = 'v'
  loop
    execute format('alter view %s set (security_invoker = true)', v.reg);
  end loop;
end $$;


-- ---------------------------------------------------------------------------
-- 5b. Fonctions SECURITY DEFINER : exécution par mt_def (soumise à la RLS)
-- ---------------------------------------------------------------------------
-- Fonctions volontairement conservées sous le propriétaire (revue manuelle, motif obligatoire).
create table if not exists public.mt_definer_revus (proname text primary key, motif text not null);
alter table public.mt_definer_revus enable row level security;
revoke all on public.mt_definer_revus from anon, authenticated;
insert into public.mt_definer_revus values
  ('login_depuis_email',        'unicité globale des identifiants de connexion (écran de login sans tenant)'),
  ('installation_vierge',       'détection du tout premier administrateur de la plateforme'),
  ('document_signature',        'clé HMAC plateforme (securite_documents_cle, non scopée)'),
  ('portail_lookup',            'portail public : désactivé dès que >= 2 tenants (voir enveloppe)'),
  ('portail_lookup__mono',      'portail public mono-tenant, appelée uniquement par l''enveloppe'),
  ('portail_donnees_publiques', 'portail public : désactivé dès que >= 2 tenants (voir enveloppe)'),
  ('portail_donnees_publiques__mono', 'portail public mono-tenant, appelée uniquement par l''enveloppe'),
  ('document_verifier',         'vérification publique : désactivée dès que >= 2 tenants (voir enveloppe)'),
  ('document_verifier__mono',   'vérification publique mono-tenant, appelée uniquement par l''enveloppe'),
  ('mt_creer_tenant',           'provisionnement plateforme (service_role uniquement)'),
  ('current_tenant_id',         'résolution du tenant (lit profiles sans RLS par construction)'),
  ('mt_tenant_ecriture',        'valeur par défaut de tenant_id')
on conflict (proname) do nothing;

-- Fonctions publiques sans notion de tenant : enveloppe qui désactive dès que plusieurs tenants.
do $$
declare w record;
begin
  for w in select * from (values
    ('portail_lookup',            'p_code text, p_telephone text',  'p_code, p_telephone', $d${"found": false, "disabled": true}$d$),
    ('portail_donnees_publiques', '',                               '',                    $d${"actif": false}$d$),
    ('document_verifier',         'p_code text, p_signature text',  'p_code, p_signature', $d${"trouve": false, "desactive": true}$d$)
  ) v(nom, args_def, args_call, off_json)
  loop
    if to_regproc('public.' || w.nom || '__mono') is null and to_regproc('public.' || w.nom) is not null then
      execute format('alter function public.%I(%s) rename to %I', w.nom,
                     (select string_agg(split_part(a, ' ', 2), ', ') from unnest(string_to_array(nullif(w.args_def, ''), ', ')) a),
                     w.nom || '__mono');
      execute format($f$create function public.%I(%s) returns jsonb language plpgsql security definer set search_path = public as $b$
        begin
          if (select count(*) from public.tenants) > 1 then return %L::jsonb; end if;
          return public.%I(%s);
        end $b$
      $f$, w.nom, w.args_def, w.off_json, w.nom || '__mono', w.args_call);
      execute format('grant execute on function public.%I(%s) to anon, authenticated', w.nom,
                     (select string_agg(split_part(a, ' ', 2), ', ') from unnest(string_to_array(nullif(w.args_def, ''), ', ')) a));
      execute format('revoke execute on function public.%I(%s) from public, anon, authenticated', w.nom || '__mono',
                     (select string_agg(split_part(a, ' ', 2), ', ') from unnest(string_to_array(nullif(w.args_def, ''), ', ')) a));
    end if;
  end loop;
end $$;

-- vider_donnees : TRUNCATE global => DELETE du seul tenant (RLS), sans remise à zéro des séquences partagées.
do $$
declare v_def text; v_new text;
begin
  v_def := pg_get_functiondef('public.vider_donnees'::regproc);
  if v_def like '%truncate table%' then
    v_new := regexp_replace(v_def, 'declare\s', E'declare v_t text; v_reste text[]; v_echec text[]; v_pass int := 0;\n  ');
    v_new := replace(v_new, $a$execute 'truncate table ' || v_sql || ' restart identity';$a$,
$b$v_reste := array(select t from unnest(v_liste) t where to_regclass('public.' || t) is not null);
  while coalesce(array_length(v_reste, 1), 0) > 0 and v_pass < 12 loop
    v_pass := v_pass + 1; v_echec := '{}';
    foreach v_t in array v_reste loop
      begin execute format('delete from public.%I', v_t);
      exception when foreign_key_violation then v_echec := v_echec || v_t; end;
    end loop;
    v_reste := v_echec;
  end loop;
  if coalesce(array_length(v_reste, 1), 0) > 0 then raise exception 'Suppression impossible (références) : %', v_reste; end if;$b$);
    v_new := regexp_replace(v_new, 'for s in select sequencename from pg_sequences.*?end loop;', '', 's');
    if v_new = v_def or v_new like '%truncate table%' then raise exception 'vider_donnees : motif introuvable, adapter la migration'; end if;
    execute v_new;
  end if;
end $$;

-- Confie toutes les autres fonctions SECURITY DEFINER (hors triggers) à mt_def.
-- À rappeler à la fin de chaque migration qui crée une fonction SECURITY DEFINER.
create or replace function public.mt_confier_fonctions() returns integer
language plpgsql as $$
declare f record; n integer := 0;
begin
  -- mt_def peut ne pas être membre de authenticated (Neon) : exécution explicite des fonctions appelées par les fonctions confiées.
  -- Inoffensif : mt_def est NOLOGIN, seules les fonctions qui lui appartiennent s'exécutent sous ce rôle.
  execute 'grant execute on all functions in schema public to mt_def';
  execute 'grant execute on all functions in schema auth to mt_def';
  execute 'grant execute on all functions in schema extensions to mt_def';
  execute 'grant create on schema public to mt_def';
  for f in
    select p.oid::regprocedure as sig
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.prosecdef and p.prokind = 'f'
      and p.prorettype <> 'trigger'::regtype
      and pg_get_userbyid(p.proowner) <> 'mt_def'
      and p.proname not in (select proname from public.mt_definer_revus)
  loop
    execute format('alter function %s owner to mt_def', f.sig);
    n := n + 1;
  end loop;
  execute 'revoke create on schema public from mt_def';
  return n;
end $$;
select public.mt_confier_fonctions();

-- ---------------------------------------------------------------------------
-- 6. Comptes : rattachement au tenant, garde-fous
-- ---------------------------------------------------------------------------
-- Nouvel utilisateur auth => profil dans le tenant indiqué par raw_app_meta_data.tenant_id
-- (renseigné côté serveur uniquement), ou l'unique tenant s'il n'y en a qu'un.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_tenant uuid;
begin
  begin v_tenant := nullif(new.raw_app_meta_data->>'tenant_id', '')::uuid;
  exception when others then v_tenant := null; end;
  if v_tenant is null then
    select id into v_tenant from public.tenants where (select count(*) from public.tenants) = 1;
  end if;
  if v_tenant is null or not exists (select 1 from public.tenants where id = v_tenant and actif) then
    raise exception 'tenant_requis : compte créé sans entreprise valide';
  end if;
  insert into public.profiles (id, tenant_id, nom_complet, email, login)
  values (new.id, v_tenant, coalesce(new.raw_user_meta_data->>'nom_complet', new.email),
          case when new.email like '%@comptes.aluexpert.local' then null else new.email end,
          public.login_depuis_email(new.email));
  return new;
end $$;

-- Un utilisateur API ne change jamais de tenant.
create or replace function public.mt_profiles_garde_tenant() returns trigger
language plpgsql as $$
begin
  if tg_op = 'UPDATE' and new.tenant_id is distinct from old.tenant_id
     and session_user in ('authenticated','anon','authenticator') then
    raise exception 'tenant_id non modifiable' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists mt_profiles_garde_tenant on public.profiles;
create trigger mt_profiles_garde_tenant before update on public.profiles
  for each row execute function public.mt_profiles_garde_tenant();

-- Premier administrateur / dernier administrateur : calculés PAR tenant.
do $$
declare v_def text;
begin
  v_def := pg_get_functiondef('public.profiles_garde_et_role'::regproc);
  if v_def not like '%tenant_id = new.tenant_id%' then
    v_def := replace(v_def, 'exists (select 1 from profiles where role_id = v_admin)',
                            'exists (select 1 from profiles where role_id = v_admin and tenant_id = new.tenant_id)');
    v_def := replace(v_def, 'from profiles where role_id = v_admin and actif and id <> old.id',
                            'from profiles where role_id = v_admin and actif and id <> old.id and tenant_id = old.tenant_id');
    if v_def not like '%tenant_id = new.tenant_id%' or v_def not like '%tenant_id = old.tenant_id%' then
      raise exception 'profiles_garde_et_role : motif introuvable, adapter la migration';
    end if;
    execute v_def;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 7. Provisionnement d'un nouveau tenant (plateforme uniquement)
-- ---------------------------------------------------------------------------
-- Clone les référentiels (plan comptable SYSCOHADA, journaux, unités, règles de caisse,
-- familles d'articles) depuis un tenant modèle. Le reste (dépôts, caisses, points de vente,
-- paramètres société, exercice) est créé par l'administrateur du tenant.
create or replace function public.mt_creer_tenant(p_nom text, p_slug text, p_source_slug text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_src uuid; v_new uuid; v_tab text; v_cols text;
begin
  select id into v_src from tenants
   where (p_source_slug is null and id = public.mt_tenant_initial()) or slug = p_source_slug limit 1;
  if v_src is null then raise exception 'tenant source introuvable'; end if;
  insert into tenants (nom, slug) values (p_nom, p_slug) returning id into v_new;

  foreach v_tab in array array['unites_mesure','compta_journaux','compta_comptes','caisse_regles_type','familles_articles']
  loop
    continue when to_regclass('public.' || v_tab) is null;
    select string_agg(quote_ident(column_name), ', ' order by ordinal_position) into v_cols
    from information_schema.columns
    where table_schema = 'public' and table_name = v_tab
      and column_name not in ('id', 'tenant_id') and is_generated = 'NEVER';
    execute format('insert into public.%I (tenant_id, %s) select %L, %s from public.%I where tenant_id = %L',
                   v_tab, v_cols, v_new, v_cols, v_tab, v_src);
  end loop;
  return v_new;
end $$;
revoke all on function public.mt_creer_tenant(text, text, text) from public, anon, authenticated;
grant execute on function public.mt_creer_tenant(text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 8. Rôles : catalogue global en lecture seule pour les tenants
-- ---------------------------------------------------------------------------
-- roles / role_permissions sont partagés. Un administrateur de tenant ne doit pas pouvoir
-- les modifier (cela affecterait tous les clients) : écriture réservée à la plateforme.
do $$
declare t text; p record;
begin
  foreach t in array array['roles','role_permissions'] loop
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = t and cmd <> 'SELECT' loop
      execute format('drop policy %I on public.%I', p.policyname, t);
    end loop;
    execute format('revoke insert, update, delete, truncate on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 9. Audit (utilisé par les tests et la CI)
-- ---------------------------------------------------------------------------
create or replace function public.mt_audit()
returns table (niveau text, objet text, detail text)
language plpgsql stable as $$
begin
  -- Tables sans tenant_id / sans RLS / sans politique d'isolation
  return query
  select 'ERREUR', c.relname::text, 'table sans tenant_id (appeler mt_activer_table)'
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p') and not c.relispartition
    and c.relname not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus')
    and not exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped);
  return query
  select 'ERREUR', c.relname::text, 'RLS désactivée ou politique mt_isolation absente/non restrictive'
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p') and not c.relispartition
    and c.relname not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus')
    and (not c.relrowsecurity or not exists (
      select 1 from pg_policy p where p.polrelid = c.oid and p.polname = 'mt_isolation' and not p.polpermissive));
  -- Unicités sans tenant_id
  return query
  select 'ERREUR', c.conrelid::regclass::text, 'contrainte ' || c.conname || ' sans tenant_id'
  from pg_constraint c join pg_class t on t.oid = c.conrelid
  where c.connamespace = 'public'::regnamespace and c.contype in ('u','p')
    and t.relname not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus','invitations')
    and not (t.relname = 'profiles' and c.contype = 'u')
    and exists (select 1 from pg_attribute a where a.attrelid = t.oid and a.attname = 'tenant_id' and not a.attisdropped)
    and not exists (select 1 from pg_attribute a where a.attrelid = c.conrelid and a.attnum = any(c.conkey) and a.attname = 'tenant_id')
    -- PK/unique basées sur un uuid/id global ou sur user_id : sûres
    and not exists (select 1 from pg_attribute a where a.attrelid = c.conrelid and a.attnum = any(c.conkey)
                    and (a.attname in ('id','user_id') or a.atttypid = 'uuid'::regtype));
  return query
  select 'ERREUR', i.tablename::text, 'index unique ' || i.indexname || ' sans tenant_id'
  from pg_indexes i
  where i.schemaname = 'public' and i.indexdef like 'CREATE UNIQUE INDEX%' and i.indexdef not like '%tenant_id%'
    and i.tablename not in ('tenants','roles','role_permissions','securite_documents_cle','mt_definer_revus','invitations','profiles')
    and i.indexname not in (select conname from pg_constraint where connamespace = 'public'::regnamespace)
    and i.indexdef !~ '\((id|user_id)\)';
  -- FK vers une clé naturelle sans tenant_id
  return query
  select 'ERREUR', c.conrelid::regclass::text, 'FK ' || c.conname || ' vers clé naturelle sans tenant_id'
  from pg_constraint c
  where c.contype = 'f' and c.connamespace = 'public'::regnamespace
    and c.confrelid not in ('public.tenants'::regclass, 'public.roles'::regclass, 'public.profiles'::regclass)
    and exists (select 1 from pg_attribute a where a.attrelid = c.confrelid and a.attname = 'tenant_id' and not a.attisdropped)
    and not exists (select 1 from pg_attribute a where a.attrelid = c.confrelid and a.attnum = any(c.confkey) and a.attname in ('id','tenant_id','user_id'));
  -- Vues sans security_invoker
  return query
  select 'ERREUR', c.relname::text, 'vue sans security_invoker (contourne la RLS)'
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'v'
    and not coalesce('security_invoker=true' = any(c.reloptions), false);
  -- Fonctions SECURITY DEFINER exécutées par un rôle qui contourne la RLS, hors liste revue
  return query
  select 'ERREUR', p.proname::text, 'SECURITY DEFINER propriétaire ' || pg_get_userbyid(p.proowner) || ' (contourne la RLS) : appeler mt_confier_fonctions() ou documenter dans mt_definer_revus'
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.prosecdef and p.prokind = 'f'
    and p.prorettype <> 'trigger'::regtype
    and pg_get_userbyid(p.proowner) <> 'mt_def'
    and p.proname not in (select proname from public.mt_definer_revus);
  -- mt_def ne doit contourner la RLS ni être propriétaire d'une table
  return query
  select 'ERREUR', 'mt_def', 'rôle mt_def superuser/bypassrls ou propriétaire de table'
  from pg_roles r where r.rolname = 'mt_def' and (r.rolsuper or r.rolbypassrls)
  union all
  select 'ERREUR', c.relname::text, 'table possédée par mt_def (contournerait la RLS)'
  from pg_class c where c.relnamespace = 'public'::regnamespace and pg_get_userbyid(c.relowner) = 'mt_def';
end $$;

commit;
