-- Qualification des motifs de sorties non couverts par caisse_proposition_compte.
-- Retourne un compte feuille SYSCOHADA ou NULL (reste à qualifier manuellement).
create or replace function public.caisse_qualifier_motif(p_motif text)
returns text language plpgsql immutable set search_path=public as $$
declare m text := upper(translate(replace(replace(coalesce(p_motif,''),'œ','oe'),'Œ','OE'),'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇàâäéèêëîïôöùûüç','AAAEEEEIIOOUUUCaaaeeeeiioouuuc'));
begin
  if m ~ 'PEAGE' then return '6181'; end if;
  if m ~ 'VIDENGE|GRAISSAGE|MECANICIEN|FREIN' then return '624'; end if;
  if m ~ 'MAIN D.{0,2}(OEUVRE|UVRE|OUVRE)' then return '621'; end if;
  if m ~ 'PERDIEME|PER DIEM' then return '663'; end if;
  if m ~ 'PACKS? D.{0,2}EAU' then return '6051'; end if;
  if m ~ 'GARDIENNAGE' then return '638'; end if;
  if m ~ 'ASSURANCE' then return '625'; end if;
  if m ~ 'RECHARGE|RECHAGE|CREDIT D.{0,2}APPEL|INTERNET' then return '628'; end if;
  if m ~ 'CONTRAVENTION' then return '657'; end if;
  if m ~ 'IMPOT|PATENTE' then return '641'; end if;
  if m ~ 'MINISTERE|MAIRIE' then return '648'; end if;
  if m ~ 'COMMISSION|BILAN' then return '632'; end if;
  if m ~ 'CARTE DE TRANSPORT' then return '614'; end if;
  if m ~ 'MISSION|VOYAGE|HOTEL|REPAS' then return '6181'; end if;
  if m ~ 'ENVELOPPE' then return '6047'; end if;
  if m ~ 'COMPAS|(^| )CLE |CUTTER|CADENAS|POMPE|PINCE A COUPER' then return '6056'; end if;
  if m ~ 'SCOTCH|CIMENT|GOUDRON|BOMBE|DILUANT|CHIFFON|MOUSSE|DIAMANT|GRAISSE|PEINTURE|AJAX|PRODUIT|PILE |ESSUE|SOUD|RALLONGE|MECHE' then return '6044'; end if;
  if m ~ 'ROULETTE|CORNIERE|GACHE|BOUCHON|POIGNET|POIGNEE|PAUMELLE|COUDE|JONCTION|EQUERRE|EQURRE|PINCES? MURALE|CONTREPLAQUE|MOUSTIQUAIRE|FILET|CREMON|GUIDE|PARCLOSE|SPIDER|CADRE|BATTANT|CACHE|TIGE|KITS?|RONDELLE|ARRONDI|DEMI ROND|TROUS|MECANISME|ACCORDEON|POTEAU|BUTTER|MAIN COURANTE|BRINOX|ALUMINOX|U DE MILIEU|^[0-9 ]*PIECES? |^[0-9 ]*TE ' then return '602'; end if;
  if m ~ 'CNPS' then return '664'; end if;
  if m ~ '(^| )SODECI' then return '6051'; end if;
  if m ~ '(^| )CIE( |$)' then return '6052'; end if;
  if m ~ '(^| )PRIMES?( |$)' then return '661'; end if;
  if m ~ '(^| )DONS?( |$)|CAREME' then return '658'; end if;
  if m ~ 'DOUANE|DEDOUAN' then return '648'; end if;
  if m ~ '(^| )(FERRONNERIE|GABARITS?|VOLETS?|AUVENTS?|AVENTS?|JALOUSI?E|JALOUSQIE|RAMPES?|PARSOL|POLYCARBONATE|MACONNERIE|CHANTIER|TRAVAUX|COMPLEMENT|SUPPLEMENT|SUPLEMENT|PORTES?)( |$)' then return '602'; end if;
  if m ~ '^ *(DEPOT|PRET) (DE )?M\.? ?BEDA' then return '462'; end if;
  if m ~ '^ *DEPOT A (MR|M|MONSIEUR) BEDA' then return '462'; end if;
  if m ~ 'BOITE A PHARMACIE' then return '6054'; end if;
  if m ~ 'FRAIS MEDICAL|ORDONNANCE|MEDICAMENT' then return '664'; end if;
  if m ~ 'SURCHA|SURNOMBRE|(^| )PONT( |$)' then return '6181'; end if;
  if m ~ 'SOUSCRIPTION|SOUCRIPTION|TABLETTE' then return '628'; end if;
  if m ~ 'CHAUFFEUR' then return '661'; end if;
  if m ~ 'CARB.*GROUPE|GROUPE.*CARB' then return '60420006'; end if;
  if m ~ '(^| )TATA( |$)' then return '624'; end if;
  if m ~ 'LIVRAISON' then return '612'; end if;
  if m ~ 'GUERITE|TRIPLEX' then return '602'; end if;
  if m ~ '^ *PRET ' then return '421'; end if;
  if m ~ '^ *DIVERS' then return '658'; end if;
  return null;
end $$;

create or replace function public.caisse_ventiler_qualifies(p_annee int, p_limit int default 5000)
returns table(ventiles int)
language plpgsql security invoker set search_path=public as $$
declare v_ex text; v_max int; v_n int := 0;
begin
  select statut into v_ex from compta_exercices where annee=p_annee;
  if v_ex is distinct from 'ouvert' then raise exception 'Exercice % absent ou non ouvert', p_annee; end if;
  perform pg_advisory_xact_lock(hashtext('ref_ecritures_'||p_annee));
  select coalesce(max(nullif(split_part(ref,'-',3),'')::int),0) into v_max from compta_ecritures where exercice_annee=p_annee and ref like 'JL-'||p_annee||'-%';
  create temp table _lot on commit drop as
  select row_number() over (order by mv.date_mouvement, mv.created_at, mv.id) rn, mv.id mvt, mv.montant, mv.motif, mv.numero, mv.date_mouvement, mv.projet_id,
         q.compte, coalesce(ca.compte_code,'571') caisse_cpt
  from caisse_mouvements mv
  join caisse_sessions s on s.id=mv.session_id and s.statut='cloturee'
  join caisses ca on ca.id=mv.caisse_id
  cross join lateral (select caisse_qualifier_motif(mv.motif) compte) q
  join compta_comptes c on c.code=q.compte and coalesce(c.actif,true)
  where mv.statut='a_ventiler' and mv.type='sortie' and mv.montant>0
    and extract(year from mv.date_mouvement)=p_annee
    and not exists (select 1 from caisse_proposition_compte(mv.motif, mv.type))
    and not exists (select 1 from compta_comptes f where f.code like q.compte||'%' and f.code<>q.compte)
  order by mv.date_mouvement, mv.created_at, mv.id limit p_limit;
  create temp table _ecr on commit drop as
  select gen_random_uuid() id, l.*, 'JL-'||p_annee||'-'||lpad((v_max+rn)::text,5,'0') ref from _lot l;
  insert into compta_ecritures(id,ref,exercice_annee,date_ecriture,journal_code,piece,libelle,projet_id,source,source_type,source_id,valide_le,valide_par,created_by)
  select id,ref,p_annee,date_mouvement::date,'CA',numero,motif,projet_id,'auto','caisse_mouvement',mvt,now(),'Automatique',auth.uid() from _ecr;
  insert into compta_lignes(ecriture_id,compte_code,sens,montant,libelle)
  select id, compte, 'D', montant, motif from _ecr union all select id, caisse_cpt, 'C', montant, motif from _ecr;
  update caisse_mouvements mv set statut='ventile', compte_ventile=e.compte, ecriture_id=e.id from _ecr e where mv.id=e.mvt and mv.statut='a_ventiler';
  get diagnostics v_n = row_count;
  return query select v_n;
end $$;
