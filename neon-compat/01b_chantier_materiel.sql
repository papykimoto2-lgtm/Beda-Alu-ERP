-- Table héritée absente de sql/00_installation_complete.sql (matériel acheté par chantier).
-- Colonnes déduites de l'app et des migrations. Idempotent.
drop table if exists public.chantier_materiel cascade;
create table public.chantier_materiel (
  id uuid primary key default gen_random_uuid(),
  projet_id uuid not null references public.projets(id) on delete cascade,
  ordre int not null default 0,
  quantite numeric(14,3) not null default 1 check (quantite >= 0),
  designation text not null,
  fournisseur text,
  prix_unitaire numeric(14,0) not null default 0 check (prix_unitaire >= 0),
  montant numeric(14,0) generated always as (round(quantite * prix_unitaire)) stored,
  statut_paiement text not null default 'Non payé',
  date_paiement date,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists idx_chantier_materiel_projet on public.chantier_materiel (projet_id, ordre);
alter table public.chantier_materiel enable row level security;
drop policy if exists chantier_materiel_all on public.chantier_materiel;
create policy chantier_materiel_all on public.chantier_materiel for all to authenticated using (true) with check (true);
grant all on public.chantier_materiel to authenticated, service_role;
