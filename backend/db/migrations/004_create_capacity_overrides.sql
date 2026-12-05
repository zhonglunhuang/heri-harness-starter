-- 產能調整：只存調整過上限的日子（例如母親節前、有兼職師傅支援），其他天用預設值：
-- 平日 12 份、週六日 18 份（PRD「規則」）。管理者在產能設定頁（/capacity）調整。
CREATE TABLE capacity_overrides (
  date DATE PRIMARY KEY,
  max_units INTEGER NOT NULL CHECK (max_units >= 0)
);
