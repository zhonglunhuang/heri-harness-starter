<!-- stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 AGENTS.md 裡 stack:python-agents 的包段落 -->
### python-agents：嚴禁

改 `src/*/` 的 agents、tools、api/channels、conversation、observability 前先讀 `agent-safety` skill（Cursor、Codex 沒有閘門，只靠這行）。

- ❌ 身分取自工具參數、header、`_meta` 或模型輸出；只准用伺服器簽的 JWT，簽不到就失敗、不退回服務帳號。
- ❌ 沒先驗發起者能操作這段對話就跑 agent 或工具（不符 → 403）。
- ❌ 寫入類工具缺冪等（tool_call_id hash；自然鍵唯一約束；工具去重 trg＋識別碼，類別、自由文字不入鍵；撞鍵一種回應，模型比對摘要）。
- ❌ 讓 agent 直接做不可逆操作，或由模型判斷客戶已確認（確認＝伺服器紀錄）。
- ❌ 對 Claude 用強制 tool_choice、送 temperature 或 prefill。
- ❌ eval mock 工具，或寫入類軌跡用 subset 比對。
- ❌ 個資沒遮罩就送進 trace 或 log。

細節：`agent-safety`、`add-tool`、`agent-conversation`、`add-agent`、`agent-eval`。
