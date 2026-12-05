// 種子資料（HERI-01）。用真正的種子檔（backend/db/seeds/）放進測試資料庫，檢查帳號與測試訂單（README「測試帳號」）。
import request from 'supertest';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { seed } from '../db/seed.js';
import { closeTestDb, createTestApp, resetTestDb, testDb, TEST_PASSWORD } from './helpers.js';

beforeEach(async () => {
  await resetTestDb();
  await seed(testDb(), { password: TEST_PASSWORD, print: () => {} });
});
afterAll(closeTestDb);

const ACCOUNTS = [
  { email: 'meijun@heri.example', name: '何美君', role: 'manager', store: null, part_time: false },
  { email: 'peishan@heri.example', name: '李佩珊', role: 'manager', store: '本店', part_time: false },
  { email: 'dacheng@heri.example', name: '吳大成', role: 'baker', store: '本店', part_time: false },
  { email: 'xiaoyun@heri.example', name: '蔡小芸', role: 'clerk', store: '本店', part_time: true },
  { email: 'yazhen@heri.example', name: '許雅珍', role: 'clerk', store: '分店', part_time: false },
];

async function counts(): Promise<Record<string, number>> {
  const { rows } = await testDb().query<Record<string, number>>(
    `SELECT (SELECT count(*)::int FROM stores) AS stores,
            (SELECT count(*)::int FROM users) AS users,
            (SELECT count(*)::int FROM orders) AS orders,
            (SELECT count(*)::int FROM order_logs) AS logs`,
  );
  return rows[0]!;
}

describe('種子資料（backend/db/seeds）', () => {
  it('兩家門市、五個測試帳號：身分、所屬門市、兼職', async () => {
    const { rows: stores } = await testDb().query('SELECT name FROM stores ORDER BY id');
    expect(stores.map((row) => row.name)).toEqual(['本店', '分店']);
    const { rows } = await testDb().query(
      `SELECT u.email, u.name, u.role, s.name AS store, u.part_time FROM users u LEFT JOIN stores s ON s.id = u.store_id ORDER BY u.id`,
    );
    expect(rows).toEqual(ACCOUNTS);
  });

  it('每個帳號都能用 SEED_USER_PASSWORD 登入，GET /api/auth/me 帶出 role 與 store_id', async () => {
    const app = createTestApp();
    for (const account of ACCOUNTS) {
      const login = await request(app).post('/api/auth/token').send({ email: account.email, password: TEST_PASSWORD });
      expect(login.status, account.email).toBe(200);
      const me = await request(app).get('/api/auth/me').set('Authorization', `Bearer ${login.body.token}`);
      expect(me.status).toBe(200);
      expect(me.body).toMatchObject({ email: account.email, role: account.role, part_time: account.part_time });
      expect(me.body).toHaveProperty('store_id');
      expect(me.body).not.toHaveProperty('password_hash');
    }
  });

  it('兩家門市各有待付訂金、已成立、可取貨、已取貨、已取消的單', async () => {
    const { rows } = await testDb().query<{ store: string; statuses: string[] }>(
      `SELECT s.name AS store, array_agg(DISTINCT o.status ORDER BY o.status) AS statuses
         FROM orders o JOIN stores s ON s.id = o.pickup_store_id
        GROUP BY s.name ORDER BY s.name`,
    );
    const all = ['cancelled', 'confirmed', 'pending_deposit', 'picked_up', 'ready'];
    expect(rows).toEqual([
      { store: '分店', statuses: all },
      { store: '本店', statuses: all },
    ]);
  });

  it('客人、電話、單號都是假的格式；價格與份量照尺寸；已付的訂金是一半', async () => {
    const { rows } = await testDb().query(
      `SELECT order_no, customer_name, customer_phone, size, units, price, discount, deposit_status, deposit_amount
         FROM orders ORDER BY id`,
    );
    expect(rows).toHaveLength(12);
    const phones = new Set<string>();
    for (const row of rows) {
      expect(row.order_no).toMatch(/^HR-\d{6}-\d{3}$/);
      expect(row.customer_name).toMatch(/^測試客人/);
      expect(row.customer_phone).toMatch(/^0900000\d{3}$/);
      phones.add(row.customer_phone.slice(-3));
      const expected = { '6 吋': [680, 1], '8 吋': [980, 2], '10 吋': [1380, 2] }[row.size as string]!;
      expect([row.price, row.units]).toEqual(expected);
      expect(row.deposit_amount).toBe(row.deposit_status === 'paid' ? Math.ceil((row.price - row.discount) / 2) : 0);
    }
    expect(phones.size).toBe(12); // 末 3 碼不重複
    const { rows: emails } = await testDb().query(`SELECT email FROM users WHERE email NOT LIKE '%.example'`);
    expect(emails).toEqual([]);
  });

  it('明天已用不超過 4 份；今天兩家門市各有一張可取貨的單；有分店接、本店取的單', async () => {
    const { rows: used } = await testDb().query<{ used: number }>(
      `SELECT COALESCE(sum(units), 0)::int AS used FROM orders
        WHERE pickup_date = (now() AT TIME ZONE 'Asia/Taipei')::date + 1 AND status <> 'cancelled'`,
    );
    expect(used[0]!.used).toBeLessThanOrEqual(4);

    const { rows: readyToday } = await testDb().query(
      `SELECT s.name FROM orders o JOIN stores s ON s.id = o.pickup_store_id
        WHERE o.status = 'ready' AND o.pickup_date = (now() AT TIME ZONE 'Asia/Taipei')::date ORDER BY s.id`,
    );
    expect(readyToday.map((row) => row.name)).toEqual(['本店', '分店']);

    const { rows: crossStore } = await testDb().query(
      `SELECT o.order_no FROM orders o
         JOIN stores pickup ON pickup.id = o.pickup_store_id
         JOIN users u ON u.id = o.created_by
         JOIN stores creator ON creator.id = u.store_id
        WHERE pickup.name = '本店' AND creator.name = '分店'`,
    );
    expect(crossStore.length).toBeGreaterThanOrEqual(1);
  });

  it('每張單都有符合狀態的訂單紀錄：第一筆是建立，最後一筆的狀態就是目前的狀態', async () => {
    const { rows } = await testDb().query(
      `SELECT o.status,
              (array_agg(l.action ORDER BY l.created_at, l.id))[1] AS first_action,
              (array_agg(l.to_status ORDER BY l.created_at DESC, l.id DESC))[1] AS last_status,
              bool_and(l.created_at <= now()) AS all_in_past
         FROM orders o JOIN order_logs l ON l.order_id = o.id
        GROUP BY o.id`,
    );
    expect(rows).toHaveLength(12);
    for (const row of rows) {
      expect(row.first_action).toBe('created');
      expect(row.last_status).toBe(row.status);
      expect(row.all_in_past).toBe(true);
    }
  });

  it('重跑：門市、帳號、訂單、紀錄的筆數都不變；改過的密碼不會被改回去', async () => {
    const before = await counts();
    expect(before).toEqual({ stores: 2, users: 5, orders: 12, logs: expect.any(Number) });
    await testDb().query(`UPDATE users SET password_hash = 'changed' WHERE email = 'xiaoyun@heri.example'`);
    await seed(testDb(), { password: TEST_PASSWORD, print: () => {} });
    expect(await counts()).toEqual(before);
    const { rows } = await testDb().query(`SELECT password_hash FROM users WHERE email = 'xiaoyun@heri.example'`);
    expect(rows[0]!.password_hash).toBe('changed');
  });
});
