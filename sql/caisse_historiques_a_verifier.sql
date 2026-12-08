-- ============================================================================
-- Sanix AluExpert ERP — Rattachements caisse historiques à vérifier
-- ============================================================================
-- Prérequis : sql/caisse_rattachement_auto.sql. Contrôle des mouvements rattachés avant le suivi de source
-- (projet_source nul). Une vérification (« Garder ») les marque 'manuel' et les sort de la liste.
-- Raisons : 'sans_nom' (aucun nom de client dans le motif), 'autre_client' (le motif ne cite que d'autres clients),
--           'date' (client à plusieurs chantiers : le chantier lié est à plus de 90 j de plus que le plus proche).
-- ============================================================================
create or replace function public.caisse_historiques_a_verifier(p_limit int default 30, p_offset int default 0)
returns table(mouvement_id uuid, numero text, date_mouvement date, motif text, montant numeric, projet_id uuid,
              client_id uuid, raison text, projet_suggere uuid, total bigint)
language sql stable set search_path = public as $$
  with pd as (select id, client_id,
                coalesce(date_debut, substring(libelle from '(\d{4}-\d{2}-\d{2})')::date, created_at::date) dref from projets),
  lk as (select m.id mid, m.numero, m.date_mouvement::date d, m.motif, m.montant, pd.id pid, pd.client_id cl, pd.dref
         from caisse_mouvements m join pd on pd.id = m.projet_id
         where m.projet_source is null and m.transfert_id is null),
  cw as (select c.id cid, upper(regexp_replace(w,'[^A-Za-z]','','g')) w
         from clients c, regexp_split_to_table(coalesce(c.nom,'')||' '||coalesce(c.prenoms,''),'\s+') w
         where length(regexp_replace(w,'[^A-Za-z]','','g')) >= 3),
  mw as (select lk.mid, regexp_split_to_table(upper(regexp_replace(lk.motif,'[^A-Za-z ]',' ','g')),'\s+') w from lk),
  ok as (select distinct lk.mid from lk join mw on mw.mid = lk.mid join cw on cw.cid = lk.cl and cw.w = mw.w),
  anyc as (select distinct mw.mid from mw
           join (select distinct upper(regexp_replace(nom,'[^A-Za-z]','','g')) w from clients
                 where length(regexp_replace(nom,'[^A-Za-z]','','g')) >= 4) n on n.w = mw.w),
  near as (select lk.mid, p2.id pid2, abs(lk.d - p2.dref) e2, abs(lk.d - lk.dref) e_lie,
             row_number() over (partition by lk.mid order by abs(lk.d - p2.dref)) rn
           from lk join pd p2 on p2.client_id = lk.cl),
  nr as (select * from near where rn = 1),
  f as (select lk.*,
          case when lk.mid not in (select mid from ok) and lk.mid not in (select mid from anyc) then 'sans_nom'
               when lk.mid not in (select mid from ok) then 'autre_client'
               when nr.e_lie > nr.e2 + 90 then 'date' end raison,
          case when nr.e_lie > nr.e2 + 90 then nr.pid2 end sugg
        from lk left join nr on nr.mid = lk.mid)
  select mid, numero, d, motif, montant, pid, cl, raison, sugg, count(*) over ()
  from f where raison is not null
  order by raison, d
  limit p_limit offset p_offset
$$;
