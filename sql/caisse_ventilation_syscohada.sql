-- Identification des comptes SYSCOHADA révisé pour les mouvements de caisse « à ventiler ».
-- LECTURE SEULE : propose un compte (rien n'est comptabilisé). Ventilation réelle = écran Compta (écriture CA, 571/572 ↔ contrepartie).
-- Priorité : 1) règles enregistrées (caisse_regles_ventilation, mot-clé le plus long) ; 2) règles métier ci-dessous.
create or replace function public.caisse_proposition_compte(p_motif text, p_type text)
returns table(compte text, regle text, confiance text)
language plpgsql stable security invoker set search_path=public as $$
declare m text := upper(translate(coalesce(p_motif,''),'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇàâäéèêëîïôöùûüç','AAAEEEEIIOOUUUCaaaeeeeiioouuuc')); r record;
begin
  select c.compte_code, c.mot_cle into r from caisse_regles_ventilation c
   where position(upper(translate(c.mot_cle,'ÀÂÄÉÈÊËÎÏÔÖÙÛÜÇàâäéèêëîïôöùûüç','AAAEEEEIIOOUUUCaaaeeeeiioouuuc')) in m)>0
   order by length(c.mot_cle) desc limit 1;
  if found then return query select r.compte_code, 'Règle enregistrée « '||r.mot_cle||' »', 'haute'; return; end if;
  if p_type='entree' then
    if m ~ '(^| )(AP+R?O|APR+O|APPO|APRO|APPR|2EM APPRO|2M APPRO)' or m like '%APPRO%CAISSE%' or m like 'TRANSFERT%' or m like 'CAISSE DU%' then
      return query select '585','Approvisionnement / virement de fonds vers la caisse','haute'; return; end if;
    if m like 'RETOUR %' then return query select '602','Retour de matières (à confirmer)','moyenne'; return; end if;
    return;
  end if;
  -- sorties
  if m ~ 'SALAIRE|SALIRE|SAILAIRE' then return query select '661','Salaires','haute'; return; end if;
  if m ~ 'JOURNALI|JOUNALI' then return query select '422','Journaliers (rémunérations dues)','haute'; return; end if;
  if m like 'REGLEMENT DES %' or m like 'REGLEMENT %' then return query select '4011','Règlement fournisseur','moyenne'; return; end if;
  if m ~ 'CARBURANT|ESSENCE|GASOIL|STATION|HUILE' then return query select '6042','Carburant / lubrifiants (sous-compte véhicule à créer)','moyenne'; return; end if;
  if m ~ 'LAVAGE|ENTRETIEN|REPARATION|VIDANGE|PNEU|GARAGE' then return query select '624','Entretien et réparations','haute'; return; end if;
  if m like 'PEAGE%' then return query select '6181','Péages — voyages et déplacements','haute'; return; end if;
  if m like 'FRAIS DE ROUTE%' then return query select '638','Frais de route','haute'; return; end if;
  if m ~ 'TRANSPORT.*ACHAT|TRANSPORT.*MATERIEL|TRANSPORT.*MARCHANDISE' then return query select '611','Transports sur achats','moyenne'; return; end if;
  if m ~ 'TRANSPORT.*(TECHNICIEN|PERSONNEL|OUVRIER|POSEUR)' then return query select '614','Transports du personnel','haute'; return; end if;
  if m like 'TRANSPORT%' then return query select '6182','Transports entre établissements et chantiers','moyenne'; return; end if;
  if m like 'LOCATION%' then return query select '622','Locations','haute'; return; end if;
  if m ~ 'MAIN D.?OEUVRE|MAIN DUVRE|POSE ' then return query select '621','Sous-traitance / main-d''œuvre','moyenne'; return; end if;
  if m ~ '^EAU |FACTURE EAU' then return query select '6051','Eau','haute'; return; end if;
  if m ~ 'POUBELLE|NETTOY|BALAI|SAVON' then return query select '6054','Fournitures d''entretien','moyenne'; return; end if;
  if m ~ 'PAPIER|STYLO|CAHIER|ENCRE|IMPRIM' then return query select '6047','Fournitures de bureau','moyenne'; return; end if;
  if m ~ 'DISQUE|CHEVILLE|(^| )POTS?( |$)|COLLE|SILICONE|VICES?( |$)|VIS( |$)|RIVET|FORET|LAME' then return query select '6044','Fournitures d''atelier (petit consommable)','moyenne'; return; end if;
  if m ~ 'LOYER' then return query select '622','Loyers','haute'; return; end if;
  if m ~ 'FACEBOOK|PUBLICITE|PUB |SPOT|AFFICHE|BANDEROLE' then return query select '627','Publicité et relations publiques','moyenne'; return; end if;
  if m ~ 'AVANCE|ACOMPTE|(^| )ACCE( |$)' then return query select '4091','Avances et acomptes versés aux fournisseurs / sous-traitants','moyenne'; return; end if;
  if m ~ 'SOLDE|TPR|ALUTRADE|SIVIMI|UNIVERS GLASS|UNIVRES GLASS|HMB|VITRAGE|VOLETS? ROULANT|MUR RIDEAU|JALOUSIE|VERRIERE' then return query select '4011','Règlement fournisseur / sous-traitant de chantier','moyenne'; return; end if;
  if m ~ 'ACHAT|BARRE|JOINT|SERRURE|ACCESSOIRE|VITRE|VOLUME|FEUILLE|PAQUET|CARTON|PAIRE|MATERIEL' then return query select '602','Achats de matières et fournitures liées','moyenne'; return; end if;
  return;
end $$;

-- Aperçu agrégé (par compte proposé) des mouvements à ventiler, pour validation comptable
create or replace function public.caisse_ventilation_apercu()
returns table(type text, compte text, libelle text, regle text, confiance text, nb bigint, montant numeric)
language sql stable security invoker set search_path=public as $$
  select mv.type, coalesce(p.compte,'—'), coalesce(c.libelle,'À qualifier'), coalesce(p.regle,'Aucune règle'), coalesce(p.confiance,'a_qualifier'), count(*), sum(mv.montant)
  from caisse_mouvements mv
  left join lateral caisse_proposition_compte(mv.motif, mv.type) p on true
  left join compta_comptes c on c.code=p.compte
  where mv.statut='a_ventiler'
  group by 1,2,3,4,5 order by 1,7 desc;
$$;
