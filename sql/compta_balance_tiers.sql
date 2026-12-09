-- Balance auxiliaire agrégée en base (clients / fournisseurs) : évite de charger toutes les écritures.
create or replace function public.compta_balance_tiers(p_annee int, p_type text, p_coll text, p_comptes text[] default '{}', p_au date default null)
returns table(compte_code text, tiers_id uuid, debit numeric, credit numeric, n bigint)
language sql stable security invoker set search_path=public as $$
  select l.compte_code, case when l.tiers_type=p_type then l.tiers_id end,
    coalesce(sum(l.montant) filter (where l.sens='D'),0), coalesce(sum(l.montant) filter (where l.sens='C'),0), count(*)
  from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
  where e.exercice_annee=p_annee and e.valide_le is not null and (p_au is null or e.date_ecriture<=p_au)
    and ((l.tiers_type=p_type and l.tiers_id is not null) or l.compte_code=any(p_comptes) or (coalesce(p_coll,'')<>'' and l.compte_code like p_coll||'%'))
  group by 1,2
$$;
revoke all on function public.compta_balance_tiers(int,text,text,text[],date) from public, anon;
grant execute on function public.compta_balance_tiers(int,text,text,text[],date) to authenticated;
