// 訂單的業務規則（docs/PRD.md）：尺寸的價格與份量、每日上限、電話、台灣日期、訂金的範圍。
// 只放規則本身，不碰資料庫；API 一律從這裡取，畫面上的數字也以後端回的為準。

/** 尺寸 → 價格（元）與份量（6 吋 1 份、8 吋以上 2 份）。何美君（H13）、吳大成（H1）。 */
export const SIZES = {
  '6 吋': { price: 680, units: 1 },
  '8 吋': { price: 980, units: 2 },
  '10 吋': { price: 1380, units: 2 },
} as const;

export type Size = keyof typeof SIZES;

export function isSize(value: unknown): value is Size {
  return typeof value === 'string' && Object.hasOwn(SIZES, value);
}

/** 訂單的狀態（資料庫的值 → 畫面上的名稱）。 */
export const STATUS_LABELS = {
  pending_deposit: '待付訂金',
  confirmed: '已成立',
  ready: '可取貨',
  picked_up: '已取貨',
  cancelled: '已取消',
} as const;

export type OrderStatus = keyof typeof STATUS_LABELS;

export function isStatus(value: unknown): value is OrderStatus {
  return typeof value === 'string' && Object.hasOwn(STATUS_LABELS, value);
}

/** 每日上限的預設值：平日 12 份、週六日 18 份（吳大成，H1）；某一天要調整，存在 capacity_overrides。 */
export const WEEKDAY_MAX_UNITS = 12;
export const WEEKEND_MAX_UNITS = 18;

/** 蛋糕上的字最多幾個字（吳大成，H6）。 */
export const MAX_CAKE_TEXT = 20;
export const MAX_CUSTOMER_NAME = 50;
export const MAX_FLAVOR = 30;
export const MAX_NOTE = 200;
/** 價格與折扣的上限（擋掉打錯的數字）。 */
export const MAX_PRICE = 100_000;
/** 取貨日最多可以選幾天以後。 */
export const MAX_DAYS_AHEAD = 365;

const TAIPEI_OFFSET_MS = 8 * 60 * 60 * 1000;
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;

/** 台灣的日期（YYYY-MM-DD）。主機用 UTC 也一樣：台灣 00:00–07:59 時，UTC 還是前一天。 */
export function taipeiDate(now: Date = new Date()): string {
  return new Date(now.getTime() + TAIPEI_OFFSET_MS).toISOString().slice(0, 10);
}

/** 是不是真的日期（YYYY-MM-DD，例如 2026-02-30 不是）。 */
export function isDate(value: unknown): value is string {
  if (typeof value !== 'string' || !DATE_PATTERN.test(value)) return false;
  const parsed = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

/** 日期加減幾天（YYYY-MM-DD）。 */
export function addDays(date: string, days: number): string {
  const parsed = new Date(`${date}T00:00:00Z`);
  parsed.setUTCDate(parsed.getUTCDate() + days);
  return parsed.toISOString().slice(0, 10);
}

/** 那一天的預設上限：週六、週日 18 份，其他天 12 份。取貨日是台灣的日期，用台灣的午夜看星期幾。 */
export function defaultMaxUnits(date: string): number {
  const weekday = new Date(`${date}T00:00:00+08:00`).getDay();
  return weekday === 0 || weekday === 6 ? WEEKEND_MAX_UNITS : WEEKDAY_MAX_UNITS;
}

/**
 * 電話只留數字：接受 0912-345-678、0912 345 678、(02)2345-6789 這類寫法。
 * 0 開頭、9 或 10 碼才算電話；不是的話回 undefined。
 */
export function normalizePhone(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined;
  const trimmed = value.trim();
  if (!/^[\d\s()+-]+$/.test(trimmed)) return undefined;
  const digits = trimmed.replace(/\D/g, '');
  return /^0\d{8,9}$/.test(digits) ? digits : undefined;
}

/** 字數：中文、英文、數字、符號都算 1 個字（和資料庫的 char_length 一樣）。 */
export function textLength(value: string): number {
  return [...value].length;
}

/** 訂金的範圍：至少是應收金額的一半（無條件進位到元），最多是應收金額（何美君，H3）。 */
export function depositRange(amountDue: number): { min: number; max: number } {
  return { min: Math.ceil(amountDue / 2), max: amountDue };
}
