// 產能設定（只有管理者）：看某一天的上限與已用份量，調整上限或改回預設（平日 12、週六日 18）。
import { useEffect, useState, type FormEvent } from 'react';
import { api, ApiError } from '../api';
import { addDays, formatDate, taipeiToday, type Capacity } from '../orders';

export function CapacitySettings() {
  const [date, setDate] = useState(() => addDays(taipeiToday(), 1));
  const [capacity, setCapacity] = useState<Capacity | null>(null);
  const [maxUnits, setMaxUnits] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  useEffect(() => {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return;
    let cancelled = false;
    api<Capacity>(`/api/capacity?date=${date}`)
      .then((data) => {
        if (cancelled) return;
        setCapacity(data);
        setMaxUnits(String(data.max_units));
      })
      .catch((err) => !cancelled && setError(err instanceof ApiError ? err.message : '讀不到產能'));
    return () => {
      cancelled = true;
    };
  }, [date]);

  async function save(value: number | null) {
    setPending(true);
    setError(null);
    setNotice(null);
    try {
      const data = await api<Capacity>(`/api/capacity/${date}`, { method: 'PUT', body: { max_units: value } });
      setCapacity(data);
      setMaxUnits(String(data.max_units));
      setNotice(`${formatDate(date)}的上限是 ${data.max_units} 份${data.is_default ? '（預設）' : ''}`);
    } catch (err) {
      setError(err instanceof ApiError ? err.message : '儲存失敗，請稍後再試');
    } finally {
      setPending(false);
    }
  }

  function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!/^\d+$/.test(maxUnits.trim())) return setError('上限要是 0 以上的整數（份）');
    void save(Number(maxUnits.trim()));
  }

  return (
    <section className="narrow">
      <h1>產能設定</h1>
      <form className="form" onSubmit={onSubmit} noValidate>
        <label>
          日期
          <input type="date" name="date" value={date} onChange={(event) => setDate(event.target.value)} />
        </label>
        {capacity && capacity.date === date && (
          <p className="hint">
            {formatDate(date)}：上限 {capacity.max_units} 份{capacity.is_default ? '（預設）' : '（調整過）'}，已用 {capacity.used_units} 份，還剩{' '}
            {capacity.remaining_units} 份
          </p>
        )}
        <label>
          這一天的上限（份）
          <input name="max_units" inputMode="numeric" value={maxUnits} onChange={(event) => setMaxUnits(event.target.value)} />
          <span className="hint">6 吋算 1 份，8 吋以上算 2 份。預設平日 12 份、週六日 18 份</span>
        </label>
        {error && (
          <p className="error" role="alert">
            {error}
          </p>
        )}
        {notice && (
          <p className="notice" role="status">
            {notice}
          </p>
        )}
        <p className="actions">
          <button type="submit" className="primary" disabled={pending}>
            儲存
          </button>
          <button type="button" onClick={() => save(null)} disabled={pending || capacity?.is_default}>
            改回預設
          </button>
        </p>
      </form>
    </section>
  );
}
