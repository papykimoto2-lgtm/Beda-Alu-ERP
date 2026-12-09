-- Appros de caisse par chèque : la contrepartie est la banque (521), pas le compte de virements internes 585.
-- OD par écriture d'origine : D 585 / C 521. Idempotent. Les autres appros restent en 585 (origine des fonds à justifier).
create or replace function public.compta_reclasser_585(p_annee int)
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
  select row_number() over (order by e.date_ecriture, e.ref) rn, e.id src, e.ref src_ref, e.date_ecriture, m.motif libelle, l.montant
  from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
  join caisse_mouvements m on m.id=e.source_id
  where e.exercice_annee=p_annee and l.compte_code='585' and l.sens='C' and l.montant>0
    and e.source_type='caisse_mouvement' and m.type='entree' and upper(m.motif) ~ 'CHEQUE|CHQ'
    and not exists (select 1 from compta_ecritures r where r.source_type='reclassement_585' and r.source_id=e.id);
  create temp table _re on commit drop as select gen_random_uuid() id, r.*, 'JL-'||p_annee||'-'||lpad((v_max+rn)::text,5,'0') ref from _rc r;
  insert into compta_ecritures(id,ref,exercice_annee,date_ecriture,journal_code,piece,libelle,source,source_type,source_id,valide_le,valide_par,created_by)
  select id, ref, p_annee, date_ecriture, 'OD', src_ref, 'Reclassement 585 → 521 : '||coalesce(libelle,''), 'auto','reclassement_585', src, now(), 'Reclassement 585', auth.uid() from _re;
  insert into compta_lignes(ecriture_id,compte_code,sens,montant,libelle)
  select id, '585', 'D', montant, 'Appro par chèque '||coalesce(libelle,'') from _re
  union all select id, '521', 'C', montant, 'Appro par chèque '||coalesce(libelle,'') from _re;
  return query select count(*)::int, coalesce(sum(montant),0) from _re;
end $$;
revoke all on function public.compta_reclasser_585(int) from public, anon;
grant execute on function public.compta_reclasser_585(int) to authenticated;
