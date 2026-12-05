// 每日產能（docs/PRD.md「產能」、AC-04、AC-13）：
//   上限 = capacity_overrides 有那一天就用它，沒有就平日 12 份、週六日 18 份
//   已用 = 取貨日是那一天、狀態不是已取消的訂單，份量加總（已取貨也算：蛋糕已經做了）
//
//   GET /api/capacity?date=2026-11-20（登入就能看）
//   {"date":"2026-11-20","max_units":12,"used_units":7,"remaining_units":5,"is_default":true}
//   PUT /api/capacity/2026-11-20 {"max_units":20}（只有管理者）：調整那一天的上限；{"max_units":null} 改回預設
//
import { Router } from 'express';
import type pg from 'pg';
import { requireRole, requireUser } from '../auth/require-user.js';
import { httpError } from '../middleware/error-handler.js';
import { defaultMaxUnits, isDate } from './rules.js';

/** 查資料庫用的介面：req.db 或交易裡的 client 都可以。 */
export interface Sql {
  query<R extends pg.QueryResultRow = pg.QueryResultRow>(text: string, params?: unknown[]): Promise<pg.QueryResult<R>>;
}

export function sqlOf(client: pg.PoolClient): Sql {
  return { query: (text, params = []) => client.query({ text, values: params }) };
}

export interface Capacity {
  date: string;
  max_units: number;
  used_units: number;
  remaining_units: number;
  /** true：用預設的上限（平日 12、週六日 18）；false：這一天調整過 */
  is_default: boolean;
}

/** 一天上限最多填多少份（擋掉打錯的數字）。 */
const MAX_UNITS = 200;

/** 那一天的產能。excludeOrderId：修改訂單時，不算這一張原本的份量。 */
export async function capacityOf(sql: Sql, date: string, excludeOrderId?: number): Promise<Capacity> {
  const { rows } = await sql.query<{ max_units: number | null; used_units: number }>(
    `SELECT (SELECT max_units FROM capacity_overrides WHERE date = $1) AS max_units,
            (SELECT COALESCE(sum(units), 0)::int FROM orders
              WHERE pickup_date = $1 AND status <> 'cancelled' AND ($2::int IS NULL OR id <> $2)) AS used_units`,
    [date, excludeOrderId ?? null],
  );
  const row = rows[0]!;
  const maxUnits = row.max_units ?? defaultMaxUnits(date);
  return {
    date,
    max_units: maxUnits,
    used_units: row.used_units,
    remaining_units: Math.max(0, maxUnits - row.used_units),
    is_default: row.max_units === null,
  };
}

export function createCapacityRouter(): Router {
  const router = Router();
  router.get('/', requireUser, async (req, res) => {
    const date = req.query.date;
    if (!isDate(date)) throw httpError(400, 'invalid_input', '日期的格式要像 2026-11-20');
    const capacity = await capacityOf(req.db, date);
    req.log.info('capacity', { date, max_units: capacity.max_units, used_units: capacity.used_units, is_default: capacity.is_default });
    res.json(capacity);
  });
  router.put('/:date', requireRole('manager'), async (req, res) => {
    const date = req.params.date;
    if (!isDate(date)) throw httpError(400, 'invalid_input', '日期的格式要像 2026-11-20');
    const value = (req.body as { max_units?: unknown } | undefined)?.max_units;
    if (value === null) {
      await req.db.query('DELETE FROM capacity_overrides WHERE date = $1', [date]);
    } else if (typeof value === 'number' && Number.isInteger(value) && value >= 0 && value <= MAX_UNITS) {
      await req.db.query(
        `INSERT INTO capacity_overrides (date, max_units) VALUES ($1, $2)
         ON CONFLICT (date) DO UPDATE SET max_units = EXCLUDED.max_units`,
        [date, value],
      );
    } else {
      throw httpError(400, 'invalid_input', `上限要是 0 到 ${MAX_UNITS} 之間的整數（份）`);
    }
    req.log.info('capacity updated', { date });
    res.json(await capacityOf(req.db, date));
  });
  return router;
}
