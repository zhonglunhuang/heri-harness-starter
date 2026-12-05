// 建立訂單與產能（HERI-01、HERI-03）。驗收條件 AC-01、AC-13、AC-14。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { setLogSink } from '../src/logger.js';
import { auth, day, insertOrder, logsOf, nextDay, orderBody, orderCountIn, setCapacity, setupHeri, type Heri } from './heri-helpers.js';
import { captureLogs, closeTestDb, createTestApp, resetTestDb } from './helpers.js';

let t: Heri;
const app = createTestApp();

beforeEach(async () => {
  await resetTestDb();
  t = await setupHeri();
});
afterAll(closeTestDb);

function create(user: { token: string }, overrides: Record<string, unknown> = {}) {
  return request(app).post('/api/orders').set(auth(user)).send(orderBody(overrides));
}

describe('POST /api/orders：建立訂單', () => {
  it('AC-01：門市人員建立後天取貨的 6 吋：價格 680、1 份、待付訂金，紀錄多一筆建立', async () => {
    const res = await create(t.clerkMain);
    expect(res.status).toBe(201);
    expect(res.body.order).toMatchObject({
      order_no: expect.stringMatching(/^HR-\d{6}-001$/),
      status: 'pending_deposit',
      pickup_store_id: t.mainStore,
      pickup_store_name: '本店',
      customer_name: '測試客人甲',
      customer_phone: '0900000101',
      pickup_date: day(2),
      size: '6 吋',
      units: 1,
      price: 680,
      discount: 0,
      amount: 680,
      deposit_status: 'unpaid',
      deposit_amount: 0,
      cake_text: '生日快樂',
      allergy_note: '不要堅果',
      created_by: t.clerkMain.id,
    });
    expect(res.body.order).not.toHaveProperty('created_by_store_id');
    expect(res.body.capacity).toMatchObject({ date: day(2), used_units: 1 });
    expect(await logsOf(res.body.order.id)).toEqual([
      { action: 'created', from_status: null, to_status: 'pending_deposit', note: '', actor_id: t.clerkMain.id },
    ]);
  });

  it('單號是建立那天的台灣日期加當天的流水號', async () => {
    const first = await create(t.clerkMain);
    const second = await create(t.clerkBranch, { pickup_store_id: t.branchStore });
    const prefix = first.body.order.order_no.slice(0, 10);
    expect(second.body.order.order_no).toBe(`${prefix}002`);
  });

  it('價格與份量一律依尺寸帶入：送 price 98、units 1 也不採用', async () => {
    const res = await create(t.clerkMain, { size: '8 吋', price: 98, units: 1, status: 'picked_up' });
    expect(res.status).toBe(201);
    expect(res.body.order).toMatchObject({ size: '8 吋', price: 980, units: 2, status: 'pending_deposit' });
    const ten = await create(t.clerkMain, { size: '10 吋' });
    expect(ten.body.order).toMatchObject({ price: 1380, units: 2 });
  });

  it('今天取貨可以建立；電話的寫法（空白、括號、連字號）都存成數字', async () => {
    const res = await create(t.clerkMain, { pickup_date: day(0), customer_phone: '(02) 2345-6789' });
    expect(res.status).toBe(201);
    expect(res.body.order).toMatchObject({ pickup_date: day(0), customer_phone: '0223456789' });
  });

  it('AC-14：門市人員送折扣回 403，不建立；管理者可以給折扣', async () => {
    const clerk = await create(t.clerkMain, { discount: 100 });
    expect(clerk.status).toBe(403);
    expect(clerk.body).toEqual({ error: 'forbidden', message: '只有管理者可以給折扣' });
    expect(await orderCountIn()).toBe(0);
    expect((await create(t.clerkMain, { discount: 0 })).status).toBe(201);

    const manager = await create(t.managerMain, { size: '8 吋', discount: 100 });
    expect(manager.status).toBe(201);
    expect(manager.body.order).toMatchObject({ price: 980, discount: 100, amount: 880 });
    const tooMuch = await create(t.manager, { discount: 681 });
    expect(tooMuch.status).toBe(400);
    expect(tooMuch.body.message).toBe('折扣要是 0 到 680 元之間的整數');
  });

  it('師傅不能建立訂單（403）；沒有登入 401', async () => {
    const baker = await create(t.baker);
    expect(baker.status).toBe(403);
    expect(baker.body).toEqual({ error: 'forbidden', message: '沒有權限' });
    const anonymous = await request(app).post('/api/orders').send(orderBody());
    expect(anonymous.status).toBe(401);
    expect(await orderCountIn()).toBe(0);
  });

  it('沒有防重複送出：一模一樣的兩次請求都是 201，建立兩張（PRD「之後做」）', async () => {
    const body = orderBody({ customer_name: '測試客人林小姐', pickup_date: day(1), size: '8 吋', flavor: '巧克力' });
    const first = await request(app).post('/api/orders').set(auth(t.clerkMain)).send(body);
    const second = await request(app).post('/api/orders').set(auth(t.clerkMain)).send(body);
    expect([first.status, second.status]).toEqual([201, 201]);
    expect(first.body.order.id).not.toBe(second.body.order.id);
    expect(second.body.capacity.used_units).toBe(4);
  });

  it('Log 不記客人的姓名、電話與訂單內容（只記 order_id 與 user_id）', async () => {
    const lines = captureLogs();
    try {
      await create(t.clerkMain, { customer_name: '測試客人記錄檢查', customer_phone: '0900-123-456' });
    } finally {
      setLogSink(() => {});
    }
    const text = lines.join('\n');
    expect(text).toMatch(/order created order_id=\d+/);
    expect(text).toContain(`user_id=${t.clerkMain.id}`);
    for (const secret of ['0900123456', '0900-123-456', '測試客人記錄檢查', '生日快樂', '不要堅果']) {
      expect(text).not.toContain(secret);
    }
  });
});

describe('產能（PRD AC-13）', () => {
  it('AC-13：預設上限平日 12 份、週六日 18 份；已取貨也算、已取消不算', async () => {
    const weekday = nextDay('weekday');
    const weekend = nextDay('weekend');
    const capacity = (date: string) => request(app).get(`/api/capacity?date=${date}`).set(auth(t.baker));
    expect((await capacity(weekday)).body).toEqual({
      date: weekday,
      max_units: 12,
      used_units: 0,
      remaining_units: 12,
      is_default: true,
    });
    expect((await capacity(weekend)).body).toMatchObject({ max_units: 18, is_default: true });

    for (const status of ['pending_deposit', 'confirmed', 'ready', 'picked_up', 'cancelled'] as const) {
      await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, size: '8 吋', pickupDate: weekday, status });
    }
    expect((await capacity(weekday)).body).toMatchObject({ used_units: 8, remaining_units: 4 });
    await setCapacity(weekday, 9);
    expect((await capacity(weekday)).body).toMatchObject({ max_units: 9, remaining_units: 1, is_default: false });
  });

  it('GET /api/capacity：日期格式不對 400；沒有登入 401', async () => {
    const bad = await request(app).get('/api/capacity?date=2026-02-30').set(auth(t.clerkMain));
    expect(bad.status).toBe(400);
    expect(bad.body.message).toBe('日期的格式要像 2026-11-20');
    expect((await request(app).get(`/api/capacity?date=${day(1)}`)).status).toBe(401);
  });

  it('AC-13：管理者調整某一天的上限、改回預設；其他身分 403；值不對 400', async () => {
    const date = nextDay('weekday', 3);
    const put = (user: { token: string }, body: unknown) =>
      request(app).put(`/api/capacity/${date}`).set(auth(user)).send(body as object);
    const changed = await put(t.managerMain, { max_units: 20 });
    expect(changed.status).toBe(200);
    expect(changed.body).toMatchObject({ date, max_units: 20, is_default: false });
    const reset = await put(t.manager, { max_units: null });
    expect(reset.body).toMatchObject({ max_units: 12, is_default: true });
    for (const user of [t.clerkMain, t.partTimer, t.baker]) {
      expect((await put(user, { max_units: 30 })).status).toBe(403);
    }
    for (const body of [{ max_units: -1 }, { max_units: 1.5 }, { max_units: '20' }, {}]) {
      expect((await put(t.manager, body)).status).toBe(400);
    }
    expect((await request(app).put('/api/capacity/2026-13-01').set(auth(t.manager)).send({ max_units: 1 })).status).toBe(400);
  });
});
