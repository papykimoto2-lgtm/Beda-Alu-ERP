-- Garde-fous SERVEUR de la comptabilité (équilibre, exercice clos, pièce visée).
-- Idempotent. Journaux CLO / AN exemptés (clôture / à-nouveaux).

-- 1) Écritures : exercice clos, pièce visée intangible
create or replace function public.chk_ecriture() returns trigger
language plpgsql set search_path=public as $$
declare r record; v_statut text; nb int;
begin
  r := case when TG_OP='DELETE' then old else new end;
  if coalesce(r.journal_code,'') in ('CLO','AN') then return r; end if;

  select statut into v_statut from compta_exercices where annee=r.exercice_annee;
  if v_statut is not null and v_statut<>'ouvert' then
    raise exception 'Exercice % clôturé : écriture verrouillée', r.exercice_annee using errcode='P0001';
  end if;

  if TG_OP='DELETE' then
    if old.valide_le is not null then
      select count(*) into nb from compta_lignes where ecriture_id=old.id;
      if nb>0 then raise exception 'Pièce % visée : suppression interdite (contre-passer)', old.ref using errcode='P0001'; end if;
    end if;
    return old;
  end if;

  if TG_OP='UPDATE' and old.valide_le is not null then
    if new.valide_le is null and not coalesce(public.is_admin(),false) then
      raise exception 'Pièce % visée : dévalidation réservée à l''administrateur', old.ref using errcode='P0001';
    end if;
    if new.ref is distinct from old.ref or new.exercice_annee is distinct from old.exercice_annee
       or new.date_ecriture is distinct from old.date_ecriture or new.journal_code is distinct from old.journal_code
       or new.piece is distinct from old.piece or new.libelle is distinct from old.libelle
       or new.projet_id is distinct from old.projet_id then
      raise exception 'Pièce % visée : modification interdite (contre-passer)', old.ref using errcode='P0001';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_chk_ecriture on public.compta_ecritures;
create trigger trg_chk_ecriture before insert or update or delete on public.compta_ecritures
  for each row execute function public.chk_ecriture();

-- 2) Lignes : pas de modification/suppression sur pièce visée ni exercice clos
create or replace function public.chk_ligne() returns trigger
language plpgsql set search_path=public as $$
declare e record; v_statut text; v_id uuid;
begin
  v_id := case when TG_OP='DELETE' then old.ecriture_id else new.ecriture_id end;
  select ref, journal_code, exercice_annee, valide_le into e from compta_ecritures where id=v_id;
  if not found or coalesce(e.journal_code,'') in ('CLO','AN') then return case when TG_OP='DELETE' then old else new end; end if;
  select statut into v_statut from compta_exercices where annee=e.exercice_annee;
  if v_statut is not null and v_statut<>'ouvert' then
    raise exception 'Exercice % clôturé : écriture verrouillée', e.exercice_annee using errcode='P0001';
  end if;
  if TG_OP in ('UPDATE','DELETE') and e.valide_le is not null then
    raise exception 'Pièce % visée : lignes intangibles (contre-passer)', e.ref using errcode='P0001';
  end if;
  return case when TG_OP='DELETE' then old else new end;
end $$;

drop trigger if exists trg_chk_ligne on public.compta_lignes;
create trigger trg_chk_ligne before insert or update or delete on public.compta_lignes
  for each row execute function public.chk_ligne();

-- 3) Équilibre D/C vérifié en fin de transaction (lignes insérées en lot)
create or replace function public.chk_equilibre() returns trigger
language plpgsql set search_path=public as $$
declare v_id uuid; d numeric; c numeric; n int; v_ref text;
begin
  v_id := case when TG_OP='DELETE' then old.ecriture_id else new.ecriture_id end;
  select coalesce(sum(montant) filter (where sens='D'),0), coalesce(sum(montant) filter (where sens='C'),0), count(*)
    into d, c, n from compta_lignes where ecriture_id=v_id;
  if n>0 and abs(d-c)>=1 then
    select ref into v_ref from compta_ecritures where id=v_id;
    raise exception 'Écriture % déséquilibrée : débit % ≠ crédit %', coalesce(v_ref,v_id::text), d, c using errcode='P0001';
  end if;
  return null;
end $$;

drop trigger if exists trg_chk_equilibre on public.compta_lignes;
create constraint trigger trg_chk_equilibre after insert or update or delete on public.compta_lignes
  deferrable initially deferred for each row execute function public.chk_equilibre();
