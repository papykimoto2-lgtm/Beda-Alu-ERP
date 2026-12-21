// Portage des 3 Edge Functions Supabase (connexion, gestion-utilisateurs, fne-proxy) en SQL direct (rôle propriétaire).
import { q, one } from './db.js';
import * as A from './auth.js';

const ok = (body, status = 200) => ({ status, body });
const MAX_ECHECS = 5;
const MSG_GENERIQUE = 'Identifiant ou mot de passe incorrect.';
const LOGIN_RE = /^[a-z0-9][a-z0-9._-]{2,29}$/;
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const DOMAINE_INTERNE = 'comptes.aluexpert.local';

// Multi-tenant (sql/multitenant) : la passerelle se connecte en propriétaire (la RLS ne s'applique pas),
// elle doit donc elle-même confiner chaque action au tenant de l'appelant.
// Sans migration multi-tenant (colonne absente) : comportement historique, aucun filtre.
let _mt;
const multiTenant = async () => (_mt ??= !!(await one(
  `select 1 from information_schema.columns where table_schema='public' and table_name='profiles' and column_name='tenant_id'`)));

export async function connexion(body, ctx) {
  const saisi = String(body.identifiant || '').trim().toLowerCase().slice(0, 120);
  const mdp = String(body.mot_de_passe || '');
  if (!saisi || !mdp) return ok({ ok: false, message: 'Identifiant et mot de passe requis.' }, 400);
  const { ip, ua } = ctx;
  const col = saisi.includes('@') ? 'email' : 'login';
  const profil = await one(`select id, login, actif, must_change from profiles where lower(${col})=$1`, [saisi]);
  const cle = (profil?.login || saisi).toLowerCase();
  const journal = (succes, detail, uid = null) =>
    q('insert into logs_connexion(login_saisi,user_id,succes,detail,ip,user_agent) values ($1,$2,$3,$4,$5,$6)', [cle, uid, succes, detail, ip, ua]);

  const recents = await q(
    `select succes from logs_connexion where login_saisi=$1 and created_at >= now() - interval '24 hours' order by created_at desc limit $2`, [cle, MAX_ECHECS + 1]);
  let echecs = 0; for (const l of recents) { if (l.succes) break; echecs++; }
  if (echecs >= MAX_ECHECS) {
    await journal(false, 'Refusé : compte bloqué (trop de tentatives)', profil?.id || null);
    return ok({ ok: false, bloque: true, message: '🔒 Compte bloqué après trop de tentatives. Réessayez dans 24 h ou demandez à un administrateur de réinitialiser votre mot de passe.' }, 429);
  }
  let email = saisi.includes('@') ? saisi : null;
  if (profil) email = (await A.utilisateur(profil.id))?.email || email;
  const restantes = () => Math.max(0, MAX_ECHECS - echecs - 1);
  if (!email) { await journal(false, 'Identifiant inconnu'); return ok({ ok: false, message: MSG_GENERIQUE, tentatives_restantes: restantes() }, 401); }

  let session;
  try { session = await A.connexionMotDePasse(email, mdp); }
  catch (e) {
    const banni = e.code === 'user_banned';
    await journal(false, banni ? 'Refusé : compte désactivé' : 'Mot de passe incorrect', profil?.id || null);
    if (banni) return ok({ ok: false, message: '⛔ Ce compte est désactivé. Contactez un administrateur.' }, 403);
    return ok({ ok: false, message: MSG_GENERIQUE, tentatives_restantes: restantes() }, 401);
  }
  const uid = session.user.id;
  const p = await one('select actif, must_change from profiles where id=$1', [uid]);
  if (p && p.actif === false) {
    await A.deconnecter(uid, null, 'global');
    await journal(false, 'Refusé : compte désactivé', uid);
    return ok({ ok: false, message: '⛔ Ce compte est désactivé. Contactez un administrateur.' }, 403);
  }
  await q('update profiles set derniere_connexion=now() where id=$1', [uid]);
  await journal(true, p?.must_change ? 'Connexion — changement de mot de passe requis' : 'Connexion réussie', uid);
  return ok({ ok: true, must_change: !!p?.must_change, session: { access_token: session.access_token, refresh_token: session.refresh_token } });
}

export async function gestionUtilisateurs(b, ctx) {
  const appelant = ctx.user; if (!appelant) return ok({ ok: false, message: 'Non authentifié' }, 401);
  const action = String(b.action || '');
  const mt = await multiTenant();
  const moi = await one(`select p.role_id, p.actif, p.must_change, ${mt ? 'p.tenant_id' : 'null::uuid as tenant_id'}, r.code from profiles p left join roles r on r.id=p.role_id where p.id=$1`, [appelant.id]);
  if (mt) {   // tenant suspendu/expiré ou compte sans tenant : plus aucune gestion de comptes
    const t = moi?.tenant_id && await one('select 1 from tenants where id=$1 and actif and (expire_le is null or expire_le >= current_date)', [moi.tenant_id]);
    if (!t) return ok({ ok: false, message: '🔒 Abonnement inactif ou expiré.' }, 403);
  }
  const perm = await one(`select peut_creer, peut_modifier from role_permissions where role_id=$1 and module_code='Utilisateurs'`,
    [moi?.role_id || '00000000-0000-0000-0000-000000000000']);
  const estAdmin = moi?.code === 'admin';
  const droit = action === 'creer' ? (estAdmin || perm?.peut_creer) : (estAdmin || perm?.peut_modifier);
  if (!moi?.actif || moi?.must_change || !droit) return ok({ ok: false, message: '🔒 Action réservée aux administrateurs des utilisateurs.' }, 403);

  const roleValide = async (id) => {
    const r = await one('select id, code from roles where id=$1', [id]).catch(() => null);
    if (!r) return 'Rôle inconnu.';
    if (r.code === 'admin' && !estAdmin) return 'Seul un administrateur peut attribuer le rôle Administrateur.';
    return null;
  };
  const loginLibre = async (login, sauf) =>
    !(await one('select 1 from profiles where lower(login)=lower($1) and ($2::uuid is null or id<>$2)', [login, sauf || null]));
  const dejaEmail = (e) => /already|registered|exists/i.test(e.message) ? 'Cet e-mail est déjà utilisé par un autre compte.' : e.message;

  try {
    if (action === 'creer') {
      const login = String(b.login || '').trim().toLowerCase(), nom = String(b.nom_complet || '').trim();
      const email = String(b.email || '').trim().toLowerCase(), mdp = String(b.mot_de_passe || '');
      if (!LOGIN_RE.test(login)) return ok({ ok: false, message: 'Identifiant invalide : 3 à 30 caractères, lettres minuscules, chiffres, point, tiret.' }, 400);
      if (!nom) return ok({ ok: false, message: 'Le nom est obligatoire.' }, 400);
      if (email && !EMAIL_RE.test(email)) return ok({ ok: false, message: 'E-mail invalide.' }, 400);
      const e1 = A.politiqueMdp(mdp); if (e1) return ok({ ok: false, message: e1 }, 400);
      const e2 = await roleValide(String(b.role_id || '')); if (e2) return ok({ ok: false, message: e2 }, 400);
      if (!(await loginLibre(login))) return ok({ ok: false, message: 'Cet identifiant est déjà utilisé.' }, 409);
      let cree;
      try { cree = await A.creerUtilisateur({ email: email || `${login}@${DOMAINE_INTERNE}`, password: mdp, meta: { nom_complet: nom }, appMeta: mt ? { tenant_id: moi.tenant_id } : {} }); }
      catch (e) { return ok({ ok: false, message: dejaEmail(e) }, 400); }
      try {
        await q(`update profiles set login=$2, nom_complet=$3, email=$4, telephone=$5, role_id=$6, must_change=true, actif=true, cree_par=$7 where id=$1`,
          [cree.id, login, nom, email || null, String(b.telephone || '').trim() || null, b.role_id, appelant.id]);
      } catch (e) { await A.supprimerUtilisateur(cree.id); return ok({ ok: false, message: e.message }, 400); }
      return ok({ ok: true, id: cree.id });
    }

    const cible = String(b.user_id || '');
    const prof = await one(`select id, login from profiles where id=$1${mt ? ' and tenant_id=$2' : ''}`, mt ? [cible, moi.tenant_id] : [cible]).catch(() => null);
    if (!prof) return ok({ ok: false, message: 'Utilisateur introuvable.' }, 404);

    if (action === 'modifier') {
      const maj = {};
      if (b.nom_complet !== undefined) { const n = String(b.nom_complet).trim(); if (!n) return ok({ ok: false, message: 'Le nom est obligatoire.' }, 400); maj.nom_complet = n; }
      if (b.telephone !== undefined) maj.telephone = String(b.telephone || '').trim() || null;
      if (b.login !== undefined) {
        const l = String(b.login).trim().toLowerCase();
        if (!LOGIN_RE.test(l)) return ok({ ok: false, message: 'Identifiant invalide.' }, 400);
        if (!(await loginLibre(l, cible))) return ok({ ok: false, message: 'Cet identifiant est déjà utilisé.' }, 409);
        maj.login = l;
      }
      if (b.role_id !== undefined) { const e = await roleValide(String(b.role_id)); if (e) return ok({ ok: false, message: e }, 400); maj.role_id = b.role_id; }
      if (b.email !== undefined) {
        const e = String(b.email || '').trim().toLowerCase();
        if (e && !EMAIL_RE.test(e)) return ok({ ok: false, message: 'E-mail invalide.' }, 400);
        try { await A.majUtilisateur(cible, { email: e || `${maj.login || prof.login || cible}@${DOMAINE_INTERNE}` }); }
        catch (er) { return ok({ ok: false, message: dejaEmail(er) }, 400); }
        maj.email = e || null;
      }
      const cols = Object.keys(maj);
      if (cols.length) await q(`update profiles set ${cols.map((c, i) => `${c}=$${i + 2}`).join(',')} where id=$1`, [cible, ...cols.map((c) => maj[c])]);
      return ok({ ok: true });
    }
    if (action === 'reinitialiser_mdp') {
      const mdp = String(b.mot_de_passe || ''); const e1 = A.politiqueMdp(mdp); if (e1) return ok({ ok: false, message: e1 }, 400);
      await A.majUtilisateur(cible, { password: mdp });
      await q('update profiles set must_change=true where id=$1', [cible]);
      await q(`insert into logs_connexion(login_saisi,user_id,succes,detail) values ($1,$2,true,'Mot de passe réinitialisé par un administrateur')`, [String(prof.login || '').toLowerCase(), cible]);
      return ok({ ok: true });
    }
    if (action === 'definir_actif') {
      if (cible === appelant.id) return ok({ ok: false, message: 'Vous ne pouvez pas désactiver votre propre compte.' }, 400);
      const actif = !!b.actif;
      try { await q('update profiles set actif=$2 where id=$1', [cible, actif]); }   // refusé si dernier administrateur
      catch (e) { return ok({ ok: false, message: e.message }, 400); }
      try { await A.majUtilisateur(cible, { banni: !actif }); }
      catch (e) { await q('update profiles set actif=$2 where id=$1', [cible, !actif]); return ok({ ok: false, message: e.message }, 400); }
      return ok({ ok: true });
    }
    return ok({ ok: false, message: 'Action inconnue.' }, 400);
  } catch (e) { return ok({ ok: false, message: e?.message || String(e) }, 500); }
}

export async function fneProxy(body, ctx) {
  if (!ctx.user) return ok({ ok: false, message: 'Non authentifié' }, 401);
  const mtf = await multiTenant();
  const tid = mtf ? (await one('select tenant_id from profiles where id=$1', [ctx.user.id]))?.tenant_id : null;
  if (mtf && !tid) return ok({ ok: false, message: 'Compte sans entreprise' }, 403);
  const p = await one(`select fne_actif,fne_environnement,fne_url_test,fne_url_prod,fne_api_key from parametres ${mtf ? 'where tenant_id=$1 ' : ''}limit 1`, mtf ? [tid] : []).catch(() => null);
  if (!p) return ok({ ok: false, message: 'Paramètres FNE introuvables' }, 500);
  if (!p.fne_actif) return ok({ ok: false, inactif: true, message: 'Certification FNE désactivée dans les Paramètres' });
  const base = String((p.fne_environnement === 'production' ? p.fne_url_prod : p.fne_url_test) || '').trim().replace(/\/+$/, '').replace(/\/external\/invoices\/sign$/, '');
  if (!base || !p.fne_api_key) return ok({ ok: false, inactif: true, message: 'URL ou clé API FNE manquante' });
  let endpoint;
  if (body.action === 'sign' || body.action === 'ping') endpoint = `${base}/external/invoices/sign`;
  else if (body.action === 'refund') {
    if (!body.invoice_id || !/^[0-9a-zA-Z-]{8,64}$/.test(body.invoice_id)) return ok({ ok: false, message: 'Identifiant de facture FNE invalide' }, 400);
    endpoint = `${base}/external/invoices/${body.invoice_id}/refund`;
  } else return ok({ ok: false, message: 'Action inconnue' }, 400);
  try {
    const res = await fetch(endpoint, {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json', Authorization: `Bearer ${p.fne_api_key}` },
      body: JSON.stringify(body.action === 'ping' ? {} : body.payload ?? {}), signal: AbortSignal.timeout(25000),
    });
    const text = await res.text(); let data = text; try { data = JSON.parse(text); } catch { /* non JSON */ }
    return ok({ ok: res.ok, status: res.status, environnement: p.fne_environnement, data });
  } catch (e) { return ok({ ok: false, message: 'API FNE injoignable : ' + (e?.message || e) }, 502); }
}
export const FONCTIONS = { connexion, 'gestion-utilisateurs': gestionUtilisateurs, 'fne-proxy': fneProxy };
