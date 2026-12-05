// 廚房製作清單與製作完成（HERI-03）。驗收條件 AC-11。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { auth, day, insertOrder, logsOf, setupHeri, type Heri } from './heri-helpers.js';
import { closeTestDb, createTestApp, resetTestDb, testDb } from './helpers.js';

let t: Heri;
const app = createTestApp();

beforeEach(async () => {
  await resetTestDb();
  t = await setupHeri();
});
afterAll(closeTestDb);

const kitchen = (user: { token: string }, date: string) => request(app).get(`/api/kitchen?date=${date}`).set(auth(user));
const ready = (user: { token: string }, id: number) => request(app).post(`/api/kitchen/${id}/ready`).set(auth(user));

describe('GET /api/kitchen：製作清單', () => {
  it('AC-11：師傅看得到明天兩家門市已成立、可取貨的單：寫字、過敏備註；沒有電話；待付訂金、已取消不列', async () => {
    const tomorrow = day(1);
    const main = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'confirmed', pickupDate: tomorrow });
    await testDb().query(`UPDATE orders SET cake_text = '生日快樂', allergy_note = '不要堅果' WHERE id = $1`, [main]);
    const branch = await insertOrder({ pickupStoreId: t.branchStore, createdBy: t.clerkBranch.id, status: 'ready', pickupDate: tomorrow, size: '8 吋' });
    await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'pending_deposit', pickupDate: tomorrow });
    await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'cancelled', pickupDate: tomorrow });
    await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'confirmed', pickupDate: day(2) });

    const res = await kitchen(t.baker, tomorrow);
    expect(res.status).toBe(200);
    expect(res.body.items.map((item: { id: number }) => item.id)).toEqual([main, branch]);
    expect(res.body.items[0]).toMatchObject({ pickup_store_name: '本店', cake_text: '生日快樂', allergy_note: '不要堅果', status: 'confirmed' });
    expect(res.body.units).toBe(3);
    expect(JSON.stringify(res.body)).not.toMatch(/customer_phone|0900/);
    expect((await kitchen(t.manager, tomorrow)).status).toBe(200);
  });

  it('門市人員（正職、兼職）403；沒有登入 401；日期不對 400', async () => {
    expect((await kitchen(t.clerkMain, day(1))).status).toBe(403);
    expect((await kitchen(t.partTimer, day(1))).status).toBe(403);
    expect((await request(app).get(`/api/kitchen?date=${day(1)}`)).status).toBe(401);
    expect((await kitchen(t.baker, '11/20')).status).toBe(400);
  });
});

describe('POST /api/kitchen/:id/ready：製作完成', () => {
  it('AC-11：已成立 → 可取貨，紀錄多一筆；其他狀態 409；門市人員 403；不存在 404', async () => {
    const id = await insertOrder({ pickupStoreId: t.branchStore, createdBy: t.clerkBranch.id, status: 'confirmed' });
    const res = await ready(t.baker, id);
    expect(res.status).toBe(200);
    expect((await logsOf(id)).at(-1)).toMatchObject({ action: 'ready', from_status: 'confirmed', to_status: 'ready', actor_id: t.baker.id });
    expect((await ready(t.baker, id)).status).toBe(409);

    const pending = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id });
    const blocked = await ready(t.baker, pending);
    expect(blocked.status).toBe(409);
    expect(blocked.body.message).toBe('這張訂單是「待付訂金」，只有已成立的訂單能標記製作完成');
    const confirmed = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'confirmed' });
    expect((await ready(t.clerkMain, confirmed)).status).toBe(403);
    expect((await ready(t.baker, 999999)).status).toBe(404);
    expect((await ready(t.baker, 'abc' as unknown as number)).status).toBe(404);
  });
});
