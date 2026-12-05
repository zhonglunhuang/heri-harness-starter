-- 兼職：門市人員裡的兼職（PRD「權限」：兼職看到的客人電話一律遮住中間 3 碼）。正職、管理者、師傅是 false。
ALTER TABLE users ADD COLUMN part_time BOOLEAN NOT NULL DEFAULT FALSE;
