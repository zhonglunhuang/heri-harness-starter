// 讀畫面（或 Postman）送來的欄位：不對就回 400，訊息說明哪裡不對、要怎麼改。
// 價格、份量、狀態、訂金一律由伺服器決定，不採用送來的值（PRD）。
import { httpError } from '../middleware/error-handler.js';
import { MAX_NOTE, textLength } from './rules.js';

export type Body = Record<string, unknown>;

export function bodyOf(body: unknown): Body {
  return typeof body === 'object' && body !== null && !Array.isArray(body) ? (body as Body) : {};
}

export function has(body: Body, name: string): boolean {
  return Object.hasOwn(body, name) && body[name] !== undefined;
}

const invalid = (message: string) => httpError(400, 'invalid_input', message);

/** 金額：0 以上的整數（元）。 */
export function money(value: unknown, label: string, max: number): number {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0 || value > max) {
    throw invalid(`${label}要是 0 到 ${max.toLocaleString('en-US')} 元之間的整數`);
  }
  return value;
}

export function discount(body: Body, basePrice: number): number {
  return money(body.discount, '折扣', basePrice);
}

/** 必填的原因（免收訂金、取消）。 */
export function reason(body: Body, label: string): string {
  const value = body.reason;
  if (typeof value !== 'string' || value.trim() === '') throw invalid(`請填${label}的原因`);
  if (textLength(value.trim()) > MAX_NOTE) throw invalid(`原因最多 ${MAX_NOTE} 個字`);
  return value.trim();
}
