-- Sorties de caisse mensuelles par caisse (hors transferts) pour les graphiques du tableau de bord Caisse. RLS de caisse_mouvements respectée.
create or replace view public.v_caisse_sorties_mensuel with (security_invoker=true) as
select date_trunc('month',date_mouvement)::date as mois, caisse_id,
       sum(montant) as sorties, count(*) as nb
from public.caisse_mouvements
where type='sortie' and transfert_id is null
group by 1,2;
grant select on public.v_caisse_sorties_mensuel to authenticated;
