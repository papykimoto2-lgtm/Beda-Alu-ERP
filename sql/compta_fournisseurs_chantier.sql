-- Compte tiers fournisseur × suivi chantier : facturé (crédit 401), réglé (débit 401), reste dû, par chantier et fournisseur.
-- Écritures validées uniquement. Les règlements sans tiers_id (ventilation caisse) ne sont pas imputables au fournisseur.
create or replace function public.compta_fournisseurs_chantier(p_projet uuid default null, p_annee int default null)
returns table(projet_id uuid, fournisseur_id uuid, facture numeric, regle numeric, reste numeric, n bigint)
language sql stable security invoker set search_path=public as $$
  select e.projet_id, l.tiers_id,
    coalesce(sum(l.montant) filter (where l.sens='C'),0),
    coalesce(sum(l.montant) filter (where l.sens='D'),0),
    coalesce(sum(l.montant) filter (where l.sens='C'),0)-coalesce(sum(l.montant) filter (where l.sens='D'),0),
    count(*)
  from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
  where l.tiers_type='fournisseur' and l.tiers_id is not null and e.valide_le is not null and e.projet_id is not null
    and (p_projet is null or e.projet_id=p_projet) and (p_annee is null or e.exercice_annee=p_annee)
  group by 1,2
$$;
revoke all on function public.compta_fournisseurs_chantier(uuid,int) from public, anon;
grant execute on function public.compta_fournisseurs_chantier(uuid,int) to authenticated;
create index if not exists compta_ecritures_projet_idx on public.compta_ecritures(projet_id) where projet_id is not null;
create index if not exists compta_lignes_tiers_idx on public.compta_lignes(tiers_type,tiers_id) where tiers_id is not null;
