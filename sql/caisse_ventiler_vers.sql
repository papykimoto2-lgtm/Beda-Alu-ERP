-- Ventile les sorties dont le compte proposé = p_source vers le compte feuille p_cible.
-- Exercice ouvert requis. Écriture CA : D p_cible / C caisse.
create or replace function public.caisse_ventiler_vers(p_annee int, p_source text, p_cible text, p_limit int default 5000)
returns table(ventiles int)
language plpgsql security invoker set search_path=public as $$
declare v_ex text; v_max int; v_n int := 0;
begin
  select statut into v_ex from compta_exercices where annee=p_annee;
  if v_ex is distinct from 'ouvert' then raise exception 'Exercice % absent ou non ouvert', p_annee; end if;
  if not exists (select 1 from compta_comptes where code=p_cible and coalesce(actif,true))
     or exists (select 1 from compta_comptes f where f.code like p_cible||'%' and f.code<>p_cible)
  then raise exception 'Compte cible % inexistant, inactif ou de regroupement', p_cible; end if;
  perform pg_advisory_xact_lock(hashtext('ref_ecritures_'||p_annee));
  select coalesce(max(nullif(split_part(ref,'-',3),'')::int),0) into v_max from compta_ecritures where exercice_annee=p_annee and ref like 'JL-'||p_annee||'-%';
  create temp table _lot on commit drop as
  select row_number() over (order by mv.date_mouvement, mv.created_at, mv.id) rn, mv.id mvt, mv.montant, mv.motif, mv.numero, mv.date_mouvement, mv.projet_id,
         coalesce(ca.compte_code,'571') caisse_cpt
  from caisse_mouvements mv
  join caisse_sessions s on s.id=mv.session_id and s.statut='cloturee'
  join caisses ca on ca.id=mv.caisse_id
  cross join lateral caisse_proposition_compte(mv.motif, mv.type) p
  where mv.statut='a_ventiler' and mv.type='sortie' and p.compte=p_source
    and extract(year from mv.date_mouvement)=p_annee and mv.montant>0
  order by mv.date_mouvement, mv.created_at, mv.id limit p_limit;
  create temp table _ecr on commit drop as
  select gen_random_uuid() id, l.*, 'JL-'||p_annee||'-'||lpad((v_max+rn)::text,5,'0') ref from _lot l;
  insert into compta_ecritures(id,ref,exercice_annee,date_ecriture,journal_code,piece,libelle,projet_id,source,source_type,source_id,valide_le,valide_par,created_by)
  select id,ref,p_annee,date_mouvement::date,'CA',numero,motif,projet_id,'auto','caisse_mouvement',mvt,now(),'Automatique',auth.uid() from _ecr;
  insert into compta_lignes(ecriture_id,compte_code,sens,montant,libelle)
  select id, p_cible, 'D', montant, motif from _ecr union all select id, caisse_cpt, 'C', montant, motif from _ecr;
  update caisse_mouvements mv set statut='ventile', compte_ventile=p_cible, ecriture_id=e.id from _ecr e where mv.id=e.mvt and mv.statut='a_ventiler';
  get diagnostics v_n = row_count;
  return query select v_n;
end $$;
