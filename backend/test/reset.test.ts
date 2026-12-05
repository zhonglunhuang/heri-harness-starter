// 線上測試環境的資料重設（npm run db:reset -- --confirm <主機名稱>）。
// 用另一個暫時的資料庫模擬線上的測試環境：先建一個唯讀帳號，
// 重設之後它照樣讀得到新建的資料表（public 沒有被刪，預設權限還在）。
import crypto from 'node:crypto';
import { afterAll, beforeAll, describe, expect, it, inject } from 'vitest';
import { confirmArg, resetKeepingSchema, resetTarget } from '../db/reset.js';
import { migrate, readMigrationFiles } from '../db/migrate.js';
import { seed } from '../db/seed.js';
import { createDb, withDatabaseName, type Db } from '../src/db.js';
import { closeTestDb, testDb, TEST_PASSWORD } from './helpers.js';

const SCRATCH_DATABASE = 'app_test_reset';
const READER = `heri_reader_${crypto.randomBytes(4).toString('hex')}`;
let db: Db;

beforeAll(async () => {
  await testDb().query(`DROP DATABASE IF EXISTS ${SCRATCH_DATABASE} WITH (FORCE)`);
  await testDb().query(`CREATE DATABASE ${SCRATCH_DATABASE}`);
  db = createDb(withDatabaseName(inject('testDatabaseUrl'), SCRATCH_DATABASE));
});

afterAll(async () => {
  await db?.close();
  await testDb().query(`DROP DATABASE IF EXISTS ${SCRATCH_DATABASE} WITH (FORCE)`);
  await testDb().query(`DROP ROLE IF EXISTS ${READER}`);
  await closeTestDb();
});

describe('--confirm 的寫法', () => {
  it('沒給、給了沒有值、兩種寫法', () => {
    expect(confirmArg([])).toBeUndefined();
    expect(confirmArg(['--confirm'])).toBe('');
    expect(confirmArg(['--confirm', '--other'])).toBe('');
    expect(confirmArg(['--confirm', 'ep-x.example.neon.tech'])).toBe('ep-x.example.neon.tech');
    expect(confirmArg(['--confirm=ep-x.example.neon.tech'])).toBe('ep-x.example.neon.tech');
  });
});

describe('可以重設哪一個資料庫', () => {
  const local = 'postgres://127.0.0.1:5432/app?user=app&password=local_only';
  const staging = 'postgresql://ep-cool-name-123.ap-southeast-1.aws.neon.tech/neondb?sslmode=require';

  it('沒有 --confirm：只能是本機、而且 APP_ENV 是 development（模板的規則）', () => {
    expect(resetTarget(local, 'development', undefined)).toEqual({ ok: true, mode: 'local', host: '127.0.0.1' });
    const remote = resetTarget(staging, 'development', undefined);
    expect(remote.ok).toBe(false);
    expect(!remote.ok && remote.reason).toContain('要重設線上的測試環境，加上 -- --confirm <主機名稱>');
    expect(resetTarget(local, 'staging', undefined).ok).toBe(false);
  });

  it('--confirm 一定要和 DATABASE_URL 的主機一樣（不分大小寫）', () => {
    expect(resetTarget(staging, 'development', '')).toEqual({
      ok: false,
      reason: '--confirm 後面要填這個資料庫的主機名稱（DATABASE_URL 的主機是 ep-cool-name-123.ap-southeast-1.aws.neon.tech）',
    });
    const wrong = resetTarget(staging, 'development', 'ep-other.ap-southeast-1.aws.neon.tech');
    expect(wrong.ok).toBe(false);
    expect(!wrong.ok && wrong.reason).toContain('和 DATABASE_URL 的主機 ep-cool-name-123.ap-southeast-1.aws.neon.tech 不一樣');
    expect(resetTarget(staging, 'staging', 'EP-COOL-NAME-123.ap-southeast-1.aws.neon.tech')).toEqual({
      ok: true,
      mode: 'confirmed',
      host: 'ep-cool-name-123.ap-southeast-1.aws.neon.tech',
    });
  });

  it('錯誤訊息只有主機名稱，不含帳號密碼', () => {
    // 帳號與密碼放在 ?user=…&password=… 的寫法（模板的寫法）
    const urlWithCredentials = 'postgresql://ep-a.neon.tech/neondb?user=neondb_owner&password=not-a-real-one';
    const refused = resetTarget(urlWithCredentials, 'development', 'ep-b.neon.tech');
    expect(!refused.ok && refused.reason).not.toMatch(/neondb_owner|not-a-real-one/);
  });
});

describe('resetKeepingSchema：重設資料、保留 public 與唯讀帳號的權限', () => {
  it('舊的資料、登入、多出來的資料表與函式都清掉；從 000 起重跑全部的 Migration 與種子資料；唯讀帳號讀得到新的資料表、寫不進去', async () => {
    await migrate(db, { print: () => {} });
    await seed(db, { password: TEST_PASSWORD, print: () => {} });
    // 唯讀帳號（FOR ROLE 換成這個資料庫的建立者）
    await db.query(`CREATE ROLE ${READER} NOLOGIN`);
    await db.query(`GRANT CONNECT ON DATABASE ${SCRATCH_DATABASE} TO ${READER}`);
    await db.query(`GRANT USAGE ON SCHEMA public TO ${READER}`);
    await db.query(`GRANT SELECT ON ALL TABLES IN SCHEMA public TO ${READER}`);
    await db.query(`ALTER DEFAULT PRIVILEGES FOR ROLE current_user IN SCHEMA public GRANT SELECT ON TABLES TO ${READER}`);
    // 重設前多出來的東西：一張後來建的單、一個登入、一個檢視、一個函式
    await db.query(
      `INSERT INTO orders (order_no, pickup_store_id, customer_name, customer_phone, pickup_date, size, flavor, units, price, created_by)
       VALUES ('T-EXTRA', 1, '測試重複', '0900000999', current_date, '8 吋', '巧克力', 2, 980, 1)`,
    );
    await db.query(`INSERT INTO sessions (id, user_id, kind, expires_at) VALUES ('old-session', 1, 'api', now() + interval '1 hour')`);
    await db.query(`CREATE VIEW tomorrow_orders AS SELECT * FROM orders`);
    await db.query(`CREATE FUNCTION heri_test_fn() RETURNS int LANGUAGE sql AS 'SELECT 1'`);

    const lines: string[] = [];
    const result = await resetKeepingSchema(db, { password: TEST_PASSWORD, print: (line) => lines.push(line) });
    // 從 000 起重跑 backend/db/migrations 的每一個檔（之後的票加了 Migration，這裡不用跟著改）
    const names = readMigrationFiles().map((file) => file.name);
    expect(names.slice(0, 5)).toEqual([
      '000_create_users_and_sessions',
      '001_create_stores',
      '002_add_store_id_to_users',
      '003_create_orders',
      '004_create_capacity_overrides',
    ]);
    expect(result.migrations).toEqual(names);
    expect(lines).toEqual([`[reset] Migration 000–${names.at(-1)!.slice(0, 3)}、種子資料 2 個檔`]);

    const { rows } = await db.query(
      `SELECT (SELECT count(*)::int FROM orders) AS orders,
              (SELECT count(*)::int FROM orders WHERE order_no = 'T-EXTRA') AS extra,
              (SELECT count(*)::int FROM sessions) AS sessions,
              (SELECT count(*)::int FROM users) AS users,
              (SELECT count(*)::int FROM pg_views WHERE schemaname = 'public') AS views,
              (SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'public' AND p.proname = 'heri_test_fn') AS functions`,
    );
    expect(rows[0]).toEqual({ orders: 12, extra: 0, sessions: 0, users: 5, views: 0, functions: 0 });

    // 唯讀帳號：public 的使用權限與預設權限都還在，新建的資料表讀得到、寫不進去
    const client = await db.pool.connect();
    try {
      await client.query(`SET ROLE ${READER}`);
      const read = await client.query('SELECT count(*)::int AS count FROM orders');
      expect(read.rows[0].count).toBe(12);
      await expect(client.query(`DELETE FROM orders`)).rejects.toMatchObject({ code: '42501' });
    } finally {
      await client.query('RESET ROLE').catch(() => {});
      client.release();
    }
  });
});
