// 新增訂單（管理者、門市人員）：依尺寸顯示價格與份量、那一天還剩幾份；寫字最多 20 個字。
// 價格、份量、產能與權限都由後端決定；這裡顯示的數字只是提示，被擋下時顯示後端的原因。
// 建立成功就到那張訂單的詳細頁（顯示「訂單已建立」與那一天還剩幾份）。
import { useEffect, useState, type FormEvent } from 'react';
import { useNavigate } from 'react-router-dom';
import { api, ApiError } from '../api';
import { useAuth } from '../auth';
import {
  addDays,
  formatDate,
  formatMoney,
  MAX_CAKE_TEXT,
  relativeDay,
  SIZE_OPTIONS,
  taipeiHour,
  taipeiToday,
  textLength,
  type Capacity,
  type Order,
  type Size,
  type Store,
} from '../orders';

/** 明天 11/8（日）；不是今天、明天、後天就只寫日期 */
function dayLabel(date: string, today: string): string {
  const relative = relativeDay(date, today);
  return relative ? `${relative} ${formatDate(date)}` : formatDate(date);
}

interface Created {
  order: Order;
  capacity: Capacity;
}

export function NewOrder() {
  const { user } = useAuth();
  const navigate = useNavigate();
  const isManager = user?.role === 'manager';
  const today = taipeiToday();

  const [stores, setStores] = useState<Store[]>([]);
  const [storeChoice, setStoreChoice] = useState<number | null>(null);
  const [customerName, setCustomerName] = useState('');
  const [customerPhone, setCustomerPhone] = useState('');
  const [pickupDate, setPickupDate] = useState(() => addDays(taipeiToday(), 1));
  const [size, setSize] = useState<Size>('6 吋');
  const [flavor, setFlavor] = useState('');
  const [cakeText, setCakeText] = useState('');
  const [allergyNote, setAllergyNote] = useState('');
  const [discount, setDiscount] = useState('');
  const [capacityFor, setCapacityFor] = useState<{ date: string; capacity: Capacity | null } | null>(null);
  const [capacityVersion, setCapacityVersion] = useState(0);
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  useEffect(() => {
    let cancelled = false;
    api<{ stores: Store[] }>('/api/stores')
      .then((result) => {
        if (!cancelled) setStores(result.stores);
      })
      .catch(() => {
        if (!cancelled) setError('讀不到門市清單，請重新整理頁面');
      });
    return () => {
      cancelled = true;
    };
  }, []);

  // 那一天還剩幾份：換日期就重新問後端（建立失敗時也重新問一次）
  useEffect(() => {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(pickupDate)) return;
    let cancelled = false;
    api<Capacity>(`/api/capacity?date=${pickupDate}`)
      .then((capacity) => {
        if (!cancelled) setCapacityFor({ date: pickupDate, capacity });
      })
      .catch(() => {
        if (!cancelled) setCapacityFor({ date: pickupDate, capacity: null });
      });
    return () => {
      cancelled = true;
    };
  }, [pickupDate, capacityVersion]);

  const userStore = typeof user?.store_id === 'number' ? user.store_id : null;
  const storeId = storeChoice ?? userStore ?? stores[0]?.id ?? null;
  const option = SIZE_OPTIONS.find((item) => item.value === size)!;
  const discountValue = isManager && discount.trim() !== '' ? Number(discount) : 0;
  const amount = option.price - (Number.isFinite(discountValue) ? discountValue : 0);
  const capacity = capacityFor?.date === pickupDate ? capacityFor.capacity : undefined;
  const cakeLength = textLength(cakeText.trim());
  const cakeTooLong = cakeLength > MAX_CAKE_TEXT;
  const needsBakerCheck = pickupDate === today || (pickupDate === addDays(today, 1) && taipeiHour() >= 18);

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    if (storeId === null) return setError('請選擇取貨門市');
    if (customerName.trim() === '') return setError('請填客人姓名');
    if (customerPhone.trim() === '') return setError('請填客人電話');
    if (pickupDate === '') return setError('請選擇取貨日');
    if (flavor.trim() === '') return setError('請填口味');
    if (cakeTooLong) return setError(`蛋糕上的字最多 ${MAX_CAKE_TEXT} 個字`);
    if (isManager && discount.trim() !== '' && !/^\d+$/.test(discount.trim())) return setError('折扣要是 0 以上的整數');

    const body: Record<string, unknown> = {
      pickup_store_id: storeId,
      customer_name: customerName.trim(),
      customer_phone: customerPhone.trim(),
      pickup_date: pickupDate,
      size,
      flavor: flavor.trim(),
      cake_text: cakeText.trim(),
      allergy_note: allergyNote.trim(),
    };
    if (isManager && discountValue > 0) body.discount = discountValue;

    setPending(true);
    setError(null);
    try {
      const result = await api<Created>('/api/orders', { method: 'POST', body });
      navigate(`/orders/${result.order.id}`, { state: { created: result.capacity } });
    } catch (err) {
      setError(err instanceof ApiError ? err.message : '發生錯誤，請稍後再試');
      setCapacityVersion((value) => value + 1);
      setPending(false);
    }
  }

  return (
    <section className="narrow">
      <h1>新增訂單</h1>
      <form className="form" onSubmit={onSubmit} noValidate>
        <fieldset className="choices">
          <legend>取貨門市</legend>
          {stores.map((store) => (
            <label key={store.id} className="choice">
              <input
                type="radio"
                name="pickup_store_id"
                value={store.id}
                checked={storeId === store.id}
                onChange={() => setStoreChoice(store.id)}
                disabled={pending}
              />
              {store.name}
            </label>
          ))}
        </fieldset>

        <label>
          客人姓名
          <input
            name="customer_name"
            autoComplete="off"
            value={customerName}
            onChange={(event) => setCustomerName(event.target.value)}
            disabled={pending}
          />
        </label>

        <label>
          客人電話
          <input
            type="tel"
            name="customer_phone"
            inputMode="tel"
            autoComplete="off"
            aria-describedby="phone-hint"
            value={customerPhone}
            onChange={(event) => setCustomerPhone(event.target.value)}
            disabled={pending}
          />
          <span id="phone-hint" className="hint">
            例如 0912-345-678
          </span>
        </label>

        <label>
          取貨日
          <input
            type="date"
            name="pickup_date"
            min={today}
            value={pickupDate}
            onChange={(event) => setPickupDate(event.target.value)}
            disabled={pending}
          />
          <span className="hint" aria-live="polite">
            {pickupDate === ''
              ? '請選擇取貨日'
              : capacity === undefined
                ? '確認產能中…'
                : capacity === null
                  ? '查不到這一天的產能'
                  : `${dayLabel(pickupDate, today)}還剩 ${capacity.remaining_units} 份（上限 ${capacity.max_units} 份）`}
          </span>
        </label>
        {capacity && capacity.remaining_units < option.units && (
          <p className="warning">
            這一天只剩 {capacity.remaining_units} 份，{size}要 {option.units} 份：請客人改日期或尺寸
          </p>
        )}
        {needsBakerCheck && <p className="warning">已過截單時間（取貨前一天 18:00），請先問師傅做不做得出來</p>}

        <fieldset className="choices">
          <legend>尺寸</legend>
          {SIZE_OPTIONS.map((item) => (
            <label key={item.value} className="choice">
              <input
                type="radio"
                name="size"
                value={item.value}
                checked={size === item.value}
                onChange={() => setSize(item.value)}
                disabled={pending}
              />
              {item.value}｜{formatMoney(item.price)}｜{item.units} 份
            </label>
          ))}
        </fieldset>

        <label>
          口味
          <input name="flavor" value={flavor} onChange={(event) => setFlavor(event.target.value)} disabled={pending} />
        </label>

        <label>
          蛋糕上的字（選填）
          <input
            name="cake_text"
            aria-describedby="cake-text-count"
            value={cakeText}
            onChange={(event) => setCakeText(event.target.value)}
            disabled={pending}
          />
          <span id="cake-text-count" className={cakeTooLong ? 'hint error' : 'hint'}>
            {cakeTooLong
              ? `最多 ${MAX_CAKE_TEXT} 個字，超過 ${cakeLength - MAX_CAKE_TEXT} 個字`
              : `還能打 ${MAX_CAKE_TEXT - cakeLength} 個字`}
          </span>
        </label>

        <label>
          過敏備註（選填）
          <textarea
            name="allergy_note"
            rows={2}
            aria-describedby="allergy-hint"
            value={allergyNote}
            onChange={(event) => setAllergyNote(event.target.value)}
            disabled={pending}
          />
          <span id="allergy-hint" className="hint">
            廚房有堅果，只能盡量避免、不能保證，請先告訴客人
          </span>
        </label>

        {isManager && (
          <label>
            折扣（選填，元）
            <input
              name="discount"
              inputMode="numeric"
              value={discount}
              onChange={(event) => setDiscount(event.target.value)}
              disabled={pending}
            />
          </label>
        )}

        <p className="total">應收金額：{formatMoney(Number.isFinite(amount) ? amount : option.price)}</p>

        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}
        <button type="submit" className="primary" disabled={pending}>
          {pending ? '建立中…' : '建立訂單'}
        </button>
      </form>
    </section>
  );
}
