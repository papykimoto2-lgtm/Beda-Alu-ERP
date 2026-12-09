-- Ventilation en masse (côté base) des mouvements de caisse « à ventiler » dont le compte SYSCOHADA proposé est de confiance haute.
-- Reproduit comptaEcritureAuto : journal CA, écriture validée « Automatique », 2 lignes équilibrées (571 ↔ compte de contrepartie).
-- Garde-fous : séance clôturée, exercice existant et ouvert, compte feuille actif du plan, idempotent (ne traite que statut='a_ventiler').
create or replace function public.caisse_ventiler_confiance_haute(p_annee int, p_limit int default 500)
returns table(ventiles int, ignores int)
language plpgsql security invoker set search_path=public as $$
declare v_ex text; v_max int; v_n int := 0;
begin
  select statut into v_ex from compta_exercices where annee=p_annee;
  if v_ex is distinct from 'ouvert' then raise exception 'Exercice % absent ou non ouvert', p_annee; end if;
  perform pg_advisory_xact_lock(hashtext('ref_ecritures_'||p_annee));
  select coalesce(max(nullif(split_part(ref,'-',3),'')::int),0) into v_max from compta_ecritures where exercice_annee=p_annee and ref like 'JL-'||p_annee||'-%';
  create temp table _lot on commit drop as
  select row_number() over (order by mv.date_mouvement, mv.created_at, mv.id) rn, mv.id mvt, mv.type, mv.montant, mv.motif, mv.numero, mv.date_mouvement, mv.projet_id,
         p.compte, coalesce(ca.compte_code,'571') caisse_cpt
  from caisse_mouvements mv
  join caisse_sessions s on s.id=mv.session_id and s.statut='cloturee'
  join caisses ca on ca.id=mv.caisse_id
  cross join lateral caisse_proposition_compte(mv.motif, mv.type) p
  join compta_comptes c on c.code=p.compte and coalesce(c.actif,true)
  where mv.statut='a_ventiler' and p.confiance='haute' and extract(year from mv.date_mouvement)=p_annee
    and mv.montant>0
    and not exists (select 1 from compta_comptes f where f.code like p.compte||'%' and f.code<>p.compte)
  order by mv.date_mouvement, mv.created_at, mv.id limit p_limit;
  create temp table _ecr on commit drop as
  select gen_random_uuid() id, l.*, 'JL-'||p_annee||'-'||lpad((v_max+rn)::text,5,'0') ref from _lot l;
  insert into compta_ecritures(id,ref,exercice_annee,date_ecriture,journal_code,piece,libelle,projet_id,source,source_type,source_id,valide_le,valide_par,created_by)
  select id,ref,p_annee,date_mouvement::date,'CA',numero,motif,projet_id,'auto','caisse_mouvement',mvt,now(),'Automatique',auth.uid() from _ecr;
  insert into compta_lignes(ecriture_id,compte_code,sens,montant,libelle)
  select id, case when type='entree' then caisse_cpt else compte end, 'D', montant, motif from _ecr
  union all
  select id, case when type='entree' then compte else caisse_cpt end, 'C', montant, motif from _ecr;
  update caisse_mouvements mv set statut='ventile', compte_ventile=e.compte, ecriture_id=e.id from _ecr e where mv.id=e.mvt and mv.statut='a_ventiler';
  get diagnostics v_n = row_count;
  return query select v_n, 0;
end $$;
