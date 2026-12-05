// 訂金與免訂金（HERI-02）。驗收條件 AC-08、AC-09。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { auth, insertOrder, logsOf, setupHeri, type Heri } from './heri-helpers.js';
import { closeTestDb, createTestApp, resetTestDb, testDb } from './helpers.js';

let t: Heri;
const app = createTestApp();

beforeEach(async () => {
  await resetTestDb();
  t = await setupHeri();
});
afterAll(closeTestDb);

function deposit(user: { token: string }, id: number, body: Record<string, unknown>) {
  return request(app).post(`/api/orders/${id}/deposit`).set(auth(user)).send(body);
}

function waive(user: { token: string }, id: number, body: Record<string, unknown>) {
  return request(app).post(`/api/orders/${id}/waive-deposit`).set(auth(user)).send(body);
}

async function state(id: number) {
  const { rows } = await testDb().query(
    'SELECT status, deposit_status, deposit_amount, deposit_note FROM orders WHERE id = $1',
    [id],
  );
  return rows[0];
}

describe('POST /api/orders/:id/deposit：記錄訂金', () => {
  it('AC-08：門市人員對 680 元的待付訂金單記錄 340 元：已成立，紀錄寫下誰、收了多少', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    const res = await deposit(t.clerkMain, id, { amount: 340 });
    expect(res.status).toBe(200);
    expect(res.body.order).toMatchObject({ status: 'confirmed', deposit_status: 'paid', deposit_amount: 340 });
    expect(await logsOf(id)).toEqual([
      {
        action: 'deposit_paid',
        from_status: 'pending_deposit',
        to_status: 'confirmed',
        note: '收到訂金 340 元',
        actor_id: t.clerkMain.id,
      },
    ]);
  });

  it('至少付應收金額的一半（無條件進位）、最多應收金額；有折扣時照折扣後的金額算', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, size: '8 吋', discount: 81 });
    // 應收 980 − 81 = 899，一半是 449.5 → 450
    for (const amount of [449, 900, 450.5, '450', undefined]) {
      const res = await deposit(t.manager, id, { amount });
      expect(res.status, String(amount)).toBe(400);
      expect(res.body.message).toBe('訂金要是 450 到 899 元之間的整數（至少付應收金額的一半）');
    }
    expect(await state(id)).toMatchObject({ status: 'pending_deposit', deposit_status: 'unpaid', deposit_amount: 0 });
    expect((await deposit(t.manager, id, { amount: 899 })).status).toBe(200);
  });

  it('已成立的單再記錄訂金：409，金額不變', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'confirmed' });
    const res = await deposit(t.clerkMain, id, { amount: 340 });
    expect(res.status).toBe(409);
    expect(res.body).toEqual({
      error: 'invalid_status',
      message: '這張訂單已經是「已成立」，只有待付訂金的訂單能處理訂金，請重新整理',
    });
    expect(await logsOf(id)).toEqual([]);
  });

  it('師傅記錄訂金：403，不改', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    expect((await deposit(t.baker, id, { amount: 340 })).status).toBe(403);
    expect(await state(id)).toMatchObject({ status: 'pending_deposit', deposit_status: 'unpaid' });
  });

  it('同時按兩次記錄訂金：只有一次成功，另一次 409', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    const results = await Promise.all([deposit(t.clerkMain, id, { amount: 340 }), deposit(t.manager, id, { amount: 680 })]);
    expect(results.map((res) => res.status).sort()).toEqual([200, 409]);
    expect((await logsOf(id)).filter((log) => log.action === 'deposit_paid')).toHaveLength(1);
  });
});

describe('POST /api/orders/:id/waive-deposit：免收訂金', () => {
  it('AC-09：不填原因被要求填、狀態不變；填了原因才變成已成立，紀錄寫原因', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    for (const body of [{}, { reason: '   ' }]) {
      const res = await waive(t.managerMain, id, body);
      expect(res.status).toBe(400);
      expect(res.body).toEqual({ error: 'invalid_input', message: '請填免收訂金的原因' });
    }
    expect(await state(id)).toMatchObject({ status: 'pending_deposit', deposit_status: 'unpaid' });

    const res = await waive(t.managerMain, id, { reason: '熟客，取貨再付' });
    expect(res.status).toBe(200);
    expect(res.body.order).toMatchObject({
      status: 'confirmed',
      deposit_status: 'waived',
      deposit_amount: 0,
      deposit_note: '熟客，取貨再付',
    });
    expect(await logsOf(id)).toEqual([
      {
        action: 'deposit_waived',
        from_status: 'pending_deposit',
        to_status: 'confirmed',
        note: '熟客，取貨再付',
        actor_id: t.managerMain.id,
      },
    ]);
  });

  it('AC-09：門市人員、師傅呼叫免收訂金：403，狀態不變', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    for (const user of [t.clerkMain, t.baker]) {
      const res = await waive(user, id, { reason: '熟客' });
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ error: 'forbidden', message: '沒有權限' });
    }
    expect(await state(id)).toMatchObject({ status: 'pending_deposit', deposit_status: 'unpaid' });
  });

  it('不是待付訂金的單：409', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'cancelled' });
    expect((await waive(t.manager, id, { reason: '熟客' })).status).toBe(409);
  });
});
