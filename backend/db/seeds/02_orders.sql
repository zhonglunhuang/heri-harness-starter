-- 測試訂單：兩家門市都有待付訂金、已成立、可取貨、已取貨、已取消的單，每張都有符合狀態的訂單紀錄。
-- - 日期一律用台灣的今天加減幾天（today），什麼時候跑都一樣新；建立時間是「幾天前的 10 點多」。
-- - 客人是「測試客人甲」「測試客人乙」……，電話是 0900-000-101 起的假號碼，末 3 碼不重複。
-- - 明天已用 3 份（甲 6 吋＋庚 8 吋；癸已取消不算）。今天有兩張可取貨的單（丙在本店、辛在分店），取貨查詢用。
-- - 丑是分店接、本店取的單：兩家門市的門市人員都看得到（PRD AC-06）。
-- 可以重跑：已經有同一位客人的單就略過（單號也不會重複）。
WITH tw AS (
  SELECT (now() AT TIME ZONE 'Asia/Taipei')::date AS today
),
seed (customer_name, phone, store_name, creator_email, created_days_ago, seq, pickup_offset,
      size, flavor, cake_text, allergy_note, status, deposit_status, deposit_note, cancel_note) AS (
  VALUES
    -- 本店取貨
    ('測試客人甲', '0900000101', '本店', 'xiaoyun@heri.example', 1, 1,  1, '6 吋',  '草莓',   '生日快樂',       '',           'pending_deposit', 'unpaid', '', ''),
    ('測試客人乙', '0900000102', '本店', 'xiaoyun@heri.example', 2, 1,  2, '8 吋',  '巧克力', '小安 6 歲生日快樂', '不要堅果',   'confirmed',       'paid',   '', ''),
    ('測試客人丙', '0900000103', '本店', 'peishan@heri.example', 3, 1,  0, '6 吋',  '芋泥',   '爸爸生日快樂',   '',           'ready',           'paid',   '', ''),
    ('測試客人丁', '0900000104', '本店', 'xiaoyun@heri.example', 4, 1, -1, '8 吋',  '檸檬',   '',               '',           'picked_up',       'paid',   '', ''),
    ('測試客人戊', '0900000105', '本店', 'xiaoyun@heri.example', 2, 2,  3, '10 吋', '草莓',   '結婚紀念日快樂', '',           'cancelled',       'unpaid', '', '客人改訂別天（測試資料）'),
    ('測試客人子', '0900000111', '本店', 'peishan@heri.example', 1, 3,  4, '6 吋',  '原味',   '歡迎回來',       '',           'confirmed',       'waived', '熟客，取貨再付（店長同意，測試資料）', ''),
    ('測試客人丑', '0900000112', '本店', 'yazhen@heri.example',  1, 4,  3, '6 吋',  '草莓',   '生日快樂',       '',           'pending_deposit', 'unpaid', '', ''),
    -- 分店取貨
    ('測試客人己', '0900000106', '分店', 'yazhen@heri.example',  1, 2,  2, '6 吋',  '巧克力', '',               '不要花生',   'pending_deposit', 'unpaid', '', ''),
    ('測試客人庚', '0900000107', '分店', 'yazhen@heri.example',  2, 3,  1, '8 吋',  '抹茶',   '畢業快樂',       '',           'confirmed',       'paid',   '', ''),
    ('測試客人辛', '0900000108', '分店', 'yazhen@heri.example',  3, 2,  0, '8 吋',  '巧克力', '生日快樂',       '不要堅果',   'ready',           'paid',   '', ''),
    ('測試客人壬', '0900000109', '分店', 'yazhen@heri.example',  4, 2, -2, '6 吋',  '草莓',   '',               '',           'picked_up',       'paid',   '', ''),
    ('測試客人癸', '0900000110', '分店', 'yazhen@heri.example',  2, 4,  1, '8 吋',  '芒果',   '',               '',           'cancelled',       'unpaid', '', '客人說不要了（測試資料）')
),
prepared AS (
  SELECT
    s.*,
    st.id AS store_id,
    u.id AS creator_id,
    tw.today - s.created_days_ago AS created_date,
    ((tw.today - s.created_days_ago) + time '10:00' + make_interval(mins => s.seq * 7)) AT TIME ZONE 'Asia/Taipei' AS created_at,
    tw.today + s.pickup_offset AS pickup_date,
    CASE s.size WHEN '6 吋' THEN 680 WHEN '8 吋' THEN 980 ELSE 1380 END AS price,
    CASE s.size WHEN '6 吋' THEN 1 ELSE 2 END AS units
  FROM seed s
  CROSS JOIN tw
  JOIN stores st ON st.name = s.store_name
  JOIN users u ON u.email = s.creator_email
  WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.customer_name = s.customer_name)
),
timed AS (
  -- 每一步的時間：訂金在建立後 15 分鐘、取消在建立後 2 小時、製作完成在取貨前一天 16:00、取貨在取貨日 15:00
  SELECT
    p.*,
    p.created_at + interval '15 minutes' AS deposit_at,
    p.created_at + interval '2 hours' AS cancelled_at,
    ((p.pickup_date - 1) + time '16:00') AT TIME ZONE 'Asia/Taipei' AS ready_at,
    (p.pickup_date + time '15:00') AT TIME ZONE 'Asia/Taipei' AS picked_up_at
  FROM prepared p
),
inserted AS (
  INSERT INTO orders (order_no, pickup_store_id, customer_name, customer_phone, pickup_date, size, flavor, units,
                      cake_text, allergy_note, price, discount, deposit_amount, deposit_status, deposit_note,
                      status, created_by, created_at, updated_at)
  SELECT
    'HR-' || to_char(t.created_date, 'YYMMDD') || '-' || lpad(t.seq::text, 3, '0'),
    t.store_id, t.customer_name, t.phone, t.pickup_date, t.size, t.flavor, t.units,
    t.cake_text, t.allergy_note, t.price, 0,
    CASE WHEN t.deposit_status = 'paid' THEN ceil(t.price / 2.0)::int ELSE 0 END,
    t.deposit_status, t.deposit_note, t.status, t.creator_id, t.created_at,
    CASE t.status
      WHEN 'pending_deposit' THEN t.created_at
      WHEN 'confirmed' THEN t.deposit_at
      WHEN 'ready' THEN t.ready_at
      WHEN 'picked_up' THEN t.picked_up_at
      ELSE t.cancelled_at
    END
  FROM timed t
  ORDER BY t.created_at
  ON CONFLICT (order_no) DO NOTHING
  RETURNING id, customer_name, deposit_amount
)
INSERT INTO order_logs (order_id, actor_id, action, from_status, to_status, note, created_at)
SELECT i.id, step.actor_id, step.action, step.from_status, step.to_status, step.note, step.at
FROM inserted i
JOIN timed t ON t.customer_name = i.customer_name
CROSS JOIN LATERAL (VALUES
  (1, 'created', NULL, 'pending_deposit', '', t.created_at, t.creator_id, true),
  (2, 'deposit_paid', 'pending_deposit', 'confirmed', '收到訂金 ' || i.deposit_amount || ' 元', t.deposit_at, t.creator_id,
     t.deposit_status = 'paid'),
  (2, 'deposit_waived', 'pending_deposit', 'confirmed', t.deposit_note, t.deposit_at, t.creator_id,
     t.deposit_status = 'waived'),
  (3, 'ready', 'confirmed', 'ready', '', t.ready_at, (SELECT id FROM users WHERE email = 'dacheng@heri.example'),
     t.status IN ('ready', 'picked_up')),
  (4, 'picked_up', 'ready', 'picked_up', '', t.picked_up_at, t.creator_id, t.status = 'picked_up'),
  (2, 'cancelled', 'pending_deposit', 'cancelled', t.cancel_note, t.cancelled_at, t.creator_id, t.status = 'cancelled')
) AS step (n, action, from_status, to_status, note, at, actor_id, applies)
WHERE step.applies
ORDER BY i.id, step.n;
