-- Import de ventes (factures + règlements) avec comptabilisation SYSCOHADA.
-- p_lignes : [{date, client, chantier?, facture, ttc, ht?, reglement_date?, reglement_mode?, reglement_montant?, reference?}]
-- Client = existant (nom ou code), jamais créé. Chantier (code ou libellé) obligatoire si le client en a plusieurs ; reporté sur les écritures (projet_id).
-- Simulation par défaut : aucune écriture. Idempotent par code facture. SECURITY INVOKER : RLS appliquée.
create or replace function public.compta_import_ventes(p_lignes jsonb, p_simuler boolean default true)
returns jsonb language plpgsql set search_path to 'public' as $$
declare
  r jsonb; i int := 0; v_tva numeric; v_date date; v_an int; v_ex text;
  v_client text; v_cid uuid; v_cc text; v_code text; v_ttc numeric; v_ht numeric; v_tv numeric;
  v_fid uuid; v_eid uuid; v_reg numeric; v_mode text; v_rd date; v_tre text; v_jr text; v_stat text;
  v_max int; v_ref text; v_pid uuid; v_chan text; v_nc int; v_ok int := 0; v_ign int := 0; v_err jsonb := '[]'; v_ca numeric := 0; v_enc numeric := 0;
  v_lock int[] := '{}';
begin
  if jsonb_typeof(p_lignes) is distinct from 'array' then raise exception 'p_lignes doit être un tableau'; end if;
  select coalesce(nullif(tva_pct,0),18) into v_tva from parametres limit 1; v_tva := coalesce(v_tva,18);
  for r in select * from jsonb_array_elements(p_lignes) loop
    i := i+1;
    begin
      v_code := nullif(trim(r->>'facture'),''); v_client := nullif(trim(r->>'client'),'');
      v_date := (r->>'date')::date; v_ttc := round((r->>'ttc')::numeric);
      if v_code is null or v_client is null or v_date is null or coalesce(v_ttc,0)<=0 then raise exception 'date, client, facture et ttc > 0 requis'; end if;
      v_an := extract(year from v_date);
      select statut into v_ex from compta_exercices where annee=v_an;
      if v_ex is distinct from 'ouvert' then raise exception 'exercice % non ouvert', v_an; end if;
      if exists(select 1 from factures where code=v_code) then v_ign := v_ign+1; continue; end if;
      v_ht := coalesce(round((r->>'ht')::numeric), round(v_ttc/(1+v_tva/100))); v_tv := v_ttc - v_ht;
      if v_tv < 0 then raise exception 'ht > ttc'; end if;
      v_mode := coalesce(nullif(r->>'reglement_mode',''),null);
      if v_mode is not null and v_mode not in ('espece','banque','mobile_money','cheque') then raise exception 'mode % invalide', v_mode; end if;
      v_reg := case when v_mode is null then 0 else least(v_ttc, coalesce(round((r->>'reglement_montant')::numeric), v_ttc)) end;
      v_rd := coalesce((r->>'reglement_date')::date, v_date);
      if v_reg>0 then
        select statut into v_ex from compta_exercices where annee=extract(year from v_rd);
        if v_ex is distinct from 'ouvert' then raise exception 'exercice règlement non ouvert'; end if;
      end if;
      select count(*), min(id::text)::uuid into v_nc, v_cid from clients where lower(code)=lower(v_client) or lower(trim(nom||' '||coalesce(prenoms,'')))=lower(v_client) or lower(trim(nom))=lower(v_client);
      if v_nc=0 then raise exception 'client "%" introuvable', v_client; end if;
      if v_nc>1 then raise exception 'client "%" ambigu (% fiches)', v_client, v_nc; end if;
      select compte_code into v_cc from clients where id=v_cid;
      v_chan := nullif(trim(r->>'chantier'),'');
      if v_chan is not null then
        select count(*), min(id::text)::uuid into v_nc, v_pid from projets where client_id=v_cid and (lower(code)=lower(v_chan) or lower(libelle)=lower(v_chan));
        if v_nc=0 then raise exception 'chantier "%" introuvable pour ce client', v_chan; end if;
        if v_nc>1 then raise exception 'chantier "%" ambigu', v_chan; end if;
      else
        select count(*), min(id::text)::uuid into v_nc, v_pid from projets where client_id=v_cid;
        if v_nc>1 then raise exception 'chantier requis : % chantiers pour ce client', v_nc; end if;
        if v_nc=0 then v_pid := null; end if;
      end if;
      v_ca := v_ca + v_ht; v_enc := v_enc + v_reg;
      if p_simuler then v_ok := v_ok+1; continue; end if;
      if v_cc is null then v_cc := compta_compte_tiers('client', v_cid); end if;
      if v_cc is null then v_cc := '4111'; end if;

      v_stat := case when v_reg>=v_ttc then 'payee' when v_reg>0 then 'payee_partielle' else 'en_attente' end;
      insert into factures(code, client_id, date_facture, total, statut, type_facture) values (v_code, v_cid, v_date, v_ttc, v_stat, 'simple') returning id into v_fid;

      perform pg_advisory_xact_lock(hashtext('ref_ecritures_'||v_an));
      select coalesce(max(nullif(split_part(ref,'-',3),'')::int),0) into v_max from compta_ecritures where exercice_annee=v_an and ref like 'JL-'||v_an||'-%';
      v_ref := 'JL-'||v_an||'-'||lpad((v_max+1)::text,5,'0');
      insert into compta_ecritures(ref,exercice_annee,date_ecriture,journal_code,piece,libelle,source,source_type,source_id,projet_id,valide_le,valide_par)
        values (v_ref,v_an,v_date,'VE',v_code,'Vente — '||v_code||' — '||v_client,'auto','facture',v_fid,v_pid,now(),'Import ventes') returning id into v_eid;
      insert into compta_lignes(ecriture_id,compte_code,libelle,sens,montant,tiers_type,tiers_id) values (v_eid,v_cc,'Facture '||v_code,'D',v_ttc,'client',v_cid);
      insert into compta_lignes(ecriture_id,compte_code,libelle,sens,montant) values (v_eid,'702','Facture '||v_code,'C',v_ht);
      if v_tv>0 then insert into compta_lignes(ecriture_id,compte_code,libelle,sens,montant) values (v_eid,'4431','TVA sur facture '||v_code,'C',v_tv); end if;

      if v_reg>0 then
        v_an := extract(year from v_rd);
        v_tre := case v_mode when 'espece' then '571' when 'mobile_money' then '552' else '521' end;
        v_jr := case v_mode when 'espece' then 'CA' when 'mobile_money' then 'MM' else 'BQ' end;
        perform pg_advisory_xact_lock(hashtext('ref_ecritures_'||v_an));
        select coalesce(max(nullif(split_part(ref,'-',3),'')::int),0) into v_max from compta_ecritures where exercice_annee=v_an and ref like 'JL-'||v_an||'-%';
        v_ref := 'JL-'||v_an||'-'||lpad((v_max+1)::text,5,'0');
        insert into compta_ecritures(ref,exercice_annee,date_ecriture,journal_code,piece,libelle,source,source_type,source_id,projet_id,valide_le,valide_par)
          values (v_ref,v_an,v_rd,v_jr,coalesce(r->>'reference',v_code),'Encaissement — '||v_code||' — '||v_client,'auto','paiement',v_fid,v_pid,now(),'Import ventes') returning id into v_eid;
        insert into compta_lignes(ecriture_id,compte_code,libelle,sens,montant) values (v_eid,v_tre,'Encaissement '||v_code,'D',v_reg);
        insert into compta_lignes(ecriture_id,compte_code,libelle,sens,montant,tiers_type,tiers_id) values (v_eid,v_cc,'Encaissement '||v_code,'C',v_reg,'client',v_cid);
        insert into paiements(facture_id,date_paiement,montant,mode,reference,ecriture_id) values (v_fid,v_rd,v_reg,v_mode,r->>'reference',v_eid);
      end if;
      v_ok := v_ok+1;
    exception when others then
      v_err := v_err || jsonb_build_object('ligne',i,'facture',v_code,'erreur',sqlerrm);
      if not p_simuler then raise; end if;
    end;
  end loop;
  return jsonb_build_object('simulation',p_simuler,'lignes',i,'importees',v_ok,'ignorees_doublons',v_ign,'erreurs',v_err,'ca_ht',v_ca,'encaisse',v_enc);
end $$;
