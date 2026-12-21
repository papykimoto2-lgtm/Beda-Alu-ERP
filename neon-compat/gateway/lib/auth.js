// Sous-ensemble GoTrue : mot de passe, sessions, refresh, utilisateur, signup initial, opérations admin.
import { randomBytes, randomUUID } from 'node:crypto';
import { q, one } from './db.js';
import { sign, sessionTtl } from './jwt.js';

export class AuthError extends Error {
  constructor(status, code, msg) { super(msg); this.status = status; this.code = code; }
}
export const publicUser = (u) => ({
  id: u.id, aud: 'authenticated', role: u.role || 'authenticated', email: u.email,
  email_confirmed_at: u.email_confirmed_at, phone: '', confirmed_at: u.email_confirmed_at,
  last_sign_in_at: u.last_sign_in_at, app_metadata: u.raw_app_meta_data || {}, user_metadata: u.raw_user_meta_data || {},
  identities: [], created_at: u.created_at, updated_at: u.updated_at,
});
const estBanni = (u) => u.banned_until && new Date(u.banned_until) > new Date();

export async function creerSession(user, sessionId = null) {
  const sid = sessionId || (await one('insert into auth.sessions(user_id) values ($1) returning id', [user.id])).id;
  const refresh = randomBytes(24).toString('base64url');
  await q('insert into auth.refresh_tokens(token,user_id,session_id) values ($1,$2,$3)', [refresh, user.id, sid]);
  const ttl = sessionTtl();
  const access = await sign({
    aud: 'authenticated', sub: user.id, role: 'authenticated', email: user.email, session_id: sid,
    app_metadata: user.raw_app_meta_data || {}, user_metadata: user.raw_user_meta_data || {},
  }, ttl);
  return { access_token: access, token_type: 'bearer', expires_in: ttl, expires_at: Math.floor(Date.now() / 1000) + ttl, refresh_token: refresh, user: publicUser(user) };
}

// Démo à durée limitée : DEMO_EXPIRES_AT (ISO 8601). Passé cette date, plus de connexion ni de refresh.
const verifierDemo = () => {
  const d = process.env.DEMO_EXPIRES_AT;
  if (d && Date.now() > Date.parse(d)) throw new AuthError(403, 'demo_expired', 'La période de démonstration est terminée. Contactez Sanix Africa.');
};

export async function connexionMotDePasse(email, password) {
  verifierDemo();
  const u = await one(
    `select * from auth.users where lower(email)=lower($1) and encrypted_password = extensions.crypt($2, encrypted_password)`,
    [String(email || '').trim(), String(password || '')]);
  if (!u) throw new AuthError(400, 'invalid_credentials', 'Invalid login credentials');
  if (estBanni(u)) throw new AuthError(400, 'user_banned', 'User is banned');
  if (!u.email_confirmed_at) throw new AuthError(400, 'email_not_confirmed', 'Email not confirmed');
  await q('update auth.users set last_sign_in_at=now() where id=$1', [u.id]);
  return creerSession({ ...u, last_sign_in_at: new Date().toISOString() });
}

export async function rafraichir(refreshToken) {
  verifierDemo();
  const r = await one(
    `select t.user_id, t.session_id, t.revoked, t.created_at from auth.refresh_tokens t where t.token=$1`, [String(refreshToken || '')]);
  if (!r || r.revoked || Date.now() - new Date(r.created_at).getTime() > 30 * 86400e3)
    throw new AuthError(400, 'refresh_token_not_found', 'Invalid Refresh Token: Refresh Token Not Found');
  const u = await one('select * from auth.users where id=$1', [r.user_id]);
  if (!u || estBanni(u)) throw new AuthError(400, 'user_banned', 'User is banned');
  // Jeton de rafraîchissement réutilisable pendant 30 j (pas de rotation : évite les courses multi-onglets)
  const s = await creerSession(u, r.session_id);
  await q('delete from auth.refresh_tokens where token=$1', [refreshToken]);
  return s;
}

export const utilisateur = (id) => one('select * from auth.users where id=$1', [id]);

export async function deconnecter(userId, sessionId, scope = 'global') {
  if (scope === 'local' && sessionId) await q('delete from auth.sessions where id=$1', [sessionId]);
  else if (scope === 'others') await q('delete from auth.sessions where user_id=$1 and id<>$2', [userId, sessionId]);
  else await q('delete from auth.sessions where user_id=$1', [userId]);
}

// appMeta : raw_app_meta_data (non modifiable par l'utilisateur) — porte tenant_id (voir sql/multitenant)
export async function creerUtilisateur({ email, password, emailConfirm = true, meta = {}, appMeta = {} }) {
  email = String(email || '').trim().toLowerCase();
  if (await one('select 1 from auth.users where lower(email)=$1', [email])) throw new AuthError(422, 'email_exists', 'User already registered');
  return one(
    `insert into auth.users(email, encrypted_password, email_confirmed_at, raw_user_meta_data, raw_app_meta_data)
     values ($1, extensions.crypt($2, extensions.gen_salt('bf')), ${emailConfirm ? 'now()' : 'null'}, $3::jsonb, '{"provider":"email","providers":["email"]}'::jsonb || $4::jsonb) returning *`,
    [email, password, JSON.stringify(meta), JSON.stringify(appMeta)]);
}

export async function majUtilisateur(id, { email, password, meta, banni }) {
  const sets = ['updated_at=now()']; const p = [id];
  if (email !== undefined) {
    const e = String(email).trim().toLowerCase();
    if (await one('select 1 from auth.users where lower(email)=$1 and id<>$2', [e, id])) throw new AuthError(422, 'email_exists', 'User already registered');
    p.push(e); sets.push(`email=$${p.length}`);
  }
  if (password !== undefined) { p.push(password); sets.push(`encrypted_password=extensions.crypt($${p.length}, extensions.gen_salt('bf'))`); }
  if (meta !== undefined) { p.push(JSON.stringify(meta)); sets.push(`raw_user_meta_data=raw_user_meta_data || $${p.length}::jsonb`); }
  if (banni !== undefined) sets.push(banni ? `banned_until=now() + interval '100 years'` : 'banned_until=null');
  const u = await one(`update auth.users set ${sets.join(',')} where id=$1 returning *`, p);
  if (!u) throw new AuthError(404, 'user_not_found', 'User not found');
  if (password !== undefined || banni) await q('delete from auth.sessions where user_id=$1', [id]);
  return u;
}
export const supprimerUtilisateur = (id) => q('delete from auth.users where id=$1', [id]);

export const politiqueMdp = (p) => {
  if (p.length < 8) return 'Le mot de passe doit contenir au moins 8 caractères.';
  if (!/[A-Z]/.test(p)) return 'Le mot de passe doit contenir au moins une majuscule.';
  if (!/[0-9]/.test(p)) return 'Le mot de passe doit contenir au moins un chiffre.';
  if (!/[^A-Za-z0-9]/.test(p)) return 'Le mot de passe doit contenir au moins un caractère spécial.';
  return null;
};

// Inscription : uniquement pour le tout premier compte (administrateur). Ensuite : comptes créés par l'admin.
export async function inscription({ email, password, data }) {
  const n = (await one('select count(*)::int n from auth.users')).n;
  if (n > 0) throw new AuthError(422, 'signup_disabled', 'Signups not allowed for this instance');
  const err = politiqueMdp(String(password || '')); if (err) throw new AuthError(422, 'weak_password', err);
  const u = await creerUtilisateur({ email, password, meta: data || {} });
  return creerSession(u);
}
export { randomUUID };
