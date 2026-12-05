-- 員工屬於哪一家門市：門市人員一定要有；老闆不屬於門市，所以可以空白。
-- 加在模板的 users 表（不另建員工表）：GET /api/auth/me 與 req.user 會自動帶出 store_id。
ALTER TABLE users ADD COLUMN store_id INTEGER REFERENCES stores(id);

CREATE INDEX users_store_id_idx ON users(store_id);
