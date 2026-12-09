-- Ancienneté des créances / dettes par tiers (méthode FIFO : les règlements soldent les pièces les plus anciennes).
-- Tranches : < 1 mois, 1-3 mois, 3-6 mois, 6-12 mois, > 12 mois. Tous exercices, écritures validées.
-- p_map : {compte_auxiliaire: tiers_id} pour les lignes qui ne portent pas tiers_id.
create or replace function public.compta_anciennete_tiers(p_type text, p_coll text, p_map jsonb default '{}', p_au date default null)
returns table(tiers_id uuid, du numeric, regle numeric, b0 numeric, b1 numeric, b2 numeric, b3 numeric, b4 numeric)
language sql stable security invoker set search_path=public as $$
  with au as (select coalesce(p_au, current_date) d, case when p_type='client' then 'D' else 'C' end ds),
  l as (
    select coalesce(case when x.tiers_type=p_type then x.tiers_id end, (p_map->>x.compte_code)::uuid) k,
           e.date_ecriture dt, x.sens, x.montant, row_number() over (order by e.date_ecriture, e.created_at, x.id) rn
    from compta_lignes x join compta_ecritures e on e.id=x.ecriture_id, au
    where e.valide_le is not null and e.date_ecriture<=au.d
      and ((x.tiers_type=p_type and x.tiers_id is not null) or (p_map ? x.compte_code) or (coalesce(p_coll,'')<>'' and x.compte_code like p_coll||'%'))
  ),
  pay as (select k, sum(montant) tp from l, au where sens<>au.ds group by k),
  det as (select k, dt, montant, sum(montant) over (partition by k order by dt, rn) cum from l, au where sens=au.ds),
  rest as (select d.k, (select d from au)-d.dt age, greatest(0, least(d.montant, d.cum-coalesce(p.tp,0))) r from det d left join pay p on p.k is not distinct from d.k)
  select r.k, (select coalesce(sum(montant),0) from det q where q.k is not distinct from r.k), coalesce(max(p.tp),0),
    coalesce(sum(r.r) filter (where r.age<30),0), coalesce(sum(r.r) filter (where r.age>=30 and r.age<90),0),
    coalesce(sum(r.r) filter (where r.age>=90 and r.age<180),0), coalesce(sum(r.r) filter (where r.age>=180 and r.age<365),0),
    coalesce(sum(r.r) filter (where r.age>=365),0)
  from rest r left join pay p on p.k is not distinct from r.k group by r.k
$$;
grant execute on function public.compta_anciennete_tiers(text,text,jsonb,date) to authenticated;
