// Relais /rest/v1 → Neon Data API (PostgREST). Le jeton utilisateur (ou un jeton anon signé ici) est vérifié
// par Neon via le JWKS exposé par cette passerelle.
import { env, must } from './env.js';
import { sign, verify } from './jwt.js';
let _anon, _anonExp = 0;
const jetonAnon = async () => {
  if (!_anon || Date.now() > _anonExp) { _anon = await sign({ role: 'anon', aud: 'authenticated' }, 600); _anonExp = Date.now() + 500e3; }
  return _anon;
};
export async function jetonPourData(authHeader, apikey) {
  const brut = (authHeader || '').replace(/^Bearer\s+/i, '').trim();
  if (!brut || brut === env('ANON_KEY') || brut === apikey && brut === env('ANON_KEY')) return jetonAnon();
  try { await verify(brut); return brut; }
  catch { return null; }
}
const GARDER = ['accept', 'accept-profile', 'content-profile', 'content-type', 'prefer', 'range', 'range-unit', 'if-match'];
export async function relayer(req, rawBody, reste, search) {
  const jeton = await jetonPourData(req.headers.authorization, req.headers.apikey);
  if (!jeton) return { status: 401, headers: { 'content-type': 'application/json' }, body: JSON.stringify({ code: 'PGRST303', message: 'JWT expired or invalid' }) };
  const h = { authorization: `Bearer ${jeton}` };
  for (const k of GARDER) if (req.headers[k]) h[k] = req.headers[k];
  const res = await fetch(`${must('DATA_API_URL').replace(/\/+$/, '')}/${reste}${search}`, {
    method: req.method, headers: h, body: ['GET', 'HEAD'].includes(req.method) ? undefined : rawBody,
  });
  const out = {};
  for (const k of ['content-type', 'content-range', 'content-location', 'location', 'preference-applied', 'range-unit', 'proxy-status'])
    if (res.headers.get(k)) out[k] = res.headers.get(k);
  return { status: res.status, headers: out, body: Buffer.from(await res.arrayBuffer()) };
}
