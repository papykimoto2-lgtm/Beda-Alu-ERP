-- ============================================================================
-- Sanix AluExpert ERP — Historique des transferts de mouvements de caisse entre chantiers
-- ============================================================================
-- Prérequis : sql/caisse_rattachement_auto.sql. Journal alimenté par trigger (non modifiable depuis le client).
-- Enregistre tout changement/détachement de chantier d'un mouvement déjà rattaché (hors annulation en bloc des rattachements auto).
-- ============================================================================
create table if not exists public.caisse_transferts_chantier (
  id uuid primary key default gen_random_uuid(),
  mouvement_id uuid not null references public.caisse_mouvements(id) on delete cascade,
  ancien_projet_id uuid references public.projets(id) on delete set null,
  nouveau_projet_id uuid references public.projets(id) on delete set null,
  auteur_id uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists idx_cai_transf_mvt on public.caisse_transferts_chantier (mouvement_id);
create index if not exists idx_cai_transf_ancien on public.caisse_transferts_chantier (ancien_projet_id);
create index if not exists idx_cai_transf_nouveau on public.caisse_transferts_chantier (nouveau_projet_id);

alter table public.caisse_transferts_chantier enable row level security;
drop policy if exists caisse_transf_lecture on public.caisse_transferts_chantier;
create policy caisse_transf_lecture on public.caisse_transferts_chantier for select to authenticated using (true);

create or replace function public.caisse_mouvements_journal_transfert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.projet_id is not null and new.projet_id is distinct from old.projet_id
     and not (new.projet_id is null and old.projet_source = 'auto') then
    insert into caisse_transferts_chantier(mouvement_id, ancien_projet_id, nouveau_projet_id)
    values (new.id, old.projet_id, new.projet_id);
  end if;
  return new;
end $$;
drop trigger if exists trg_caisse_mouvements_journal_transfert on public.caisse_mouvements;
create trigger trg_caisse_mouvements_journal_transfert after update of projet_id
  on public.caisse_mouvements for each row execute function public.caisse_mouvements_journal_transfert();
