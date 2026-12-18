-- Rattache aux fournisseurs les règlements de caisse déjà comptabilisés (ligne 401* sans tiers) quand le bénéficiaire
-- correspond exactement (casse ignorée) à UN seul fournisseur. Seul le tiers change (montants intacts) ; trace via trg_audit_ligne. Idempotent.
update public.compta_lignes l set tiers_type='fournisseur', tiers_id=f.id
from public.compta_ecritures e
join public.caisse_mouvements m on m.id=e.source_id and m.type='sortie'
join lateral (select (array_agg(id))[1] id from public.fournisseurs where lower(trim(nom))=lower(trim(m.beneficiaire)) having count(*)=1) f on f.id is not null
where l.ecriture_id=e.id and e.source_type='caisse_mouvement' and l.sens='D' and l.compte_code like '401%' and l.tiers_id is null;
