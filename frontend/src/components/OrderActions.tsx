// 訂單詳細頁的「可以做的事」：依身分與狀態顯示能按的動作。
// 只是避免按錯：權限、狀態與金額一律由伺服器檢查，被擋下時顯示後端的原因。
import { useState, type FormEvent } from 'react';
import { api, ApiError } from '../api';
import { formatDate, formatMoney, type Capacity, type Order } from '../orders';

interface ActionProps {
  order: Order;
  onDone(message: string): void;
}

function errorText(err: unknown): string {
  return err instanceof ApiError ? err.message : '發生錯誤，請稍後再試';
}

export function OrderActions({ order, role, onDone }: ActionProps & { role: unknown }) {
  const isManager = role === 'manager';
  const canTakeOrders = isManager || role === 'clerk';
  const pendingDeposit = order.status === 'pending_deposit';
  const showDeposit = canTakeOrders && pendingDeposit;
  const showWaive = isManager && pendingDeposit;
  // 取消：管理者限待付訂金、已成立；門市人員限待付訂金（PRD 第六、七段）
  const showCancel = (isManager && (pendingDeposit || order.status === 'confirmed')) || (role === 'clerk' && pendingDeposit);
  if (!showDeposit && !showWaive && !showCancel) return null;

  return (
    <section className="actions-panel">
      <h2>可以做的事</h2>
      {showDeposit && <DepositForm order={order} onDone={onDone} />}
      {showWaive && <WaiveForm order={order} onDone={onDone} />}
      {showCancel && <CancelForm order={order} onDone={onDone} />}
    </section>
  );
}

/** 記錄訂金：至少付應收金額的一半（金額先填好一半）。 */
function DepositForm({ order, onDone }: ActionProps) {
  const min = Math.ceil(order.amount / 2);
  const [amount, setAmount] = useState(String(min));
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    if (!/^\d+$/.test(amount.trim())) return setError('請填收到的訂金（整數，單位是元）');
    const value = Number(amount.trim());
    setPending(true);
    setError(null);
    try {
      await api(`/api/orders/${order.id}/deposit`, { method: 'POST', body: { amount: value } });
      onDone(`已記錄訂金 ${formatMoney(value)}，訂單已成立`);
    } catch (err) {
      setError(errorText(err));
      setPending(false);
    }
  }

  return (
    <form className="form card" onSubmit={onSubmit} noValidate>
      <h3>記錄訂金</h3>
      <label>
        收到的訂金（元）
        <input
          name="deposit_amount"
          inputMode="numeric"
          aria-describedby="deposit-hint"
          value={amount}
          onChange={(event) => setAmount(event.target.value)}
          disabled={pending}
        />
        <span id="deposit-hint" className="hint">
          至少 {formatMoney(min)}（應收 {formatMoney(order.amount)} 的一半），最多 {formatMoney(order.amount)}
        </span>
      </label>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      <button type="submit" className="primary" disabled={pending}>
        {pending ? '記錄中…' : '記錄訂金'}
      </button>
    </form>
  );
}

/** 免收訂金（只有管理者）：熟客取貨再付，一定要寫原因。 */
function WaiveForm({ order, onDone }: ActionProps) {
  const [reason, setReason] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    if (reason.trim() === '') return setError('請填免收訂金的原因');
    setPending(true);
    setError(null);
    try {
      await api(`/api/orders/${order.id}/waive-deposit`, { method: 'POST', body: { reason: reason.trim() } });
      onDone('已免收訂金，訂單已成立');
    } catch (err) {
      setError(errorText(err));
      setPending(false);
    }
  }

  return (
    <form className="form card" onSubmit={onSubmit} noValidate>
      <h3>免收訂金</h3>
      <label>
        原因
        <textarea
          name="waive_reason"
          rows={2}
          aria-describedby="waive-hint"
          value={reason}
          onChange={(event) => setReason(event.target.value)}
          disabled={pending}
        />
        <span id="waive-hint" className="hint">
          例如：熟客，取貨再付（店長同意）
        </span>
      </label>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      <button type="submit" disabled={pending}>
        {pending ? '處理中…' : '免收訂金'}
      </button>
    </form>
  );
}

/** 取消訂單：一定要寫原因；在頁面上再確認一次（不用瀏覽器的跳出視窗）。取消後那一天的份量釋放。 */
function CancelForm({ order, onDone }: ActionProps) {
  const [reason, setReason] = useState('');
  const [confirming, setConfirming] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (reason.trim() === '') return setError('請填取消的原因');
    setError(null);
    setConfirming(true);
  }

  async function onConfirm() {
    if (pending) return;
    setPending(true);
    setError(null);
    try {
      const result = await api<{ capacity: Capacity }>(`/api/orders/${order.id}/cancel`, {
        method: 'POST',
        body: { reason: reason.trim() },
      });
      onDone(`已取消訂單。${formatDate(result.capacity.date)}還剩 ${result.capacity.remaining_units} 份`);
    } catch (err) {
      setError(errorText(err));
      setConfirming(false);
      setPending(false);
    }
  }

  return (
    <form className="form card" onSubmit={onSubmit} noValidate>
      <h3>取消訂單</h3>
      <label>
        原因
        <textarea
          name="cancel_reason"
          rows={2}
          aria-describedby="cancel-hint"
          value={reason}
          onChange={(event) => {
            setReason(event.target.value);
            setConfirming(false);
          }}
          disabled={pending}
        />
        <span id="cancel-hint" className="hint">
          {order.deposit_status === 'paid'
            ? `已收訂金 ${formatMoney(order.deposit_amount)}：退不退也寫在原因`
            : '例如：客人改訂別天；重複建立（與 HR-261119-003 相同）'}
        </span>
      </label>
      {error && (
        <p className="error" role="alert">
          {error}
        </p>
      )}
      {confirming ? (
        <div className="confirm" role="group" aria-label="確認取消">
          <p>取消這張訂單？取消後不能改回來，{order.units} 份會還給那一天。</p>
          <p className="actions">
            <button type="button" className="danger" onClick={onConfirm} disabled={pending}>
              {pending ? '取消中…' : '確定取消'}
            </button>
            <button type="button" onClick={() => setConfirming(false)} disabled={pending}>
              先不要
            </button>
          </p>
        </div>
      ) : (
        <button type="submit">取消訂單</button>
      )}
    </form>
  );
}
