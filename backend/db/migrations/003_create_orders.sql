-- 訂單與訂單紀錄（PRD「資料」）。金額一律用整數（元）；訂單不刪除，用「取消」並留下紀錄。
CREATE TABLE orders (
  id SERIAL PRIMARY KEY,
  -- 單號：HR-建立那天的台灣日期（YYMMDD）-當天的流水號，例如 HR-261119-003
  order_no TEXT NOT NULL UNIQUE,
  pickup_store_id INTEGER NOT NULL REFERENCES stores(id),
  -- 個資：客人姓名與電話（電話只存數字）。誰看得到見 PRD「權限」；Log 一律不記
  customer_name TEXT NOT NULL,
  customer_phone TEXT NOT NULL,
  pickup_date DATE NOT NULL,
  size TEXT NOT NULL CHECK (size IN ('6 吋', '8 吋', '10 吋')),
  flavor TEXT NOT NULL,
  -- 份量：6 吋 1 份、8 吋以上 2 份（伺服器依尺寸算，不採用畫面送來的值）
  units INTEGER NOT NULL CHECK (units > 0),
  -- 蛋糕上的字：最多 20 個字，可以空白
  cake_text TEXT NOT NULL DEFAULT '' CHECK (char_length(cake_text) <= 20),
  allergy_note TEXT NOT NULL DEFAULT '',
  -- 價格依尺寸帶入；折扣只有管理者能給。應收金額 = price - discount
  price INTEGER NOT NULL CHECK (price >= 0),
  discount INTEGER NOT NULL DEFAULT 0 CHECK (discount >= 0 AND discount <= price),
  deposit_amount INTEGER NOT NULL DEFAULT 0 CHECK (deposit_amount >= 0),
  -- 訂金：unpaid 未付、paid 已付、waived 免收（deposit_note 寫原因）
  deposit_status TEXT NOT NULL DEFAULT 'unpaid' CHECK (deposit_status IN ('unpaid', 'paid', 'waived')),
  deposit_note TEXT NOT NULL DEFAULT '',
  -- 狀態：待付訂金、已成立、可取貨、已取貨、已取消（PRD「狀態機」）
  status TEXT NOT NULL DEFAULT 'pending_deposit'
    CHECK (status IN ('pending_deposit', 'confirmed', 'ready', 'picked_up', 'cancelled')),
  created_by INTEGER NOT NULL REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 列表依取貨日篩選、產能依取貨日加總、門市人員依門市看
CREATE INDEX orders_pickup_date_idx ON orders(pickup_date);
CREATE INDEX orders_pickup_store_id_idx ON orders(pickup_store_id);
CREATE INDEX orders_created_by_idx ON orders(created_by);

-- 訂單紀錄：誰、什麼時候、做了什麼。只新增，不修改、不刪除
CREATE TABLE order_logs (
  id SERIAL PRIMARY KEY,
  order_id INTEGER NOT NULL REFERENCES orders(id),
  actor_id INTEGER NOT NULL REFERENCES users(id),
  -- created 建立、updated 修改、deposit_paid 收到訂金、deposit_waived 免收訂金、
  -- ready 製作完成、picked_up 已取貨、cancelled 取消
  action TEXT NOT NULL,
  from_status TEXT,
  to_status TEXT,
  note TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX order_logs_order_id_idx ON order_logs(order_id);
