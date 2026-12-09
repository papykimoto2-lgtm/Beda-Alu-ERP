-- Lots d'écritures visées automatiquement, à revoir et viser par un humain (compta_viser).
create or replace view public.v_compta_revue_lots with (security_invoker=true) as
select e.exercice_annee, to_char(e.date_ecriture,'YYYY-MM') mois, e.journal_code, e.source_type, e.valide_par,
  count(distinct e.id) ecritures, sum(l.montant) filter (where l.sens='D') montant,
  max(l.montant) filter (where l.sens='D') plus_gros,
  count(distinct e.id) filter (where e.valide_par not in ('Automatique','Automatique (rattrapage mise à niveau)') and e.valide_par !~ '@') hors_visa_humain
from public.compta_ecritures e join public.compta_lignes l on l.ecriture_id=e.id
where e.valide_par !~ '@'
group by 1,2,3,4,5;
comment on view public.v_compta_revue_lots is 'Lots d''écritures visées automatiquement, à revoir et viser par un humain (compta_viser)';
revoke all on public.v_compta_revue_lots from anon;
grant select on public.v_compta_revue_lots to authenticated;
