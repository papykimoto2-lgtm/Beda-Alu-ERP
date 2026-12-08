-- ============================================================================
-- Sanix AluExpert ERP — Typage des chantiers restants par mots du matériel
-- ============================================================================
-- Prérequis : sql/type_chantier_auto.sql. Test à blanc sur les chantiers typés d'après leur commande :
-- 95 % de réussite quand une prédiction existe. Types posés avec type_source = 'auto' (à vérifier / valider).
-- ============================================================================
create or replace function public.projets_typer_par_mots() returns int
language plpgsql set search_path = public as $$
declare n int;
begin
  with sc as (
    select m.projet_id,
      sum((m.designation ~* '(rail|vantail|trirail|coulissant|battant|cadre|paumelle|jalousie|moustiquaire|moust|parclose|compas|cremone|dormant|ouvrant|serrure|gache|traverse|vitrage|sflt|roulette|poign|centrale|laterale|fixe)')::int) alu,
      sum((m.designation ~* '(pince|spider|u channel|u chanel|jonction|inox|main courante|support mural|bouton|naco|barre 42|barre 12|316|304|coude)')::int) inox,
      sum((m.designation ~* '(corniere|portail|tube carre|fer plat|soudure|tole|poteau)')::int) fer
    from chantier_materiel m join projets p on p.id = m.projet_id and p.type_chantier is null
    group by m.projet_id),
  r as (select projet_id, case
      when inox > alu and inox >= fer and inox > 0 then 'inox'
      when fer > alu and fer > inox then 'ferronnerie'
      when alu > 0 and alu >= inox and alu >= fer then 'alu' end pred from sc)
  update projets p set type_chantier = r.pred, type_source = 'auto'
    from r where p.id = r.projet_id and p.type_chantier is null and r.pred is not null;
  get diagnostics n = row_count;
  return n;
end $$;
