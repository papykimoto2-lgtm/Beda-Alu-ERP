-- ============================================================================
-- Tests d'isolation multi-tenant — AluExpert
-- Exécution : scripts/test-multitenant.sh  (psql, rôle propriétaire, ON_ERROR_STOP=1)
-- Tout est annulé en fin de script (ROLLBACK) : aucune donnée laissée.
-- Chaque test lève une exception en cas d'échec => code de sortie != 0.
-- ============================================================================
\set ON_ERROR_STOP 1
begin;

-- Neon : le propriétaire n'a pas SET sur anon/service_role. Octroi limité à cette transaction (ROLLBACK final).
do $$ declare r text; begin
  foreach r in array array['anon','authenticated','service_role'] loop
    begin execute format('grant %I to %I with set true', r, current_user);
    exception when others then null; end;
  end loop;
end $$;

create or replace function pg_temp.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  if p_cond is not true then raise exception 'ÉCHEC : %', p_msg; end if;
  raise notice 'ok   : %', p_msg;
end $$;

-- Exécute p_sql sous l'identité API d'un utilisateur ; renvoie un message d'erreur ou 'OK'
create or replace function pg_temp.api(p_uid uuid, p_sql text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '{"role":"anon"}' else jsonb_build_object('sub', p_uid, 'role', 'authenticated')::text end, true);
  execute case when p_uid is null then 'set local role anon' else 'set local role authenticated' end;
  begin
    execute p_sql;
    v := 'OK';
  exception when others then v := sqlstate || ' ' || sqlerrm;
  end;
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;

-- Compte d'une requête sous identité API (sans erreur attendue)
create or replace function pg_temp.api_n(p_uid uuid, p_sql text) returns bigint language plpgsql as $$
declare n bigint;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '{"role":"anon"}' else jsonb_build_object('sub', p_uid, 'role', 'authenticated')::text end, true);
  execute case when p_uid is null then 'set local role anon' else 'set local role authenticated' end;
  begin execute p_sql into n;
  exception when others then
    execute 'reset role'; perform set_config('request.jwt.claims', '', true);
    raise exception 'requête API en erreur (%): %', p_sql, sqlerrm;
  end;
  execute 'reset role'; perform set_config('request.jwt.claims', '', true);
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- Jeu de données : tenants A (existant) et B, 2 utilisateurs dans B
-- ---------------------------------------------------------------------------
create temp table ctx (cle text primary key, val uuid);
do $$
declare ta uuid := public.mt_tenant_initial(); tb uuid; ua uuid; ub uuid; ub2 uuid; a_avait_admin boolean;
begin
  -- Base déjà exploitée (ex. SAROUMI) : le tenant A peut avoir déjà son administrateur
  select exists (select 1 from profiles p join roles r on r.id = p.role_id where p.tenant_id = ta and r.code = 'admin' and p.actif) into a_avait_admin;
  -- Tenant initial déjà exploité : les tests utilisent un tenant A neuf (le tenant initial reste intact)
  if a_avait_admin then ta := public.mt_creer_tenant('Entreprise A', 'entreprise-a-test'); a_avait_admin := false; end if;
  tb := public.mt_creer_tenant('Entreprise B', 'entreprise-b-test');
  insert into ctx values ('ta', ta), ('tb', tb);

  insert into auth.users (email, raw_app_meta_data) values ('a1@test.local', jsonb_build_object('tenant_id', ta)) returning id into ua;
  insert into auth.users (email, raw_app_meta_data) values ('b1@test.local', jsonb_build_object('tenant_id', tb)) returning id into ub;
  insert into auth.users (email, raw_app_meta_data) values ('b2@test.local', jsonb_build_object('tenant_id', tb)) returning id into ub2;
  insert into ctx values ('ua', ua), ('ub', ub), ('ub2', ub2);
  update public.profiles set must_change = false where id in (ua, ub, ub2);

  -- Un administrateur PAR tenant (le premier compte de chaque tenant)
  perform pg_temp.ok((select r.code from profiles p join roles r on r.id = p.role_id where p.id = ua) = case when a_avait_admin then 'sans_role' else 'admin' end, 'premier compte du tenant A = admin (ou sans_role si A a déjà un admin)');
  perform pg_temp.ok((select r.code from profiles p join roles r on r.id = p.role_id where p.id = ub) = 'admin', 'premier compte du tenant B = admin (même si A a déjà un admin)');
  perform pg_temp.ok((select r.code from profiles p join roles r on r.id = p.role_id where p.id = ub2) = 'sans_role', 'second compte de B = sans_role');
  perform pg_temp.ok((select tenant_id from profiles where id = ub) = tb, 'profil B rattaché au tenant B');

  -- Création de compte sans tenant valide (2 tenants existent) : refusée
  begin
    insert into auth.users (email) values ('orphelin@test.local');
    raise exception 'ÉCHEC : compte sans tenant accepté';
  exception when raise_exception then
    if sqlerrm not like 'tenant_requis%' then raise; end if;
    raise notice 'ok   : compte sans tenant refusé (%)', sqlerrm;
  end;

  -- Données métier (insérées par le propriétaire, tenant explicite)
  insert into public.clients (tenant_id, nom, code) values (ta, 'Client A1', 'CLI-T1'), (ta, 'Client A2', 'CLI-T2');
  insert into public.clients (tenant_id, nom, code) values (tb, 'Client B1', 'CLI-T1'), (tb, 'Client B2', 'CLI-T3');
  insert into public.fournisseurs (tenant_id, nom) values (ta, 'Fourn A'), (tb, 'Fourn B');
  insert into public.projets (tenant_id, libelle) values (ta, 'Projet A'), (tb, 'Projet B');
  insert into public.parametres (tenant_id) select tb where not exists (select 1 from parametres where tenant_id = tb);
  insert into public.parametres (tenant_id) select ta where not exists (select 1 from parametres where tenant_id = ta);
end $$;

-- ---------------------------------------------------------------------------
-- 1. Audit structurel
-- ---------------------------------------------------------------------------
do $$ declare n int; l text;
begin
  select count(*), string_agg(objet || ' → ' || detail, E'\n  ') into n, l from public.mt_audit() where niveau = 'ERREUR';
  perform pg_temp.ok(n = 0, 'mt_audit : aucune erreur' || coalesce(E'\n  ' || l, ''));
end $$;

-- ---------------------------------------------------------------------------
-- 2. Lecture : chacun ne voit que son tenant
-- ---------------------------------------------------------------------------
do $$
declare ua uuid := (select val from ctx where cle='ua'); ub uuid := (select val from ctx where cle='ub');
        ta uuid := (select val from ctx where cle='ta'); tb uuid := (select val from ctx where cle='tb');
begin
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from clients') = 2, 'A voit ses 2 clients');
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from clients') = 2, 'B voit ses 2 clients');
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from clients where nom like ''Client B%''') = 0, 'A ne voit aucun client de B');
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from fournisseurs') = 1, 'A voit 1 fournisseur');
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from projets') = 1, 'A voit 1 projet');
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from profiles') = 1, 'A ne voit que le profil de son tenant');
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from profiles') = 2, 'B voit les 2 profils de son tenant');
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from tenants') = 1, 'A ne voit que son tenant');
  perform pg_temp.ok(pg_temp.api_n(ua, format('select count(*) from compta_comptes where tenant_id = %L', tb)) = 0, 'A ne voit pas le plan comptable de B');
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from compta_comptes') = (select count(*) from compta_comptes where tenant_id = ta), 'A voit tout son plan comptable');
  perform pg_temp.ok(pg_temp.api(null, 'select count(*) from clients') <> 'OK' or pg_temp.api_n(null, 'select count(*) from clients') = 0, 'anonyme : aucun accès aux clients');
end $$;

-- ---------------------------------------------------------------------------
-- 3. Lecture générique : aucune table scopée ne laisse voir un autre tenant
-- ---------------------------------------------------------------------------
do $$
declare ua uuid := (select val from ctx where cle='ua'); ta uuid := (select val from ctx where cle='ta');
        t record; n bigint; v_total int := 0;
begin
  for t in select c.relname from pg_class c
           where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
             and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped)
             and has_table_privilege('authenticated', c.oid, 'select')   -- sans droit SELECT : aucune fuite possible
  loop
    n := pg_temp.api_n(ua, format('select count(*) from public.%I where tenant_id is distinct from %L', t.relname, ta));
    if n <> 0 then raise exception 'ÉCHEC : % lignes d''un autre tenant visibles dans %', n, t.relname; end if;
    v_total := v_total + 1;
  end loop;
  perform pg_temp.ok(v_total > 60, format('%s tables scopées : aucune fuite en lecture', v_total));
end $$;

-- ---------------------------------------------------------------------------
-- 4. Écriture : pas d'accès croisé, tenant imposé
-- ---------------------------------------------------------------------------
do $$
declare ua uuid := (select val from ctx where cle='ua'); ub uuid := (select val from ctx where cle='ub');
        ta uuid := (select val from ctx where cle='ta'); tb uuid := (select val from ctx where cle='tb');
        r text; id_b uuid := (select id from clients where tenant_id = tb and nom = 'Client B1');
begin
  -- update / delete d'une ligne de B par A : 0 ligne touchée
  perform pg_temp.api(ua, format('update clients set nom = ''PIRATE'' where id = %L', id_b));
  perform pg_temp.ok((select nom from clients where id = id_b) = 'Client B1', 'A ne peut pas modifier un client de B');
  perform pg_temp.api(ua, format('delete from clients where id = %L', id_b));
  perform pg_temp.ok(exists (select 1 from clients where id = id_b), 'A ne peut pas supprimer un client de B');

  -- insert avec le tenant de B : refusé
  r := pg_temp.api(ua, format('insert into clients (tenant_id, nom, code) values (%L, ''Intrus'', ''X1'')', tb));
  perform pg_temp.ok(r like '42501%', 'A ne peut pas insérer dans B (' || r || ')');

  -- insert sans tenant : atterrit dans le tenant de l'appelant
  r := pg_temp.api(ua, 'insert into clients (nom, code) values (''Nouveau A'', ''CLI-T9'')');
  perform pg_temp.ok(r = 'OK', 'insert sans tenant_id accepté (' || r || ')');
  perform pg_temp.ok((select tenant_id from clients where code = 'CLI-T9') = ta, 'tenant_id rempli automatiquement avec celui de l''appelant');

  -- déplacer une ligne vers B : refusé
  r := pg_temp.api(ua, format('update clients set tenant_id = %L where code = ''CLI-T9''', tb));
  perform pg_temp.ok(r like '42501%', 'A ne peut pas déplacer une ligne vers B (' || r || ')');

  -- anonyme : aucune écriture
  r := pg_temp.api(null, 'insert into clients (nom) values (''anon'')');
  perform pg_temp.ok(r <> 'OK', 'anonyme : insertion refusée');
end $$;

-- ---------------------------------------------------------------------------
-- 5. Unicités par tenant et clés composites
-- ---------------------------------------------------------------------------
do $$
declare ta uuid := (select val from ctx where cle='ta'); tb uuid := (select val from ctx where cle='tb'); r text;
begin
  perform pg_temp.ok((select count(*) from clients where code = 'CLI-T1') = 2, 'même code client autorisé dans 2 tenants');
  begin
    insert into clients (tenant_id, nom, code) values (ta, 'Doublon', 'CLI-T1');
    raise exception 'ÉCHEC : doublon de code accepté dans un même tenant';
  exception when unique_violation then raise notice 'ok   : doublon refusé dans un même tenant'; end;

  -- FK composite : un client de B ne peut pas pointer vers un compte qui n'existe que chez A
  insert into compta_comptes (tenant_id, code, libelle, classe, nature) values (ta, '4119999', 'Compte A seul', 4, 'actif');
  begin
    update clients set compte_code = '4119999' where tenant_id = tb and code = 'CLI-T3';
    raise exception 'ÉCHEC : FK inter-tenant acceptée';
  exception when foreign_key_violation then raise notice 'ok   : FK composite empêche le lien vers le compte d''un autre tenant'; end;
  update clients set compte_code = '4119999' where tenant_id = ta and code = 'CLI-T1';
  perform pg_temp.ok(true, 'FK composite : lien vers un compte du même tenant accepté');
  perform pg_temp.ok((select count(*) from compta_comptes where code = '4111' and tenant_id in (select val from ctx where cle in ('ta','tb'))) = 2, 'plan comptable cloné : compte 4111 présent dans A et B');
end $$;

-- ---------------------------------------------------------------------------
-- 6. Comptes : tenant non modifiable, rôles non modifiables
-- ---------------------------------------------------------------------------
do $$
declare ua uuid := (select val from ctx where cle='ua'); ub uuid := (select val from ctx where cle='ub');
        ta uuid := (select val from ctx where cle='ta'); tb uuid := (select val from ctx where cle='tb'); r text;
begin
  r := pg_temp.api(ua, format('update profiles set tenant_id = %L where id = %L', tb, ua));
  perform pg_temp.ok(r <> 'OK', 'un utilisateur ne peut pas changer son tenant (' || r || ')');
  perform pg_temp.api(ua, format('update profiles set nom_complet = ''PIRATE'' where id = %L', ub));
  perform pg_temp.ok((select nom_complet from profiles where id = ub) is distinct from 'PIRATE', 'A ne peut pas modifier un profil de B');
  r := pg_temp.api(ua, 'insert into roles (code, label) values (''pirate'', ''x'')');
  perform pg_temp.ok(r like '42501%', 'un admin de tenant ne peut pas créer de rôle global (' || r || ')');
  r := pg_temp.api(ua, 'update role_permissions set peut_modifier = true');
  perform pg_temp.ok(r like '42501%', 'un admin de tenant ne peut pas modifier les droits globaux (' || r || ')');
  r := pg_temp.api(ua, 'select public.mt_creer_tenant(''x'', ''xx'', null)');
  perform pg_temp.ok(r like '42501%', 'mt_creer_tenant non exécutable par un utilisateur API (' || r || ')');
  r := pg_temp.api(ua, 'select count(*) from mt_definer_revus');
  perform pg_temp.ok(r <> 'OK', 'mt_definer_revus inaccessible à l''API');
end $$;

-- ---------------------------------------------------------------------------
-- 7. Fonctions SECURITY DEFINER (RPC) : confinées au tenant de l'appelant
-- ---------------------------------------------------------------------------
do $$
declare ua uuid := (select val from ctx where cle='ua'); ub uuid := (select val from ctx where cle='ub');
        ta uuid := (select val from ctx where cle='ta'); tb uuid := (select val from ctx where cle='tb'); r text;
begin
  perform pg_temp.ok(pg_temp.api_n(ua, 'select count(*) from (select public.est_utilisateur_autorise() x) s where x') = 1, 'A est un utilisateur autorisé');

  -- déconnexion générale : ne touche que le tenant de l'admin
  r := pg_temp.api(ua, 'select public.forcer_deconnexion_generale()');
  perform pg_temp.ok(r = 'OK', 'forcer_deconnexion_generale exécutable par admin A (' || r || ')');
  perform pg_temp.ok((select deconnexion_forcee_le from parametres where tenant_id = ta) is not null, 'déconnexion forcée appliquée au tenant A');
  perform pg_temp.ok((select deconnexion_forcee_le from parametres where tenant_id = tb) is null, 'déconnexion forcée NON appliquée au tenant B');

  -- numérotation d'inventaire et plan comptable : sans erreur sous RLS
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.inventaire_prochain_code(date)', 'execute'), 'fonction interne toujours non exécutable par l''API (droits conservés)');
  perform pg_temp.ok(has_function_privilege('authenticated', 'public.forcer_deconnexion_generale()', 'execute'), 'fonction exposée toujours exécutable par l''API (droits conservés)');
  r := pg_temp.api(ua, 'select public.compta_plan_normaliser(8, false, ''{}''::jsonb)');
  perform pg_temp.ok(r = 'OK', 'compta_plan_normaliser (simulation) exécutable (' || r || ')');

  -- remise à zéro : ne vide que le tenant de l'admin
  perform pg_temp.ok((select count(*) from clients where tenant_id = tb) = 2, 'avant vidage : B a 2 clients');
  r := pg_temp.api(ua, 'select public.vider_donnees(''operations'')');
  perform pg_temp.ok(r = 'OK', 'vider_donnees(operations) exécutable par admin A (' || r || ')');
  perform pg_temp.ok((select count(*) from clients where tenant_id = ta) = 0, 'vidage : clients de A supprimés');
  perform pg_temp.ok((select count(*) from clients where tenant_id = tb) = 2, 'vidage : clients de B INTACTS');
  perform pg_temp.ok((select count(*) from projets where tenant_id = tb) = 1, 'vidage : projets de B INTACTS');

  -- portail public / vérification de documents : désactivés tant qu'il y a plusieurs tenants
  perform pg_temp.ok(public.portail_donnees_publiques() = '{"actif": false}'::jsonb, 'portail public désactivé avec 2 tenants');
  perform pg_temp.ok((public.portail_lookup('X', '0102030405')->>'disabled')::boolean, 'recherche portail désactivée avec 2 tenants');
end $$;

-- ---------------------------------------------------------------------------
-- 8. Vues : la RLS de l'appelant s'applique
-- ---------------------------------------------------------------------------
do $$
declare ua uuid := (select val from ctx where cle='ua'); v record; n int := 0; r text;
begin
  for v in select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'v' loop
    r := pg_temp.api(ua, format('select count(*) from public.%I', v.relname));
    perform pg_temp.ok(r = 'OK', format('vue %s lisible sous RLS (%s)', v.relname, r));
    n := n + 1;
  end loop;
  perform pg_temp.ok(n > 0, 'vues testées : ' || n);
end $$;

-- ---------------------------------------------------------------------------
-- 9. Suspension / expiration d'un tenant coupe tous les accès
-- ---------------------------------------------------------------------------
do $$
declare ub uuid := (select val from ctx where cle='ub'); tb uuid := (select val from ctx where cle='tb');
begin
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from projets') = 1, 'B actif : accès normal');
  update tenants set actif = false where id = tb;
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from projets') = 0, 'B suspendu : plus aucune donnée');
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from profiles') = 0, 'B suspendu : profil invisible');
  update tenants set actif = true, expire_le = current_date - 1 where id = tb;
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from projets') = 0, 'B expiré : plus aucune donnée');
  update tenants set expire_le = null where id = tb;
  perform pg_temp.ok(pg_temp.api_n(ub, 'select count(*) from projets') = 1, 'B réactivé : accès rétabli');
end $$;

rollback;
\echo 'TOUS LES TESTS D''ISOLATION SONT PASSÉS'
