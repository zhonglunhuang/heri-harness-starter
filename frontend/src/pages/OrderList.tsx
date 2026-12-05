// 訂單列表（管理者、門市人員）：依取貨日、門市、狀態篩選；張數與金額合計；明天還剩幾份。
// 看得到哪些訂單、電話遮不遮，都由後端決定（門市人員只看自己門市，電話在 API 就遮住中間）。
// 篩選放在網址（?date=…&store_id=…&status=…），重新整理或從詳細頁回來都還在。
import { useEffect, useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import { api, ApiError } from '../api';
import {
  addDays,
  formatDate,
  formatDateTime,
  formatMoney,
  formatPhone,
  relativeDay,
  STATUS_LABELS,
  taipeiToday,
  type Capacity,
  type Order,
  type OrderStatus,
  type Store,
} from '../orders';

interface ListResult {
  orders: Order[];
  count: number;
  total_amount: number;
}

const STATUS_OPTIONS = Object.entries(STATUS_LABELS) as [OrderStatus, string][];

export function OrderList() {
  const [params, setParams] = useSearchParams();
  const date = params.get('date') ?? '';
  const storeId = params.get('store_id') ?? '';
  const status = params.get('status') ?? '';
  const query = new URLSearchParams(
    Object.entries({ date, store_id: storeId, status }).filter(([, value]) => value !== ''),
  ).toString();

  const today = taipeiToday();
  const tomorrow = addDays(today, 1);
  const [stores, setStores] = useState<Store[]>([]);
  const [tomorrowCapacity, setTomorrowCapacity] = useState<Capacity | null>(null);
  const [result, setResult] = useState<{ query: string; data?: ListResult; error?: string } | null>(null);

  useEffect(() => {
    let cancelled = false;
    api<{ stores: Store[] }>('/api/stores')
      .then((data) => !cancelled && setStores(data.stores))
      .catch(() => {});
    api<Capacity>(`/api/capacity?date=${tomorrow}`)
      .then((data) => !cancelled && setTomorrowCapacity(data))
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [tomorrow]);

  useEffect(() => {
    let cancelled = false;
    api<ListResult>(`/api/orders${query ? `?${query}` : ''}`)
      .then((data) => !cancelled && setResult({ query, data }))
      .catch((err) => {
        if (!cancelled) setResult({ query, error: err instanceof ApiError ? err.message : '讀不到訂單，請重新整理頁面' });
      });
    return () => {
      cancelled = true;
    };
  }, [query]);

  function setFilter(name: string, value: string) {
    const next = new URLSearchParams(params);
    if (value) next.set(name, value);
    else next.delete(name);
    setParams(next, { replace: true });
  }

  const current = result?.query === query ? result : undefined;
  const data = current?.data;

  return (
    <section>
      <div className="page-head">
        <h1>訂單列表</h1>
        <Link to="/orders/new" className="button-link primary">
          新增訂單
        </Link>
      </div>
      {tomorrowCapacity && (
        <p className="hint">
          明天 {formatDate(tomorrow)}還剩 {tomorrowCapacity.remaining_units} 份（上限 {tomorrowCapacity.max_units} 份）
        </p>
      )}

      <div className="filters">
        <label>
          取貨日
          <input type="date" name="date" value={date} onChange={(event) => setFilter('date', event.target.value)} />
        </label>
        <div className="quick-dates" role="group" aria-label="快速選日期">
          <button type="button" aria-pressed={date === today} onClick={() => setFilter('date', today)}>
            今天
          </button>
          <button type="button" aria-pressed={date === tomorrow} onClick={() => setFilter('date', tomorrow)}>
            明天
          </button>
          <button type="button" aria-pressed={date === ''} onClick={() => setFilter('date', '')}>
            全部日期
          </button>
        </div>
        <label>
          門市
          <select name="store_id" value={storeId} onChange={(event) => setFilter('store_id', event.target.value)}>
            <option value="">全部門市</option>
            {stores.map((store) => (
              <option key={store.id} value={store.id}>
                {store.name}
              </option>
            ))}
          </select>
        </label>
        <label>
          狀態
          <select name="status" value={status} onChange={(event) => setFilter('status', event.target.value)}>
            <option value="">全部狀態</option>
            {STATUS_OPTIONS.map(([value, label]) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
        </label>
      </div>

      {!current && <p className="hint">載入中…</p>}
      {current?.error && (
        <p className="error" role="alert">
          {current.error}
        </p>
      )}
      {data && (
        <>
          <p className="summary" aria-live="polite">
            共 {data.count} 張，金額合計 {formatMoney(data.total_amount)}（不含已取消）
          </p>
          {data.count > data.orders.length && (
            <p className="warning">只顯示前 {data.orders.length} 張：請用取貨日縮小範圍</p>
          )}
          {data.orders.length === 0 ? (
            <p className="hint">找不到符合的訂單</p>
          ) : (
            <ul className="order-list">
              {data.orders.map((order) => (
                <li key={order.id}>
                  <Link to={`/orders/${order.id}`} className={`card order-card${order.status === 'cancelled' ? ' muted' : ''}`}>
                    <span className="order-card-head">
                      <span className="order-no">{order.order_no}</span>
                      <span className={`badge status-${order.status}`}>{STATUS_LABELS[order.status]}</span>
                    </span>
                    <span>
                      取貨 {formatDate(order.pickup_date)}
                      {relativeDay(order.pickup_date, today) && ` ${relativeDay(order.pickup_date, today)}`}｜{order.pickup_store_name}
                    </span>
                    <span>
                      {order.customer_name}｜{formatPhone(order.customer_phone)}
                    </span>
                    <span>
                      {order.size} {order.flavor}
                      {order.cake_text && `｜「${order.cake_text}」`}
                    </span>
                    {order.allergy_note && <span className="allergy">過敏：{order.allergy_note}</span>}
                    <span className="hint">
                      應收 {formatMoney(order.amount)}｜建立 {formatDateTime(order.created_at, { seconds: true })} {order.created_by_name}
                    </span>
                  </Link>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </section>
  );
}
