-- Consommations de stock historiques issues du brouillard de caisse.
-- Registre analytique séparé : aucune écriture dans mouvements_stock et aucun changement de stock physique.
create table if not exists public.consommations_stock_historiques (
  id uuid primary key default gen_random_uuid(),
  source_key text not null unique,
  source_file text not null,
  source_sheet text not null,
  source_row integer not null,
  date_mouvement date,
  reference_brouillard text,
  libelle_original text not null,
  quantite numeric check (quantite is null or quantite > 0),
  quantite_confirmee boolean not null default false,
  projet_id uuid references public.projets(id) on delete set null,
  composant_id uuid references public.composants(id) on delete set null,
  prix_unitaire numeric check (prix_unitaire is null or prix_unitaire >= 0),
  statut text not null default 'a_affecter' check (statut in ('a_affecter','a_valoriser','a_confirmer','affecte')),
  observation text,
  imported_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_csh_projet_date on public.consommations_stock_historiques(projet_id,date_mouvement desc);
create index if not exists idx_csh_statut_date on public.consommations_stock_historiques(statut,date_mouvement desc);
create index if not exists idx_csh_libelle on public.consommations_stock_historiques using gin(to_tsvector('simple',libelle_original));

alter table public.consommations_stock_historiques enable row level security;
drop policy if exists csh_select on public.consommations_stock_historiques;
drop policy if exists csh_insert on public.consommations_stock_historiques;
drop policy if exists csh_update on public.consommations_stock_historiques;
drop policy if exists csh_delete on public.consommations_stock_historiques;
create policy csh_select on public.consommations_stock_historiques for select to authenticated using (public.est_utilisateur_autorise());
create policy csh_insert on public.consommations_stock_historiques for insert to authenticated with check (public.est_utilisateur_autorise());
create policy csh_update on public.consommations_stock_historiques for update to authenticated using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
create policy csh_delete on public.consommations_stock_historiques for delete to authenticated using (public.est_utilisateur_autorise());
grant select,insert,update,delete on public.consommations_stock_historiques to authenticated;

-- Les 20 colonnes existantes sont conservées dans le même ordre pour ne pas casser les écrans.
create or replace view public.v_depenses_chantier with (security_invoker=true) as
with mat as (
  select projet_id, sum(montant) engage, sum(montant) filter (where statut_paiement ilike 'pay%') paye
  from chantier_materiel group by 1
),
cai as (
  select projet_id, sum(montant) decaisse
  from caisse_mouvements where type='sortie' and projet_id is not null group by 1
),
stk as (
  select m.projet_id,
    sum((-m.quantite) * coalesce(nullif(m.cmup_apres,0),nullif(m.prix_unitaire,0),nullif(c.cmup,0),nullif(c.prix_unitaire,0),0)) filter (where m.quantite<0) materiel_stock_consomme,
    sum((-m.quantite) * coalesce(nullif(m.cmup_apres,0),nullif(m.prix_unitaire,0),0)) filter (where m.quantite<0) materiel_stock_valeur_historique,
    sum((-m.quantite) * coalesce(nullif(c.cmup,0),nullif(c.prix_unitaire,0),0)) filter (where m.quantite<0 and nullif(m.cmup_apres,0) is null and nullif(m.prix_unitaire,0) is null) materiel_stock_valeur_estimee,
    count(*) filter (where m.quantite<0) nb_mouvements_stock,
    count(*) filter (where m.quantite<0 and nullif(m.cmup_apres,0) is null and nullif(m.prix_unitaire,0) is null and coalesce(nullif(c.cmup,0),nullif(c.prix_unitaire,0)) is not null) nb_stock_valorise_prix_actuel,
    count(*) filter (where m.quantite<0 and coalesce(nullif(m.cmup_apres,0),nullif(m.prix_unitaire,0),nullif(c.cmup,0),nullif(c.prix_unitaire,0)) is null) nb_stock_non_valorise
  from mouvements_stock m left join composants c on c.id=m.composant_id
  where m.type='sortie' and m.projet_id is not null group by m.projet_id
),
hst as (
  select projet_id,
    sum(quantite*prix_unitaire) filter (where quantite_confirmee and quantite is not null and prix_unitaire is not null) montant_valorise,
    count(*) nb_consommations,
    count(*) filter (where not quantite_confirmee or quantite is null or prix_unitaire is null) nb_non_valorise
  from consommations_stock_historiques
  where projet_id is not null group by projet_id
),
dv as (
  select projet_id,sum(total) total from devis
  where projet_id is not null and is_current and coalesce(statut,'')<>'annule'
  group by projet_id
)
select p.id projet_id,p.code,p.libelle,p.n_facture,p.etape,p.client_id,
  coalesce(nullif(trim(c.nom||' '||coalesce(c.prenoms,'')),''),'—') client,c.code client_code,
  coalesce(mat.engage,0) materiel_engage,coalesce(mat.paye,0) materiel_paye,
  coalesce(mat.engage,0)-coalesce(mat.paye,0) materiel_reste,
  coalesce(cai.decaisse,0) decaisse_caisse,
  coalesce(dv.total,p.montant_marche) marche,
  case when dv.total is not null then 'devis' when p.montant_marche is not null then 'saisi' end marche_source,
  coalesce(stk.materiel_stock_consomme,0)+coalesce(hst.montant_valorise,0) materiel_stock_consomme,
  coalesce(stk.nb_mouvements_stock,0) nb_mouvements_stock,
  coalesce(stk.nb_stock_non_valorise,0)+coalesce(hst.nb_non_valorise,0) nb_stock_non_valorise,
  coalesce(stk.materiel_stock_valeur_historique,0)+coalesce(hst.montant_valorise,0) materiel_stock_valeur_historique,
  coalesce(stk.materiel_stock_valeur_estimee,0) materiel_stock_valeur_estimee,
  coalesce(stk.nb_stock_valorise_prix_actuel,0) nb_stock_valorise_prix_actuel,
  coalesce(stk.materiel_stock_consomme,0) materiel_stock_sorties_courantes,
  coalesce(hst.montant_valorise,0) materiel_stock_historique,
  coalesce(hst.nb_consommations,0) nb_consommations_stock_historiques,
  coalesce(hst.nb_non_valorise,0) nb_stock_historique_non_valorise
from projets p left join clients c on c.id=p.client_id
left join mat on mat.projet_id=p.id
left join cai on cai.projet_id=p.id
left join stk on stk.projet_id=p.id
left join hst on hst.projet_id=p.id
left join dv on dv.projet_id=p.id;