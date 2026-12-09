-- Flux de caisse mensuels (entrées / sorties) pour les graphiques. RLS de caisse_mouvements respectée.
create or replace view public.v_caisse_mensuel with (security_invoker=true) as
select date_trunc('month',date_mouvement)::date as mois,
       coalesce(sum(montant) filter (where type='entree'),0) as entrees,
       coalesce(sum(montant) filter (where type='sortie'),0) as sorties,
       count(*) as nb
from public.caisse_mouvements
group by 1;
grant select on public.v_caisse_mensuel to authenticated;
