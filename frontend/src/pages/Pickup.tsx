// 取貨查詢（管理者、門市人員）：輸入單號或電話末 3 碼找單，核對蛋糕、收尾款，按「已取貨」。
// 找得到哪些單、電話遮不遮，都由後端決定。
import { useState, type FormEvent } from 'react';
import { Link } from 'react-router-dom';
import { api, ApiError } from '../api';
import { formatDate, formatMoney, formatPhone, STATUS_LABELS, type Order } from '../orders';

export function Pickup() {
  const [q, setQ] = useState('');
  const [orders, setOrders] = useState<Order[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  async function search(text: string) {
    const res = await api<{ orders: Order[] }>(`/api/orders?q=${encodeURIComponent(text)}`);
    setOrders(res.orders);
  }

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const text = q.trim();
    if (!/^[A-Za-z0-9-]{3,20}$/.test(text)) return setError('請輸入單號或電話末 3 碼');
    setPending(true);
    setError(null);
    setNotice(null);
    try {
      await search(text);
    } catch (err) {
      setError(err instanceof ApiError ? err.message : '查詢失敗，請稍後再試');
    } finally {
      setPending(false);
    }
  }

  async function markPickedUp(order: Order) {
    setPending(true);
    setError(null);
    try {
      await api(`/api/orders/${order.id}/pickup`, { method: 'POST' });
      setNotice(`${order.order_no} 已取貨`);
      await search(q.trim());
    } catch (err) {
      setError(err instanceof ApiError ? err.message : '發生錯誤，請稍後再試');
    } finally {
      setPending(false);
    }
  }

  return (
    <section className="narrow">
      <h1>取貨查詢</h1>
      <form className="form" onSubmit={onSubmit} noValidate>
        <label>
          單號或電話末 3 碼
          <input name="q" value={q} onChange={(event) => setQ(event.target.value)} inputMode="text" autoComplete="off" />
        </label>
        <button type="submit" className="primary" disabled={pending}>
          查詢
        </button>
      </form>
      {notice && (
        <p className="notice" role="status">
          {notice}
        </p>
      )}
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {orders && orders.length === 0 && <p className="hint">找不到符合的訂單</p>}
      {orders && orders.length > 0 && (
        <ul className="order-list">
          {orders.map((order) => (
            <li key={order.id} className="card">
              <span className="order-card-head">
                <Link to={`/orders/${order.id}`} className="order-no">
                  {order.order_no}
                </Link>
                <span className={`badge status-${order.status}`}>{STATUS_LABELS[order.status]}</span>
              </span>
              <p>
                {order.customer_name}｜{formatPhone(order.customer_phone)}
              </p>
              <p>
                取貨 {formatDate(order.pickup_date)}｜{order.pickup_store_name}｜{order.size} {order.flavor}
                {order.cake_text && `｜「${order.cake_text}」`}
              </p>
              <p>尾款 {formatMoney(order.amount - order.deposit_amount)}</p>
              {order.status === 'ready' && (
                <button type="button" className="primary" onClick={() => markPickedUp(order)} disabled={pending}>
                  已取貨
                </button>
              )}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
