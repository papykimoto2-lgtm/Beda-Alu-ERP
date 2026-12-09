-- Reclassement du compte 422 (règlements de caisse mal imputés) par écriture OD : D compte réel / C 422.
-- Les pièces d'origine (visées) ne sont pas modifiées. Idempotent : une pièce d'origine n'est reclassée qu'une fois.
-- Cibles : salaires/journaliers/techniciens → 661 ; loyers → 622 ; fournisseurs identifiés → 4011.
create or replace function public.compta_reclasser_422_cible(p_libelle text)
returns text language plpgsql immutable set search_path=public as $$
declare m text := upper(translate(coalesce(p_libelle,''),'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇàâäéèêëîïôöùûüç','AAAEEEEIIOOUUUCaaaeeeeiioouuuc'));
begin
  if m ~ 'LOYER|IMMOBILIER' and m !~ 'SALAIRE' then return '622'; end if;
  if m ~ 'UNIVERS GLASS|(^| )HMB( |$)|ALUTRADE' then return '4011'; end if;
  if m ~ 'SALAIRE|SALIRE|SAILAIRE|SALARIER|EMPLOYE|JOURNALIER|JOUNALIER|TECHNICIEN|OUVRIER|EQUIPE|INFORMATICIEN' and m !~ 'LOYER' then return '661'; end if;
  return null;
end $$;

create or replace function public.compta_reclasser_422(p_annee int)
returns table(pieces int, montant numeric) language plpgsql security invoker set search_path=public as $$
#variable_conflict use_column
declare v_ex text; v_max int;
begin
  if not public.is_admin() then raise exception 'Droit administrateur requis' using errcode='42501'; end if;
  select statut into v_ex from compta_exercices where annee=p_annee;
  if v_ex is distinct from 'ouvert' then raise exception 'Exercice % absent ou non ouvert', p_annee; end if;
  perform pg_advisory_xact_lock(hashtext('ref_ecritures_'||p_annee));
  select coalesce(max(nullif(split_part(ref,'-',3),'')::int),0) into v_max from compta_ecritures where exercice_annee=p_annee and ref like 'JL-'||p_annee||'-%';
  create temp table _rc on commit drop as
  select row_number() over (order by e.date_ecriture, e.ref, l.id) rn, e.id src, e.ref src_ref, e.date_ecriture, l.libelle, l.montant, public.compta_reclasser_422_cible(l.libelle) cible
  from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
  where e.exercice_annee=p_annee and l.compte_code='422' and l.sens='D' and l.montant>0
    and e.source_type='caisse_mouvement' and public.compta_reclasser_422_cible(l.libelle) is not null
    and not exists (select 1 from compta_ecritures r where r.source_type='reclassement_422' and r.source_id=e.id);
  create temp table _re on commit drop as select gen_random_uuid() id, r.*, 'JL-'||p_annee||'-'||lpad((v_max+rn)::text,5,'0') ref from _rc r;
  insert into compta_ecritures(id,ref,exercice_annee,date_ecriture,journal_code,piece,libelle,source,source_type,source_id,valide_le,valide_par,created_by)
  select id, ref, p_annee, date_ecriture, 'OD', src_ref, 'Reclassement 422 → '||cible||' : '||coalesce(libelle,''), 'auto','reclassement_422', src, now(), 'Reclassement 422', auth.uid() from _re;
  insert into compta_lignes(ecriture_id,compte_code,sens,montant,libelle)
  select id, cible, 'D', montant, 'Reclassement '||coalesce(libelle,'') from _re
  union all select id, '422', 'C', montant, 'Reclassement '||coalesce(libelle,'') from _re;
  return query select count(*)::int, coalesce(sum(montant),0) from _re;
end $$;
revoke all on function public.compta_reclasser_422(int), public.compta_reclasser_422_cible(text) from public, anon;
grant execute on function public.compta_reclasser_422(int), public.compta_reclasser_422_cible(text) to authenticated;
