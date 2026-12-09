-- Journal d'audit SERVEUR de la comptabilité (écritures + modifications/suppressions de lignes).
-- Écriture par triggers SECURITY DEFINER uniquement ; lecture réservée à l'admin ; journal inaltérable.
create table if not exists public.compta_audit (
  id bigint generated always as identity primary key,
  entite text not null check (entite in ('ecriture','ligne')),
  action text not null check (action in ('INSERT','UPDATE','DELETE')),
  ecriture_id uuid,
  ref text,
  exercice_annee int,
  avant jsonb,
  apres jsonb,
  user_id uuid default auth.uid(),
  user_email text default (auth.jwt()->>'email'),
  created_at timestamptz not null default now()
);
create index if not exists idx_compta_audit_ecriture on public.compta_audit(ecriture_id, created_at desc);
create index if not exists idx_compta_audit_date on public.compta_audit(created_at desc);

alter table public.compta_audit enable row level security;
drop policy if exists compta_audit_lecture_admin on public.compta_audit;
create policy compta_audit_lecture_admin on public.compta_audit for select to authenticated using (public.is_admin());
revoke all on public.compta_audit from anon, authenticated;
grant select on public.compta_audit to authenticated;

create or replace function public.compta_audit_ecriture() returns trigger
language plpgsql security definer set search_path=public as $$
declare r record;
begin
  r := case when TG_OP='DELETE' then old else new end;
  insert into compta_audit(entite,action,ecriture_id,ref,exercice_annee,avant,apres)
  values ('ecriture',TG_OP,r.id,r.ref,r.exercice_annee,
          case when TG_OP in ('UPDATE','DELETE') then to_jsonb(old) end,
          case when TG_OP in ('INSERT','UPDATE') then to_jsonb(new) end);
  return null;
end $$;

create or replace function public.compta_audit_ligne() returns trigger
language plpgsql security definer set search_path=public as $$
declare e record;
begin
  select ref, exercice_annee into e from compta_ecritures where id=old.ecriture_id;
  insert into compta_audit(entite,action,ecriture_id,ref,exercice_annee,avant,apres)
  values ('ligne',TG_OP,old.ecriture_id,e.ref,e.exercice_annee,to_jsonb(old),case when TG_OP='UPDATE' then to_jsonb(new) end);
  return null;
end $$;

create or replace function public.compta_audit_inalterable() returns trigger
language plpgsql set search_path=public as $$
begin raise exception 'Journal d''audit inaltérable' using errcode='P0001'; end $$;

drop trigger if exists trg_audit_ecriture on public.compta_ecritures;
create trigger trg_audit_ecriture after insert or update or delete on public.compta_ecritures
  for each row execute function public.compta_audit_ecriture();
drop trigger if exists trg_audit_ligne on public.compta_lignes;
create trigger trg_audit_ligne after update or delete on public.compta_lignes
  for each row execute function public.compta_audit_ligne();
drop trigger if exists trg_audit_inalterable on public.compta_audit;
create trigger trg_audit_inalterable before update or delete on public.compta_audit
  for each row execute function public.compta_audit_inalterable();
