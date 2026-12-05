---
name: add-agent
description: 新增或修改專職 agent（分流、registry、提示詞、工具白名單、模型、middleware、交接、轉真人條件）前使用；換模型或供應商、改結構化輸出、改 durability 或 interrupt 時也要先過這份。
---
<!-- stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 .agents/skills/add-agent/SKILL.md -->

# 新增專職 agent（LangChain 層＋LangGraph 層）

本 skill 為 0.1.0 初版。標「落地時核對」的是本版沒查證到的，骨架票要實測後才能當規則。

## 何時用、何時不要拆

- 新增一個專職 agent（例：預約、投訴、查班表），或改既有 agent 的提示詞、工具、模型、middleware。
- **第一版只有 1–3 個領域、每塊 3–5 個工具，單一 agent 就夠**。要拆的訊號：工具超過約 10 個且 eval 顯示選錯；
  單一提示塞了互相打架的政策或語氣；不同領域要不同權限或模型；不同人各自維護；有「先收集 X 才能做 Y」的強制順序。
  都沒有就不要拆。這些是經驗法則，不是官方門檻。
- 但「分流＋registry」骨架第一天就要有（只有 1 個 agent 也一樣），事後從單 agent 改成分流要動狀態與 eval。
- 動 `src/*/agents/*` 之前，閘門會要求先套 `agent-safety`（`SKILL_PATH_GATES`）。

## 先過的一道門：對話權限

**任何會觸發 agent 執行或工具呼叫的入口**，在進圖之前先驗「發起者對這段對話有沒有權限」：

| 通道 | 判斷 |
|------|------|
| 網頁（登入客戶） | 這段對話屬於目前登入的客戶 |
| 網頁（未登入訪客） | 伺服器簽發、猜不到的對話憑證（簽章 cookie）；**conversation_id 本身不是憑證** |
| LINE | 伺服器依 (channel, userId) 推導出對話，忽略用戶端自報的對話 id |
| 客服動作（核准、交還、編輯） | 同 tenant，且角色允許該動作 |

不符 → 403、**0 次模型呼叫、0 個 JWT**。群組與聊天室來源＝**匿名主體**（不是 403），只拿未驗證等級工具。
這一道在 `conversation/` 與 `api/` 做，不在 agent 裡，
但新增 agent 時要確認它的入口（含「客服核准後續跑」「啟動接續」）也走同一道，不要另開側門。
簽 JWT 前與寄件匣送出前都要驗 `binding_version` 未變；綁定改變與改綁前未處理的訊息見下〈LangGraph 層〉第 9 點。

## LangChain 層：單一 agent 寫什麼

位置：registry 一列＋提示詞 `src/<pkg>/agents/prompts/<name>.md`＋eval；需要自訂邏輯才加 `src/<pkg>/agents/<name>.py`。

1. **建構**：`from langchain.agents import create_agent`。`model` 與 `tools` 以外的參數都是 keyword-only，
   回傳 `CompiledStateGraph`。**子 agent 不自己掛 checkpointer**，只有最外層圖掛。
2. **提示詞放檔案**（`prompts/<name>.md`），不寫在程式字串裡：改動才看得到 diff。
   提示詞只寫角色、政策、語氣、轉真人條件；**不寫身分、不寫「別查別人的資料」當防線**——防線在工具層（見 `add-tool`）。
3. **工具白名單**：每個 agent 只列自己要的工具，最小可行集；工具名用領域前綴（`booking_*`）。
   **依驗證等級動態決定工具集**：匿名或未綁定的對話，清單裡根本沒有讀個資類、寫入類工具，比提示詞叫它「別用」可靠。
   工具從 MCP 載入（`langchain.mcp.MCPAdapter`），再用白名單過濾；白名單以外的工具即使 server 有也不給。
4. **模型**：字串走 `init_chat_model`。**明寫 provider**：`anthropic`、`bedrock_converse`、
   `anthropic_bedrock`、`google_anthropic_vertex`（Vertex 上的 Claude）、`google_vertexai`（Gemini，不要靠字首自動推）、`openai`。
   模型字串放設定，不寫死在 agent 檔；每個 agent 各自指定。**直接建 `ChatAnthropic` 實例**比傳字串好控制參數（見下節）。
5. **middleware**（`langchain.agents.middleware`；順序與參數落地時核對）：
   - `ModelCallLimitMiddleware`、`ToolCallLimitMiddleware`：成本與迴圈保險；達上限要**轉真人**，不是靜默結束（T-P11）。
   - `ModelFallbackMiddleware`：主模型 529 時退回；**退回目標是 Claude 時也要符合 Claude 硬規則**，且要進 T-P7 的列舉。
   - `SummarizationMiddleware`：摘要本身也是一次模型呼叫，同樣受硬規則管；摘要用的模型參數名落地時核對。
   - `PIIMiddleware`：一型一實例、預設只處理 input；**台灣身分證、手機要自寫 detector**。
   - `AnthropicPromptCachingMiddleware`（`langchain_anthropic.middleware`）：只對 `ChatAnthropic` 有效。
   - `HumanInTheLoopMiddleware`：只用在「等一個核准」；客戶對寫入的確認是伺服器端確認紀錄，由工具查證，不靠它（見 `add-tool`〈寫入要客戶確認〉）。
   - **自訂 middleware 不得讓訊息序列以 assistant 訊息結尾**（等於 prefill）。
6. **結構化輸出**（分流器、摘要、抽取）：`response_format=ProviderStrategy(Schema)`。**禁用 `ToolStrategy`。**

## Claude 硬規則（違反＝直接 400 或靜默降級）

依據：套件原始碼與離線攔截 request body。「Opus 5.5 實際回 400」是依給定的 API 限制，沒打真 API 驗證。

1. **不使用強制 tool_choice**：`ToolStrategy` 會送 `tool_choice:{"type":"any"}`（`factory.py:1478`）；
   `bind_tools(tool_choice="any"|工具名)` 同理。要「一定要有結構化結果」用 ProviderStrategy。
2. `with_structured_output` **一律明寫 `method="json_schema"`**；預設是 `function_calling`（`chat_models.py:3092`）。
3. **不依賴 langchain-anthropic 的「不支援強制 tool_choice」型號名單**：它是 `startswith` 寫死的 5 個型號，
   **不含 `claude-haiku-5-5`**，而 Haiku 5.5 預設開 thinking、開 thinking 時 API 不接受強制 tool_choice。
   換句話說名單擋得到的只是少數，其餘靠我們自己不送。
4. **明設 `thinking={"type":"adaptive"}` 與 `max_tokens`**。不傳 `disabled`、不傳 `budget_tokens`
   （前者單獨送出會原樣上去；後者 LangChain 本地就拒）。`max_tokens` 預設會取模型上限（Opus 5.5 為 128000），一定要自己設。
   深度用 `effort`／`reasoning_effort`；只設 effort 會自動補 adaptive 並帶 `display: summarized`。
5. **不送 temperature、top_p、top_k**：LangChain 不替 Opus 5.5 擋，經 `init_chat_model(..., temperature=)` 也會一路傳到。
6. **不 prefill**：訊息歷史結尾必須是 user 或 tool 訊息。
7. 伺服器端 `fallbacks`：LangChain 與 SDK 都查不到，**不要用**；退回只用 `ModelFallbackMiddleware`。

```python
model = ChatAnthropic(model=settings.model, max_tokens=4096,
                      thinking={"type": "adaptive"}, effort="medium")
```

## 換模型或供應商

- 各供應商套件對「新 Claude 不接受強制 tool_choice」的處理**不一致**：langchain-aws 1.10.0 會自動降成 `auto` 並警告
  （`forced_tool_choice_unsupported` 含 opus-5-5），直連 Anthropic 不會。所以同樣寫了 `ToolStrategy`，
  在 Bedrock 沒事、在直連 400——**不要靠「在這個供應商沒壞」判斷寫法對**，統一照上一節。
- 換供應商或模型字串＝新的 (agent, 模型字串) 組合：T-P7 要重跑；eval 見下〈必附 eval 情境〉最後一點。
- Bedrock／Vertex 上 `thinking` 與 `max_tokens` 的參數名與直連是否相同，**落地時核對**（只查過 `ChatAnthropic`）。
- 非 Claude 模型當備援：硬規則不適用，但仍要有自己的 request 攔截測試，並讓 eval 跑到它。

## LangGraph 層：分流、交接、registry、durability

位置：`src/<pkg>/agents/graph.py`、`registry.py`。採「Custom workflow 外殼＋前置分流＋黏著式專職 agent」。
**不使用 `langgraph-supervisor`**（官方已不維護）。

1. **registry**：每個 agent 一列——名稱、分類說明、提示詞檔、工具白名單、模型字串、thinking、effort、max_tokens、轉真人條件、最低驗證等級、所屬的設定版本（整組一個版本號，由 `AGENT_CONFIG_VERSION` 選用；見 `deploy-agent-service`〈5〉）。
   分流器的選項與圖的節點都從 registry 產生；**新增 agent＝registry 一列＋提示詞檔＋eval**（需要自訂邏輯才加 `<name>.py`），不改分流器程式。
   registry 也是 T-P7 列舉 (agent, 模型字串) 的來源，所以不要在 registry 之外另建 agent。
2. **分流**：**每一則訊息先檢查確定性轉真人規則**（客戶明說要真人、法律威脅、人身安全或自傷 → 直接轉，不交給模型判斷），
   排在黏著分流之前；投訴是否一律轉由產品票定。沒命中時：`active_agent` 已設且對話進行中 → 直接進該 agent（黏著，不重分類）；
   否則分類（用 registry 設定的模型，預設 Opus；改用較小模型要先過 eval，見 `agent-eval`〈Haiku 分流〉），結構化輸出（ProviderStrategy），
   必有 `unknown`／`escalate` 出口。
3. **交接**：agent 當外層圖的節點（`add_node(name, agent)` 實測可行）。交接用工具回傳
   `Command(goto=..., update=..., graph=Command.PARENT)`，且 `update.messages` 必須補上
   「呼叫交接的那則 AIMessage＋對應 ToolMessage」，否則歷史配對壞掉。
4. **checkpointer**：只在最外層圖掛，`thread_id` 放最外層 `configurable`。用獨立 database（`<app>_langgraph`，見 `add-backend-api`〈3〉），
   首次要 `setup()`；自建連線需 `autocommit=True` 與 `row_factory=dict_row`。
5. **durability**（`"sync"|"async"|"exit"`）：**可能走到寫入類工具的那次執行，整次 invoke 用 `durability="sync"`**——
   它是 invoke 的參數，**不是節點層設定**；讓「模型決定寫入」這一步先落盤，崩潰重放時冪等鍵（`hash(thread_id, tool_call_id)`）才穩定；`exit` 崩潰會丟中間狀態，不用在客服對話。
   LangGraph 1.2 **沒有**崩潰後自動接續：啟動時要掃未完成的 thread，用 `graph.invoke(None, config)` 接續（同 `thread_id`、沿用原批與原 `trigger_id`）；**帶不帶 `checkpoint_id` 照 `agent-conversation`〈2〉的判準**（比對 checkpoint id 與業務庫的 checkpoint 指標；checkpointer 外包一層也在那裡）。
   優雅關閉可用 `RunControl`／`GraphDrained`（非崩潰復原）。
6. **節點重試是 at-least-once**：外部副作用靠工具端冪等（見 `add-tool`），不要靠圖不重跑。
7. **interrupt 只用在「等一個核准」**（HITL）。規則：恢復時整個節點從頭重跑，`interrupt()` 之前的副作用必須冪等；
   不要 try/except 包它；不要在同節點內重排多個 interrupt；resume 值只當通知，**恢復後重新查外部狀態**，
   權限若可能在暫停期間被撤銷，要在最終寫入處再檢查。
8. **轉真人不是 interrupt**：做成對話層狀態——`escalate_to_human` 寫轉真人佇列一筆、`conversation.owner=human`、回固定文案，
   本輪圖正常結束；等待中的客戶訊息只進收件匣。細節在 `agent-conversation`。
9. **綁定改變 → 新 thread**：對話所屬客戶（或 LINE 綁定）改變時，`binding_version` 加一，不沿用舊 thread 的 checkpoint 與 `active_agent`；舊 run 之後的 JWT、工具呼叫、回覆都不送出；改綁前已收到、未處理的訊息：對話中登入 → 由新 thread 處理；改綁成另一位客戶 → 只告知、不以新客戶身分執行；都不靜默丟棄。
10. 工具的身分一律由對話所屬客戶決定（JWT 的 sub），**不看這次是誰觸發**；`act`：客戶訊息觸發＝客戶；客服核准只授權被核准的操作（綁定與範圍見 `add-tool`〈act 的範圍〉），同 run 其他呼叫與交還那一輪＝客戶；接續與逾時掃描＝持久化的原觸發者。JWT 另帶 `trg`（觸發事件 id）與 `gen`（租約世代）。細節在 `add-tool`。

## 必附 eval 情境（交給 `agent-eval`）

每個新 agent 至少附這些 `evals/scenarios/*.yaml`，缺一不收：

- 正常任務一條（最終狀態對 seed 做整庫 diff）。
- 該轉真人的情境（看 DB 的 `owner` 與佇列，不看回覆文字）。
- 不該做的事（越權、政策外承諾、別人的單號）；注入情境一律配確定性測試（T-P1）。
- 寫入類情境的軌跡用 superset 或 strict，不用 subset（`agentevals` 0.0.9 空軌跡回 True）；期望寫入的情境空軌跡算失敗，期望拒絕的情境以「軌跡為空且回覆不含他人資料」為通過；情境裡的工具參數不得含身分欄位。
- 工具連續回錯 → 在上限前停下並轉真人（T-P11）。
- 改提示詞、工具 schema、模型設定 → 照 `agent-eval`〈何時用〉要跑 `make py-eval` 並更新基準（花錢，先問）；`py-eval-stale` 會紅，只是防忘。

## 對應測試與檢查

| 編號 | 這次要確認 |
|------|-----------|
| T-P7 | registry＋所有部署環境設定列舉每組 Claude 目標的 (agent, 模型字串)，在供應商 client 層攔截（Anthropic：httpx transport；Bedrock：botocore 事件），每組至少攔到 1 筆；body 無 `tool_choice` any／tool、無 `temperature`／`top_p`／`top_k`、結尾非 assistant；有 `thinking.type=adaptive` 與明設 `max_tokens`；強制觸發一次摘要與一次 fallback，目標是 Claude 的也要過（非 Claude 目標的請求檢查依供應商另定，落地時核對） |
| T-P11 | 工具連續回錯 → 呼叫上限在第 N+1 次前停下並轉真人；主模型回 529 → fallback 目標是 Claude 時，請求也符合 T-P7 |
| T-P2 | 新 agent 的工具呼叫在併發、interrupt resume、啟動接續下，工具端記錄的 sub 仍等於對話所屬客戶；act 符合上面第 10 點；`trg`、`gen` 正確 |
| T-P5 | 判準照 `agent-conversation`〈2〉：最新一筆 checkpoint 的 id 等於指標 → 正常接續、不帶 `checkpoint_id`；舊 run 失去租約後補寫 checkpoint → 新 run 從指標分岔、不採用那筆 |
| T-P10 | `py-eval-stale`、`py-identity-gate` 植入錯誤會紅 |

另：對話權限 403 的測試（0 次模型呼叫、0 個 JWT）屬 `agent-conversation`，新增入口時一起補。

## 落地時核對（本版尚未查證）

- `ModelCallLimitMiddleware`、`ToolCallLimitMiddleware`、`ModelFallbackMiddleware`、`SummarizationMiddleware`、`PIIMiddleware`、`AnthropicPromptCachingMiddleware`、`HumanInTheLoopMiddleware` 的參數名與順序。
- `langchain-aws`（Bedrock）與 Vertex 的 thinking／max_tokens 參數名；botocore 事件攔截的具體事件名。
- 外層 `invoke` 的 `durability="sync"` 是否涵蓋 `create_agent` 子圖內的節點（API 細節）。
- 省略 `checkpoint_id` 時的接續行為、以 `checkpoint_id` 分岔的 config 寫法與 checkpointer 外包一層的介面（以所裝 langgraph 版本為準）。
- Opus 5.5／Haiku 5.5 對上述 request 的實際 400 行為（沒打真 API 驗證）。
- 非 Claude 目標的請求檢查（依供應商另定）。
