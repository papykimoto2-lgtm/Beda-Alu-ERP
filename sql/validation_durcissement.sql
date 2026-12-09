-- ============================================================================
-- Sanix AluExpert ERP — DURCISSEMENT du circuit de validation (revue du 2026-12-09)
-- Prérequis : validation_dg.sql, validations_hierarchie.sql, caisse_previsions.sql. Idempotent.
--  1. Séparation des tâches : nul ne valide sa propre demande de caisse (sauf administrateur = DG, tracé).
--  2. RLS caisse_mouvements : fin de la politique « tout utilisateur connecté » ; suppression réservée
--     aux validateurs/gestionnaires, journalisée ; champs structurants d'un bon validé figés.
--  3. Garde d'insertion : exemptions « vente comptoir » / « encaissement facture » strictement bornées.
--  4. Prévisions : liées aux demandes de bon (prevision_id), réalisées automatiquement à la validation,
--     montant plafonné à celui validé, lecture limitée.
-- ============================================================================

-- ---------- 1. Séparation des tâches ----------
alter table public.caisse_demandes add column if not exists auto_validee boolean not null default false;
alter table public.caisse_demandes add column if not exists prevision_id uuid references public.caisse_previsions(id) on delete set null;
update public.caisse_demandes set auto_validee = true where decide_par is not null and decide_par = demande_par and not auto_validee;
create index if not exists idx_caisse_demandes_prevision on public.caisse_demandes (prevision_id) where prevision_id is not null;

create or replace function public.caisse_demande_decider(p_id uuid, p_decision text, p_motif text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d caisse_demandes; s_src uuid; s_dst uuid; v_num text; n int; v_trf uuid; m1 uuid; m2 uuid;
        v_nom text; c_src text; c_dst text; v_cpt_vir text; v_auto boolean;
begin
  if auth.uid() is null then raise exception 'Non authentifié'; end if;
  select * into d from caisse_demandes where id = p_id for update;
  if d.id is null then return jsonb_build_object('ok',false,'message','Demande introuvable'); end if;
  if d.statut <> 'en_attente' then return jsonb_build_object('ok',false,'message','Cette demande a déjà été traitée ('||d.statut||')'); end if;
  if not public.peut_valider_caisse(d.montant) then
    return jsonb_build_object('ok',false,'message','🔒 Votre plafond de validation ne couvre pas '||replace(to_char(d.montant,'FM999,999,999,990'),',',' ')||' FCFA : un responsable habilité (DG) doit intervenir.');
  end if;
  v_auto := d.demande_par = auth.uid();
  if v_auto and not public.is_admin() then
    return jsonb_build_object('ok',false,'message','🔒 Séparation des tâches : vous ne pouvez pas valider votre propre demande. Un autre responsable habilité (ou le DG) doit décider.');
  end if;
  select coalesce(nom_complet, login) into v_nom from profiles where id = auth.uid();
  if p_decision = 'rejeter' then
    if coalesce(trim(p_motif),'') = '' then return jsonb_build_object('ok',false,'message','Motif du rejet obligatoire'); end if;
    update caisse_demandes set statut='rejetee', motif_rejet=trim(p_motif), decide_par=auth.uid(), decide_nom=v_nom, decide_le=now(), auto_validee=v_auto where id = d.id;
    return jsonb_build_object('ok',true,'statut','rejetee');
  end if;
  if p_decision <> 'valider' then raise exception 'Décision inconnue'; end if;
  select id into s_src from caisse_sessions where caisse_id = d.caisse_id and statut = 'ouverte'
    order by (id = d.session_id) desc, ouverte_le desc limit 1;
  select nom into c_src from caisses where id = d.caisse_id;
  if s_src is null then
    return jsonb_build_object('ok',false,'message','Aucune séance ouverte sur la caisse « '||coalesce(c_src,'')||' » : ouvrez-la pour valider (le bon s''inscrit dans le solde de la séance).');
  end if;
  perform set_config('app.caisse_validation', '1', true);
  if d.type = 'transfert' then
    select id into s_dst from caisse_sessions where caisse_id = d.caisse_dest_id and statut = 'ouverte' order by ouverte_le desc limit 1;
    select nom into c_dst from caisses where id = d.caisse_dest_id;
    if s_dst is null then return jsonb_build_object('ok',false,'message','La caisse destination « '||coalesce(c_dst,'')||' » doit avoir une séance ouverte.'); end if;
    v_trf := gen_random_uuid();
    select coalesce(nullif(comptes_defaut->>'virement_interne',''), '585') into v_cpt_vir from parametres limit 1;
    v_cpt_vir := coalesce(v_cpt_vir, '585');
    if not exists (select 1 from compta_comptes where code = v_cpt_vir) then v_cpt_vir := null; end if;
    insert into caisse_mouvements (session_id, caisse_id, numero, date_mouvement, type, montant, motif, beneficiaire, statut, transfert_id, created_by, projet_id, compte_ventile)
      values (s_src, d.caisse_id, 'TRF-OUT', current_date, 'sortie', d.montant, coalesce(nullif(d.motif,''), 'Transfert vers '||coalesce(c_dst,'caisse')), d.beneficiaire, 'a_ventiler', v_trf, d.demande_par, d.projet_id, v_cpt_vir)
      returning id into m1;
    insert into caisse_mouvements (session_id, caisse_id, numero, date_mouvement, type, montant, motif, statut, transfert_id, created_by, compte_ventile)
      values (s_dst, d.caisse_dest_id, 'TRF-IN', current_date, 'entree', d.montant, 'Transfert depuis '||coalesce(c_src,'caisse'), 'a_ventiler', v_trf, d.demande_par, v_cpt_vir)
      returning id into m2;
  else
    perform pg_advisory_xact_lock(hashtext('caisse_bons_' || d.caisse_id::text));
    select greatest(count(*), coalesce(max(nullif(regexp_replace(numero, '^.*-', ''), '')::int) filter (where numero ~ '^(BE|BS)-[0-9]+$'), 0)) + 1
      into n from caisse_mouvements where caisse_id = d.caisse_id;
    v_num := (case when d.type = 'entree' then 'BE' else 'BS' end) || '-' || lpad(n::text, 5, '0');
    insert into caisse_mouvements (session_id, caisse_id, numero, date_mouvement, type, montant, motif, beneficiaire, statut, created_by, projet_id, compte_ventile)
      values (s_src, d.caisse_id, v_num, d.date_mouvement, d.type, d.montant, d.motif, d.beneficiaire, 'a_ventiler', d.demande_par, d.projet_id, d.compte_imputation)
      returning id into m1;
  end if;
  update caisse_demandes set statut='validee', decide_par=auth.uid(), decide_nom=v_nom, decide_le=now(), mouvement_id=m1, mouvement_dest_id=m2, auto_validee=v_auto where id = d.id;
  -- Prévision liée : réalisée automatiquement avec le numéro du bon créé
  if d.prevision_id is not null then
    update caisse_previsions set statut='realisee', realise_le=now(), bon_numero=coalesce(v_num,'TRF'), caisse_id=coalesce(caisse_id, d.caisse_id)
     where id = d.prevision_id and statut = 'validee';
  end if;
  return jsonb_build_object('ok',true,'statut','validee','mouvement_id',m1,'numero',coalesce(v_num,'TRF'));
end $$;
revoke execute on function public.caisse_demande_decider(uuid,text,text) from public, anon;
grant execute on function public.caisse_demande_decider(uuid,text,text) to authenticated;

-- ---------- 4a. Demande liée à une prévision : contrôles à la création ----------
create or replace function public.caisse_demandes_controle_prevision() returns trigger
language plpgsql security definer set search_path = public as $$
declare p caisse_previsions;
begin
  if new.prevision_id is null then return new; end if;
  select * into p from caisse_previsions where id = new.prevision_id for update;
  if p.id is null or p.statut <> 'validee' then raise exception 'Prévision non validée : impossible de l''utiliser pour un bon de sortie'; end if;
  if new.type <> 'sortie' then raise exception 'Une prévision de dépense se décaisse par un bon de sortie'; end if;
  if new.montant > p.montant then raise exception 'Le bon (% FCFA) dépasse le montant validé de la prévision % (% FCFA)', new.montant, p.numero, p.montant; end if;
  if p.caisse_id is not null and p.caisse_id <> new.caisse_id then raise exception 'Cette prévision est prévue sur une autre caisse'; end if;
  if exists (select 1 from caisse_demandes x where x.prevision_id = p.id and x.statut in ('en_attente','validee')) then
    raise exception 'Cette prévision est déjà liée à une demande de bon en cours ou validée';
  end if;
  return new;
end $$;
drop trigger if exists trg_caisse_demandes_controle_prevision on public.caisse_demandes;
create trigger trg_caisse_demandes_controle_prevision before insert on public.caisse_demandes
  for each row execute function public.caisse_demandes_controle_prevision();

-- ---------- 4b. Réalisation directe (bon créé sans demande) : contrôlée, plus de texte libre ----------
create or replace function public.caisse_prevision_realiser(p_id uuid, p_bon_numero text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d caisse_previsions; m caisse_mouvements;
begin
  if auth.uid() is null or not public.est_utilisateur_autorise() then raise exception 'Accès refusé'; end if;
  select * into d from caisse_previsions where id = p_id for update;
  if d.id is null then return jsonb_build_object('ok',false,'message','Prévision introuvable'); end if;
  if d.statut <> 'validee' then return jsonb_build_object('ok',false,'message','Prévision non validée ('||d.statut||')'); end if;
  select * into m from caisse_mouvements where numero = p_bon_numero and type = 'sortie' and numero ~ '^BS-'
    and created_at > now() - interval '1 day' and created_by = auth.uid() order by created_at desc limit 1;
  if m.id is null then return jsonb_build_object('ok',false,'message','Bon de sortie introuvable : la prévision reste à réaliser'); end if;
  if m.montant > d.montant then return jsonb_build_object('ok',false,'message','Le bon dépasse le montant validé de la prévision'); end if;
  if d.caisse_id is not null and d.caisse_id <> m.caisse_id then return jsonb_build_object('ok',false,'message','Prévision prévue sur une autre caisse'); end if;
  if not public.peut_utiliser_caisse(m.caisse_id) then return jsonb_build_object('ok',false,'message','Caisse non autorisée'); end if;
  if exists (select 1 from caisse_previsions x where x.bon_numero = p_bon_numero and x.id <> d.id and x.statut = 'realisee') then
    return jsonb_build_object('ok',false,'message','Ce bon est déjà rattaché à une autre prévision');
  end if;
  update caisse_previsions set statut='realisee', realise_le=now(), bon_numero=m.numero, caisse_id=coalesce(caisse_id, m.caisse_id) where id = d.id;
  return jsonb_build_object('ok',true);
end $$;
grant execute on function public.caisse_prevision_realiser(uuid,text) to authenticated;

-- ---------- 4c. Lecture des prévisions : auteur, validateurs, utilisateurs de la caisse prévue ----------
drop policy if exists "cprev_select" on public.caisse_previsions;
create policy "cprev_select" on public.caisse_previsions for select to authenticated
  using (demande_par = auth.uid() or public.est_validateur_caisse() or public.est_gestionnaire_caisse()
         or (caisse_id is not null and public.peut_utiliser_caisse(caisse_id)));

-- ---------- 2. RLS caisse_mouvements ----------
drop policy if exists "authenticated_all_caisse_mouvements" on public.caisse_mouvements;
drop policy if exists "mvt_lecture" on public.caisse_mouvements;
create policy "mvt_lecture" on public.caisse_mouvements for select to authenticated using (true);
drop policy if exists "mvt_modification" on public.caisse_mouvements;
create policy "mvt_modification" on public.caisse_mouvements for update to authenticated using (true) with check (true);
drop policy if exists "mvt_suppression" on public.caisse_mouvements;
create policy "mvt_suppression" on public.caisse_mouvements for delete to authenticated
  using (public.est_gestionnaire_caisse() or public.peut_valider_caisse(montant));
-- (l'INSERT reste régi par « mouvements_saisie_affectes » + le garde de validation ; le tout sous « acces_comptes_autorises »)

-- Journal des suppressions
create or replace function public.caisse_mouvements_journal_suppression() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into caisse_mouvements_audit (mouvement_id, caisse_id, numero, action, donnees, details, user_email)
    values (old.id, old.caisse_id, old.numero, 'suppression', to_jsonb(old), 'Montant '||old.montant||' — '||coalesce(old.motif,''),
            (select email from auth.users where id = auth.uid()));
  return old;
end $$;
drop trigger if exists trg_caisse_mouvements_journal_suppression on public.caisse_mouvements;
create trigger trg_caisse_mouvements_journal_suppression before delete on public.caisse_mouvements
  for each row execute function public.caisse_mouvements_journal_suppression();

-- Champs structurants figés ; sur un bon validé / transfert, montant, type, date, motif, bénéficiaire = validateur habilité
create or replace function public.caisse_mouvements_garde_montant() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_mode text;
begin
  if coalesce(current_setting('app.caisse_validation', true), '') = '1' or auth.uid() is null then return new; end if;
  if new.caisse_id is distinct from old.caisse_id or new.session_id is distinct from old.session_id
     or new.numero is distinct from old.numero or new.transfert_id is distinct from old.transfert_id
     or new.created_by is distinct from old.created_by or new.created_at is distinct from old.created_at then
    raise exception 'Mouvement de caisse : caisse, séance, numéro, transfert et auteur ne sont pas modifiables.';
  end if;
  select coalesce(validation_caisse_mode, 'tous') into v_mode from parametres limit 1;
  if coalesce(v_mode, 'tous') = 'aucun' then return new; end if;
  if (old.numero ~ '^(BE|BS)-' or old.transfert_id is not null)
     and (new.montant is distinct from old.montant or new.type is distinct from old.type or new.date_mouvement is distinct from old.date_mouvement
          or new.motif is distinct from old.motif or new.beneficiaire is distinct from old.beneficiaire) then
    if not public.peut_valider_caisse(greatest(new.montant, old.montant)) then
      raise exception 'Circuit de validation : seul un responsable dont le plafond couvre % FCFA peut modifier ce bon validé.', greatest(new.montant, old.montant);
    end if;
  end if;
  return new;
end $$;

-- ---------- 3. Garde d'insertion : exemptions bornées ----------
create or replace function public.caisse_mouvements_garde_validation() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_mode text; v_plafond numeric;
begin
  if coalesce(current_setting('app.caisse_validation', true), '') = '1' then return new; end if;
  select coalesce(validation_caisse_mode, 'tous') into v_mode from parametres limit 1;
  if coalesce(v_mode, 'tous') = 'aucun' or auth.uid() is null then return new; end if;
  -- Vente comptoir : un seul mouvement par vente, de son auteur, sur sa caisse, au plus égal au total (entrée) / annulation (sortie)
  if exists (select 1 from ventes_comptoir v
              where ((v.code = new.numero and new.type = 'entree') or (v.code || '-AN' = new.numero and new.type = 'sortie'))
                and (v.caisse_id is null or v.caisse_id = new.caisse_id)
                and (v.created_by is null or v.created_by = auth.uid() or public.est_gestionnaire_caisse())
                and new.montant <= coalesce(v.total, 0) + 0.005)
     and not exists (select 1 from caisse_mouvements x where x.numero = new.numero and x.caisse_id = new.caisse_id) then
    return new;
  end if;
  if new.numero like 'ENC-%' and new.type = 'entree'
     and exists (select 1 from factures f where 'ENC-' || f.code = new.numero and new.montant <= coalesce(f.total, 0) + 0.005) then
    return new;
  end if;
  if new.created_at is not null and new.created_at < now() - interval '2 seconds' and public.peut_valider_caisse(new.montant) then return new; end if;
  if v_mode = 'plafond' then
    v_plafond := public.mon_plafond_validation();
    if new.transfert_id is null and (v_plafond is null or new.montant <= v_plafond) then return new; end if;
  end if;
  raise exception 'Circuit de validation : ce mouvement de caisse doit faire l''objet d''une demande validée par un responsable habilité (DG).';
end $$;

notify pgrst, 'reload schema';
