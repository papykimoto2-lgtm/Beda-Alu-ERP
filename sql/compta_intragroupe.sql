-- Intragroupe : opérations avec une entité du groupe (compte 466 « Groupe, comptes courants »).
-- Pièce Beda en brouillard + suivi de la confirmation côté contrepartie (réciprocité). Prérequis : compta_integrite.sql, compta_audit.sql.
create table if not exists public.compta_intragroupe (
  id uuid primary key default gen_random_uuid(),
  ecriture_id uuid not null unique references public.compta_ecritures(id) on delete restrict,
  contrepartie text not null check (length(trim(contrepartie)) >= 2),
  nature text not null check (nature in ('treso','refact')),
  sens text not null check (sens in ('donne','recoit')),  -- donne: Beda avance (D 466) ; recoit: Beda reçoit (C 466)
  montant numeric not null check (montant > 0),
  date_operation date not null,
  miroir_statut text not null default 'a_confirmer' check (miroir_statut in ('a_confirmer','confirme')),
  miroir_ref text,
  miroir_le timestamptz,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists compta_intragroupe_contrepartie_idx on public.compta_intragroupe(contrepartie, date_operation);
alter table public.compta_intragroupe enable row level security;
drop policy if exists compta_intragroupe_admin on public.compta_intragroupe;
create policy compta_intragroupe_admin on public.compta_intragroupe for all to authenticated using (public.is_admin()) with check (public.is_admin());
revoke all on public.compta_intragroupe from anon;

-- Passer une opération : D 466 / C trésorerie (donne) ou D trésorerie / C 466 (reçoit). Brouillard (visa ultérieur).
create or replace function public.compta_intragroupe_passer(
  p_date date, p_contrepartie text, p_sens text, p_montant numeric, p_libelle text,
  p_compte_treso text default '571', p_piece text default null
) returns jsonb language plpgsql security invoker set search_path = public as $$
declare mt numeric := round(p_montant); an int := extract(year from p_date)::int;
  v_ex text; v_id uuid := gen_random_uuid(); v_ref text; mx int; ok boolean;
begin
  if not public.is_admin() then raise exception 'Droit administrateur requis' using errcode='42501'; end if;
  if p_sens not in ('donne','recoit') then raise exception 'Sens inconnu : %', p_sens; end if;
  if p_date is null or p_date > current_date then raise exception 'Date requise, non future'; end if;
  if mt is null or mt <= 0 then raise exception 'Montant positif requis'; end if;
  if coalesce(length(trim(p_contrepartie)),0) < 2 then raise exception 'Contrepartie requise'; end if;
  if coalesce(length(trim(p_libelle)),0) < 3 then raise exception 'Libellé requis'; end if;
  select statut into v_ex from public.compta_exercices where annee = an;
  if v_ex is distinct from 'ouvert' then raise exception 'Exercice % non ouvert', an; end if;
  for ok in select (select count(*) = 1 from public.compta_comptes where code = c and actif and not exists (select 1 from public.compta_comptes f where f.code <> c and f.code like c || '%'))
              from unnest(array['466', p_compte_treso]) c loop
    if not ok then raise exception 'Compte inexistant, inactif ou de regroupement (466 / %)', p_compte_treso; end if;
  end loop;
  perform pg_advisory_xact_lock(hashtext('jl_ref:' || an));
  select coalesce(max(substr(ref, length('JL-'||an||'-')+1)::int),0) into mx from public.compta_ecritures
   where ref like 'JL-'||an||'-%' and substr(ref, length('JL-'||an||'-')+1) ~ '^[0-9]+$';
  v_ref := 'JL-'||an||'-'||lpad((mx+1)::text,5,'0');
  insert into public.compta_ecritures(id, ref, exercice_annee, date_ecriture, journal_code, piece, libelle, source, source_type)
    values (v_id, v_ref, an, p_date, 'OD', coalesce(nullif(p_piece,''), v_ref), p_libelle || ' — ' || trim(p_contrepartie), 'manuel', 'intragroupe');
  insert into public.compta_lignes(ecriture_id, compte_code, libelle, sens, montant) values
    (v_id, case when p_sens='donne' then '466' else p_compte_treso end, p_libelle, 'D', mt),
    (v_id, case when p_sens='donne' then p_compte_treso else '466' end, p_libelle, 'C', mt);
  insert into public.compta_intragroupe(ecriture_id, contrepartie, nature, sens, montant, date_operation)
    values (v_id, trim(p_contrepartie), 'treso', p_sens, mt, p_date);
  return jsonb_build_object('ecriture_id', v_id, 'ref', v_ref, 'montant', mt);
end $$;

-- Confirmation côté contrepartie (référence de sa pièce miroir)
create or replace function public.compta_intragroupe_confirmer(p_id uuid, p_miroir_ref text)
returns void language plpgsql security invoker set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Droit administrateur requis' using errcode='42501'; end if;
  if coalesce(length(trim(p_miroir_ref)),0) < 2 then raise exception 'Référence miroir requise'; end if;
  update public.compta_intragroupe set miroir_statut='confirme', miroir_ref=trim(p_miroir_ref), miroir_le=now() where id = p_id;
  if not found then raise exception 'Opération introuvable'; end if;
end $$;

-- Réciprocité : solde 466 par contrepartie (+ = elle nous doit) et non confirmé
create or replace view public.v_compta_intragroupe with (security_invoker = true) as
select contrepartie,
  sum(case when sens='donne' then montant else -montant end) as solde,
  count(*) as nb,
  count(*) filter (where miroir_statut='a_confirmer') as nb_a_confirmer,
  sum(montant) filter (where miroir_statut='a_confirmer') as montant_a_confirmer
from public.compta_intragroupe group by contrepartie;

revoke all on function public.compta_intragroupe_passer(date,text,text,numeric,text,text,text) from public, anon;
grant execute on function public.compta_intragroupe_passer(date,text,text,numeric,text,text,text) to authenticated;
revoke all on function public.compta_intragroupe_confirmer(uuid,text) from public, anon;
grant execute on function public.compta_intragroupe_confirmer(uuid,text) to authenticated;
