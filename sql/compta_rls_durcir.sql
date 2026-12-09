-- Retire les politiques RLS permissives (authenticated_all_*) des tables comptables.
-- Les politiques restrictives par droit de module restent seules actives.
drop policy if exists authenticated_all_compta_comptes on public.compta_comptes;
drop policy if exists authenticated_all_compta_ecritures on public.compta_ecritures;
drop policy if exists authenticated_all_compta_exercices on public.compta_exercices;
drop policy if exists authenticated_all_compta_journaux on public.compta_journaux;
drop policy if exists authenticated_all_compta_lignes on public.compta_lignes;
