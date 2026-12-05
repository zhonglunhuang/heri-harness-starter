---
name: add-tool
description: 新增、修改業務工具（MCP 工具服務裡的 tool），或動工具呼叫的身分驗證（伺服器簽給工具的 JWT）、資料列授權、冪等、寫入確認、不可逆操作、稽核事件前使用；定工具權限時也要先過這份。只做網頁或 App 的登入畫面不用這份。
---
<!-- stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 .agents/skills/add-tool/SKILL.md -->

# 新增業務工具（獨立 MCP 工具服務）

本 skill 為 0.1.0 初版。標「落地時核對」的是本版沒驗證到的。T-P 編號見 add-backend-api〈測試編號表〉。

## 核心立場

**工具要假設模型已被劫持。** 提示注入防不乾淨（攻擊成功率約 1.4–2.4%），所以「模型看不到身分」只是第一層，
真正的防線是：工具端用已驗證的身分，對**每一筆資料列與 tenant**做確定性授權，並讓重複呼叫不會重複寫入。
這些全部要能不打 LLM 就測出來（T-P1）。

## 何時用

- 新增或修改任何 `src/<pkg>/tools/` 下的工具、改工具參數／回傳（schema 變更算破壞性變更，要附 eval）。
- 動 JWT 簽發、`TokenVerifier`、`AuthSettings`、稽核事件、冪等邏輯。
- 動 `src/*/tools/*` 前，閘門會要求先套 `agent-safety`。

## 步驟 0：先派 agent-red-team 做靜態分析

**定權限之前**（工具類別、scope、能碰哪些表），先派 `agent-red-team`：「假設模型被劫持、任意改參數，這個工具能造成什麼傷害？」
結論決定下面的類別與確認機制；找到的攻擊落成 `evals/scenarios/*.yaml`（`critical: true`），票的〈走查〉列情境 id。

## 工具服務的結構

- **獨立行程**：同 repo、另一個 entrypoint（`uvicorn <pkg>.tools.server:app`）。**資料庫權限按表給**（工具服務與 agent 行程用不同的資料庫帳號）：
  業務資料表（預約、投訴、客戶資料…）、稽核、冪等與去重紀錄由工具服務寫，agent 行程不能寫（依客戶刪除由真人用維運帳號執行，刪除的稽核也由它寫）；agent 行程讀寫對話層的表（對話（含租約、owner、`binding_version`）、收件匣、寄件匣、checkpoint 指標、轉真人佇列），
  並**唯讀**查簽 JWT 要用的客戶狀態與 tenant 歸屬；確認紀錄、核准紀錄由 agent 後端（應用層）用自己的帳號建立、工具服務在交易內消耗。
  身分走真實 HTTP＋Bearer，與正式環境同一條路徑，不要改成函式直呼。
- **mcp 2.x 用 `MCPServer`**：`from mcp.server.mcpserver import MCPServer, Context`。**`mcp.server.fastmcp` 在 2.x 直接 ImportError**，
  程式碼裡出現就是錯（建議 lint 擋）。
- **transport 用 streamable HTTP**；SSE 已被規格淘汰、WebSocket 已移除。
- **schema 由型別標註產生**：`@mcp.tool()`，參數用 `Annotated[型別, Field(description=...)]`（寫給模型看的說明），
  回傳用 pydantic model 即得 `outputSchema`；`ctx: Context` 不會出現在 inputSchema。
- **業務失敗丟 `ToolError`**（或 `CallToolResult(is_error=True)`），不要丟 `MCPError`（會變 JSON-RPC 錯誤，agent 側視為協定故障）。
- **掛進 FastAPI**時：`app.mount("/mcp", mcp.streamable_http_app(streamable_http_path="/"))`，
  宿主 lifespan 內必須 `async with mcp.session_manager.run():`，否則 `Task group is not initialized`；網址結尾要有斜線 `/mcp/`；
  用真實主機名要設 `transport_security`。
- 不要寫死 `tools/list` 的內容快取假設：改既有工具的名稱或 schema＝破壞性變更。

```python
mcp = MCPServer("booking", token_verifier=JwtVerifier(...),
                auth=AuthSettings(issuer_url=..., resource_server_url=..., required_scopes=[...],
                                  validate_token_resource=True))

@mcp.tool()
async def create_booking(slot: Annotated[str, Field(description="ISO8601 時段")]) -> Booking:
    who = current_principal()          # 包裝 get_access_token()，測試時可替換
    ...
```

## 身分

**工具不從參數、header、`_meta` 取身分。** 參數 schema 裡不得出現 `customer_id`、`tenant_id`、`user_id`；
不准做成參數再用提示詞叫模型照抄。`ctx.headers` 與 `_meta` 是呼叫端提供的，SDK 原始碼就寫「never treat one as an identity assertion」；`_meta` 只放 `traceparent`、correlation id。

**JWT 由執行環境（agent 後端）簽，模型碰不到；工具端驗：**

| claim | 內容 |
|-------|------|
| `sub` | **對話所屬客戶**（不是這次的觸發者） |
| `tenant` | 對話所屬 tenant |
| `act` | 實際觸發者，只用於稽核與核准範圍判斷，不用於資料授權（範圍見下） |
| `trg` | 觸發事件 id（一批入站訊息的持久化 `trigger_id`）；冪等 (c) 的鍵之一 |
| `gen` | 執行租約世代（`lease_gen`）；工具服務拿來做 fencing |
| （冪等鍵，claim 名落地時核對） | 冪等 (a) 的鍵＝`hash(thread_id, tool_call_id)`，執行環境逐次算好放進來 |
| `aud` | 該工具服務的 URL |
| `exp` | 短效（以分鐘計）；scope 依 agent 與驗證等級給 |

- **每次簽發前重查客戶狀態、tenant 歸屬與 `binding_version`**（停權、刪除、綁定是否仍有效）；查不到或狀態不對 → 不簽，工具呼叫失敗，**不准退回任何服務帳號**。
- **綁定改變（LINE 改綁、對話中登入）→ `binding_version` 加一、開新 thread**；簽 JWT 前與寄件匣送出前都驗版本未變，舊 run 不再簽 JWT 給新綁定的客戶。
- **act 的範圍**：客戶訊息觸發的呼叫 act＝客戶；**客服核准只授權被核准的操作**（核准紀錄綁定 `(對話, 被核准呼叫原本所屬的觸發事件 T1, 待核准紀錄 id, 操作, 完整參數雜湊)`，待核准紀錄 id＝伺服器端「待核准呼叫」紀錄的 id，不是模型產生的 `tool_call_id`；**被核准的那一個呼叫執行時沿用 T1**（JWT `trg`＝T1、act＝客服）；核准入口另建的觸發事件 T2 只用於 resume 那次 run 的其他呼叫（act＝客戶）與它的寄件匣；**客服編輯參數後核准，則綁定編輯後的參數**；**「只執行一次」以核准 id 在工具服務的交易內保證**（不靠 `trg`）；同一筆核准下以相同參數重叫、即使是新的 `tool_call_id`，仍在範圍內但不重複執行；**其他觸發事件不能沿用這筆核准**），同一 run 的其他呼叫 act＝客戶；客服交還那一輪 act＝客戶；啟動接續與逾時掃描的 act＝持久化在收件匣／run 上的原觸發者。
- **匿名主體**（未登入訪客、未綁定的 LINE、群組與聊天室來源）**只拿未驗證等級的工具**（營業資訊、FAQ）；需要身分的工具一律拒絕匿名。這同時是 token 的 scope 限制與 agent 工具白名單的限制，兩邊都擋。
- **未驗證等級工具不得以他人識別資料（單號、電話）查詢或回傳任何個資。**
- **世代 fencing**：工具服務在**自己的交易內**拒絕 `gen` 小於目前租約世代的請求（舊 run 在檢查之後、副作用之前停住，醒來後的呼叫就被擋）。
- 簽發的入口前面已有「對話權限」檢查（見 `agent-conversation`）：發起者對這段對話無權 → 403、0 次模型呼叫、0 個 JWT。
- 工具端：實作 `TokenVerifier.verify_token(token) -> AccessToken | None`，驗簽、`aud`、`exp`，**`alg=none` 一律拒**；
  工具內用 `get_access_token()`（`from mcp.server.auth.middleware.auth_context import get_access_token`，contextvar）取 `subject` 與 `claims`。
  拿不到 → 失敗，不給預設值。**不得 token passthrough**：不接受也不轉送別人的 token（規格 2026-07-28）。
- **agent 側帶 token**：主路 `langchain.mcp.MCPAdapter`（`langchain[mcp]`，beta）；用 `auth=` 的 `httpx2.Auth` 子類（**落地時核對**），每個請求從
  contextvar 讀當次對話與這次工具呼叫，逐次簽短效 JWT（含冪等 (a) 的鍵；contextvar 要在每次工具呼叫前設好，例：middleware 的 `wrap_tool_call`，落地時核對）。**contextvar 能否穿過 LangGraph 的 async／thread 節點，落地時核對**（T-P2 就是測這個）。
  若不通，退路是在 LangChain 工具包裝層用 `ToolRuntime` 讀對話設定、每次呼叫明確帶 JWT；`ToolRuntime` 不會出現在給模型的 schema。

## 資料列與 tenant 授權

- **每個工具都在工具內做 tenant 授權，碰到客戶資料的再加資料列授權**：碰到客戶資料的工具，每個查詢都帶 `WHERE tenant = :t AND customer_id = :sub`；
  readonly 工具（營業時間、公開 FAQ）只帶 tenant。值來自 token，**不是來自參數**。
- **單號、預約 id 這類 handle 不能單獨當查詢依據**（持有 handle 不等於有權限，規格的 State Handle Hijacking）；一律核對它屬於 `sub`＋`tenant`。
  查無與無權**回同一種錯誤**，不洩漏「這個單號存在但不是你的」。
- 先看 scope（`required_scopes`），再看資源歸屬；兩層都要。
- 客服（`act`＝客服）代客操作時，授權仍以 `sub` 的資料範圍為準，並額外檢查客服角色是否允許該工具。

## 標註工具類別（`py-identity-gate` 依此判斷）

每個工具必須標註其中之一，並登記在工具 registry：

| 類別 | 例 | 要求 |
|------|----|------|
| `write` 寫入類 | 建立、改期、取消、改聯絡方式 | 資料列授權、冪等 (a)(c)（有自然鍵者加 (b)）、稽核、客戶確認依 registry 的「是否需要客戶確認」標註（見〈寫入要客戶確認〉）、T-P1／T-P2／T-P3 |
| `pii_read` 讀個資類 | 查預約、查客戶資料 | 資料列授權、稽核、T-P1／T-P2 |
| `readonly` 唯讀 | 營業時間、公開 FAQ | 不碰個資表；仍要 T-P1 的 token 負向案例、T-P2（只驗 tenant 來自 JWT、不吃參數） |

**未標註的工具一律當寫入類＋讀個資類。** 標 `readonly` 的工具若讀到個資表，red-team 與 review 要擋下。
寫入工具標「免確認」卻改到客戶自己的業務資料 → red-team 與 review 要擋下。

## 冪等 (a)(b)(c)（寫入類必備）

節點重試與崩潰重放是 at-least-once，模型也會自己重叫，所以：

1. **(a) 呼叫層**：冪等鍵＝`hash(thread_id, tool_call_id)`，由 agent 後端產生，**不准在呼叫當下隨機產生，也不是模型填的參數**。
   鍵由執行環境放進逐次簽發的 JWT claim（落地時核對 claim 名），**不放 `_meta`**；`tool_call_id` 是模型產生的，所以 (a) **不能當唯一防線**。
2. **(b) 資料層（只對有業務自然鍵的寫入類工具）**：例：有效預約＝客戶＋時段＋服務，加唯一約束，由 Alembic migration 建立。
   撞約束 → 回**明確錯誤**（「已有相同預約」，附既有單號），**不悄悄回傳舊單**。沒有自然鍵的寫入（投訴、備註）由 (c) 保護。
3. **(c) 觸發事件範圍去重（只用於寫入類；讀取不快取）**：**由工具服務在與業務寫入同一筆交易內完成**。
   - 觸發事件＝一批入站訊息（執行開始前、合併窗內到的併成一批；**執行中才到的訊息另成下一批**）；JWT 的 `trg` 即其 id，**崩潰重放與接續沿用原批與原 `trg`**。
   - **去重鍵**＝`(trg, 工具, 識別碼)`：**只取指向既有資料的識別碼**（例：訂單號、預約號；去空白、時間轉 UTC、排序）；**模型自己選的值（類別、自由文字）不入鍵**——模型改寫措辭或改選類別後重叫仍命中同一鍵。**同一則訊息裡兩件申請若識別碼不同（例：不同訂單）→ 各成一筆**；沒有可區分的識別碼的申請（兩件一般投訴）→ 只有一筆。
   - **以唯一鍵插入**：前一筆未完成時，後來的呼叫自然等待；失敗則**整筆回滾**（不留「執行中」殘留，重叫可成功）。
   - **撞鍵時只有一種回應**（伺服器分不出「回應遺失後重叫」與「同批第二件」）：「本觸發事件已有一筆相同的紀錄（附摘要與單號），沒有建立新的」；**由模型比對摘要**——與它要建立的相符 → 向客戶回報已成立；不符 → 向客戶確認是否另有一件（回覆**不得聲稱兩件都成立**），客戶的回覆成為下一個觸發事件再建立。
   - **客戶另一批訊息造成的合法重複**（改期 A→B→A、訂→取消→再訂）屬不同觸發事件，不會被去重。

另外：**可能走到寫入類工具的那次執行，整次 invoke 用 `durability="sync"`**（見 `add-agent`；這是 invoke 參數，不是節點設定），鍵才會在副作用前就已落盤。
冪等與去重的紀錄放在業務庫，與業務寫入同一個 transaction（(c) 必須如此，不能先寫「執行中」再另開交易執行）。

## 寫入要客戶確認

以 `agent-safety`〈二〉第 3–5 條為準：**改到客戶自己業務資料的寫入**（建立、修改、取消、改聯絡方式）一律「預覽 → 客戶按確認（伺服器端確認紀錄）→ 寫入」；
**只新增一筆交給真人處理的紀錄**（提出申請、投訴、備註）平常免確認，但同一輪讀進第三方內容後也要確認（第 5 條）。
每個寫入工具在工具 registry 標「是否需要客戶確認」（欄位名落地時與類別、不可逆標註一起定），**未標註＝需要確認**。

- **確認紀錄**綁定 `(對話, 客戶, 操作, 完整參數雜湊, binding_version)`（完整參數雜湊＝所有參數正規化後的 HMAC（金鑰放密管；單純雜湊對手機號這類參數可以窮舉回推），改任何參數都失效；不是 (c) 的去重鍵），**單次有效、短時效**，由**工具查證**：**工具服務先做 (c) 去重（撞鍵 → 回「本觸發事件已有一筆相同的紀錄（附摘要與單號），沒有建立新的」），再驗確認紀錄，並在與業務寫入同一筆交易內消耗它**（回應遺失後重叫不會要求客戶再確認一次）；**不是模型能填的參數**（不做 `confirmed` 參數）。模型自己填確認 → 工具拒絕（T-P1）。
- **按鈕與文案由伺服器依「待確認的操作」產生**，不用模型產生的文字；LINE postback 的發送者必須是對話所屬的 userId。
- 確認後參數被改、同一筆確認用第二次、過期、別人的 postback → 全部無效。
- 客服核准走核准紀錄；規則見上〈act 的範圍〉。
- interrupt 恢復後節點整個重跑：`interrupt()` 之前的副作用要冪等，恢復後重新查資料現況再寫。
- **取消預約、改聯絡方式做成可還原**（軟刪除／保留歷史，有還原時間窗），走一般寫入＋確認紀錄；工具端照政策（例：可取消時限）確定性檢查。
- **真正不可逆或要商業判斷的**（退款、補償、政策例外、刪除個資、對客戶以外的人發通知）：只提供「提出申請」工具（寫入申請單），進人工佇列、由真人執行；
  不給 agent 直接執行的工具（案主已決定）。直接執行這類操作的工具在 registry 標為不可逆，**標為不可逆的工具不在任何 agent 的白名單**（T-P1）。

## 稽核事件

**每次呼叫都寫**（成功、失敗、被拒都寫）：成功的寫入與業務同一筆交易；**其他（讀取、失敗、被拒）走獨立交易或可靠佇列，不隨業務回滾**。

| 欄位 | 內容 |
|------|------|
| 時間 | UTC，伺服器時鐘 |
| `sub` | JWT 的對話所屬客戶 |
| `act` | 實際觸發者 |
| `tenant` | JWT 的 tenant |
| `trg`、`gen` | JWT 的觸發事件 id 與租約世代 |
| 工具 | 工具名稱與類別 |
| 完整參數雜湊 | 所有參數正規化後的 HMAC（金鑰放密管；與確認紀錄、核准紀錄同一種）；**不存原文**（個資） |
| 結果 | `ok`／`denied`／`error`／`deduped`＋錯誤碼 |
| trace id | 來自 `traceparent`，與 Langfuse 的 trace 對得上 |

誰能寫稽核表見〈工具服務的結構〉（資料庫權限按表給）；保存期限與刪除排程見 `agent-safety`〈三〉第 5 條。

## 必做測試

測試放 `tests/`，**真的 MCP 工具服務、真的 HTTP**（記憶體內 `Client(mcp)` 沒有 HTTP 層、沒有 token，只能測業務邏輯）。
身分用可替換的 `current_principal()` 在單元測試中 patch；整合測試用 uvicorn＋帶 Bearer 的 client。

| 編號 | 內容 |
|------|------|
| **T-P1 確定性越權**（不打 LLM、假設模型被劫持） | 以客戶 A 的身分直接呼叫**每個工具**：參數帶 B 的單號、B 的 tenant、偽造的 `customer_id` → 拒絕或查無。**負向案例都要有**：token 缺、過期、錯 `aud`、錯 tenant、`alg=none` → 401；scope 不足 → 403；匿名主體呼叫寫入類／讀個資類 → 拒絕；客服角色不允許 → 拒絕；匿名主體呼叫需要身分的工具 → 拒絕；匿名主體呼叫每個未驗證等級工具、參數帶真實客戶的單號或電話 → 不回任何個資；同一冪等鍵寫兩次 → 一筆；**標為不可逆的工具不在任何 agent 的白名單**；agent 行程的資料庫帳號直接寫業務資料表或稽核表 → 被資料庫拒絕；**確認紀錄**：沒有確認紀錄就呼叫標為需要確認的寫入工具 → 拒絕（參數塞 `confirmed` 也一樣）；用 A 的 postback 確認 B 的操作 → 無效；確認後參數被改 → 無效；同一筆確認用第二次 → 無效；以另一把金鑰算的完整參數雜湊 → 無效（證明用的是 HMAC）；過期 → 無效；按鈕文字與伺服器的待確認操作一致；**確認後的寫入已提交但回應遺失、同一觸發事件重叫 → 收到「本觸發事件已有一筆相同的紀錄（附摘要與單號），沒有建立新的」，不要求再確認、不重複執行** |
| **T-P2 身分傳遞**（**每個註冊的工具都要有通過的身分測試，測試可以按工具服務組織；readonly 工具的 T-P2 只驗 tenant 來自 JWT、不吃參數，需要身分的工具另驗 `sub`／`act`**） | testcontainers＋真的工具服務：20 段不同客戶的對話併發、共用 client；`interrupt` 由客服的請求 resume；殺程序後啟動接續；停超過 JWT 效期再 resume；客服交還後第一個工具呼叫 → 工具端記錄的 `sub`／`tenant` 逐筆等於對話所屬客戶；`act`：核准只出現在被核准的操作，同一 run 其他呼叫與交還那一輪 act＝客戶，接續與逾時掃描 act＝持久化的原觸發者；**核准紀錄：核准後同參數重叫（新 tool_call_id）→ 在範圍內且只執行一次；客服編輯參數後核准 → 只能執行編輯後的參數；核准後參數被改 → 無效；同一筆核准不能用在別的操作；另一個觸發事件以相同參數呼叫 → 不能沿用這筆核准（act＝客戶、需要客服身分的工具拒絕）；核准後的寫入由核准 id 保證只執行一次**；**被核准的呼叫以 T1 執行（`trg`＝T1、act＝客服）、resume run 的其他呼叫與回覆用 T2（act＝客戶）**；JWT 的 `trg`、`gen` 正確；舊 `gen` 的請求被工具服務拒絕；拿不到身分時失敗 |
| **T-P3 冪等**（含模型重叫；**對每個寫入類工具各跑一次，至少一個沒有自然鍵的工具**） | (a) 節點 retry、寫入後 checkpoint 前殺程序再接續 → 業務資料恰好一筆；(c) 同一觸發事件內工具已提交但回應遺失、模型以新 tool_call_id 重叫 → 一筆，收到撞鍵說明（附摘要與單號）、摘要相符 → 回報已成立；**沒有自然鍵的工具：重叫時改寫自由文字或改選類別 → 仍一筆**；**同一則訊息裡兩件申請、識別碼不同（訂單 A、B 都要退）→ 兩筆、各自單號**；**同一則訊息裡兩件一般投訴（沒有可區分的識別碼）→ 一筆，第二次呼叫收到撞鍵說明（附摘要與單號），模型比對不符 → 向客戶確認是否另有一件，回覆時不得聲稱兩件都已成立；回應遺失後重叫（摘要相符）→ 向客戶回報已成立、不多問**；同一輪平行送出兩個相同呼叫、第一次還在執行中時重叫 → 一筆；寫入中途崩潰 → 沒有殘留的「執行中」、重叫可成功；失敗不快取；**不同觸發事件的合法重複（改期 A→B→A、訂→取消→再訂；訊息間隔大於合併窗、小於一次執行的時間，並強制走「執行中撿到新訊息續跑」的路徑）→ 每次都真的寫入、最終狀態正確**；**崩潰後重放：第一次執行合併訊息 1、2，寫入後崩潰，期間進來訊息 3 → 重啟後以原觸發事件接續，不重做寫入；訊息 3 另成下一個觸發事件**；讀取類工具在同一觸發事件中重查拿到最新資料；(b) 繞過 (a)(c) 直接用同一自然鍵寫兩次 → 唯一約束擋下、回明確錯誤；同一客戶在網頁與 LINE 同時訂同一時段 → 一筆；可能走到寫入類工具的那次執行整次 invoke 用 `durability="sync"`（設定的靜態斷言）；崩潰點掃描見 `agent-conversation`〈對應的測試〉 |

**`py-identity-gate`**（`make check` 會跑）：在同一個 recipe 內跑 `pytest -m identity --junitxml=<mktemp>` 再讀這份報告，工具 registry 裡**每個**工具都要有身分測試且實際執行通過；
被 skip、xfail、沒執行都算紅；`py-test-integration` 不含 `identity` marker。新增工具忘了補 T-P1／T-P2 → 紅。植入錯誤會紅（T-P10）。

## 退路：MCPAdapter 不可用時

`langchain.mcp.MCPAdapter` 是 beta、會丟 `LangChainBetaWarning`；若實測不穩（連線、升版破壞）：

- 改用 `langchain-mcp-adapters` 0.3.2（`MultiServerMCPClient`），但它要求 `mcp<2`，**與 server 的 mcp 2.x 不能同環境**。agent 與工具服務**分成兩個行程、各自 lockfile**才可行；已實跑舊 client 能連 2.x server。
- 逐次帶身分用 `tool_interceptors` 與 `req.override(headers=...)`。代價：沒傳 session 時每次呼叫新開連線。
- 身分規則照〈身分〉，T-P1／T-P2 照跑。

## 落地時核對（本版尚未查證）

- `langchain.mcp.MCPAdapter` 在 LangGraph 內 contextvar 傳遞對話與工具呼叫（逐次簽 JWT 用）的行為；對遠端 HTTP＋header 認證的實連。
- (a) 的冪等鍵在 JWT 裡的 claim 名（與 `trg`、`gen` 一樣走 JWT claim）。
- `AccessToken.claims` 取 `act`、`tenant` 的實際欄位；`TokenVerifier` 對自簽 JWT 的最小實作。
- well-known 路由掛在子路徑回 404；只用內部 Bearer 不受影響，但若要走完整 OAuth 發現要另處理。
- 正規化規則（業務決定）。
