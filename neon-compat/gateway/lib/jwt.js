import { SignJWT, jwtVerify, importPKCS8, importJWK, exportJWK } from 'jose';
import { createPublicKey as nodePub } from 'node:crypto';
import { env, must } from './env.js';
const kid = () => env('JWT_KID', 'aluexpert-1');
let _priv, _jwk;
const priv = async () => (_priv ??= await importPKCS8(must('JWT_PRIVATE_KEY').replace(/\\n/g, '\n'), 'ES256'));
export const jwks = async () => {
  if (!_jwk) {
    const pub = nodePub(must('JWT_PRIVATE_KEY').replace(/\\n/g, '\n'));
    _jwk = { ...(await exportJWK(pub)), kid: kid(), alg: 'ES256', use: 'sig' };
  }
  return { keys: [_jwk] };
};
export const sign = async (claims, ttlSeconds) => new SignJWT(claims)
  .setProtectedHeader({ alg: 'ES256', kid: kid(), typ: 'JWT' })
  .setIssuedAt().setExpirationTime(`${ttlSeconds}s`).sign(await priv());
export const verify = async (token) => {
  const { keys } = await jwks();
  const pub = await importJWK(keys[0], 'ES256');
  return (await jwtVerify(token, pub, { audience: undefined })).payload;
};
export const sessionTtl = () => Math.round(Number(env('SESSION_HOURS', '1')) * 3600);
