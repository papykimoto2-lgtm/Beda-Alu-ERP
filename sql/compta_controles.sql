-- Contrôles comptables d'un exercice : retourne {synthese:[...], details:{code:[...]}} (100 lignes max par contrôle).
create or replace function public.compta_controles(p_annee int)
returns jsonb language plpgsql stable security invoker set search_path=public as $$
declare v_bad text[]; r jsonb := '{}'::jsonb; s jsonb := '[]'::jsonb; n int; m numeric;
begin
  -- Comptes fautifs calculés une seule fois (évite un EXISTS corrélé par ligne : 2,6 s → 0,16 s)
  select coalesce(array_agg(d.code),'{}') into v_bad from (select distinct l.compte_code code from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id where e.exercice_annee=p_annee) d where not exists (select 1 from compta_comptes c where c.code=d.code and coalesce(c.actif,true)) or exists (select 1 from compta_comptes f where f.code like d.code||'%' and f.code<>d.code);
  -- 1) Écritures déséquilibrées
  select count(*), coalesce(sum(abs(ecart)),0) into n, m from (select sum(case when l.sens='D' then l.montant else -l.montant end) ecart from compta_ecritures e join compta_lignes l on l.ecriture_id=e.id where e.exercice_annee=p_annee group by e.id having abs(sum(case when l.sens='D' then l.montant else -l.montant end))>=1) q;
  s := s || jsonb_build_object('code','DESEQ','titre','Écritures déséquilibrées','gravite','bloquant','nb',n,'montant',m);
  r := r || jsonb_build_object('DESEQ', coalesce((select jsonb_agg(jsonb_build_object('ref',ref,'date',date_ecriture,'libelle',libelle,'montant',ecart)) from (
     select e.ref, e.date_ecriture, e.libelle, sum(case when l.sens='D' then l.montant else -l.montant end) ecart from compta_ecritures e join compta_lignes l on l.ecriture_id=e.id
     where e.exercice_annee=p_annee group by e.id having abs(sum(case when l.sens='D' then l.montant else -l.montant end))>=1 order by e.date_ecriture limit 100) z),'[]'));

  -- 2) Écritures sans ligne
  select count(*) into n from compta_ecritures e where e.exercice_annee=p_annee and not exists (select 1 from compta_lignes l where l.ecriture_id=e.id);
  s := s || jsonb_build_object('code','SANSLIGNE','titre','Écritures sans ligne','gravite','bloquant','nb',n,'montant',0);
  r := r || jsonb_build_object('SANSLIGNE', coalesce((select jsonb_agg(jsonb_build_object('ref',ref,'date',date_ecriture,'libelle',libelle,'montant',0)) from (
     select e.ref,e.date_ecriture,e.libelle from compta_ecritures e where e.exercice_annee=p_annee and not exists (select 1 from compta_lignes l where l.ecriture_id=e.id) order by e.date_ecriture limit 100) z),'[]'));

  -- 3) Comptes inconnus, inactifs ou de regroupement
  select count(*), coalesce(sum(l.montant),0) into n, m from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
   where e.exercice_annee=p_annee and l.compte_code = any(v_bad);
  s := s || jsonb_build_object('code','COMPTE','titre','Comptes inconnus, inactifs ou de regroupement','gravite','bloquant','nb',n,'montant',m);
  r := r || jsonb_build_object('COMPTE', coalesce((select jsonb_agg(jsonb_build_object('ref',ref,'date',date_ecriture,'libelle',libelle||' — compte '||compte_code,'montant',montant)) from (
     select e.ref,e.date_ecriture,e.libelle,l.compte_code,l.montant from compta_lignes l join compta_ecritures e on e.id=l.ecriture_id
      where e.exercice_annee=p_annee and l.compte_code = any(v_bad) order by e.date_ecriture limit 100) z),'[]'));

  -- 4) Dates incohérentes (hors exercice ou futur)
  select count(*) into n from compta_ecritures e where e.exercice_annee=p_annee and coalesce(e.journal_code,'') not in ('CLO','AN')
    and (e.date_ecriture is null or extract(year from e.date_ecriture)<>p_annee or e.date_ecriture>current_date);
  s := s || jsonb_build_object('code','DATE','titre','Dates incohérentes (hors exercice ou futures)','gravite','avertissement','nb',n,'montant',0);
  r := r || jsonb_build_object('DATE', coalesce((select jsonb_agg(jsonb_build_object('ref',ref,'date',date_ecriture,'libelle',libelle,'montant',0)) from (
     select e.ref,e.date_ecriture,e.libelle from compta_ecritures e where e.exercice_annee=p_annee and coalesce(e.journal_code,'') not in ('CLO','AN')
      and (e.date_ecriture is null or extract(year from e.date_ecriture)<>p_annee or e.date_ecriture>current_date) order by e.date_ecriture limit 100) z),'[]'));

  -- 5) Doublons probables (même date, même libellé, même montant)
  with g as (select e.date_ecriture, upper(trim(e.libelle)) lib, sum(case when l.sens='D' then l.montant else 0 end) mt, count(distinct e.id) k
             from compta_ecritures e join compta_lignes l on l.ecriture_id=e.id where e.exercice_annee=p_annee and coalesce(e.journal_code,'') not in ('CLO','AN')
             group by e.id, e.date_ecriture, upper(trim(e.libelle))),
       h as (select date_ecriture, lib, mt, count(*) k from g group by 1,2,3 having count(*)>1)
  select coalesce(sum(k),0), coalesce(sum(mt*(k-1)),0) into n, m from h;
  s := s || jsonb_build_object('code','DOUBLON','titre','Doublons probables (même date, libellé, montant)','gravite','avertissement','nb',n,'montant',m);
  r := r || jsonb_build_object('DOUBLON', coalesce((select jsonb_agg(jsonb_build_object('ref',k||' écritures','date',date_ecriture,'libelle',lib,'montant',mt)) from (
     with g as (select e.date_ecriture, upper(trim(e.libelle)) lib, sum(case when l.sens='D' then l.montant else 0 end) mt from compta_ecritures e join compta_lignes l on l.ecriture_id=e.id
                where e.exercice_annee=p_annee and coalesce(e.journal_code,'') not in ('CLO','AN') group by e.id, e.date_ecriture, upper(trim(e.libelle)))
     select date_ecriture, lib, mt, count(*) k from g group by 1,2,3 having count(*)>1 order by mt desc limit 100) z),'[]'));

  -- 6) Brouillard (non visées)
  select count(*) into n from compta_ecritures where exercice_annee=p_annee and valide_le is null;
  s := s || jsonb_build_object('code','BROUILLARD','titre','Écritures non visées (brouillard)','gravite','info','nb',n,'montant',0);
  r := r || jsonb_build_object('BROUILLARD', coalesce((select jsonb_agg(jsonb_build_object('ref',ref,'date',date_ecriture,'libelle',libelle,'montant',0)) from (
     select ref,date_ecriture,libelle from compta_ecritures where exercice_annee=p_annee and valide_le is null order by date_ecriture limit 100) z),'[]'));

  -- 7) Mouvements de caisse clôturés non ventilés
  select count(*), coalesce(sum(mv.montant),0) into n, m from caisse_mouvements mv join caisse_sessions s on s.id=mv.session_id and s.statut='cloturee'
   where mv.statut='a_ventiler' and extract(year from mv.date_mouvement)=p_annee;
  s := s || jsonb_build_object('code','CAISSE_NV','titre','Mouvements de caisse clôturés non ventilés','gravite','avertissement','nb',n,'montant',m);
  r := r || jsonb_build_object('CAISSE_NV', coalesce((select jsonb_agg(jsonb_build_object('ref',numero,'date',date_mouvement,'libelle',motif,'montant',montant)) from (
     select mv.numero,mv.date_mouvement,mv.motif,mv.montant from caisse_mouvements mv join caisse_sessions s on s.id=mv.session_id and s.statut='cloturee'
      where mv.statut='a_ventiler' and extract(year from mv.date_mouvement)=p_annee order by mv.montant desc limit 100) z),'[]'));

  -- 8) Caisse ↔ comptabilité : mouvement ventilé sans écriture, ou montant différent
  select count(*), coalesce(sum(abs(mv.montant-coalesce(x.mt,0))),0) into n, m from caisse_mouvements mv
   left join lateral (select sum(l.montant) filter (where l.sens='D') mt from compta_lignes l where l.ecriture_id=mv.ecriture_id) x on true
   where mv.statut='ventile' and extract(year from mv.date_mouvement)=p_annee and (mv.ecriture_id is null or abs(mv.montant-coalesce(x.mt,0))>=1);
  s := s || jsonb_build_object('code','CAISSE_ECART','titre','Caisse ↔ compta : mouvement sans écriture ou montant différent','gravite','bloquant','nb',n,'montant',m);
  r := r || jsonb_build_object('CAISSE_ECART', coalesce((select jsonb_agg(jsonb_build_object('ref',numero,'date',date_mouvement,'libelle',motif,'montant',montant)) from (
     select mv.numero,mv.date_mouvement,mv.motif,mv.montant from caisse_mouvements mv
      left join lateral (select sum(l.montant) filter (where l.sens='D') mt from compta_lignes l where l.ecriture_id=mv.ecriture_id) x on true
      where mv.statut='ventile' and extract(year from mv.date_mouvement)=p_annee and (mv.ecriture_id is null or abs(mv.montant-coalesce(x.mt,0))>=1) order by mv.montant desc limit 100) z),'[]'));

  return jsonb_build_object('annee',p_annee,'synthese',s,'details',r);
end $$;
