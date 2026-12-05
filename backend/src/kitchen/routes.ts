// 廚房製作清單（PRD AC-11）：師傅與管理者用；門市人員 403。兩家門市的單都在，不回傳電話。
//
//   GET  /api/kitchen?date=2026-11-20   那一天已成立（要做）與可取貨（做好了）的單；待付訂金、已取消不列
//   POST /api/kitchen/:id/ready         製作完成：已成立 → 可取貨（其他狀態 409）
import { Router } from 'express';
import { getUser, requireRole } from '../auth/require-user.js';
import { httpError } from '../middleware/error-handler.js';
import { sqlOf } from '../orders/capacity.js';
import { insertLog, orderNotFound, parseOrderId } from '../orders/queries.js';
import { isDate, STATUS_LABELS, type OrderStatus } from '../orders/rules.js';

export interface KitchenItem {
  id: number;
  order_no: string;
  status: OrderStatus;
  pickup_store_name: string;
  customer_name: string;
  size: string;
  flavor: string;
  units: number;
  cake_text: string;
  allergy_note: string;
}

export function createKitchenRouter(): Router {
  const router = Router();

  router.get('/', requireRole('manager', 'baker'), async (req, res) => {
    const date = req.query.date;
    if (!isDate(date)) throw httpError(400, 'invalid_input', '日期的格式要像 2026-11-20');
    // 只選製作需要的欄位：沒有電話、金額
    const { rows } = await req.db.query<KitchenItem>(
      `SELECT o.id, o.order_no, o.status, s.name AS pickup_store_name, o.customer_name,
              o.size, o.flavor, o.units, o.cake_text, o.allergy_note
         FROM orders o JOIN stores s ON s.id = o.pickup_store_id
        WHERE o.pickup_date = $1 AND o.status IN ('confirmed', 'ready')
        ORDER BY o.pickup_store_id, o.order_no`,
      [date],
    );
    res.json({ date, items: rows, units: rows.reduce((sum, row) => sum + row.units, 0) });
  });

  router.post('/:id/ready', requireRole('manager', 'baker'), async (req, res) => {
    const user = getUser(req);
    const id = parseOrderId(req.params.id);
    if (id === undefined) throw orderNotFound();
    await req.db.tx(async (client) => {
      const sql = sqlOf(client);
      const { rows } = await sql.query<{ status: OrderStatus }>('SELECT status FROM orders WHERE id = $1 FOR UPDATE', [id]);
      const current = rows[0];
      if (!current) throw orderNotFound();
      if (current.status !== 'confirmed') {
        throw httpError(409, 'invalid_status', `這張訂單是「${STATUS_LABELS[current.status]}」，只有已成立的訂單能標記製作完成`);
      }
      await sql.query(`UPDATE orders SET status = 'ready', updated_at = now() WHERE id = $1`, [id]);
      await insertLog(sql, { orderId: id, actorId: user.id, action: 'ready', fromStatus: 'confirmed', toStatus: 'ready' });
    });
    req.log.info('order ready', { order_id: id });
    res.json({ id, status: 'ready' });
  });

  return router;
}
