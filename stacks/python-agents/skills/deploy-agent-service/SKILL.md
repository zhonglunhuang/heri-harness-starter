---
name: deploy-agent-service
description: 要把 agent 服務（Python 後端）部署到 stage 或 prod、選模型供應商與推論地區、架 Langfuse、設後端的環境變數、跑後端的 migration、灰度上線或回滾、或評估要不要換執行環境（LangSmith Agent Server、Temporal、DBOS、AgentCore）時使用。只部署前端（網頁、App）不用這份。
---
<!-- stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 .agents/skills/deploy-agent-service/SKILL.md -->

# 部署 agent 服務

## 0. 部署是對外動作，先問

merge 進 `stage`、推 `stage`／`prod`、部署、回滾（切設定版本）、改雲端設定、申請 ZDR、改 DNS 都是對外動作。
依 AGENTS.md「分支與出貨流程」：檢查綠燈後先問使用者「上實機嗎？」，同意才做；**授權單次有效，不跨票、不跨回合**。
本 skill 的清單是「問之前先備齊的資料」，不是授權。要花錢或動到客戶資料的步驟逐項問。

## 1. 供應商與推論地區決策表

先問客戶三題：(a) 對話內容可否離開台灣？(b) 可否離開亞洲？(c) 要不要 ZDR（供應商不留存）？答案寫進專案設定與部署文件。

| 客戶要求 | 選項 | 注意 |
|---|---|---|
| 無特別限制 | Anthropic API（`global`），或 Claude Platform on AWS（客戶已用 AWS、要 Marketplace 計費） | 要 ZDR 要向 Anthropic 申請（每個 org 一份） |
| 限美國 | `inference_geo: us`（價格 ×1.1） | 靜態資料也在美國 |
| 不出亞洲或在日本 | **Bedrock 東京／大阪 `jp.`**，型號用 **Opus 5.5 或 Haiku 5.5**（Sonnet 5.5 沒有 `jp.`） | 用 `GetInferenceProfile` 從實際來源區域確認目的區域；`jp.` 是東京＋大阪跨區 |
| 資料留在台灣（含推論） | **目前沒有 Claude 供應商做得到**：Claude 沒有台灣境內推論；Bedrock 台北（ap-east-2）只能當來源區域走 `global.` | 選項：AWS AI Factories 進客戶機房（台灣可用性查不到）；非 Claude 自架模型；與客戶書面協議「靜態資料留台灣、遮罩後送出境推論」。**簽約前就要問清楚** |
| 應用資料在台灣、推論可出境 | 應用與 Postgres 放台北或客戶機房；模型走 Bedrock `global.` 或 Anthropic API | 送出前遮罩個資；trace 平台也要在台灣 |
| Azure／GCP 為主 | Foundry（Global Standard）／Vertex | Foundry 沒有亞洲 Data Zone；台灣區沒有 Claude，Vertex 新加坡的可用性文件有矛盾，先實測 |
| 要供應商不留存、不想申請 ZDR | Bedrock（AWS 為資料處理者） | 跨區推論可能在 opt-in 區域暫存供濫用偵測 |
| 不可上雲 | AI Factories 或自架開源模型 | 價格與台灣可用性查不到 |

- **模型 ID 全放設定**，不寫死：各平台格式不同（`claude-opus-5-5`、`anthropic.claude-opus-5-5`、`jp.anthropic.claude-opus-5-5`、Foundry 的 deployment name）。
- 雲端版（Bedrock、Vertex、Foundry）**沒有伺服器端 fallbacks**：fallback 在應用層做（`ModelFallbackMiddleware`），而且 fallback 路徑上 **Claude 目標**的請求也要符合 Claude 硬規則（T-P7）；非 Claude 目標的請求檢查依供應商另定（落地時核對）。
- 功能以 Bedrock 能力為最小公分母設計（不用伺服器端工具、Files API、MCP connector、Batch），才切得了供應商。
- 上線前**實測並存證推論地點**：Bedrock 用 `GetInferenceProfile`；Anthropic API 看回應的 `usage.inference_geo`。
- **落地時核對**：Bedrock 價目頁（`jp.`／`au.`／區域端點是否 +10%）；台北 ap-east-2 runtime 實際可呼叫性
  （`aws bedrock list-inference-profiles --region ap-east-2` 加一次真呼叫）；bedrock-mantle 東京是否真有 In-Region（兩份官方文件不一致）；
  Vertex 新加坡對 Opus 5.5／Sonnet 5.5 是否可直接呼叫；Foundry 可部署區域；LangSmith Cloud 資料所在區域。

## 2. Langfuse 自架：位置、保存與刪除

- Langfuse 的位置要與資料落地決定一致：客戶要求資料在台灣，trace 就不能送到海外的 Langfuse Cloud 或 LangSmith Cloud。
- 官方 compose 只適合本機或單一測試 VM（7 個服務：web、worker、可選 ai-gateway、ClickHouse、MinIO、Redis、Postgres；建議 4 核／16GiB），
  沒有高可用、擴縮、備份；**正式環境用 Kubernetes（Helm）或各雲指引**。本機用 `make py-obs-up` 才啟動，不隨一般開發起。
  實際記憶體占用沒量過（只有官方規格）。
- 官方 compose 裡每個 `# CHANGEME`（`SALT`、`ENCRYPTION_KEY`、`NEXTAUTH_SECRET`、各密碼、S3 secret、`REDIS_AUTH`）**上線前必改**；
  3000 與 9090 埠預設綁所有網卡，本機也要改綁 127.0.0.1。不要把官方 compose 整份複製進專案，用官方檔加覆寫檔。
- **開源版沒有伺服器端遮罩與 retention 管理**（都要 Enterprise license key）：①個資在 **SDK 端**遮罩
  （`Langfuse(mask=...)`；走第三方 OTel 儀表用 `mask_otel_spans`），送出前就遮；②保存期限靠**自己的刪除排程**（刪 Postgres 與 ClickHouse，MinIO 事件檔一併處理）。
  兩者都要有測試（T-P6 遮罩回歸、T-P8 刪除），並列入觀察。
- 依客戶刪除（個資刪除請求）要同時清：業務庫裡該客戶的所有資料列（對話層、業務資料表、冪等與去重、確認與核准紀錄、死信等）、checkpoint 庫、Langfuse（ClickHouse、MinIO）、長期記憶 Store（該客戶的 namespace），
  範圍以 `agent-conversation`〈6. 保存與刪除〉為準。業務資料表有保存義務的紀錄（例：交易）改成去識別而不是刪除，哪些表、保存多久由產品票定、請法務確認；
  稽核表要不要保留、保留的稽核裡 `sub`／`act` 要不要假名化，請法務確認、結論寫進產品票，決定前不要自己排除。備份受同一保存期限。T-P8 在 staging 驗一次。
- OTLP 只收 HTTP（`/api/public/otel`＋`x-langfuse-ingestion-version=4`），不是 gRPC 4317。OTel GenAI 慣例仍是 Development，semconv 版本要鎖。

## 3. 環境變數清單

用 pydantic-settings 讀；缺必填就啟動失敗並指出變數名。密鑰放密管，不進程式碼與映像。
表中必填項是 AGENTS.md〈核心原則〉第 4 條（設定要有預設值）的例外：沒有安全的預設值。

| 變數 | 必填 | 說明 |
|---|---|---|
| `DATABASE_URL` | 是 | 業務庫（Alembic 只連這個）；工具服務與 agent 行程用不同的資料庫帳號（權限按表給，見 `add-tool`） |
| `CHECKPOINT_DATABASE_URL` | **是，不給預設、不准等於業務庫** | `<app>_langgraph`；規則與啟動檢查見 `add-backend-api`〈3. checkpoint 庫分離與第二道保險〉 |
| 模型供應商憑證與區域、模型 ID | 是 | 依 §1；Bedrock 用 IAM 角色，禁長期 bearer token |
| `MCP_TOOLS_URL` | 是 | 工具服務位址（結尾斜線依實際掛載路徑，實測過 `/mcp/`） |
| JWT 簽發／驗證金鑰、issuer、audience | 是 | 對話綁定身分簽短效 JWT，工具端驗 audience |
| 完整參數雜湊的 HMAC 金鑰 | 是，沒有預設值 | 放密管；agent 後端（建確認、核准紀錄）與工具服務（驗確認、寫稽核）都要；輪替時保留舊金鑰供查證 |
| 通道憑證（LINE channel secret／token） | 啟用通道時 | 驗簽用 |
| `OTEL_TRACES_EXPORTER` | 是，沒設就啟動失敗 | OTel 標準變數：正式環境設 `otlp`，本機可設 `console` 或 `none`（讀取方式落地時核對） |
| `OTEL_EXPORTER_OTLP_ENDPOINT` 與 headers | `OTEL_TRACES_EXPORTER=otlp` 時必填 | Langfuse 金鑰放 headers |
| `AGENT_CONFIG_VERSION` | 是 | 見 §5 |
| 成本上限、呼叫上限、保存天數 | 是 | 由 agent-safety 與保存政策決定 |

## 4. 部署順序與 migration

1. `make check` 綠（在有 Docker 的環境或 CI；`check-fast` 不算）；`py-eval-stale` 綠；這次改動命中 `agent-eval`〈何時用〉就先跑 `make py-eval`（花錢，先問）。
2. 建好兩個 database：`make py-db-init`（冪等）確認 `<app>_langgraph` 存在。
3. **migration 由部署流程單獨跑一次**（`alembic upgrade head`，只連業務庫），不在容器啟動時跑；
   新舊版本程式會短暫共存，migration 要向下相容（先加欄位、再切程式、最後才移除舊欄位，分兩次部署）。
4. 部署工具服務，再部署 agent／API（工具 schema 改了，舊版 agent 會呼叫失敗）。
5. 升 `langgraph` 或 checkpoint 套件前，先跑 T-P12（舊版寫入的 checkpoint 升版後能接續）。
6. 滾動更新要 graceful shutdown：處理中的對話等結束或交回收件匣；回 200 之後崩潰的訊息由啟動掃描補處理。

## 5. agent 設定版本、灰度上線與回滾

- **agent 設定＝prompt＋工具白名單＋模型設定（含 thinking、effort、max_tokens）**，整組當一個有版本號的單位（內容雜湊或遞增版號），
  放在 `agents/` 的 registry；版本與 `py-eval-stale` 的雜湊對得上（雜湊含**所有部署環境設定裡的型號字串**：改任一環境的型號都要重跑 `make py-eval`）。
- 每個 trace 與每筆對話都標記 agent 設定版本（Langfuse tag 或 span 屬性），客訴時才知道當時是哪一版。
- **灰度**：新版先放小比例流量（參考業界做法 5–10%），按對話（thread）固定分到哪一版，不要同一段對話中途換版。
  看這幾項再放大：轉真人比率、工具錯誤率、每通成本與 token、線上抽樣評分。任一項明顯變差就停。
- **回滾＝把設定版本切回前一版**（舊版設定要保留、不可變），不需要重新部署程式——**只限**只動 prompt／工具白名單／模型設定、
  且舊版設定仍在部署物裡的版本。動到程式或 schema 的版本，回滾要重新部署；改了狀態結構的版本，新版寫入的 checkpoint 舊版要讀得懂
  （不然回滾後那些對話接不起來），做法寫進該版上線說明。回滾是對外動作，先問（見 §0）。
- 灰度比例的實作方式（環境變數、資料庫表或功能旗標）是設計題，第一版選最簡單的並寫測試（同一 thread 永遠同版）。

## 6. 上線檢查清單

- [ ] 客戶資料落地三題已問，供應商與推論地區已寫入設定，推論地點已實測存證
- [ ] Langfuse 位置與資料落地一致；§2 列的那組密鑰全換；`OTEL_TRACES_EXPORTER` 是 `otlp`；SDK 端遮罩測試綠；刪除排程與保存天數已啟用
- [ ] 若有 ZDR 需求：已申請並確認沒用到 ZDR 不涵蓋的功能（Batch、Files、MCP connector、code execution）
- [ ] `CHECKPOINT_DATABASE_URL` 已設且是獨立 database；備份與加密涵蓋兩個庫
- [ ] migration 已單獨跑；`py-migrations-lint` 綠
- [ ] 通道：驗簽、`webhookEventId` 去重、2 秒內回 2xx、背景處理；細節見 T-P4／T-P19
- [ ] 崩潰接回機制已演練；寫入類工具冪等；同一對話的執行租約有效（DB `now()`、watchdog 續約、fencing；見 troubleshoot-agents）
- [ ] 429／5xx 重試與退避；供應商 fallback 已測；配額與預估尖峰比對過
- [ ] 成本：用實際中文對話量 token、量 prompt cache 命中率、設每通、每日、每 tenant 上限與告警
- [ ] agent 設定版本已標記；灰度比例與回滾步驟已演練一次
- [ ] 轉真人條件、成本上限、個資不進 trace 都經 agent-safety 檢查；退款、補償、政策例外、刪除個資、對客戶以外的人發通知只有「提出申請」工具（案主已決定）
- [ ] 上線後 24 小時內看線上抽樣有資料（0 筆要告警）

## 7. 何時換執行環境

第一版：自架 FastAPI＋LangGraph＋Postgres checkpointer。出現下列訊號才評估，並開票討論，不自己決定：

- **LangSmith Agent Server**：需要完整 double texting 語意、cron、長時間人工審核後續跑，自己維護成本超過授權費。
  Cloud 要 Plus 以上；**自架或 hybrid 要 Enterprise**；standalone 要授權金鑰並連外驗證。要先確認 LangSmith 資料所在區域是否符合落地要求。
- **Temporal 或 DBOS**：對話要等客戶或真人數日後原地續跑、程序崩潰必須自動接回、大量並行。
  checkpoint 不等於崩潰續跑，現況靠啟動掃描與租約補。Temporal 的 LangGraph 外掛撰寫時仍是公開預覽；DBOS 本包沒查，**落地時核對**。
- **AWS AgentCore Runtime（資料落地退路）**：技術上搬得動（圖與 HTTP 入口分離、狀態外存、設定走環境變數、JWT 身分）。
  **台北沒有 AgentCore**，最近是東京或新加坡；且 Runtime 在東京不代表推論留在東京（Claude 推論仍看 `jp.` 或 `global.`）。
  只是「技術上可搬」，不是已解決；入口協定契約（port、路徑）與 VPC 連資料庫沒驗過，**落地時核對**。
- 不評估：Claude Managed Agents（不符 ZDR）、Azure Foundry hosted agents（仍是預覽）。
