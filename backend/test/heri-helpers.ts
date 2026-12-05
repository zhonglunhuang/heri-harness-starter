// 禾日訂單的測試共用工具（建立在 helpers.ts 之上）：兩家門市、三種身分的帳號、建立訂單的請求、直接放一張訂單。
//
//   const t = await setupHeri();                       // 本店、分店，與 manager / managerMain / baker / clerkMain / partTimer / clerkBranch
//   await request(app).post('/api/orders').set(auth(t.clerkMain)).send(orderBody({ size: '8 吋' }));
//   const id = await insertOrder({ pickupStoreId: t.mainStore, createdBy: t.clerkMain.id, status: 'confirmed' });
import { taipeiDate, addDays, SIZES, type OrderStatus, type Size } from '../src/orders/rules.js';
import type { UserRow } from '../src/auth/session.js';
import { createUser, loginAs, testDb } from './helpers.js';

export interface HeriUser extends UserRow {
  token: string;
}

export interface Heri {
  mainStore: number;
  branchStore: number;
  /** 管理者（老闆），不屬於門市 */
  manager: HeriUser;
  /** 管理者（店長），本店 */
  managerMain: HeriUser;
  /** 師傅，本店 */
  baker: HeriUser;
  /** 門市人員，本店，正職 */
  clerkMain: HeriUser;
  /** 門市人員，本店，兼職（看到的電話要遮住） */
  partTimer: HeriUser;
  /** 門市人員，分店，正職 */
  clerkBranch: HeriUser;
}

async function withToken(user: UserRow): Promise<HeriUser> {
  return { ...user, token: await loginAs(user.email) };
}

/** 兩家門市與六個帳號（每個都已經登入，token 放在 .token）。 */
export async function setupHeri(): Promise<Heri> {
  const { rows } = await testDb().query<{ id: number; name: string }>(
    `INSERT INTO stores (name) VALUES ('本店'), ('分店') RETURNING id, name`,
  );
  const mainStore = rows.find((row) => row.name === '本店')!.id;
  const branchStore = rows.find((row) => row.name === '分店')!.id;
  return {
    mainStore,
    branchStore,
    manager: await withToken(await createUser({ name: '測試老闆', role: 'manager', store_id: null })),
    managerMain: await withToken(await createUser({ name: '測試店長', role: 'manager', store_id: mainStore })),
    baker: await withToken(await createUser({ name: '測試師傅', role: 'baker', store_id: mainStore })),
    clerkMain: await withToken(await createUser({ name: '測試門市本店', role: 'clerk', store_id: mainStore })),
    partTimer: await withToken(await createUser({ name: '測試兼職本店', role: 'clerk', store_id: mainStore, part_time: true })),
    clerkBranch: await withToken(await createUser({ name: '測試門市分店', role: 'clerk', store_id: branchStore })),
  };
}

export function auth(user: { token: string }): Record<string, string> {
  return { Authorization: `Bearer ${user.token}` };
}

/** 台灣的今天加幾天（YYYY-MM-DD）。 */
export function day(offset: number): string {
  return addDays(taipeiDate(), offset);
}

/** 從今天加幾天起，找下一個平日或週末（測試預設上限用）。 */
export function nextDay(kind: 'weekday' | 'weekend', from = 1): string {
  for (let offset = from; ; offset += 1) {
    const weekday = new Date(`${day(offset)}T00:00:00Z`).getUTCDay();
    const weekend = weekday === 0 || weekday === 6;
    if ((kind === 'weekend') === weekend) return day(offset);
  }
}

/** 建立訂單的 body：預設是本店（第一家門市）後天取貨的 6 吋草莓蛋糕。 */
export function orderBody(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    pickup_store_id: 1,
    customer_name: '測試客人甲',
    customer_phone: '0900-000-101',
    pickup_date: day(2),
    size: '6 吋',
    flavor: '草莓',
    cake_text: '生日快樂',
    allergy_note: '不要堅果',
    ...overrides,
  };
}

export async function setCapacity(date: string, maxUnits: number): Promise<void> {
  await testDb().query(
    `INSERT INTO capacity_overrides (date, max_units) VALUES ($1, $2)
     ON CONFLICT (date) DO UPDATE SET max_units = EXCLUDED.max_units`,
    [date, maxUnits],
  );
}

let orderCount = 0;

/** 直接放一張訂單（不經過 API），回傳 id。 */
export async function insertOrder(fields: {
  pickupStoreId: number;
  createdBy: number;
  status?: OrderStatus;
  size?: Size;
  pickupDate?: string;
  customerName?: string;
  customerPhone?: string;
  discount?: number;
}): Promise<number> {
  orderCount += 1;
  const size = fields.size ?? '6 吋';
  const status = fields.status ?? 'pending_deposit';
  const { rows } = await testDb().query<{ id: number }>(
    `INSERT INTO orders (order_no, pickup_store_id, customer_name, customer_phone, pickup_date, size, flavor, units,
                         price, discount, deposit_status, deposit_amount, status, created_by)
     VALUES ($1, $2, $3, $4, $5, $6, '巧克力', $7, $8, $9, $10, $11, $12, $13)
     RETURNING id`,
    [
      `T-${String(orderCount).padStart(4, '0')}`,
      fields.pickupStoreId,
      fields.customerName ?? `測試客人${orderCount}`,
      fields.customerPhone ?? `0900000${String(100 + (orderCount % 900)).padStart(3, '0')}`,
      fields.pickupDate ?? day(2),
      size,
      SIZES[size].units,
      SIZES[size].price,
      fields.discount ?? 0,
      status === 'pending_deposit' || status === 'cancelled' ? 'unpaid' : 'paid',
      status === 'pending_deposit' || status === 'cancelled' ? 0 : Math.ceil(SIZES[size].price / 2),
      status,
      fields.createdBy,
    ],
  );
  return rows[0]!.id;
}

export async function orderCountIn(): Promise<number> {
  const { rows } = await testDb().query<{ count: number }>('SELECT count(*)::int AS count FROM orders');
  return rows[0]!.count;
}

export interface LogRow {
  action: string;
  from_status: string | null;
  to_status: string | null;
  note: string;
  actor_id: number;
}

export async function logsOf(orderId: number): Promise<LogRow[]> {
  const { rows } = await testDb().query<LogRow>(
    'SELECT action, from_status, to_status, note, actor_id FROM order_logs WHERE order_id = $1 ORDER BY id',
    [orderId],
  );
  return rows;
}
