-- Agrégats comptables côté base : évite de charger toutes les écritures dans le navigateur
-- (le serveur plafonne chaque réponse à 1000 lignes : états tronqués et lents).
create index if not exists idx_compta_lignes_compte on public.compta_lignes(compte_code);
create index if not exists idx_compta_lignes_ecriture on public.compta_lignes(ecriture_id);
create index if not exists idx_compta_ecritures_exercice_date on public.compta_ecritures(exercice_annee, date_ecriture desc, ref desc);
create index if not exists idx_compta_ecritures_brouillon on public.compta_ecritures(exercice_annee) where valide_le is null;

create or replace function public.compta_balance(p_annee int, p_valides boolean default true)
returns table(code text, debit numeric, credit numeric, n bigint)
language sql stable security invoker set search_path=public as $$
  select l.compte_code, coalesce(sum(l.montant) filter (where l.sens='D'),0), coalesce(sum(l.montant) filter (where l.sens='C'),0), count(*)
  from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
  where e.exercice_annee=p_annee and (not p_valides or e.valide_le is not null)
  group by l.compte_code order by l.compte_code
$$;
create or replace function public.compta_comptes_utilises()
returns table(code text) language sql stable security invoker set search_path=public as $$
  select distinct compte_code from compta_lignes
$$;
create or replace function public.compta_brouillons_nb(p_annee int)
returns bigint language sql stable security invoker set search_path=public as $$
  select count(*) from compta_ecritures where exercice_annee=p_annee and valide_le is null
$$;
create or replace function public.compta_grand_livre(p_annee int, p_compte text, p_sous boolean default true)
returns table(compte_code text, sens text, montant numeric, libelle text, ref text, date_ecriture date, journal_code text, piece text, ecr_libelle text)
language sql stable security invoker set search_path=public as $$
  select l.compte_code, l.sens, l.montant, l.libelle, e.ref, e.date_ecriture, e.journal_code, e.piece, e.libelle
  from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
  where e.exercice_annee=p_annee and e.valide_le is not null
    and (l.compte_code=p_compte or (p_sous and l.compte_code like p_compte||'%'))
  order by e.date_ecriture, e.ref, l.id
$$;
revoke all on function public.compta_balance(int,boolean), public.compta_comptes_utilises(), public.compta_brouillons_nb(int), public.compta_grand_livre(int,text,boolean) from public, anon;
grant execute on function public.compta_balance(int,boolean), public.compta_comptes_utilises(), public.compta_brouillons_nb(int), public.compta_grand_livre(int,text,boolean) to authenticated;
