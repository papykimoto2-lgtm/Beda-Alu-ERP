alter table public.projets add column if not exists montant_marche numeric(14,0) check (montant_marche is null or montant_marche >= 0);
comment on column public.projets.montant_marche is 'Montant TTC du marché du chantier (FCFA)';
-- Reprise : somme des commandes du chantier, uniquement si le n° de facture n'est porté que par ce chantier
with c as (
  select upper(regexp_replace(n_facture,'\s|^N°|^N','','gi')) k, sum(montant) m from commandes_chantier where n_facture is not null group by 1
), p as (
  select id, upper(regexp_replace(n_facture,'\s|^N°|^N','','gi')) k, count(*) over (partition by upper(regexp_replace(n_facture,'\s|^N°|^N','','gi'))) np
  from projets where n_facture is not null and n_facture<>''
)
update projets set montant_marche = c.m from p join c on c.k=p.k where projets.id=p.id and p.np=1 and projets.montant_marche is null and c.m>0;
