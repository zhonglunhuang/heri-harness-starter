// 訂單畫面共用的型別、名稱與格式（和後端 backend/src/orders/ 的契約一致；數字與權限以後端回的為準）。

export type OrderStatus = 'pending_deposit' | 'confirmed' | 'ready' | 'picked_up' | 'cancelled';
export type DepositStatus = 'unpaid' | 'paid' | 'waived';
export type Size = '6 吋' | '8 吋' | '10 吋';

export interface Store {
  id: number;
  name: string;
}

export interface Order {
  id: number;
  order_no: string;
  status: OrderStatus;
  pickup_store_id: number;
  pickup_store_name: string;
  customer_name: string;
  /** 管理者與正職是完整的數字；兼職是 0900***101（由後端決定） */
  customer_phone: string;
  pickup_date: string;
  size: Size;
  flavor: string;
  units: number;
  cake_text: string;
  allergy_note: string;
  price: number;
  discount: number;
  amount: number;
  deposit_amount: number;
  deposit_status: DepositStatus;
  deposit_note: string;
  created_by: number;
  created_by_name: string;
  created_at: string;
  updated_at: string;
}

export interface Capacity {
  date: string;
  max_units: number;
  used_units: number;
  remaining_units: number;
  is_default: boolean;
}

/** 尺寸的價格與份量（只用來顯示；實際的價格由後端依尺寸帶入）。 */
export const SIZE_OPTIONS: { value: Size; price: number; units: number }[] = [
  { value: '6 吋', price: 680, units: 1 },
  { value: '8 吋', price: 980, units: 2 },
  { value: '10 吋', price: 1380, units: 2 },
];

export const STATUS_LABELS: Record<OrderStatus, string> = {
  pending_deposit: '待付訂金',
  confirmed: '已成立',
  ready: '可取貨',
  picked_up: '已取貨',
  cancelled: '已取消',
};

export const DEPOSIT_LABELS: Record<DepositStatus, string> = {
  unpaid: '未付',
  paid: '已付',
  waived: '免收',
};

/** 蛋糕上的字最多幾個字（和後端一樣）。 */
export const MAX_CAKE_TEXT = 20;

export function textLength(value: string): number {
  return [...value].length;
}

export function formatMoney(value: number): string {
  return `${value.toLocaleString('en-US')} 元`;
}

/** 0900000101 → 0900-000-101；遮住的（0900***101）與市話照原樣。 */
export function formatPhone(phone: string): string {
  return /^09\d{8}$/.test(phone) ? `${phone.slice(0, 4)}-${phone.slice(4, 7)}-${phone.slice(7)}` : phone;
}

const TAIPEI_OFFSET_MS = 8 * 60 * 60 * 1000;
const WEEKDAYS = ['日', '一', '二', '三', '四', '五', '六'];

/** 台灣的日期（YYYY-MM-DD）。 */
export function taipeiToday(now: Date = new Date()): string {
  return new Date(now.getTime() + TAIPEI_OFFSET_MS).toISOString().slice(0, 10);
}

/** 台灣的現在是幾點（0–23）。 */
export function taipeiHour(now: Date = new Date()): number {
  return new Date(now.getTime() + TAIPEI_OFFSET_MS).getUTCHours();
}

export function addDays(date: string, days: number): string {
  const parsed = new Date(`${date}T00:00:00Z`);
  parsed.setUTCDate(parsed.getUTCDate() + days);
  return parsed.toISOString().slice(0, 10);
}

/** 2026-11-20 → 11/20（五） */
export function formatDate(date: string): string {
  const parsed = new Date(`${date}T00:00:00Z`);
  return `${parsed.getUTCMonth() + 1}/${parsed.getUTCDate()}（${WEEKDAYS[parsed.getUTCDay()]}）`;
}

/** 時間點 → 台灣時間的 11/20 14:05（seconds：11/20 14:05:31，查重複訂單時看兩張差幾秒） */
export function formatDateTime(value: string, { seconds = false } = {}): string {
  const taipei = new Date(new Date(value).getTime() + TAIPEI_OFFSET_MS);
  const pad = (n: number) => String(n).padStart(2, '0');
  const time = `${pad(taipei.getUTCHours())}:${pad(taipei.getUTCMinutes())}${seconds ? `:${pad(taipei.getUTCSeconds())}` : ''}`;
  return `${taipei.getUTCMonth() + 1}/${taipei.getUTCDate()} ${time}`;
}

/** 相對於今天的說法：今天、明天、後天，其他天只寫日期。 */
export function relativeDay(date: string, today: string = taipeiToday()): string {
  if (date === today) return '今天';
  if (date === addDays(today, 1)) return '明天';
  if (date === addDays(today, 2)) return '後天';
  return '';
}

/** 訂單紀錄的動作（order_logs.action）在畫面上的名稱。 */
export const LOG_ACTION_LABELS: Record<string, string> = {
  created: '建立訂單',
  updated: '修改訂單',
  deposit_paid: '收到訂金',
  deposit_waived: '免收訂金',
  ready: '製作完成',
  picked_up: '已取貨',
  cancelled: '取消訂單',
};

export interface OrderLog {
  id: number;
  action: string;
  from_status: OrderStatus | null;
  to_status: OrderStatus | null;
  note: string;
  actor_name: string;
  created_at: string;
}

export function canTakeOrders(role: unknown): boolean {
  return role === 'manager' || role === 'clerk';
}
