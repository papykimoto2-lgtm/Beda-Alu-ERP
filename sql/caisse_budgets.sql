-- Budget mensuel de caisse par type de dépense (enregistré, une ligne par mois et par type).
-- Écriture réservée aux validateurs Caisse (est_validateur_caisse) ; lecture : utilisateurs autorisés.
create table if not exists public.caisse_budgets (
  id uuid primary key default gen_random_uuid(),
  mois date not null check (mois = date_trunc('month', mois)::date),
  cle text not null,                         -- compte à 3 chiffres (ex. 602, 661) ou '—' (non classé)
  nature text not null check (nature in ('charge','reglement','autre')),
  libelle text not null,
  montant numeric(14,0) not null check (montant >= 0),
  methode text,                              -- moyenne | mediane | tronquee | manuel
  created_by uuid default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (mois, cle)
);
alter table public.caisse_budgets enable row level security;
drop policy if exists cbud_select on public.caisse_budgets;
create policy cbud_select on public.caisse_budgets for select to authenticated using (true);
drop policy if exists cbud_ecrire on public.caisse_budgets;
create policy cbud_ecrire on public.caisse_budgets for all to authenticated
  using (public.est_validateur_caisse()) with check (public.est_validateur_caisse());
drop policy if exists acces_comptes_autorises on public.caisse_budgets;
create policy acces_comptes_autorises on public.caisse_budgets as restrictive for all to authenticated
  using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
create or replace function public.trg_caisse_budgets_maj() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists trg_caisse_budgets_maj on public.caisse_budgets;
create trigger trg_caisse_budgets_maj before update on public.caisse_budgets for each row execute function public.trg_caisse_budgets_maj();
