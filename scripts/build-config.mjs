// Génère config.js au déploiement depuis les variables d'environnement (une installation par client).
//   SUPABASE_URL        URL publique de l'API (Supabase, ou passerelle Neon)
//   SUPABASE_ANON_KEY   clé publique « anon » (publique par conception ; la sécurité repose sur la RLS)
//   CONFIG_STRICT=1     échoue si les variables sont absentes (à activer pour tout nouveau client)
// Sans variables et sans CONFIG_STRICT : conserve le config.js versionné (installation historique).
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const url = (process.env.SUPABASE_URL || '').trim().replace(/\/+$/, '');
const cle = (process.env.SUPABASE_ANON_KEY || '').trim();
const strict = /^(1|true|oui)$/i.test(process.env.CONFIG_STRICT || '');
const stop = (m) => { console.error('build-config : ' + m); process.exit(1); };

if (!url && !cle) {
  if (strict) stop('SUPABASE_URL et SUPABASE_ANON_KEY sont obligatoires (CONFIG_STRICT=1).');
  console.log('build-config : aucune variable, config.js versionné conservé.');
  process.exit(0);
}
if (!url || !cle) stop('définir SUPABASE_URL ET SUPABASE_ANON_KEY (une seule des deux est présente).');
if (!/^https:\/\/[^\s/]+(\/[^\s]*)?$/.test(url) || /VOTRE-PROJET/i.test(url)) stop('SUPABASE_URL invalide (https:// requis).');
if (!/^[\w-]+\.[\w-]+\.[\w-]+$/.test(cle)) stop('SUPABASE_ANON_KEY invalide (jeton JWT attendu).');
try {
  const p = JSON.parse(Buffer.from(cle.split('.')[1], 'base64url').toString());
  if (p.role !== 'anon') stop(`la clé fournie a le rôle « ${p.role} » : seule la clé publique « anon » est autorisée dans le navigateur.`);
} catch { stop('SUPABASE_ANON_KEY illisible.'); }

const sortie = fileURLToPath(new URL('../config.js', import.meta.url));
writeFileSync(sortie,
`/* Généré au déploiement par scripts/build-config.mjs — ne pas modifier. */
window.SB_CFG = ${JSON.stringify({ SUPABASE_URL: url, SUPABASE_ANON_KEY: cle }, null, 2)};
`);
console.log('build-config : config.js généré pour ' + new URL(url).host);
