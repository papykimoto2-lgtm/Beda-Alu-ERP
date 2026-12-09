-- Dépenses engagées par chantier (matériel engagé / payé, décaissements de caisse, marché)
create or replace view public.v_depenses_chantier with (security_invoker=true) as
with mat as (
  select projet_id, sum(montant) engage, sum(montant) filter (where statut_paiement ilike 'pay%') paye
  from chantier_materiel group by 1),
cai as (
  select projet_id, sum(montant) decaisse from caisse_mouvements where type='sortie' and projet_id is not null group by 1),
dv as (
  select projet_id, sum(total) total from devis where projet_id is not null and is_current and coalesce(statut,'')<>'annule' group by 1)
select p.id projet_id, p.code, p.libelle, p.n_facture, p.etape, p.client_id,
  coalesce(nullif(trim(c.nom||' '||coalesce(c.prenoms,'')),''),'—') client, c.code client_code,
  coalesce(mat.engage,0) materiel_engage, coalesce(mat.paye,0) materiel_paye,
  coalesce(mat.engage,0)-coalesce(mat.paye,0) materiel_reste,
  coalesce(cai.decaisse,0) decaisse_caisse,
  coalesce(dv.total, p.montant_marche) marche,
  case when dv.total is not null then 'devis' when p.montant_marche is not null then 'saisi' end marche_source
from projets p left join clients c on c.id=p.client_id
left join mat on mat.projet_id=p.id left join cai on cai.projet_id=p.id left join dv on dv.projet_id=p.id;
