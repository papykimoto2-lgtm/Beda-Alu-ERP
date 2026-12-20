// Passerelle Supabase-compatible : /auth/v1, /rest/v1 (→ Neon Data API), /functions/v1, /.well-known/jwks.json
import * as A from '../lib/auth.js';
import { jwks, verify } from '../lib/jwt.js';
import { relayer } from '../lib/postgrest.js';
import { FONCTIONS } from '../lib/functions.js';
import { env } from '../lib/env.js';

const CORS = (req) => {
  const perm = env('ALLOWED_ORIGINS', '*').split(',').map((s) => s.trim());
  const o = req.headers.origin;
  return {
    'access-control-allow-origin': perm.includes('*') ? '*' : perm.includes(o) ? o : perm[0],
    'access-control-allow-headers': req.headers['access-control-request-headers'] || 'authorization, apikey, content-type, x-client-info, accept-profile, content-profile, prefer, range',
    'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS,HEAD',
    'access-control-expose-headers': 'content-range, content-location, preference-applied, range-unit',
    'access-control-max-age': '86400', vary: 'Origin',
  };
};
const brut = (req) => new Promise((res, rej) => { const c = []; req.on('data', (d) => c.push(d)); req.on('end', () => res(Buffer.concat(c))); req.on('error', rej); });
const jeton = async (req) => {
  const t = (req.headers.authorization || '').replace(/^Bearer\s+/i, '').trim();
  if (!t || t === env('ANON_KEY')) return null;
  try { const p = await verify(t); return p.role === 'authenticated' && p.sub ? p : null; } catch { return null; }
};
const parse = (b) => { try { return b.length ? JSON.parse(b.toString('utf8')) : {}; } catch { return null; } };

export default async function handler(req, res) {
  const cors = CORS(req);
  const envoyer = (status, body, headers = {}) => {
    const buf = Buffer.isBuffer(body) ? body : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body ?? {}));
    res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store', ...cors, ...headers });
    res.end(req.method === 'HEAD' ? undefined : buf);
  };
  if (req.method === 'OPTIONS') return envoyer(204, '');
  const url = new URL(req.url, 'http://x');
  const chemin = url.pathname;
  try {
    if (chemin === '/health') return envoyer(200, { ok: true });
    if (chemin === '/.well-known/jwks.json') return envoyer(200, await jwks(), { 'cache-control': 'public, max-age=300' });
    const corps = ['GET', 'HEAD'].includes(req.method) ? Buffer.alloc(0) : await brut(req);

    if (chemin.startsWith('/rest/v1/')) {
      const reste = chemin.slice('/rest/v1/'.length);
      // Paramètres ajoutés par la plateforme (rewrite Vercel : path=<reste>, jetons _vercel_*) : jamais transmis à PostgREST
      for (const k of [...url.searchParams.keys()]) {
        if (k.startsWith('_vercel') || (k === 'path' && [reste, reste.split('/')[0]].includes(url.searchParams.get(k)))) url.searchParams.delete(k);
      }
      const r = await relayer(req, corps, reste, url.searchParams.toString() ? '?' + url.searchParams.toString() : '');
      return envoyer(r.status, r.body, r.headers);
    }
    if (chemin.startsWith('/functions/v1/')) {
      const f = FONCTIONS[chemin.slice('/functions/v1/'.length).replace(/\/+$/, '')];
      if (!f) return envoyer(404, { ok: false, message: 'Fonction inconnue' });
      if (req.method !== 'POST') return envoyer(405, { ok: false, message: 'Méthode non autorisée' });
      const b = parse(corps); if (b === null) return envoyer(400, { ok: false, message: 'Requête invalide' });
      const claims = await jeton(req);
      const ctx = { user: claims ? { id: claims.sub, email: claims.email } : null,
        ip: (req.headers['x-forwarded-for'] || '').split(',')[0].trim() || null, ua: String(req.headers['user-agent'] || '').slice(0, 200) || null };
      const r = await f(b, ctx);
      return envoyer(r.status, r.body);
    }
    if (chemin.startsWith('/auth/v1/')) {
      const route = chemin.slice('/auth/v1/'.length).replace(/\/+$/, '');
      const b = parse(corps); if (b === null) return envoyer(400, { code: 400, error_code: 'bad_json', msg: 'Invalid JSON' });
      try {
        if (route === 'token' && req.method === 'POST') {
          const g = url.searchParams.get('grant_type');
          if (g === 'password') return envoyer(200, await A.connexionMotDePasse(b.email, b.password));
          if (g === 'refresh_token') return envoyer(200, await A.rafraichir(b.refresh_token));
          return envoyer(400, { code: 400, error_code: 'unsupported_grant_type', msg: 'Unsupported grant_type' });
        }
        if (route === 'signup' && req.method === 'POST') return envoyer(200, await A.inscription(b));
        if (route === 'settings') return envoyer(200, { external: {}, disable_signup: false, mailer_autoconfirm: true, phone_autoconfirm: false });
        const c = await jeton(req);
        if (!c) return envoyer(401, { code: 401, error_code: 'bad_jwt', msg: 'invalid JWT: unable to parse or verify signature' });
        if (route === 'user' && req.method === 'GET') {
          const u = await A.utilisateur(c.sub); if (!u) return envoyer(401, { code: 401, error_code: 'user_not_found', msg: 'User from sub claim in JWT does not exist' });
          return envoyer(200, A.publicUser(u));
        }
        if (route === 'user' && req.method === 'PUT') {
          if (b.password !== undefined) { const e = A.politiqueMdp(String(b.password)); if (e) return envoyer(422, { code: 422, error_code: 'weak_password', msg: e }); }
          return envoyer(200, A.publicUser(await A.majUtilisateur(c.sub, { email: b.email, password: b.password, meta: b.data })));
        }
        if (route === 'logout' && req.method === 'POST') { await A.deconnecter(c.sub, c.session_id, url.searchParams.get('scope') || 'global'); return envoyer(204, ''); }
      } catch (e) {
        if (e instanceof A.AuthError) return envoyer(e.status, { code: e.status, error_code: e.code, msg: e.message });
        throw e;
      }
      return envoyer(404, { code: 404, error_code: 'not_found', msg: 'Route inconnue' });
    }
    if (chemin.startsWith('/realtime/v1/')) return envoyer(404, { message: 'Realtime non disponible' });
    return envoyer(404, { message: 'Introuvable' });
  } catch (e) {
    console.error(e);
    return envoyer(500, { message: 'Erreur interne' });
  }
}
