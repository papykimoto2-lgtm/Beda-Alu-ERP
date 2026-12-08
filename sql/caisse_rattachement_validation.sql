-- ============================================================================
-- Sanix AluExpert ERP — Écran de validation des rattachements caisse → chantier incertains
-- ============================================================================
-- Prérequis : sql/caisse_rattachement_auto_v2.sql.
-- Propositions NON appliquées automatiquement : client identifié dans le motif mais plusieurs chantiers,
-- ou écart de date > 90 jours. La validation se fait à l'écran (projet_source = 'manuel').
-- ============================================================================
create or replace function public.caisse_propositions_incertaines(p_limit int default 50, p_offset int default 0)
returns table(mouvement_id uuid, numero text, date_mouvement date, motif text, montant numeric,
              client_id uuid, client_nom text, projet_id uuid, ecart_jours int, nb_chantiers int, total bigint)
language sql stable set search_path = public as $$
  with cl as (select id, upper(regexp_replace(nom,'[^A-Za-z]','','g')) nom from clients
              where length(regexp_replace(nom,'[^A-Za-z]','','g')) >= 4),
  m as (select id, date_mouvement d, regexp_split_to_table(upper(regexp_replace(motif,'[^A-Za-z ]',' ','g')),'\s+') w
        from caisse_mouvements where projet_id is null and transfert_id is null and type = 'sortie'),
  c as (select distinct m.id mid, m.d, cl.id client_id from m join cl on cl.nom = m.w),
  u1 as (select * from (select *, count(*) over (partition by mid) nc from c) z where nc = 1),
  pd as (select id, client_id,
           coalesce(date_debut, substring(libelle from '(\d{4}-\d{2}-\d{2})')::date, created_at::date) dref,
           (date_debut is not null or libelle ~ '\d{4}-\d{2}-\d{2}') fiable,
           count(*) over (partition by client_id) nch from projets),
  cand as (select u1.mid, u1.client_id, p.id pid, p.nch, p.fiable, abs(u1.d - p.dref)::int ecart,
             row_number() over (partition by u1.mid order by abs(u1.d - p.dref)) rn
           from u1 join pd p on p.client_id = u1.client_id),
  f as (select * from cand where rn = 1 and not (nch = 1 and (not fiable or ecart <= 90)))
  select mv.id, mv.numero, mv.date_mouvement::date, mv.motif, mv.montant, f.client_id,
         trim(coalesce(c2.nom,'')||' '||coalesce(c2.prenoms,'')), f.pid, f.ecart, f.nch::int, count(*) over ()
  from f join caisse_mouvements mv on mv.id = f.mid join clients c2 on c2.id = f.client_id
  order by c2.nom, mv.date_mouvement
  limit p_limit offset p_offset
$$;
