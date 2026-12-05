-- 門市：本店、分店（PRD「資料」）。只有本店有廚房，兩家門市的訂單都由本店的師傅製作。
CREATE TABLE stores (
  id SERIAL PRIMARY KEY,
  name TEXT NOT NULL UNIQUE
);
