# AluExpert sur Neon — couche de compatibilité Supabase

Le frontend (`index.html`) parle à Supabase (`/auth/v1`, `/rest/v1`, `/functions/v1`). Neon fournit Postgres + Data API (PostgREST) mais ni GoTrue ni Edge Functions. Cette couche comble l'écart sans toucher au frontend.

```
navigateur (supabase-js) ──► passerelle Vercel ──► Neon Postgres (auth.*, public.*)
                              ├ /auth/v1       GoTrue minimal (mot de passe, refresh, user, signup du 1er admin)
                              ├ /functions/v1  connexion · gestion-utilisateurs · fne-proxy (portés en SQL direct)
                              ├ /rest/v1  ───► Neon Data API (valide le JWT via /.well-known/jwks.json)
                              └ /.well-known/jwks.json
```

## Ordre obligatoire
1. Créer le projet Neon, **provisionner la Data API en premier** (`auth_provider=external`, `skip_auth_schema=true`, `jwt_role_claim_key=$.role`, `db_schemas=["public"]`) : Neon crée alors `authenticator`/`authenticated`. Un projet où ces rôles existent déjà est refusé.
2. Appliquer la base ci-dessous.

## Base
1. `00_compat_supabase.sql` : schémas `auth`/`extensions`, rôles `anon`/`authenticated`/`service_role`, `auth.uid()/role()/jwt()`, `auth.users|sessions|refresh_tokens`.
2. `../sql/00_installation_complete.sql`
3. `01_commandes_chantier.sql`, `01b_chantier_materiel.sql` : tables héritées absentes de l'installateur (utilisées par l'app et les migrations).
4. Migrations postérieures de `../sql/` (voir historique git), `run-sql.mjs` pour les appliquer (`DATABASE_URL=… node run-sql.mjs f.sql`, `KEEP_GOING=1` pour continuer après erreur).

## Passerelle (`gateway/`)
Variables Vercel : `DATABASE_URL` (secret), `JWT_PRIVATE_KEY` (secret), `ANON_KEY`, `DATA_API_URL`, `ALLOWED_ORIGINS`, `SESSION_HOURS`, `DEMO_EXPIRES_AT` (optionnel, ISO 8601 : démo à durée limitée, connexion et refresh refusés ensuite).
- `node scripts/gen-keys.mjs` → clé privée + `ANON_KEY`.
- Déployer `neon-compat/gateway` (root directory) sur Vercel.
- Neon : `provision_neon_data_api` (`auth_provider=external`, `jwks_url=<passerelle>/.well-known/jwks.json`, `jwt_role_claim_key=$.role`, `skip_auth_schema=true`, schéma exposé `public`).
- Frontend : `config.js` → `SUPABASE_URL=<URL passerelle>`, `SUPABASE_ANON_KEY=<ANON_KEY>`.

## Limites
- Realtime (`sb.channel`) non disponible : l'app fonctionne, sans notifications temps réel.
- Refresh tokens non rotatifs (valables 30 j, supprimés au refresh) ; signup public refusé dès le premier compte.
- Pas de stockage (Storage) : non utilisé par l'app.
