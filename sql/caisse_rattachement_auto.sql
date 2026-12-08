-- ============================================================================
-- Sanix AluExpert ERP — Rattachement automatique des mouvements de caisse à un chantier
-- ============================================================================
-- Prérequis : sql/type_chantier.sql, sql/caisse_type_chantier.sql.
-- Pour un mouvement sans chantier : si le motif contient le nom d'UN SEUL client (mot entier, ≥ 4 lettres),
-- on retient son chantier le plus proche de la date du mouvement, à au plus p_ecart_max jours
-- (test à blanc sur l'existant : ~81 % de concordance à ≤ 30 jours).
-- Traçabilité : projet_source = 'auto' (annulable en bloc) ; une saisie manuelle ultérieure vaut 'manuel'.
-- Les écritures comptables déjà générées ne sont pas modifiées.
-- ============================================================================
alter table public.caisse_mouvements add column if not exists projet_source text;
alter table public.caisse_mouvements drop constraint if exists caisse_mouvements_projet_source_check;
alter table public.caisse_mouvements add constraint caisse_mouvements_projet_source_check
  check (projet_source is null or projet_source in ('auto','manuel'));
create index if not exists idx_caisse_mvt_projet_source on public.caisse_mouvements (projet_source) where projet_source is not null;

-- Propositions (lecture seule)
create or replace function public.caisse_rattachement_propositions(p_ecart_max int default 30)
returns table(mouvement_id uuid, projet_id uuid, client_id uuid, ecart_jours int)
language sql stable set search_path = public as $$
  with cl as (select id, upper(regexp_replace(nom,'[^A-Za-z]','','g')) nom from clients
              where length(regexp_replace(nom,'[^A-Za-z]','','g')) >= 4),
  m as (select id, date_mouvement, regexp_split_to_table(upper(regexp_replace(motif,'[^A-Za-z ]',' ','g')),'\s+') w
        from caisse_mouvements where projet_id is null and transfert_id is null and type = 'sortie'),
  c as (select distinct m.id mid, m.date_mouvement d, cl.id client_id from m join cl on cl.nom = m.w),
  u as (select * from (select *, count(*) over (partition by mid) nc from c) z where nc = 1),
  cand as (select u.mid, u.client_id, p.id pid, abs(u.d - coalesce(p.date_debut, p.created_at::date)) ecart,
             row_number() over (partition by u.mid order by abs(u.d - coalesce(p.date_debut, p.created_at::date)), p.created_at) rn
           from u join projets p on p.client_id = u.client_id)
  select mid, pid, client_id, ecart::int from cand where rn = 1 and ecart <= p_ecart_max
$$;

create or replace function public.caisse_rattacher_auto(p_ecart_max int default 30) returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  update caisse_mouvements m set projet_id = x.projet_id, projet_source = 'auto'
    from caisse_rattachement_propositions(p_ecart_max) x
    where m.id = x.mouvement_id and m.projet_id is null;
  get diagnostics n = row_count;
  return n;
end $$;

-- Annulation en bloc des rattachements automatiques
create or replace function public.caisse_annuler_rattachements_auto() returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  update caisse_mouvements set projet_id = null, projet_source = null where projet_source = 'auto';
  get diagnostics n = row_count;
  return n;
end $$;

-- Un rattachement modifié à la main devient « manuel »
create or replace function public.caisse_mouvements_projet_source() returns trigger
language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if new.projet_id is not null and new.projet_source is null then new.projet_source := 'manuel'; end if;
  elsif new.projet_id is distinct from old.projet_id and new.projet_source is not distinct from old.projet_source then
    new.projet_source := case when new.projet_id is null then null else 'manuel' end;
  end if;
  return new;
end $$;
drop trigger if exists trg_caisse_mouvements_projet_source on public.caisse_mouvements;
create trigger trg_caisse_mouvements_projet_source before insert or update of projet_id, projet_source
  on public.caisse_mouvements for each row execute function public.caisse_mouvements_projet_source();
