# Postman Collection

用 Postman 直接呼叫 API，不經過畫面：用來證明「伺服器端真的擋住了」（例如 AC-02 到 AC-07）。

1. Postman → Import → 選 `practice.postman_collection.json`。
2. 點這個 Collection 的名稱 → Variables 分頁，在 Value 欄填：`base_url`（本機 `http://localhost:4000`；測試環境填 `https://heri.你的網域`，最後不要加 `/`）、`email`（README 的測試帳號）、`password`（本機是 `.env` 的 `SEED_USER_PASSWORD`；測試環境在主機執行 `sh deploy/password.sh` 看）。不要按 Share。
3. 送「取得 Token」：Token 自動存進 `token`，12 小時有效。
4. 其他請求的 Authorization 分頁選 Bearer Token、填 `{{token}}`。沒帶 Authorization 就是「沒有登入」，應該回 401。
5. 換身分：改 `email` 再送一次「取得 Token」。

Postman 會自動帶上存起來的 Cookie：測「沒有登入」之前，先在 Cookies 刪掉這個網址的 Cookie。
匯出前用文字編輯器搜尋 `password` 與 `token`，確認沒有真正的密碼或 Token。
