-- Visa en masse avec contrôle préalable, et dévalidation administrateur motivée.

-- Vise les écritures dont tous les contrôles bloquants passent ; retourne {vises, refuses:[{ref,motif}]}.
create or replace function public.compta_viser(p_ids uuid[])
returns jsonb language plpgsql security invoker set search_path=public as $$
declare v_ok uuid[]; v_ref jsonb; v_email text := coalesce(auth.jwt()->>'email','inconnu'); n int;
begin
  with e as (
    select e.id, e.ref,
      case
        when x.statut is not null and x.statut<>'ouvert' then 'Exercice clôturé'
        when coalesce(l.nb,0)<2 then 'Moins de deux lignes'
        when abs(coalesce(l.d,0)-coalesce(l.c,0))>=1 then 'Écriture déséquilibrée'
        when coalesce(l.mauvais,0)>0 then 'Compte inconnu, inactif ou de regroupement'
      end motif
    from compta_ecritures e
    left join compta_exercices x on x.annee=e.exercice_annee
    left join lateral (
      select count(*) nb, sum(case when sens='D' then montant else 0 end) d, sum(case when sens='C' then montant else 0 end) c,
             count(*) filter (where not exists (select 1 from compta_comptes c2 where c2.code=li.compte_code and coalesce(c2.actif,true))
                 or exists (select 1 from compta_comptes f where f.code like li.compte_code||'%' and f.code<>li.compte_code)) mauvais
      from compta_lignes li where li.ecriture_id=e.id) l on true
    where e.id = any(p_ids) and e.valide_le is null)
  select coalesce(array_agg(id) filter (where motif is null),'{}'),
         coalesce(jsonb_agg(jsonb_build_object('ref',ref,'motif',motif)) filter (where motif is not null),'[]')
    into v_ok, v_ref from e;
  update compta_ecritures set valide_le=now(), valide_par=v_email where id = any(v_ok) and valide_le is null;
  get diagnostics n = row_count;
  return jsonb_build_object('vises',n,'refuses',v_ref);
end $$;

-- Dévalide (administrateur uniquement, motif obligatoire, tracé dans compta_audit).
create or replace function public.compta_devalider(p_ids uuid[], p_motif text)
returns int language plpgsql security definer set search_path=public as $$
declare n int := 0; r record;
begin
  if not coalesce(public.is_admin(),false) then raise exception 'Dévalidation réservée à l''administrateur' using errcode='P0001'; end if;
  if length(trim(coalesce(p_motif,'')))<5 then raise exception 'Motif obligatoire (5 caractères minimum)' using errcode='P0001'; end if;
  for r in select id, ref, exercice_annee from compta_ecritures where id = any(p_ids) and valide_le is not null loop
    update compta_ecritures set valide_le=null, valide_par=null where id=r.id;
    insert into compta_audit(entite,action,ecriture_id,ref,exercice_annee,apres)
      values ('ecriture','UPDATE',r.id,r.ref,r.exercice_annee,jsonb_build_object('devalidation',true,'motif',trim(p_motif)));
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.compta_devalider(uuid[],text) from public, anon;
grant execute on function public.compta_devalider(uuid[],text) to authenticated;
