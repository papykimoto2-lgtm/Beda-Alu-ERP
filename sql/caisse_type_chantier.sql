-- ============================================================================
-- Sanix AluExpert ERP — Type de chantier sur les mouvements de caisse + règles par mot-clé
-- ============================================================================
-- Prérequis : sql/type_chantier.sql.
-- Un mouvement de caisse porte un type (inox / alu / ferronnerie / volets_roulants) :
--   1) saisi à la main (source « manuel ») ;
--   2) sinon hérité du chantier rattaché (source « projet ») ;
--   3) sinon déduit d'un mot-clé du motif (table caisse_regles_type, source « regle »).
-- Idempotent.
-- ============================================================================
alter table public.caisse_mouvements add column if not exists type_chantier text;
alter table public.caisse_mouvements add column if not exists type_source text;
alter table public.caisse_mouvements drop constraint if exists caisse_mouvements_type_chantier_check;
alter table public.caisse_mouvements add constraint caisse_mouvements_type_chantier_check
  check (type_chantier is null or type_chantier in ('inox','alu','ferronnerie','volets_roulants'));
alter table public.caisse_mouvements drop constraint if exists caisse_mouvements_type_source_check;
alter table public.caisse_mouvements add constraint caisse_mouvements_type_source_check
  check (type_source is null or type_source in ('manuel','projet','regle'));
create index if not exists idx_caisse_mvt_type_chantier on public.caisse_mouvements (type_chantier);

create table if not exists public.caisse_regles_type (
  id uuid primary key default gen_random_uuid(),
  mot_cle text not null,
  type_chantier text not null check (type_chantier in ('inox','alu','ferronnerie','volets_roulants')),
  ordre int not null default 100,
  created_at timestamptz not null default now()
);
create unique index if not exists uq_caisse_regles_type_mot on public.caisse_regles_type (lower(mot_cle));
alter table public.caisse_regles_type enable row level security;
drop policy if exists authenticated_all_caisse_regles_type on public.caisse_regles_type;
create policy authenticated_all_caisse_regles_type on public.caisse_regles_type
  for all to authenticated using (true) with check (true);

insert into public.caisse_regles_type (mot_cle, type_chantier, ordre) values
  ('inox','inox',10), ('volet','volets_roulants',10), ('verriere','alu',20), ('vitre','alu',20),
  ('aluminium','alu',20), ('alu','alu',30), ('corniere','ferronnerie',20), ('portail','ferronnerie',20),
  ('tube carre','ferronnerie',20), ('fer','ferronnerie',40)
on conflict do nothing;

-- Type déduit d'un motif : première règle (ordre, puis mot-clé le plus long) dont le mot figure comme mot entier
create or replace function public.caisse_type_depuis_motif(p_motif text)
returns text language sql stable set search_path = public as $$
  select r.type_chantier from caisse_regles_type r
  where p_motif ~* ('\m' || regexp_replace(r.mot_cle, '([][(){}.*+?^$|\\])', '\\\1', 'g') || '\M')
  order by r.ordre, length(r.mot_cle) desc limit 1
$$;

create or replace function public.caisse_mouvements_type_auto() returns trigger
language plpgsql set search_path = public as $$
declare v_t text;
begin
  if new.type_chantier is not null and new.type_source is distinct from 'projet' and new.type_source is distinct from 'regle'
     and (tg_op = 'INSERT' or new.type_chantier is distinct from old.type_chantier) then
    new.type_source := 'manuel';
  end if;
  if new.type_source = 'manuel' and new.type_chantier is not null then return new; end if;
  if new.projet_id is not null then select type_chantier into v_t from projets where id = new.projet_id; end if;
  if v_t is not null then new.type_chantier := v_t; new.type_source := 'projet';
  else
    v_t := caisse_type_depuis_motif(new.motif);
    new.type_chantier := v_t; new.type_source := case when v_t is null then null else 'regle' end;
  end if;
  return new;
end $$;
drop trigger if exists trg_caisse_mouvements_type_auto on public.caisse_mouvements;
create trigger trg_caisse_mouvements_type_auto before insert or update of motif, projet_id, type_chantier, type_source
  on public.caisse_mouvements for each row execute function public.caisse_mouvements_type_auto();

-- Un chantier typé / retypé propage son type aux mouvements non fixés à la main
create or replace function public.projets_propage_type() returns trigger
language plpgsql set search_path = public as $$
begin
  update caisse_mouvements set type_chantier = new.type_chantier, type_source = case when new.type_chantier is null then null else 'projet' end
    where projet_id = new.id and type_source is distinct from 'manuel';
  return new;
end $$;
drop trigger if exists trg_projets_propage_type on public.projets;
create trigger trg_projets_propage_type after update of type_chantier on public.projets
  for each row when (old.type_chantier is distinct from new.type_chantier) execute function public.projets_propage_type();

-- Réapplication complète (après modification des règles) : ne touche pas aux types saisis à la main
create or replace function public.caisse_reappliquer_types() returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  update caisse_mouvements m set motif = m.motif where m.type_source is distinct from 'manuel';
  get diagnostics n = row_count;
  return n;
end $$;

-- Reprise de l'existant
update public.caisse_mouvements set motif = motif where type_source is distinct from 'manuel';

-- Dépenses / recettes par type et par période (chantier rattaché ou non)
create or replace function public.depenses_caisse_par_type(p_du date default null, p_au date default null)
returns table(type_chantier text, nb bigint, depenses numeric, recettes numeric, nb_sans_chantier bigint)
language sql stable set search_path = public as $$
  select coalesce(m.type_chantier,'non_affecte'), count(*),
         coalesce(sum(m.montant) filter (where m.type='sortie'),0),
         coalesce(sum(m.montant) filter (where m.type='entree'),0),
         count(*) filter (where m.projet_id is null)
  from caisse_mouvements m
  where m.transfert_id is null and (p_du is null or m.date_mouvement >= p_du) and (p_au is null or m.date_mouvement <= p_au)
  group by 1
$$;
