// 取消訂單（HERI-02）。驗收條件 AC-10。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { auth, day, insertOrder, logsOf, orderBody, setCapacity, setupHeri, type Heri } from './heri-helpers.js';
import { closeTestDb, createTestApp, resetTestDb, testDb } from './helpers.js';

let t: Heri;
const app = createTestApp();

beforeEach(async () => {
  await resetTestDb();
  t = await setupHeri();
});
afterAll(closeTestDb);

function cancel(user: { token: string }, id: number, body: Record<string, unknown> = { reason: '客人說不要了' }) {
  return request(app).post(`/api/orders/${id}/cancel`).set(auth(user)).send(body);
}

function capacity(date: string) {
  return request(app).get(`/api/capacity?date=${date}`).set(auth(t.manager));
}

async function statusOf(id: number): Promise<string> {
  const { rows } = await testDb().query<{ status: string }>('SELECT status FROM orders WHERE id = $1', [id]);
  return rows[0]!.status;
}

describe('POST /api/orders/:id/cancel：取消訂單', () => {
  it('AC-10：取消後那一天的份量釋放；紀錄寫原因與前後的狀態', async () => {
    const date = day(3);
    await setCapacity(date, 2);
    const first = await request(app).post('/api/orders').set(auth(t.clerkMain)).send(orderBody({ pickup_date: date, size: '8 吋' }));
    expect(first.status).toBe(201);
    expect((await capacity(date)).body).toMatchObject({ used_units: 2, remaining_units: 0 });

    const res = await cancel(t.managerMain, first.body.order.id, { reason: '客人改訂別天' });
    expect(res.status).toBe(200);
    expect(res.body.order.status).toBe('cancelled');
    expect(res.body.capacity).toMatchObject({ date, used_units: 0, remaining_units: 2 });
    expect((await logsOf(first.body.order.id)).at(-1)).toEqual({
      action: 'cancelled',
      from_status: 'pending_deposit',
      to_status: 'cancelled',
      note: '客人改訂別天',
      actor_id: t.managerMain.id,
    });
  });

  it('原因必填：不填回 400，狀態不變', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    for (const body of [{}, { reason: '' }, { reason: '  ' }]) {
      const res = await cancel(t.manager, id, body);
      expect(res.status).toBe(400);
      expect(res.body).toEqual({ error: 'invalid_input', message: '請填取消的原因' });
    }
    expect(await statusOf(id)).toBe('pending_deposit');
  });

  it('門市人員：自己門市的待付訂金可以取消；已成立的回 403', async () => {
    const pending = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    expect((await cancel(t.clerkMain, pending)).status).toBe(200);

    const confirmed = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'confirmed' });
    const res = await cancel(t.clerkMain, confirmed);
    expect(res.status).toBe(403);
    expect(res.body).toEqual({ error: 'forbidden', message: '門市人員只能取消待付訂金的訂單；已成立的訂單請找管理者取消' });
    expect(await statusOf(confirmed)).toBe('confirmed');
  });

  it('師傅不能取消（403）；沒有登入 401', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    expect((await cancel(t.baker, id)).status).toBe(403);
    expect((await request(app).post(`/api/orders/${id}/cancel`).send({ reason: 'x' })).status).toBe(401);
    expect(await statusOf(id)).toBe('pending_deposit');
  });

  it('管理者：已成立可以取消；可取貨、已取貨、已取消回 409（狀態機沒有這些轉換）', async () => {
    const confirmed = await insertOrder({ pickupStoreId: t.branchStore, createdBy: t.clerkBranch.id, status: 'confirmed' });
    const ok = await cancel(t.manager, confirmed);
    expect(ok.status).toBe(200);
    expect((await logsOf(confirmed)).at(-1)).toMatchObject({ from_status: 'confirmed', to_status: 'cancelled' });

    const cases: [string, string][] = [
      ['ready', '蛋糕已經做好（可取貨），不能取消；客人不來拿，請管理者另外處理'],
      ['picked_up', '客人已經取貨，不能取消'],
      ['cancelled', '這張訂單已經取消了，請重新整理'],
    ];
    for (const [status, message] of cases) {
      const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: status as 'ready' });
      const res = await cancel(t.manager, id);
      expect(res.status, status).toBe(409);
      expect(res.body.message).toBe(message);
      expect(await statusOf(id)).toBe(status);
    }
  });

  it('已取消的單改不回來：記錄訂金、免收訂金、取貨都 409', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    await cancel(t.manager, id);
    expect((await request(app).post(`/api/orders/${id}/deposit`).set(auth(t.manager)).send({ amount: 340 })).status).toBe(409);
    expect((await request(app).post(`/api/orders/${id}/waive-deposit`).set(auth(t.manager)).send({ reason: '熟客' })).status).toBe(409);
    expect((await request(app).post(`/api/orders/${id}/pickup`).set(auth(t.manager))).status).toBe(409);
    expect(await statusOf(id)).toBe('cancelled');
  });
});

describe('重複訂單用取消修正', () => {
  it('同一個請求連送兩次都 201 → 管理者取消較晚的那一張 → 明天的剩餘份量多 2 份、紀錄多一筆取消', async () => {
    const tomorrow = day(1);
    const body = orderBody({
      customer_name: '測試客人林小姐',
      pickup_date: tomorrow,
      size: '8 吋',
      flavor: '巧克力',
      cake_text: '生日快樂',
    });
    const first = await request(app).post('/api/orders').set(auth(t.clerkMain)).send(body);
    const second = await request(app).post('/api/orders').set(auth(t.clerkMain)).send(body);
    expect([first.status, second.status]).toEqual([201, 201]);
    const before = (await capacity(tomorrow)).body.remaining_units;

    const res = await cancel(t.manager, second.body.order.id, {
      reason: `重複建立（與 ${first.body.order.order_no} 相同），客人只訂一個，已電話確認`,
    });
    expect(res.status).toBe(200);
    expect((await capacity(tomorrow)).body.remaining_units).toBe(before + 2);
    expect((await logsOf(second.body.order.id)).map((log) => log.action)).toEqual(['created', 'cancelled']);
    expect(await statusOf(first.body.order.id)).toBe('pending_deposit');
  });
});
