-- 兩家門市與每一種身分的測試帳號。可以重跑：已經有的門市與帳號不會重複建立，改過的密碼也不會被改回去。
-- 密碼不寫在這裡：每個帳號的密碼都是環境變數 SEED_USER_PASSWORD（工具算好雜湊值放進 app.seed_password_hash）。
-- 人物取自課程的模擬客戶劇本，全部是虛構的；Email 用 .example 結尾，不會寄到任何人。
INSERT INTO stores (name) VALUES ('本店'), ('分店')
ON CONFLICT (name) DO NOTHING;

INSERT INTO users (email, name, role, store_id, part_time, password_hash)
SELECT v.email, v.name, v.role, s.id, v.part_time, current_setting('app.seed_password_hash')
FROM (VALUES
  (1, 'meijun@heri.example',  '何美君', 'manager', NULL,   FALSE),  -- 老闆：不屬於門市
  (2, 'peishan@heri.example', '李佩珊', 'manager', '本店', FALSE),  -- 本店店長
  (3, 'dacheng@heri.example', '吳大成', 'baker',   '本店', FALSE),  -- 主廚（廚房在本店）
  (4, 'xiaoyun@heri.example', '蔡小芸', 'clerk',   '本店', TRUE),   -- 本店兼職門市
  (5, 'yazhen@heri.example',  '許雅珍', 'clerk',   '分店', FALSE)   -- 分店正職門市
) AS v(sort, email, name, role, store_name, part_time)
LEFT JOIN stores s ON s.name = v.store_name
ORDER BY v.sort
ON CONFLICT (email) DO NOTHING;
