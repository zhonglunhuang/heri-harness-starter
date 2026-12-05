// 訂單的資料存取：查一張訂單、寫訂單紀錄、回給畫面的格式。
// 師傅不能看訂單（只看製作清單），由路由的 requireRole 擋下。
import type { UserRow } from '../auth/session.js';
import { httpError } from '../middleware/error-handler.js';
import type { Sql } from './capacity.js';
import type { OrderStatus, Size } from './rules.js';

export interface OrderRow {
  id: number;
  order_no: string;
  status: OrderStatus;
  pickup_store_id: number;
  pickup_store_name: string;
  customer_name: string;
  customer_phone: string;
  /** YYYY-MM-DD（台灣的日期，用文字傳，不轉成時間） */
  pickup_date: string;
  size: Size;
  flavor: string;
  units: number;
  cake_text: string;
  allergy_note: string;
  price: number;
  discount: number;
  /** 應收金額 = price - discount */
  amount: number;
  deposit_amount: number;
  deposit_status: 'unpaid' | 'paid' | 'waived';
  deposit_note: string;
  created_by: number;
  created_by_name: string;
  /** 建立者所屬的門市（判斷「自己門市的訂單」用，不回給畫面） */
  created_by_store_id: number | null;
  created_at: Date;
  updated_at: Date;
}

/** 回給畫面的訂單：不含 created_by_store_id。 */
export type OrderView = Omit<OrderRow, 'created_by_store_id'>;

export const ORDER_SELECT = `
  SELECT o.id, o.order_no, o.status, o.pickup_store_id, ps.name AS pickup_store_name,
         o.customer_name, o.customer_phone, o.pickup_date::text AS pickup_date, o.size, o.flavor, o.units,
         o.cake_text, o.allergy_note, o.price, o.discount, (o.price - o.discount) AS amount,
         o.deposit_amount, o.deposit_status, o.deposit_note,
         o.created_by, cu.name AS created_by_name, cu.store_id AS created_by_store_id,
         o.created_at, o.updated_at
    FROM orders o
    JOIN stores ps ON ps.id = o.pickup_store_id
    JOIN users cu ON cu.id = o.created_by`;

export function isManager(user: UserRow): boolean {
  return user.role === 'manager';
}

export function userStoreId(user: UserRow): number | null {
  return typeof user.store_id === 'number' ? user.store_id : null;
}

/** 這個人看得到這張訂單嗎（管理者與門市人員）。 */
export function canSeeOrder(user: UserRow, _order: Pick<OrderRow, 'pickup_store_id' | 'created_by_store_id'>): boolean {
  return isManager(user) || user.role === 'clerk';
}

/** 網址裡的編號：正整數才查，其他一律當成找不到。 */
export function parseOrderId(value: unknown): number | undefined {
  if (typeof value !== 'string' || !/^\d{1,9}$/.test(value)) return undefined;
  const id = Number(value);
  return id > 0 ? id : undefined;
}

export const orderNotFound = () => httpError(404, 'order_not_found', '找不到這張訂單');

/**
 * 查一張訂單；看不到的和不存在的一樣回 404，不讓人用編號試出哪些單存在。
 * forUpdate：要改這張單時用（交易裡），鎖住這一列，同時按的兩個動作排隊。
 */
export async function findVisibleOrder(
  sql: Sql,
  user: UserRow,
  rawId: unknown,
  { forUpdate = false }: { forUpdate?: boolean } = {},
): Promise<OrderRow> {
  const id = parseOrderId(rawId);
  if (id === undefined) throw orderNotFound();
  const { rows } = await sql.query<OrderRow>(`${ORDER_SELECT} WHERE o.id = $1${forUpdate ? ' FOR UPDATE OF o' : ''}`, [id]);
  const order = rows[0];
  if (!order || !canSeeOrder(user, order)) throw orderNotFound();
  return order;
}

export async function loadOrder(sql: Sql, id: number): Promise<OrderRow> {
  const { rows } = await sql.query<OrderRow>(`${ORDER_SELECT} WHERE o.id = $1`, [id]);
  return rows[0]!;
}

/** 回給畫面的格式。 */
export function presentOrder(order: OrderRow, _user: UserRow): OrderView {
  const { created_by_store_id: _storeId, ...view } = order;
  return view;
}

export interface OrderLog {
  orderId: number;
  actorId: number;
  action: 'created' | 'updated' | 'deposit_paid' | 'deposit_waived' | 'ready' | 'picked_up' | 'cancelled';
  fromStatus?: OrderStatus | null;
  toStatus?: OrderStatus | null;
  note?: string;
}

/** 寫一筆訂單紀錄（只新增）。 */
export async function insertLog(sql: Sql, log: OrderLog): Promise<void> {
  await sql.query(
    `INSERT INTO order_logs (order_id, actor_id, action, from_status, to_status, note) VALUES ($1, $2, $3, $4, $5, $6)`,
    [log.orderId, log.actorId, log.action, log.fromStatus ?? null, log.toStatus ?? null, log.note ?? ''],
  );
}
