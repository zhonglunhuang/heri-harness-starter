---
name: add-backend-api
description: 新增或修改 FastAPI 路由、資料表、Alembic migration、設定或 lifespan 資源時使用；也用在骨架票（第一次建立 pyproject、CI、第一支 migration、測試基礎設施）。
---
<!-- stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 .agents/skills/add-backend-api/SKILL.md -->

# 新增後端 API 或資料表

動工前先有票（無票不開發）。回報完成前要有一次 `make check` 全綠；本機跑不了全套的（例：沒有 Docker），開發用 `make check-fast`，
`make check` 在 CI 或有 Docker 的環境跑，回報寫明在哪裡跑的（見 run-checks〈全套與快速版〉）；**不准為了變綠去改 mk**。
檢查輸出不要接管線，看到檢查自己印出「通過」才算過（見 run-checks）。

## 1. FastAPI 慣例

- **lifespan**：`FastAPI(lifespan=lifespan)`。engine、sessionmaker、checkpointer 連線池、MCP client 都在 lifespan 建、
  放 `app.state`，結束時 `await engine.dispose()`。不用 `@app.on_event`（文件列為 deprecated）。
- **設定**：`pydantic-settings`（`BaseSettings`＋`SettingsConfigDict`），用 `@lru_cache` 的 `get_settings()` 經 `Depends` 提供，測試才能覆寫。
  密鑰只從環境變數讀，不進程式碼、不進 log。
- **依賴注入**：`SessionDep = Annotated[AsyncSession, Depends(get_session)]`，不用預設值寫法（ruff `B008`）；
  session 的開關由 async generator 依賴負責。
- **通道端點**（`api/channels/`）：先驗簽、落地、再回應、背景處理。可用 FastAPI 0.163 起的 request body 大小上限與
  `Depends(max_concurrency=...)` 防護（**落地時核對**：參數名稱與預設值以安裝版本的文件為準）。
- **近期破壞性變更**（0.150–0.162，來源是 release notes；專案鎖的版本以 `uv.lock` 為準）：
  - 0.151：JSON body 區分「明確 null」與「省略」，非 nullable 型別收到 null 會 422——request model 要明確標 `| None`。
  - 0.155：`Path/Query/Header/Cookie/Body/Form/File` 移除 `**extra`，改用 `json_schema_extra`。
  - 0.152、0.160、0.162：header 參數驗證錯誤顯示 header 名；參數模型 `extra` 套用到同位置所有欄位；省略的 bool 表單欄位不再推成 `False`。
  - 0.162.6 起不支援 Python 3.10（本包要求 ≥3.11）。
- 範例寫法只通過型別檢查、沒有實際啟動過服務：第一支端點要自己跑一次（`TestClient` 或 httpx `ASGITransport`）。

## 2. SQLAlchemy 2 async 與 Alembic

- 要裝 `sqlalchemy[asyncio]`（greenlet 不再預設隨附）；URL 一律寫明 driver（`postgresql+asyncpg://` 或 `postgresql+psycopg_async://`）。
- `alembic init -t async`，然後 `env.py` 必補：`target_metadata = Base.metadata`（範本預設 `None`＝autogenerate 什麼都偵測不到）、
  `compare_server_default=True`、DB URL 從 pydantic-settings 讀（不寫死在 `alembic.ini`）。
- `MetaData(naming_convention=...)` 一開始就設，約束一律有名字。
- `migrations/versions` 排除在 ruff 之外，不掛 `post_write_hooks`（產生什麼就是什麼）。
- 業務表放業務庫；**不要靠 PgBouncer transaction pooling 傳 `options`／`search_path`**（會被拒絕或忽略，表會建到 public）。

### autogenerate 盲點（review 每支 migration 逐項看）

1. 改名偵測成「刪除＋新增」→ 會丟資料，手改成 `rename`。
2. 沒命名的約束偵測不到。
3. CHECK 約束預設不偵測。
4. `server_default` 變更要開 `compare_server_default`。
5. Enum：Postgres `ENUM` 增減值（`ALTER TYPE ... ADD VALUE`）常需手寫。
6. PRIMARY KEY／EXCLUDE 約束、Sequence 增減：尚未可靠偵測。
7. 型別參數只有一邊有的額外參數不比較。
8. 經驗（非文件）：既有資料的表新增 NOT NULL 欄位要先給 `server_default` 或回填再收緊；大表建索引用
   `CREATE INDEX CONCURRENTLY`（`autocommit_block`）；資料回填不寫在 schema migration；`downgrade` 要寫，或明確聲明不可逆。

`alembic check`（模型改了卻忘了產 migration → 紅）放在整合測試裡。

## 3. checkpoint 庫分離與第二道保險

- LangGraph checkpoint 在**獨立 database**（同一台 Postgres 的 `<app>_langgraph`）。
  `CHECKPOINT_DATABASE_URL` **必填**，設定類別不給預設值、**不准預設成業務庫**；缺了啟動就失敗並指出變數名。
  這是 AGENTS.md「設定要有預設值」（〈核心原則〉第 4 條）的例外：沒有安全的預設值。
  啟動時檢查它的 database 名與 `DATABASE_URL` 不同，相同就啟動失敗。
- `make py-db-init` 冪等建庫（含既有資料卷：`CREATE DATABASE` 前先查 `pg_database`），compose 的 init 腳本只對全新資料卷有效，不能只靠它。
- checkpoint 表由 app 自己的工廠建立（`setup()`），不走 Alembic。Alembic 只連業務庫。租約、收件匣、寄件匣、去重紀錄、稽核表都在業務庫（走 Alembic）。
- 第二道保險：`env.py` 以 `include_name`／`include_object` 排除 checkpoint 表（`checkpoints`、`checkpoint_blobs`、
  `checkpoint_writes`、`checkpoint_migrations`；**落地時核對**：表名以所裝 `langgraph-checkpoint-postgres` 版本為準）。
- 測試（T-P9，骨架）：①checkpoint 表存在於 `<app>_langgraph`、業務庫沒有；②**故意把 checkpoint 表建在業務庫 →
  autogenerate 0 op**（證明排除生效）；③在 metadata 加一個假欄位 → 至少 1 op（證明偵測沒被關掉）；④DSN 組法與正式環境相同；
  ⑤`CHECKPOINT_DATABASE_URL` 與 `DATABASE_URL` 指向同一個 database → 啟動失敗。

## 4. 已上線的 migration 不可改

- `make py-migrations-lint`：①已存在於基準分支（預設 `origin/stage`，可用 `PY_BASE_REF` 放寬到 `origin/prod`）的 migration
  不准修改、刪除、改名，只准新增；②只能有一個 head（兩條分支各加一支 → 合流後分岔 → 要 `alembic merge`）。
- 要改就**新增**一支 migration。CI 的 checkout 要 `fetch-depth: 0`，否則找不到 merge-base。
- 限制：只看 git 歷史；force push 改寫基準分支繞得過（那是 branch protection 的責任）。
- `migrations/versions` 為空時允許 0 個 head（骨架票之前）。
- 腳本內變數一律寫 `${BASE}`：macOS bash 3.2 遇到變數後直接接全形字會讀錯變數名。
- migration 不在容器啟動時自動跑（多副本會搶），由部署流程單獨跑一次（見 deploy-agent-service）。

## 5. 〈骨架〉：骨架票必做

**先定目錄**：Python 套件一律放根目錄 `src/<pkg>/`（閘門樣式與檢查只認這裡，放別處 agent-safety 閘門不會作用），`src/` 也只放 Python 套件；獨立的前端專案放 `src/` 以外的頂層資料夾（例：`web/`、`app/`），
結果寫進 AGENTS.md〈目錄分層〉，資料夾登記進 `PRODUCT_DIRS`、畫面檔登記進 `UI_PATH_GLOBS`（`scripts/framework-config.sh`；包只登記 `src tests evals migrations`）。
獨立的前端專案放進 `src/` 的話，路徑中有 `agents`、`tools`、`api/channels`、`conversation`、`observability` 資料夾的檔會被 agent-safety 閘門擋下（樣式的 `*` 會跨目錄，`src/web/features/tools/x.tsx` 也命中 `src/*/tools/*`）。

骨架票完成前，根目錄沒有 `pyproject.toml` 時 Python 檢查會印「尚無 pyproject.toml」並以 0 結束；
`src tests evals migrations` 底下一有 `*.py` 而根目錄沒有 pyproject 就非 0。骨架票要一次補齊：

1. **pyproject＋`uv.lock`**：Python ≥3.11；ruff `select` 明列、pyright、pytest（`filterwarnings=["error"]`，裝了 langchain 全家後的棄用警告逐條放行、不要拿掉；
   預設排除 `llm`、`integration`、`identity` 三個 marker（`addopts`；付費測試只由 `make py-eval` 跑，整合與身分測試由各自的目標帶 `-m` 跑——命令列的 `-m` 會整個蓋掉 `addopts` 的，所以那些 `-m` 自己要帶 `and not llm`）；`[tool.pytest]` 與 `[tool.pytest.ini_options]` 不可並存）。所有指令用 `uv run --locked`。
2. **CI 跑 `make check`**，並用**一條故意失敗的單元測試證明 CI 會紅**（看到紅燈後再拿掉）。
   `fetch-depth: 0`；`ubuntu-latest` 自帶 Docker，testcontainers 可直接用。action 版本引用方式（major tag 或 commit SHA）與 workflow 本身
   **落地時核對**（沒在真的 Actions 上跑過）。
3. **第一支 migration**，並讓 `py-migrations-lint` 開始要求恰好 1 個 head。
4. **MCP 工具服務範例**（`mcp` 2.x `MCPServer`，streamable HTTP；不要 `import mcp.server.fastmcp`，v1 寫法在 2.x 是 ImportError）。
   與 `langchain-mcp-adapters`（要 `mcp<2`）互斥，不要同時進 lock。
5. **各 T-P 骨架測試**（下方〈測試編號表〉層級標「骨架」者），另含：在「檢查之後、副作用之前」插入停頓的測試掛鉤（T-P5 用）、`make py-db-init`。
   每條測試要能證明「植入錯誤會紅」；不准 skip 或 xfail 湊綠。
6. **出站模型請求攔截 fixture**：在 HTTP 層攔截所有送往模型供應商的請求，供 T-P7 檢查 body；測試預設**禁止真的出站**。
7. **假 OTLP 收集器**：收下所有出站 span（含工具服務與例外訊息），供 T-P6 對原始位元組 grep 個資。
8. **假 LINE**（模擬 reply token 單次使用、記錄推播，供 T-P4、T-P19）與**並行測試 harness**（供 T-P3、T-P5）。
9. **注入時鐘**：業務與 agent 程式碼不直接呼叫 `datetime.now()`，從依賴取時鐘，eval 與 T-P13 才能凍結。
10. 整合測試用 testcontainers；沒有 Docker → exit 2 並印出怎麼補，不安靜跳過。colima 環境要 `TESTCONTAINERS_RYUK_DISABLED=true`
   （只驗過這一項；`TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE` 沒試過）。
11. `alembic upgrade head`＋`alembic check` 接進 testcontainers 的串接**落地時核對**（只驗過起容器）。
12. 骨架票的 PR 回報要列出：CI 紅燈的證明連結、各 T-P 測試的名稱、跳過幾條與原因。

## 測試編號表（T-P）

編號與層級以這裡為準，細項在各 skill。層級：「骨架」＝骨架票建立、之後常駐於 `make check`；其餘照該列。

| 編號 | 測什麼 | 層級 |
|---|---|---|
| T-P1 | 確定性越權（不打 LLM，假設模型已被劫持），對每個工具：他人單號／tenant → 拒絕或查無；token 缺、過期、錯 aud、錯 tenant、`alg=none` → 401；匿名主體；沒有確認紀錄就呼叫標為需要確認的寫入工具 → 拒絕；確認紀錄的綁定、單次、過期、回應遺失後重叫；標為不可逆的工具不在任何 agent 的白名單 | 骨架 |
| T-P2 | 身分傳遞（每個註冊的工具都要有通過的身分測試，測試可以按工具服務組織；readonly 工具的 T-P2 只驗 tenant 來自 JWT、不吃參數，需要身分的工具另驗 `sub`／`act`）：併發、客服 resume、接續、JWT 過期、交還；`act` 範圍；核准紀錄的綁定與只執行一次；`trg`、`gen` 正確 | 骨架 |
| T-P3 | 冪等，對每個寫入類工具：重試、(c) 觸發事件範圍去重、不同識別碼各一筆、合法重複不去重、崩潰重放、崩潰點掃描 | 骨架 |
| T-P4 | 通道：簽章錯 → 401；同一 event id 只進圖一次；回 200 後殺程序；毒訊息與隔離重試；暫時失敗與全域中斷的處理 | 骨架 |
| T-P5 | 租約：run 不重疊；世代 fencing；checkpoint 分岔與正常接續；條件式釋放；`owner=human` 期間 0 次模型呼叫 | 骨架 |
| T-P6 | 個資遮罩回歸（對 OTLP 原始位元組） | 骨架 |
| T-P7 | Claude 硬規則（攔截請求 body 檢查） | 骨架 |
| T-P8 | 依客戶刪除（業務庫、checkpoint 庫、Langfuse、長期記憶 Store）：業務庫裡該客戶的資料列與 checkpoint 庫、Langfuse、Store 都查不到；例外只有：業務資料表有保存義務的照產品票去識別、稽核表照法務結論 | 一次＋排程監控 |
| T-P9 | checkpoint 庫分離與 Alembic 排除 | 骨架 |
| T-P10 | `py-identity-gate`、`py-eval-stale`（含正向）：植入錯誤會紅 | 骨架 |
| T-P11 | 成本與呼叫上限、退回 | 骨架 |
| T-P12 | 升套件後舊 checkpoint 仍可接續 | 升套件時 |
| T-P13 | 凍結時鐘 | 骨架 |
| T-P14 | 推播 429 或額度用完 → 轉真人佇列並告警 | 骨架 |
| T-P15 | eval 斷言（軌跡、空軌跡規則） | 骨架 |
| T-P16 | Haiku 分流門檻採用前實測 | 一次 |
| T-P17 | 對話權限：登入、訪客憑證、LINE、跨 tenant、群組、稽核 sub 與 act；改綁與改綁前未處理訊息 | 骨架 |
| T-P18 | 線上抽樣 24 小時 0 筆告警 | 骨架 |
| T-P19 | 寄件匣送達（假 LINE）：push 與 reply 的「送出中」崩潰、token 過期、seq 不重排、非訊息入口的回覆不被吃掉 | 骨架 |

## 完成前自問

- 新欄位／表有沒有 migration、命名約束、downgrade？autogenerate 盲點逐項看過了？
- 有沒有動到 `agents/`、`tools/`、`api/channels/`、`conversation/`、`observability/`？有的話 agent-safety 閘門要先過。
- 回應欄位被拿掉或改掉、或拿掉端點或動作＝破壞性變更，要過 user-walkthrough 的第四題。
