-- ============================================================================
-- Validation PAR UTILISATEUR : plafond personnel (remplace celui du rôle) et interdiction de valider.
-- Plafond effectif = plafond personnel s'il est renseigné, sinon plafond du rôle (vide = illimité).
-- Seul un administrateur peut modifier ces colonnes (garde de profiles). Idempotent.
-- ============================================================================
alter table public.profiles add column if not exists plafond_validation_perso numeric;
alter table public.profiles drop constraint if exists profiles_plafond_validation_perso_check;
alter table public.profiles add constraint profiles_plafond_validation_perso_check check (plafond_validation_perso is null or plafond_validation_perso >= 0);
alter table public.profiles add column if not exists validation_interdite boolean not null default false;

create or replace function public.profiles_garde_et_role() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_admin uuid; v_sans uuid; v_nb_admins int; appelant_admin boolean;
begin
  select id into v_admin from roles where code = 'admin';
  select id into v_sans from roles where code = 'sans_role';
  appelant_admin := public.is_admin();
  if tg_op = 'INSERT' then
    if auth.uid() is not null and not appelant_admin then new.role_id := null; new.plafond_validation_perso := null; new.validation_interdite := false; end if;
    if new.role_id is null then
      new.role_id := case when exists (select 1 from profiles where role_id = v_admin) then v_sans else v_admin end;
    end if;
  else
    if auth.uid() is not null and not appelant_admin
       and coalesce(current_setting('app.maj_compte_autorisee', true), '') <> '1' then
      new.role_id := old.role_id; new.actif := old.actif; new.login := old.login;
      new.must_change := old.must_change; new.cree_par := old.cree_par;
      new.plafond_validation_perso := old.plafond_validation_perso; new.validation_interdite := old.validation_interdite;
    end if;
    if old.role_id = v_admin and old.actif and (new.role_id is distinct from v_admin or not new.actif) then
      select count(*) into v_nb_admins from profiles where role_id = v_admin and actif and id <> old.id;
      if v_nb_admins = 0 then raise exception 'Impossible : ce compte est le dernier administrateur actif'; end if;
    end if;
  end if;
  new.role := (select code from roles where id = new.role_id);
  return new;
end $$;

create or replace function public.mon_plafond_validation() returns numeric
language sql stable security definer set search_path = public as $$
  select case when p.plafond_validation_perso is not null then p.plafond_validation_perso else r.plafond_validation end
    from profiles p join roles r on r.id = p.role_id where p.id = auth.uid();
$$;

create or replace function public.peut_valider(p_module text, p_montant numeric) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from profiles p join roles r on r.id = p.role_id
    left join role_permissions rp on rp.role_id = r.id and rp.module_code = p_module
    where p.id = auth.uid() and p.actif and not p.must_change and not p.validation_interdite
      and (r.code = 'admin' or coalesce(rp.peut_valider, false))
      and (case when p.plafond_validation_perso is not null then p.plafond_validation_perso else r.plafond_validation end is null
           or (case when p.plafond_validation_perso is not null then p.plafond_validation_perso else r.plafond_validation end) >= coalesce(p_montant, 0))
      and (r.code = 'admin' or r.niveau >= public.validation_niveau_requis(p_montant))
  );
$$;
notify pgrst, 'reload schema';
