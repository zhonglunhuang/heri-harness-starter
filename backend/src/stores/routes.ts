// 門市清單：GET /api/stores（登入就能看）→ {"stores":[{"id":1,"name":"本店"},{"id":2,"name":"分店"}]}
// 新增訂單選取貨門市、訂單列表篩選門市用。
import { Router } from 'express';
import { requireUser } from '../auth/require-user.js';

export function createStoresRouter(): Router {
  const router = Router();
  router.get('/', requireUser, async (req, res) => {
    const { rows } = await req.db.query<{ id: number; name: string }>('SELECT id, name FROM stores ORDER BY id');
    res.json({ stores: rows });
  });
  return router;
}
