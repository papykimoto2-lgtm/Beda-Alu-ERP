import { neon, Pool } from '@neondatabase/serverless';
import { must } from './env.js';
let _sql, _pool;
// Par défaut : SQL sur HTTP (serverless). DB_DRIVER=pool : WebSocket (tests locaux derrière un proxy).
export const q = async (text, params = []) => {
  if (process.env.DB_DRIVER === 'pool') { _pool ??= new Pool({ connectionString: must('DATABASE_URL') }); return (await _pool.query(text, params)).rows; }
  _sql ??= neon(must('DATABASE_URL'));
  return _sql.query(text, params);           // → tableau de lignes
};
export const one = async (text, params) => (await q(text, params))[0] ?? null;
