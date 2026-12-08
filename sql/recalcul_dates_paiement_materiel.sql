-- Recalcule date_paiement des lignes de matériel payées par rapprochement caisse :
-- date = sortie de caisse (citant le fournisseur) qui couvre la ligne, lignes prises dans l'ordre.
-- Ne touche que les lignes dont la date égale la date de la dernière sortie (date unique posée par l'ancien rapprochement).
with l as (
  select m.id, m.projet_id, m.date_paiement, m.statut_paiement,
         left(regexp_replace(translate(upper(m.fournisseur),'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ','AAAEEEEIIOOUUUC'),'[^A-Z]','','g'),6) cle,
         sum(m.montant) over (partition by m.projet_id, left(regexp_replace(translate(upper(m.fournisseur),'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ','AAAEEEEIIOOUUUC'),'[^A-Z]','','g'),6) order by m.ordre nulls last, m.id) cum
  from chantier_materiel m where m.fournisseur is not null and m.projet_id is not null),
l2 as (select * from l where length(cle)>=4),
mv as (
  select l.projet_id, l.cle, c.date_mouvement::date d,
         sum(c.montant) over (partition by l.projet_id, l.cle order by c.date_mouvement, c.numero, c.id) mcum
  from (select distinct projet_id, cle from l2) l
  join caisse_mouvements c on c.projet_id=l.projet_id and c.type='sortie'
   and translate(upper(c.motif),'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ','AAAEEEEIIOOUUUC') like '%'||l.cle||'%'),
mx as (select projet_id, cle, max(d) dmax, max(mcum) tot from mv group by 1,2),
r as (select l2.id,
  (select d from mv where mv.projet_id=l2.projet_id and mv.cle=l2.cle and mv.mcum>=l2.cum order by mcum limit 1) nouvelle
 from l2 join mx on mx.projet_id=l2.projet_id and mx.cle=l2.cle
 where translate(lower(l2.statut_paiement),'é','e') ~ '^p[a-z]*ye' and l2.cum<=mx.tot and l2.date_paiement=mx.dmax)
update chantier_materiel m set date_paiement=r.nouvelle
from r where r.id=m.id and r.nouvelle is not null and m.date_paiement is distinct from r.nouvelle;
