// 取貨（HERI-03）。驗收條件 AC-12（找單的 q 篩選在 orders-list.test.ts）。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { auth, insertOrder, logsOf, setupHeri, type Heri } from './heri-helpers.js';
import { closeTestDb, createTestApp, resetTestDb } from './helpers.js';

let t: Heri;
const app = createTestApp();

beforeEach(async () => {
  await resetTestDb();
  t = await setupHeri();
});
afterAll(closeTestDb);

const pickup = (user: { token: string }, id: number) => request(app).post(`/api/orders/${id}/pickup`).set(auth(user));

describe('POST /api/orders/:id/pickup：標記已取貨', () => {
  it('AC-12：可取貨 → 已取貨，紀錄寫收了多少尾款', async () => {
    const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'ready', size: '8 吋' });
    const res = await pickup(t.clerkMain, id);
    expect(res.status).toBe(200);
    expect(res.body.order.status).toBe('picked_up');
    expect((await logsOf(id)).at(-1)).toMatchObject({
      action: 'picked_up',
      from_status: 'ready',
      to_status: 'picked_up',
      note: '收尾款 490 元',
      actor_id: t.clerkMain.id,
    });
  });

  it('不是可取貨的單：409，狀態不變；師傅 403', async () => {
    for (const status of ['pending_deposit', 'confirmed', 'picked_up', 'cancelled'] as const) {
      const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status });
      expect((await pickup(t.manager, id)).status, status).toBe(409);
    }
    const ready = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'ready' });
    expect((await pickup(t.baker, ready)).status).toBe(403);
  });
});
