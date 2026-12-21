# Multi-tenant (SaaS, base partagée)

Une base, plusieurs entreprises. Isolation par `tenant_id` + RLS.

## Appliquer
- Rôle **propriétaire** (pas l'API). PostgreSQL ≥ 15. Idempotent.
- `psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/multitenant/01_multitenant.sql`
- Sauvegarde obligatoire avant. Bases SAROUMI / Beda : **non migrées**.
- Tests : `scripts/test-multitenant.sh` (ROLLBACK). Base de test : `scripts/build-multitenant-db.sh`. CI : `.github/workflows/multitenant.yml`.

## Neon
- Appliqué sur SAROUMI le 21/12/2026 (sauvegarde : branche `backup-avant-multitenant-2026-12-21`). Audit 0 erreur, tests passés.
- `neondb_owner` n'a pas l'option ADMIN sur `authenticated` : `mt_def` n'en est pas membre, ses droits sont donnés explicitement (tables, séquences, fonctions).
- Tests : le lanceur doit retirer les lignes `\` (`\set`, `\echo`) si `psql` n'est pas utilisé. Le test accorde `SET` sur anon/authenticated/service_role dans sa transaction (annulée).
- Tests rejouables sur une base déjà exploitée : tenant A neuf créé si le tenant initial a déjà un admin.

## Conception
- `tenants` (nom, slug, plan, actif, expire_le). Tenant suspendu/expiré → `current_tenant_id()` NULL → aucun accès.
- Chaque table : `tenant_id` NOT NULL (défaut = tenant de l'appelant), FK, index, politique RESTRICTIVE `mt_isolation` en plus des politiques existantes.
- Uniques et PK par tenant. FK composites pour clés naturelles (compta_comptes, compta_journaux, unites_mesure, photos_articles).
- Vues `security_invoker`. Fonctions SECURITY DEFINER réattribuées au rôle `mt_def` (sans bypass RLS).
- `roles` / `role_permissions` : catalogue global, lecture seule pour les tenants.
- Créer un tenant : `select mt_creer_tenant('Nom','slug'[,'slug_source'])` (service_role). Clone unités, journaux, plan comptable, règles caisse, familles.
- Créer un utilisateur : gateway `gestion-utilisateurs` (tenant = celui de l'admin appelant, via `raw_app_meta_data.tenant_id`). Inscription publique : **désactivée**.

## Règles d'évolution
- Nouvelle table → `select mt_activer_table('public.ma_table')`.
- Nouvelle fonction SECURITY DEFINER → `select mt_confier_fonctions()` ou documenter dans `mt_definer_revus`.
- Contrôle : `select * from mt_audit()` doit renvoyer 0 ligne.

## Limites connues
- Oracle d'existence inter-tenant via FK uuid simples (accepté).
- Pas de rôles par tenant.
- Portail public et vérification de documents : désactivés dès 2 tenants.
- `securite_documents_cle` : clé HMAC globale.
- Séquences de codes globales : trous par tenant (numérotation continue SYSCOHADA à traiter par tenant avant production).
- Realtime non supporté.
- `login_depuis_email`, `installation_vierge` : exécutés en propriétaire (login unique global).
