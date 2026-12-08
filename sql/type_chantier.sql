-- ============================================================================
-- Sanix AluExpert ERP — Type de chantier (inox / alu / ferronnerie / volets roulants)
-- ============================================================================
-- Chaque chantier a un type ; les dépenses de caisse (caisse_mouvements.projet_id) en héritent
-- pour la synthèse par type (État de suivi chantier). Idempotent.
-- ============================================================================
alter table public.projets add column if not exists type_chantier text;
alter table public.projets drop constraint if exists projets_type_chantier_check;
alter table public.projets add constraint projets_type_chantier_check
  check (type_chantier is null or type_chantier in ('inox','alu','ferronnerie','volets_roulants'));
create index if not exists idx_projets_type_chantier on public.projets (type_chantier);

-- Reprise de l'existant : déduction depuis le libellé (mots-clés), sinon laissé « Non typé » pour saisie
update public.projets set type_chantier = case
    when libelle ~* '(volets?\s*roulants?|\mVR\M)' then 'volets_roulants'
    when libelle ~* '(inox)' then 'inox'
    when libelle ~* '(ferronn|\mfer\M|portail|garde[- ]?corps)' then 'ferronnerie'
    when libelle ~* '(\malu|alumin)' then 'alu'
  end
  where type_chantier is null;

-- Vue : dépenses de caisse par type de chantier
create or replace view public.v_depenses_caisse_par_type with (security_invoker = true) as
  select coalesce(p.type_chantier,'non_type') as type_chantier,
         count(*) as nb_mouvements,
         coalesce(sum(m.montant) filter (where m.type='sortie'),0) as depenses,
         coalesce(sum(m.montant) filter (where m.type='entree'),0) as recettes
  from public.caisse_mouvements m
  join public.projets p on p.id = m.projet_id
  where m.transfert_id is null
  group by 1;
