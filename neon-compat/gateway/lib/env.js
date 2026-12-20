// Variables d'environnement (Vercel → Settings → Environment Variables). Aucun secret côté navigateur.
//  DATABASE_URL   chaîne Neon (rôle propriétaire) — serveur uniquement
//  JWT_PRIVATE_KEY clé privée ES256 PKCS8 PEM
//  JWT_KID        identifiant de clé (défaut: aluexpert-1)
//  ANON_KEY       JWT public (role=anon) donné au navigateur (config.js)
//  DATA_API_URL   URL Neon Data API (…/neondb/rest/v1)
//  ALLOWED_ORIGINS origines CORS séparées par des virgules (défaut: *)
//  SESSION_HOURS  durée du jeton d'accès (défaut 1)
export const env = (k, d) => process.env[k] ?? d;
export const must = (k) => { const v = process.env[k]; if (!v) throw new Error(`Variable manquante: ${k}`); return v; };
