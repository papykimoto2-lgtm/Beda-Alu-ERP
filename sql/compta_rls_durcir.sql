-- Retire les politiques RLS permissives (authenticated_all_*) des tables comptables.
-- Les politiques restrictives par droit de module restent seules actives.
drop policy if exists authenticated_all_compta_comptes on public.compta_comptes;
drop policy if exists authenticated_all_compta_ecritures on public.compta_ecritures;
drop policy if exists authenticated_all_compta_exercices on public.compta_exercices;
drop policy if exists authenticated_all_compta_journaux on public.compta_journaux;
drop policy if exists authenticated_all_compta_lignes on public.compta_lignes;

-- CORRECTIF : "acces_comptes_autorises" est RESTRICTIVE ; sans politique permissive, plus aucune ligne n'est visible.
-- Politiques permissives limitées aux utilisateurs autorisés (même condition que la restrictive).
create policy compta_comptes_utilisateur_autorise on public.compta_comptes for all to authenticated using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
create policy compta_ecritures_utilisateur_autorise on public.compta_ecritures for all to authenticated using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
create policy compta_exercices_utilisateur_autorise on public.compta_exercices for all to authenticated using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
create policy compta_journaux_utilisateur_autorise on public.compta_journaux for all to authenticated using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
create policy compta_lignes_utilisateur_autorise on public.compta_lignes for all to authenticated using (public.est_utilisateur_autorise()) with check (public.est_utilisateur_autorise());
