-- Bon de caisse : fournisseur (compte tiers) renseigné sur le bon, reporté sur le mouvement à la validation DG.
alter table public.caisse_demandes   add column if not exists fournisseur_id uuid references public.fournisseurs(id) on delete set null;
alter table public.caisse_mouvements add column if not exists fournisseur_id uuid references public.fournisseurs(id) on delete set null;
create index if not exists caisse_mouvements_fournisseur_idx on public.caisse_mouvements(fournisseur_id) where fournisseur_id is not null;

-- Validation (RPC existante inchangée) : le mouvement créé hérite du fournisseur de la demande.
create or replace function public.caisse_demande_report_fournisseur() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  if new.fournisseur_id is not null and new.mouvement_id is not null then
    update caisse_mouvements set fournisseur_id=new.fournisseur_id where id=new.mouvement_id and fournisseur_id is distinct from new.fournisseur_id;
  end if;
  return null;
end $$;
revoke all on function public.caisse_demande_report_fournisseur() from public, anon, authenticated;
drop trigger if exists trg_caisse_demande_report_fournisseur on public.caisse_demandes;
create trigger trg_caisse_demande_report_fournisseur after update of mouvement_id on public.caisse_demandes
  for each row execute function public.caisse_demande_report_fournisseur();
