// 廚房製作清單（師傅、管理者）：那一天已成立與可取貨的單，大字顯示尺寸、口味、寫字，過敏備註醒目；沒有電話。
// 做好按「製作完成」：已成立 → 可取貨（狀態由後端檢查）。
import { useEffect, useState } from 'react';
import { api, ApiError } from '../api';
import { addDays, formatDate, relativeDay, STATUS_LABELS, taipeiToday, type OrderStatus } from '../orders';

interface Item {
  id: number;
  order_no: string;
  status: OrderStatus;
  pickup_store_name: string;
  customer_name: string;
  size: string;
  flavor: string;
  units: number;
  cake_text: string;
  allergy_note: string;
}

export function Kitchen() {
  const today = taipeiToday();
  const [date, setDate] = useState(() => addDays(today, 1));
  const [result, setResult] = useState<{ date: string; items?: Item[]; units?: number; error?: string } | null>(null);
  const [version, setVersion] = useState(0);
  const [pendingId, setPendingId] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return;
    let cancelled = false;
    api<{ items: Item[]; units: number }>(`/api/kitchen?date=${date}`)
      .then((data) => !cancelled && setResult({ date, items: data.items, units: data.units }))
      .catch((err) => {
        if (!cancelled) setResult({ date, error: err instanceof ApiError ? err.message : '讀不到製作清單，請重新整理頁面' });
      });
    return () => {
      cancelled = true;
    };
  }, [date, version]);

  async function markReady(id: number) {
    setPendingId(id);
    setError(null);
    try {
      await api(`/api/kitchen/${id}/ready`, { method: 'POST' });
      setVersion((value) => value + 1);
    } catch (err) {
      setError(err instanceof ApiError ? err.message : '發生錯誤，請稍後再試');
    } finally {
      setPendingId(null);
    }
  }

  const current = result?.date === date ? result : undefined;
  return (
    <section>
      <h1>製作清單</h1>
      <div className="filters">
        <label>
          取貨日
          <input type="date" name="date" value={date} onChange={(event) => setDate(event.target.value)} />
        </label>
        <div className="quick-dates" role="group" aria-label="快速選日期">
          <button type="button" aria-pressed={date === today} onClick={() => setDate(today)}>
            今天
          </button>
          <button type="button" aria-pressed={date === addDays(today, 1)} onClick={() => setDate(addDays(today, 1))}>
            明天
          </button>
        </div>
      </div>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {!current && <p className="hint">載入中…</p>}
      {current?.error && (
        <p className="error" role="alert">
          {current.error}
        </p>
      )}
      {current?.items && (
        <>
          <p className="summary">
            {formatDate(date)}
            {relativeDay(date, today) && ` ${relativeDay(date, today)}`}：{current.items.length} 個蛋糕，共 {current.units} 份
          </p>
          {current.items.length === 0 ? (
            <p className="hint">這一天沒有要做的蛋糕（待付訂金的單還沒成立，不列）</p>
          ) : (
            <ul className="order-list">
              {current.items.map((item) => (
                <li key={item.id} className="card kitchen-item">
                  <span className="order-card-head">
                    <span className="order-no">
                      {item.order_no}｜{item.pickup_store_name}取
                    </span>
                    <span className={`badge status-${item.status}`}>{STATUS_LABELS[item.status]}</span>
                  </span>
                  <span className="kitchen-cake">
                    {item.size} {item.flavor}
                  </span>
                  <span className="kitchen-cake">{item.cake_text ? `「${item.cake_text}」` : '（不寫字）'}</span>
                  {item.allergy_note && <span className="allergy kitchen-allergy">過敏：{item.allergy_note}</span>}
                  <span className="hint">{item.customer_name}</span>
                  {item.status === 'confirmed' && (
                    <button type="button" className="primary" onClick={() => markReady(item.id)} disabled={pendingId !== null}>
                      {pendingId === item.id ? '處理中…' : '製作完成'}
                    </button>
                  )}
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </section>
  );
}
