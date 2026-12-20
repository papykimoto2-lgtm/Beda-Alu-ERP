// Génère la paire ES256 de la passerelle et la clé publique « anon » pour config.js.
// Usage: node scripts/gen-keys.mjs  → imprime JWT_PRIVATE_KEY (à mettre dans Vercel, jamais dans git) et ANON_KEY.
import { generateKeyPair, exportPKCS8, SignJWT } from 'jose';
const { privateKey } = await generateKeyPair('ES256', { extractable: true });
const pem = await exportPKCS8(privateKey);
const anon = await new SignJWT({ role: 'anon', iss: 'aluexpert-neon' })
  .setProtectedHeader({ alg: 'ES256', kid: 'aluexpert-1', typ: 'JWT' }).setIssuedAt().setExpirationTime('20y').sign(privateKey);
console.log('JWT_PRIVATE_KEY=\n' + pem + '\nANON_KEY=' + anon);
