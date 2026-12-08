-- ============================================================================
-- Sanix AluExpert ERP — Rattachement automatique v2 (haute confiance)
-- ============================================================================
-- Prérequis : sql/caisse_rattachement_auto.sql.
-- Même principe (nom d'un seul client dans le motif) mais date de référence du chantier = date de début,
-- sinon date lue dans le libellé « Fiche N… - AAAA-MM-JJ », sinon date de création (peu fiable).
-- Retenus (test à blanc ≈ 95 %) : client n'ayant qu'UN chantier et (date de chantier non fiable, ou écart ≤ 90 jours).
-- Les cas incertains (chantiers multiples, écart > 90 j) ne sont pas rattachés automatiquement.
-- Traçabilité : projet_source = 'auto' ; annulable via caisse_annuler_rattachements_auto().
-- ============================================================================
create or replace function public.caisse_rattacher_auto_v2() returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  with cl as (select id, upper(regexp_replace(nom,'[^A-Za-z]','','g')) nom from clients
              where length(regexp_replace(nom,'[^A-Za-z]','','g')) >= 4),
  m as (select id, date_mouvement, regexp_split_to_table(upper(regexp_replace(motif,'[^A-Za-z ]',' ','g')),'\s+') w
        from caisse_mouvements where projet_id is null and transfert_id is null and type = 'sortie'),
  c as (select distinct m.id mid, m.date_mouvement d, cl.id client_id from m join cl on cl.nom = m.w),
  u1 as (select * from (select *, count(*) over (partition by mid) nc from c) z where nc = 1),
  pd as (select id, client_id,
           coalesce(date_debut, substring(libelle from '(\d{4}-\d{2}-\d{2})')::date, created_at::date) dref,
           (date_debut is not null or libelle ~ '\d{4}-\d{2}-\d{2}') fiable,
           count(*) over (partition by client_id) nch from projets),
  cand as (select u1.mid, p.id pid, p.nch, p.fiable, abs(u1.d - p.dref) ecart,
             row_number() over (partition by u1.mid order by abs(u1.d - p.dref)) rn
           from u1 join pd p on p.client_id = u1.client_id)
  update caisse_mouvements mv set projet_id = cand.pid, projet_source = 'auto'
    from cand where cand.rn = 1 and cand.nch = 1 and (not cand.fiable or cand.ecart <= 90)
      and mv.id = cand.mid and mv.projet_id is null;
  get diagnostics n = row_count;
  return n;
end $$;
