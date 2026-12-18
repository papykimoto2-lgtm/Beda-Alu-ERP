-- Sanix AluExpert ERP — Comptes fournisseurs × chantiers (PR #157). Idempotent. À exécuter une fois dans Supabase → SQL Editor.
begin;

-- ===== compta_fournisseurs_chantier =====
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

-- ===== caisse_bon_fournisseur =====
-- Bon de caisse : fournisseur (compte tiers) renseigné sur le bon, reporté sur le mouvement à la validation DG.
alter table public.caisse_demandes   add column if not exists fournisseur_id uuid references public.fournisseurs(id) on delete set null;
alter table public.caisse_mouvements add column if not exists fournisseur_id uuid references public.fournisseurs(id) on delete set null;
create index if not exists caisse_mouvements_fournisseur_idx on public.caisse_mouvements(fournisseur_id) where fournisseur_id is not null;

-- Validation (RPC existante inchangée) : le mouvement créé hérite du fournisseur de la demande.
create or replace function public.caisse_demande_report_fournisseur() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  if new.fournisseur_id is not null and new.mouvement_id is not null then
    update caisse_mouvements set fournisseur_id=new.fournisseur_id where id=new.mouvement_id and fournisseur_id is distinct from new.fournisseur_id;
  end if;
  return null;
end $$;
revoke all on function public.caisse_demande_report_fournisseur() from public, anon, authenticated;
drop trigger if exists trg_caisse_demande_report_fournisseur on public.caisse_demandes;
create trigger trg_caisse_demande_report_fournisseur after update of mouvement_id on public.caisse_demandes
  for each row execute function public.caisse_demande_report_fournisseur();

-- ===== compta_caisse_tiers_historique =====
-- Rattache aux fournisseurs les règlements de caisse déjà comptabilisés (ligne 401* sans tiers) quand le bénéficiaire
-- correspond exactement (casse ignorée) à UN seul fournisseur. Seul le tiers change (montants intacts) ; trace via trg_audit_ligne. Idempotent.
update public.compta_lignes l set tiers_type='fournisseur', tiers_id=f.id
from public.compta_ecritures e
join public.caisse_mouvements m on m.id=e.source_id and m.type='sortie'
join lateral (select (array_agg(id))[1] id from public.fournisseurs where lower(trim(nom))=lower(trim(m.beneficiaire)) having count(*)=1) f on f.id is not null
where l.ecriture_id=e.id and e.source_type='caisse_mouvement' and l.sens='D' and l.compte_code like '401%' and l.tiers_id is null;

commit;
