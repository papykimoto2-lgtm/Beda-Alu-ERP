// Usage: DATABASE_URL=... node run-sql.mjs fichier.sql [...]  (WebSocket Neon, via proxy HTTPS si présent)
import { Pool, neonConfig } from '@neondatabase/serverless';
import ws from 'ws';
import { HttpsProxyAgent } from 'https-proxy-agent';
import { readFileSync } from 'node:fs';
const px = process.env.HTTPS_PROXY || process.env.https_proxy;
neonConfig.webSocketConstructor = px
  ? class extends ws { constructor(u, p) { super(u, p, { agent: new HttpsProxyAgent(px) }); } }
  : ws;
const pool = new Pool({ connectionString: process.env.DATABASE_URL });
for (const f of process.argv.slice(2)) {
  const t0 = Date.now();
  try { await pool.query(readFileSync(f, 'utf8')); console.log('OK', f, Date.now() - t0 + 'ms'); }
  catch (e) { console.error('ERREUR', f, e.message, e.position ? '@' + e.position : ''); process.exitCode = 1; if (!process.env.KEEP_GOING) break; }
}
await pool.end();
