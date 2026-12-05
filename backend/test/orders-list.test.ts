// 訂單列表、取貨查詢與詳細（HERI-01、HERI-03）。門市範圍與電話遮罩（票 B）的測試在 orders-scope.test.ts。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { auth, day, insertOrder, setupHeri, type Heri } from './heri-helpers.js';
import { closeTestDb, createTestApp, resetTestDb, testDb } from './helpers.js';

let t: Heri;
let ids: Record<string, number>;
const app = createTestApp();

beforeEach(async () => {
  await resetTestDb();
  t = await setupHeri();
  ids = {
    // 本店接、本店取
    mainOwn: await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, customerPhone: '0900000101', pickupDate: day(1) }),
    // 分店接、分店取（已取消）
    branchCancelled: await insertOrder({
      pickupStoreId: t.branchStore,
      createdBy: t.clerkBranch.id,
      customerPhone: '0900000102',
      pickupDate: day(1),
      size: '8 吋',
      status: 'cancelled',
    }),
    // 分店接、本店取：兩家門市都看得到
    crossStore: await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkBranch.id, customerPhone: '0900000103', pickupDate: day(2) }),
    // 老闆（不屬於門市）接、分店取
    managerBranch: await insertOrder({
      pickupStoreId: t.branchStore,
      createdBy: t.manager.id,
      customerPhone: '0900000104',
      pickupDate: day(2),
      size: '8 吋',
      status: 'confirmed',
      discount: 80,
    }),
  };
});
afterAll(closeTestDb);

function list(user: { token: string }, query = '') {
  return request(app).get(`/api/orders${query}`).set(auth(user));
}

describe('GET /api/orders：訂單列表', () => {
  it('管理者：兩家門市都看得到、完整電話；張數與金額合計（不含已取消）；依取貨日排序', async () => {
    const res = await list(t.manager);
    expect(res.status).toBe(200);
    expect(res.body.orders.map((order: { id: number }) => order.id)).toEqual([
      ids.mainOwn,
      ids.branchCancelled,
      ids.crossStore,
      ids.managerBranch,
    ]);
    expect(res.body.orders.map((order: { customer_phone: string }) => order.customer_phone)).toEqual([
      '0900000101',
      '0900000102',
      '0900000103',
      '0900000104',
    ]);
    // 680 + 680 + (980 − 80)；已取消的 980 不算
    expect(res.body).toMatchObject({ count: 4, total_amount: 2260 });
  });

  it('篩選取貨日、門市、狀態；張數與合計跟著篩選', async () => {
    const byDate = await list(t.manager, `?date=${day(2)}`);
    expect(byDate.body.orders.map((order: { id: number }) => order.id)).toEqual([ids.crossStore, ids.managerBranch]);
    const byStore = await list(t.manager, `?store_id=${t.mainStore}`);
    expect(byStore.body).toMatchObject({ count: 2, total_amount: 1360 });
    const byStatus = await list(t.manager, '?status=cancelled');
    expect(byStatus.body).toMatchObject({ count: 1, total_amount: 0 });
  });

  it('AC-12：取貨查詢 q：電話末 3 碼、完整單號、單號的流水號都找得到；格式不對 400', async () => {
    const byPhone = await list(t.manager, '?q=103');
    expect(byPhone.body.orders.map((order: { id: number }) => order.id)).toEqual([ids.crossStore]);
    const { rows } = await testDb().query<{ order_no: string }>('SELECT order_no FROM orders WHERE id = $1', [ids.managerBranch]);
    const orderNo = rows[0]!.order_no;
    expect((await list(t.manager, `?q=${orderNo}`)).body.orders.map((order: { id: number }) => order.id)).toEqual([ids.managerBranch]);
    expect((await list(t.manager, `?q=${orderNo.toLowerCase()}`)).body.count).toBe(1);
    expect((await list(t.manager, '?q=999')).body).toMatchObject({ orders: [], count: 0 });
    expect((await list(t.manager, '?q=1')).status).toBe(400);
    expect((await list(t.manager, "?q=1' OR 1=1")).status).toBe(400);
  });

  it('篩選的值不對：400', async () => {
    expect((await list(t.manager, '?date=11/20')).body.message).toBe('日期的格式要像 2026-11-20');
    expect((await list(t.manager, '?store_id=abc')).body.message).toBe('門市的編號不對');
    expect((await list(t.manager, '?status=done')).status).toBe(400);
  });

  it('師傅呼叫列表回 403，沒有任何訂單資料', async () => {
    const res = await list(t.baker);
    expect(res.status).toBe(403);
    expect(res.body).toEqual({ error: 'forbidden', message: '沒有權限' });
  });

  it('沒有登入回 401', async () => {
    const res = await request(app).get('/api/orders');
    expect(res.status).toBe(401);
    expect(res.body).toEqual({ error: 'unauthorized', message: '請先登入' });
  });

  it('一次最多回 200 張，張數照樣算全部', async () => {
    await testDb().query(
      `INSERT INTO orders (order_no, pickup_store_id, customer_name, customer_phone, pickup_date, size, flavor, units, price, created_by)
       SELECT 'B-' || n, $1, '測試客人' || n, '0900000999', $2, '6 吋', '草莓', 1, 680, $3 FROM generate_series(1, 200) AS n`,
      [t.mainStore, day(9), t.clerkMain.id],
    );
    const res = await list(t.manager);
    expect(res.body.orders).toHaveLength(200);
    expect(res.body.count).toBe(204);
  });
});

describe('GET /api/orders/:id：訂單詳細', () => {
  it('正職門市人員看自己門市的訂單：完整電話與訂單紀錄', async () => {
    await testDb().query(
      `INSERT INTO order_logs (order_id, actor_id, action, to_status) VALUES ($1, $2, 'created', 'pending_deposit')`,
      [ids.crossStore, t.clerkBranch.id],
    );
    const res = await request(app).get(`/api/orders/${ids.crossStore}`).set(auth(t.clerkMain));
    expect(res.status).toBe(200);
    expect(res.body.order).toMatchObject({ id: ids.crossStore, customer_phone: '0900000103', pickup_store_name: '本店' });
    expect(res.body.order).not.toHaveProperty('created_by_store_id');
    expect(res.body.logs).toEqual([
      expect.objectContaining({ action: 'created', to_status: 'pending_deposit', actor_name: '測試門市分店' }),
    ]);
  });

  it('師傅打開訂單詳細回 403，沒有電話或任何訂單資料', async () => {
    const res = await request(app).get(`/api/orders/${ids.mainOwn}`).set(auth(t.baker));
    expect(res.status).toBe(403);
    expect(JSON.stringify(res.body)).not.toContain('0900');
  });

  it('管理者看得到所有門市的訂單', async () => {
    for (const id of Object.values(ids)) {
      expect((await request(app).get(`/api/orders/${id}`).set(auth(t.managerMain))).status).toBe(200);
    }
  });
});
