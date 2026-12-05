// 訂單詳細（管理者、門市人員的自己門市）：訂單內容、完整電話、訂金與訂單紀錄，以及依身分與狀態能做的事。
// 看不到的單（另一家門市、不存在）後端一律回「找不到這張訂單」。
import { useEffect, useState } from 'react';
import { Link, useLocation, useParams } from 'react-router-dom';
import { api, ApiError } from '../api';
import { useAuth } from '../auth';
import { OrderActions } from '../components/OrderActions';
import {
  DEPOSIT_LABELS,
  formatDate,
  formatDateTime,
  formatMoney,
  formatPhone,
  LOG_ACTION_LABELS,
  relativeDay,
  STATUS_LABELS,
  type Capacity,
  type Order,
  type OrderLog,
} from '../orders';

interface Detail {
  order: Order;
  logs: OrderLog[];
}

export function OrderDetail() {
  const { id = '' } = useParams();
  const { user } = useAuth();
  const location = useLocation();
  const createdCapacity = (location.state as { created?: Capacity } | null)?.created;
  const [result, setResult] = useState<{ id: string; data?: Detail; error?: string } | null>(null);
  const [version, setVersion] = useState(0);
  const [notice, setNotice] = useState<{ id: string; message: string } | null>(null);

  useEffect(() => {
    let cancelled = false;
    api<Detail>(`/api/orders/${encodeURIComponent(id)}`)
      .then((data) => !cancelled && setResult({ id, data }))
      .catch((err) => {
        if (!cancelled) setResult({ id, error: err instanceof ApiError ? err.message : '讀不到這張訂單，請重新整理頁面' });
      });
    return () => {
      cancelled = true;
    };
  }, [id, version]);

  /** 動作完成：顯示結果，重新讀一次這張單（狀態、紀錄都以後端為準）。 */
  function onDone(message: string) {
    setNotice({ id, message });
    setVersion((value) => value + 1);
    window.scrollTo({ top: 0 });
  }

  const current = result?.id === id ? result : undefined;
  if (!current) return <p className="hint">載入中…</p>;
  if (current.error || !current.data) {
    return (
      <section>
        <h1>{current.error ?? '找不到這張訂單'}</h1>
        <p>
          <Link to="/orders">回訂單列表</Link>
        </p>
      </section>
    );
  }

  const { order, logs } = current.data;
  const relative = relativeDay(order.pickup_date);
  return (
    <section className="narrow">
      {notice?.id === id ? (
        <p className="notice" role="status">
          {notice.message}
        </p>
      ) : createdCapacity && (
        <p className="notice" role="status">
          訂單已建立。{formatDate(createdCapacity.date)}還剩 {createdCapacity.remaining_units} 份。
          <Link to="/orders/new">再新增一張</Link>
        </p>
      )}
      <div className="page-head">
        <h1>{order.order_no}</h1>
        <span className={`badge status-${order.status}`}>{STATUS_LABELS[order.status]}</span>
      </div>

      <dl className="fields card">
        <dt>取貨</dt>
        <dd>
          {formatDate(order.pickup_date)}
          {relative && ` ${relative}`}｜{order.pickup_store_name}
        </dd>
        <dt>客人</dt>
        <dd>
          {order.customer_name}｜
          {order.customer_phone.includes('*') ? (
            formatPhone(order.customer_phone)
          ) : (
            <a href={`tel:${order.customer_phone}`}>{formatPhone(order.customer_phone)}</a>
          )}
        </dd>
        <dt>蛋糕</dt>
        <dd>
          {order.size} {order.flavor}（{order.units} 份）
        </dd>
        <dt>寫字</dt>
        <dd>{order.cake_text ? `「${order.cake_text}」` : '（沒有）'}</dd>
        <dt>過敏備註</dt>
        <dd className={order.allergy_note ? 'allergy' : undefined}>{order.allergy_note || '（沒有）'}</dd>
        <dt>金額</dt>
        <dd>
          {formatMoney(order.price)}
          {order.discount > 0 && `，折扣 ${formatMoney(order.discount)}`}｜應收 {formatMoney(order.amount)}
        </dd>
        <dt>訂金</dt>
        <dd>
          {DEPOSIT_LABELS[order.deposit_status]}
          {order.deposit_status === 'paid' && ` ${formatMoney(order.deposit_amount)}`}
          {order.deposit_status === 'waived' && order.deposit_note && `（${order.deposit_note}）`}
        </dd>
        <dt>建立</dt>
        <dd>
          {formatDateTime(order.created_at, { seconds: true })} {order.created_by_name}
        </dd>
      </dl>

      <OrderActions key={`${order.id}-${order.status}`} order={order} role={user?.role} onDone={onDone} />

      <h2>訂單紀錄</h2>
      <ol className="log-list">
        {logs.map((log) => (
          <li key={log.id}>
            <span className="hint">
              {formatDateTime(log.created_at, { seconds: true })}｜{log.actor_name}
            </span>
            <span>
              {LOG_ACTION_LABELS[log.action] ?? log.action}
              {log.from_status && log.to_status && log.from_status !== log.to_status
                ? `：${STATUS_LABELS[log.from_status]} → ${STATUS_LABELS[log.to_status]}`
                : ''}
            </span>
            {log.note && <span className="log-note">{log.note}</span>}
          </li>
        ))}
      </ol>

      <p className="actions">
        <Link to="/orders">回訂單列表</Link>
      </p>
    </section>
  );
}
