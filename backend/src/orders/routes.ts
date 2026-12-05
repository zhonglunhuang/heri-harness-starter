// 訂單的 API（docs/PRD.md；權限一律在這裡檢查，不相信畫面送來的身分、門市、價格或狀態）。
//
//   GET   /api/orders        訂單列表；篩選 date、store_id、status、q（單號或電話末 3 碼）
//   GET   /api/orders/:id    訂單詳細與訂單紀錄
//   POST  /api/orders        建立訂單（管理者、門市人員）：價格與份量依尺寸帶入；折扣只有管理者能給
//   POST  /api/orders/:id/deposit         記錄收到訂金（至少一半）：待付訂金 → 已成立
//   POST  /api/orders/:id/waive-deposit   免收訂金（只有管理者，必填原因）：待付訂金 → 已成立
//   POST  /api/orders/:id/cancel          取消（必填原因）：管理者限待付訂金、已成立；門市人員限待付訂金。份量釋放
//   POST  /api/orders/:id/pickup          標記已取貨：可取貨 → 已取貨
// 師傅不能看訂單（只看製作清單 /api/kitchen），由 requireRole 擋下（403）。
// Log 只記 order_id 與 user_id（請求那一行），不記客人的姓名、電話與訂單內容。
import { Router } from 'express';
import { getUser, requireRole } from '../auth/require-user.js';
import { httpError } from '../middleware/error-handler.js';
import { capacityOf, sqlOf } from './capacity.js';
import * as input from './input.js';
import {
  findVisibleOrder,
  insertLog,
  isManager,
  loadOrder,
  ORDER_SELECT,
  presentOrder,
  type OrderRow,
} from './queries.js';
import { depositRange, isDate, isStatus, SIZES, STATUS_LABELS, type OrderStatus, type Size } from './rules.js';

/** 列表一次最多回幾張（篩選取貨日就不會超過）。 */
export const LIST_LIMIT = 200;

export function createOrdersRouter(): Router {
  const router = Router();

  router.get('/', requireRole('manager', 'clerk'), async (req, res) => {
    const user = getUser(req);
    const { date, store_id: storeFilter, status, q } = req.query;
    const conditions: string[] = [];
    const params: unknown[] = [];
    const add = (condition: (placeholder: string) => string, value: unknown) => {
      params.push(value);
      conditions.push(condition(`$${params.length}`));
    };
    if (date !== undefined && date !== '') {
      if (!isDate(date)) throw httpError(400, 'invalid_input', '日期的格式要像 2026-11-20');
      add((p) => `o.pickup_date = ${p}`, date);
    }
    if (storeFilter !== undefined && storeFilter !== '') {
      if (typeof storeFilter !== 'string' || !/^\d{1,9}$/.test(storeFilter)) {
        throw httpError(400, 'invalid_input', '門市的編號不對');
      }
      add((p) => `o.pickup_store_id = ${p}`, Number(storeFilter));
    }
    if (q !== undefined && q !== '') {
      // 取貨查詢：單號（完整或後半段，例如 HR-261119-003、003）或電話末 3 碼
      if (typeof q !== 'string' || !/^[A-Za-z0-9-]{3,20}$/.test(q.trim())) {
        throw httpError(400, 'invalid_input', '請輸入單號或電話末 3 碼');
      }
      const text = q.trim().toUpperCase();
      add((p) => `(o.order_no = ${p} OR o.order_no LIKE '%-' || ${p} OR (length(${p}) = 3 AND right(o.customer_phone, 3) = ${p}))`, text);
    }
    if (status !== undefined && status !== '') {
      if (!isStatus(status)) {
        throw httpError(400, 'invalid_input', '狀態只能是 pending_deposit、confirmed、ready、picked_up 或 cancelled');
      }
      add((p) => `o.status = ${p}`, status);
    }
    const where = conditions.length > 0 ? `WHERE ${conditions.join(' AND ')}` : '';

    const summary = await req.db.query<{ count: number; total_amount: number }>(
      `SELECT count(*)::int AS count,
              COALESCE(sum(o.price - o.discount) FILTER (WHERE o.status <> 'cancelled'), 0)::int AS total_amount
         FROM orders o JOIN users cu ON cu.id = o.created_by
       ${where}`,
      params,
    );
    const { rows } = await req.db.query<OrderRow>(
      `${ORDER_SELECT} ${where} ORDER BY o.pickup_date, o.created_at, o.id LIMIT ${LIST_LIMIT}`,
      params,
    );
    res.json({
      orders: rows.map((row) => presentOrder(row, user)),
      count: summary.rows[0]!.count,
      total_amount: summary.rows[0]!.total_amount,
    });
  });

  router.get('/:id', requireRole('manager', 'clerk'), async (req, res) => {
    const user = getUser(req);
    const order = await findVisibleOrder(req.db, user, req.params.id);
    const { rows: logs } = await req.db.query(
      `SELECT l.id, l.action, l.from_status, l.to_status, l.note, l.created_at, u.name AS actor_name
         FROM order_logs l JOIN users u ON u.id = l.actor_id
        WHERE l.order_id = $1
        ORDER BY l.created_at, l.id`,
      [order.id],
    );
    res.json({ order: presentOrder(order, user), logs });
  });

  router.post('/', requireRole('manager', 'clerk'), async (req, res) => {
    const user = getUser(req);
    const body = input.bodyOf(req.body);
    // 折扣只有管理者能給（AC-14）：門市人員送了折扣，整張不建立
    if (!isManager(user) && input.has(body, 'discount') && body.discount !== 0) {
      throw httpError(403, 'forbidden', '只有管理者可以給折扣');
    }
    // 欄位的檢查目前只有畫面（frontend/src/pages/NewOrder.tsx）在做，這裡照收
    const fields = {
      pickupStoreId: Number(body.pickup_store_id),
      customerName: String(body.customer_name ?? '').trim(),
      customerPhone: String(body.customer_phone ?? '').replace(/\D/g, ''),
      pickupDate: String(body.pickup_date ?? ''),
      size: body.size as Size,
      flavor: String(body.flavor ?? '').trim(),
      cakeText: String(body.cake_text ?? '').trim(),
      allergyNote: String(body.allergy_note ?? '').trim(),
    };
    // 價格與份量一律依尺寸帶入，不採用送來的 price、units
    const { price, units } = SIZES[fields.size];
    const discount = input.has(body, 'discount') ? input.discount(body, price) : 0;

    const created = await req.db.tx(async (client) => {
      const sql = sqlOf(client);

      // 單號：HR-建立那天的台灣日期-當天的流水號（取當天最大的號碼加 1）
      const { rows } = await sql.query<{ id: number }>(
        `WITH prefix AS (SELECT 'HR-' || to_char((now() AT TIME ZONE 'Asia/Taipei')::date, 'YYMMDD') || '-' AS value)
         INSERT INTO orders (order_no, pickup_store_id, customer_name, customer_phone, pickup_date, size, flavor, units,
                             cake_text, allergy_note, price, discount, created_by)
         SELECT prefix.value || lpad((COALESCE((SELECT max(substring(order_no FROM 11)::int) FROM orders
                                                 WHERE order_no LIKE prefix.value || '%'), 0) + 1)::text, 3, '0'),
                $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12
           FROM prefix
         RETURNING id`,
        [
          fields.pickupStoreId,
          fields.customerName,
          fields.customerPhone,
          fields.pickupDate,
          fields.size,
          fields.flavor,
          units,
          fields.cakeText,
          fields.allergyNote,
          price,
          discount,
          user.id,
        ],
      );
      const id = rows[0]!.id;
      await insertLog(sql, { orderId: id, actorId: user.id, action: 'created', toStatus: 'pending_deposit' });
      return { order: await loadOrder(sql, id), capacity: await capacityOf(sql, fields.pickupDate) };
    });

    req.log.info('order created', { order_id: created.order.id });
    res.status(201).json({ order: presentOrder(created.order, user), capacity: created.capacity });
  });

  router.post('/:id/deposit', requireRole('manager', 'clerk'), async (req, res) => {
    const user = getUser(req);
    const body = input.bodyOf(req.body);
    const order = await req.db.tx(async (client) => {
      const sql = sqlOf(client);
      // 門市人員只限自己門市的訂單（其他門市 404）；鎖住這一列，同時按的動作排隊
      const current = await findVisibleOrder(sql, user, req.params.id, { forUpdate: true });
      if (current.status !== 'pending_deposit') throw notPendingDeposit(current.status);
      const { min, max } = depositRange(current.amount);
      const amount = body.amount;
      if (typeof amount !== 'number' || !Number.isInteger(amount) || amount < min || amount > max) {
        throw httpError(400, 'invalid_input', `訂金要是 ${min} 到 ${max} 元之間的整數（至少付應收金額的一半）`);
      }
      await sql.query(
        `UPDATE orders SET deposit_amount = $2, deposit_status = 'paid', status = 'confirmed', updated_at = now() WHERE id = $1`,
        [current.id, amount],
      );
      await insertLog(sql, {
        orderId: current.id,
        actorId: user.id,
        action: 'deposit_paid',
        fromStatus: 'pending_deposit',
        toStatus: 'confirmed',
        note: `收到訂金 ${amount} 元`,
      });
      return loadOrder(sql, current.id);
    });
    res.json({ order: presentOrder(order, user) });
  });

  // 免收訂金：熟客取貨再付，店長以上決定、一定要寫原因（PRD AC-09）
  router.post('/:id/waive-deposit', requireRole('manager'), async (req, res) => {
    const user = getUser(req);
    const reason = input.reason(input.bodyOf(req.body), '免收訂金');
    const order = await req.db.tx(async (client) => {
      const sql = sqlOf(client);
      const current = await findVisibleOrder(sql, user, req.params.id, { forUpdate: true });
      if (current.status !== 'pending_deposit') throw notPendingDeposit(current.status);
      await sql.query(
        `UPDATE orders SET deposit_amount = 0, deposit_status = 'waived', deposit_note = $2, status = 'confirmed', updated_at = now()
          WHERE id = $1`,
        [current.id, reason],
      );
      await insertLog(sql, {
        orderId: current.id,
        actorId: user.id,
        action: 'deposit_waived',
        fromStatus: 'pending_deposit',
        toStatus: 'confirmed',
        note: reason,
      });
      return loadOrder(sql, current.id);
    });
    res.json({ order: presentOrder(order, user) });
  });

  // 取消：訂單不刪除，改成已取消並寫原因；已取消的單不算進那一天的產能（份量釋放）
  router.post('/:id/cancel', requireRole('manager', 'clerk'), async (req, res) => {
    const user = getUser(req);
    const reason = input.reason(input.bodyOf(req.body), '取消');
    const result = await req.db.tx(async (client) => {
      const sql = sqlOf(client);
      const current = await findVisibleOrder(sql, user, req.params.id, { forUpdate: true });
      if (!isManager(user) && current.status === 'confirmed') {
        throw httpError(403, 'forbidden', '門市人員只能取消待付訂金的訂單；已成立的訂單請找管理者取消');
      }
      if (current.status !== 'pending_deposit' && current.status !== 'confirmed') throw cannotCancel(current.status);
      await sql.query(`UPDATE orders SET status = 'cancelled', updated_at = now() WHERE id = $1`, [current.id]);
      await insertLog(sql, {
        orderId: current.id,
        actorId: user.id,
        action: 'cancelled',
        fromStatus: current.status,
        toStatus: 'cancelled',
        note: reason,
      });
      return { order: await loadOrder(sql, current.id), capacity: await capacityOf(sql, current.pickup_date) };
    });
    res.json({ order: presentOrder(result.order, user), capacity: result.capacity });
  });

  // 取貨：客人來拿，門市找到單、收尾款，標記已取貨（只限可取貨）
  router.post('/:id/pickup', requireRole('manager', 'clerk'), async (req, res) => {
    const user = getUser(req);
    const order = await req.db.tx(async (client) => {
      const sql = sqlOf(client);
      const current = await findVisibleOrder(sql, user, req.params.id, { forUpdate: true });
      if (current.status !== 'ready') {
        throw httpError(409, 'invalid_status', `這張訂單是「${STATUS_LABELS[current.status]}」，只有可取貨的訂單能標記已取貨`);
      }
      await sql.query(`UPDATE orders SET status = 'picked_up', updated_at = now() WHERE id = $1`, [current.id]);
      const balance = current.amount - current.deposit_amount;
      await insertLog(sql, {
        orderId: current.id,
        actorId: user.id,
        action: 'picked_up',
        fromStatus: 'ready',
        toStatus: 'picked_up',
        note: balance > 0 ? `收尾款 ${balance} 元` : '',
      });
      return loadOrder(sql, current.id);
    });
    res.json({ order: presentOrder(order, user) });
  });

  return router;
}

/** 狀態機沒有的取消（PRD 狀態機）：可取貨、已取貨、已取消。 */
function cannotCancel(status: OrderStatus) {
  const message =
    status === 'ready'
      ? '蛋糕已經做好（可取貨），不能取消；客人不來拿，請管理者另外處理'
      : status === 'picked_up'
        ? '客人已經取貨，不能取消'
        : '這張訂單已經取消了，請重新整理';
  return httpError(409, 'invalid_status', message);
}

/** 訂金只能在待付訂金時處理（重複按、或別人剛處理過）。 */
function notPendingDeposit(status: OrderStatus) {
  return httpError(409, 'invalid_status', `這張訂單已經是「${STATUS_LABELS[status]}」，只有待付訂金的訂單能處理訂金，請重新整理`);
}
