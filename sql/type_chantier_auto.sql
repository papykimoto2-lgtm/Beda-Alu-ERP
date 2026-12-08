-- ============================================================================
-- Sanix AluExpert ERP — Typage automatique des chantiers non typés
-- ============================================================================
-- Prérequis : sql/type_chantier.sql, sql/caisse_type_chantier.sql.
-- Classifieur bayésien (mots du matériel du chantier + motifs de ses sorties de caisse), appris sur les
-- chantiers typés à la main ou d'après leur commande. Test à blanc : ~88 % de réussite (≈ 91 % si marge ≥ 8).
-- Les types posés sont marqués type_source = 'auto' : à vérifier dans Chantiers → « 🛠️ Typer les chantiers ».
-- Idempotent.
-- ============================================================================
alter table public.projets add column if not exists type_source text;
alter table public.projets drop constraint if exists projets_type_source_check;
alter table public.projets add constraint projets_type_source_check check (type_source is null or type_source in ('manuel','commande','auto'));
update public.projets set type_source = 'commande' where type_chantier is not null and type_source is null;

create or replace function public.projets_type_source() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.type_chantier is null then new.type_source := null;
  elsif tg_op = 'INSERT' then if new.type_source is null then new.type_source := 'manuel'; end if;
  elsif new.type_chantier is distinct from old.type_chantier and new.type_source is not distinct from old.type_source then
    new.type_source := 'manuel';
  end if;
  return new;
end $$;
drop trigger if exists trg_projets_type_source on public.projets;
create trigger trg_projets_type_source before insert or update of type_chantier, type_source
  on public.projets for each row execute function public.projets_type_source();

create or replace function public.projets_proposer_types()
returns table(projet_id uuid, type_propose text, marge numeric)
language sql stable set search_path = public as $$
  with src as (
    select projet_id pid, designation txt from chantier_materiel
    union all select projet_id, motif from caisse_mouvements where projet_id is not null and type = 'sortie'),
  w as (select distinct pid, lower(x) mot
        from src, regexp_split_to_table(regexp_replace(txt,'[^A-Za-zÀ-ÿ ]',' ','g'),'\s+') x where length(x) >= 4),
  ty as (select id pid, type_chantier t from projets where type_chantier is not null and type_source in ('manuel','commande')),
  types as (select t, count(*) nt from ty group by t),
  tt as (select count(*) n from ty),
  cnt as (select w.mot, ty.t, count(*) c from w join ty using (pid) group by 1,2),
  cible as (select id pid from projets where type_chantier is null),
  sc as (select ci.pid, t2.t, ln(t2.nt::float / (select n from tt)) + coalesce(sum(ln((coalesce(c.c,0) + 0.5) / (t2.nt + 1.0))), 0) s
         from cible ci join types t2 on true join w on w.pid = ci.pid left join cnt c on c.mot = w.mot and c.t = t2.t
         group by ci.pid, t2.t, t2.nt),
  rk as (select *, row_number() over (partition by pid order by s desc) r, s - lead(s) over (partition by pid order by s desc) m from sc)
  select pid, t, round(m::numeric, 1) from rk where r = 1
$$;

create or replace function public.projets_typer_auto(p_marge numeric default 8) returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  update projets p set type_chantier = x.type_propose, type_source = 'auto'
    from projets_proposer_types() x
    where p.id = x.projet_id and p.type_chantier is null and x.marge >= p_marge;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.projets_valider_types_auto() returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  update projets set type_source = 'manuel' where type_source = 'auto';
  get diagnostics n = row_count;
  return n;
end $$;
