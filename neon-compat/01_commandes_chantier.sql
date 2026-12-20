-- Table héritée absente de sql/00_installation_complete.sql mais exigée par plusieurs migrations et l'app
-- (suivi des commandes par facture). Colonnes déduites de l'usage dans index.html. Idempotent.
create table if not exists public.commandes_chantier (
  id uuid primary key default gen_random_uuid(),
  n_facture text, client text, categorie text, designation text,
  date_commande date, mode_paiement text,
  montant numeric(14,0) not null default 0 check (montant >= 0),
  avance numeric(14,0) not null default 0,
  reste numeric(14,0) not null default 0,
  ordre int not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists idx_commandes_chantier_facture on public.commandes_chantier (n_facture);
alter table public.commandes_chantier enable row level security;
drop policy if exists commandes_chantier_all on public.commandes_chantier;
create policy commandes_chantier_all on public.commandes_chantier for all to authenticated using (true) with check (true);
grant all on public.commandes_chantier to authenticated, service_role;
