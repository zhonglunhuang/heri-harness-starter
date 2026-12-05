# python-agents 技術棧包（0.1.0）

給 Python 3.11+ 的 AI agent 服務：FastAPI、LangGraph、SQLAlchemy async、Alembic、Postgres、Langfuse。
安裝：`make stack-install p=python-agents`（setup 與 framework 入口共用）。

## 內容

- 8 個 skill：add-agent、add-tool、agent-conversation、agent-eval、agent-safety、add-backend-api、deploy-agent-service、troubleshoot-agents
- 1 個 subagent：agent-red-team（假設模型已被完全劫持，找工具與身分規則最多能造成的傷害；靜態、動態兩種時機與派法見 agent-safety〈八〉）
- `config.sh`：產品目錄、agent-safety 路徑閘門、`.env` 複製、不准接管線的指令（由 `scripts/config-loader.sh` 載入，只准雙引號字面值）
- `stack.mk`：檢查目標（見下）
- `agents-md.md`：AGENTS.md 的技術棧段落

## 檢查目標

| 目標 | 內容 |
|---|---|
| `check-python-agents` | py-lint、py-format-check、py-typecheck、py-migrations-lint、py-test、py-test-integration（不含 `identity` marker）、py-identity-gate（同一 recipe 內跑 `pytest -m identity` 再讀報告）、py-eval-stale（依序，fail-fast；掛進根 `check`） |
| `check-fast-python-agents` | py-lint、py-format-check、py-typecheck、py-test（開發迴圈用，不需 Docker） |
| `py-eval` | 呼叫真實模型、花錢；絕不進任何 check，只能手動跑 |
| `py-obs-up` | 啟動 Langfuse（compose profile `obs`，約 16GiB 記憶體） |
| `py-db-init` | 冪等建立 checkpoint database |
| `py-fix` | ruff --fix 加 format（會改檔） |

指令一律 `uv run --locked`。checkpoint database 名稱是 `<app>_langgraph`（`PY_APP`、`PY_CHECKPOINT_DB`）。變數都是 `PY_` 前綴、用 `?=`，可在命令列或測試時覆蓋（例 `make py-lint PY_UV_RUN=true`）。

## 骨架票之前

只認根目錄 `pyproject.toml`：沒有它、而且 `src tests evals migrations` 底下也沒有 `*.py`，每個檢查目標印「尚無 pyproject.toml」並 exit 0。有 `*.py` 卻沒有根目錄 pyproject → exit 1 並說明。這個狀態只該存在到骨架票完成。

## 限制

- 整合測試要 Docker；沒有 Docker 時 `py-test-integration` exit 2（不安靜跳過）。沒有 Docker 的環境完整檢查要在 CI 或有 Docker 的機器跑，不准為了變綠改 mk。
- pytest 沒收到任何測試（exit 5）算失敗；骨架票要附冒煙測試。
- `py-migrations-lint`、`py-identity-gate`、`py-eval-stale` 呼叫的腳本由骨架票提供（清單見 PACK.md），包不附。
- 根 Makefile 的接法由模板負責：原本的 `check:` 規則與原本的 `.PHONY` 都不動；整個框架附加區塊緊接在 `help` 的 recipe 之後（前面不空行）、原 `check:` 規則之前，從 `# ── 框架附加（…）──` 註解開始、到 `# ── 框架附加結束 ──` 結尾，內容依序為：`.DEFAULT_GOAL := help`、`-include make/stack-*.mk`、`STACK_CHECKS_AT_CHECK := $(STACK_CHECKS)`、`STACK_CHECKS_FAST_AT_CHECK := $(STACK_CHECKS_FAST)`、框架自己的 `.PHONY` 行、`check: conflict-lint stack-guard $(STACK_CHECKS)`、`check-fast: $(STACK_CHECKS_FAST)`，以及 conflict-lint、stack-guard、stack-install、stack-sync、stack-pack-lint 等新目標（make 會把兩處 `check:` 的前置條件併進同一目標並保留原 recipe；`:=` 在讀到那一行時立即展開，所以 include 一定要在 `_AT_CHECK` 之前）。之後的模板版本要加框架目標，一律加在結尾標記之前。包的 mk 只負責 `STACK_CHECKS += check-python-agents`、`STACK_CHECKS_FAST += check-fast-python-agents`。
- Python 套件一律放根目錄 `src/<pkg>/`，`src/` 也只放 Python 套件；獨立的前端專案放 `src/` 以外的頂層資料夾（例：`web/`、`app/`），並登記進 `PRODUCT_DIRS`、`UI_PATH_GLOBS`（包只登記 `src tests evals migrations`）。agent-safety 閘門的樣式（`src/*/agents/*` 等，見 `config.sh`）只認根目錄的 `src/`，套件放別處閘門不會作用；樣式裡 `*` 會跨目錄，獨立的前端專案放進 `src/` 的話，路徑中有 `agents`、`tools`、`api/channels`、`conversation`、`observability` 資料夾的檔會被擋。
- 目標只靠 make 的先決條件排序，不要用 `make -j` 跑 check。
- 在 colima 上跑整合測試可能需要環境變數 `TESTCONTAINERS_RYUK_DISABLED=true`（只驗過這個；socket 覆寫沒試）。

## 專案插槽：.githooks/pre-push（選用，包不自動寫入）

模板 `.githooks/pre-push` 末段留了「專案自己的推送前檢查」插槽。要在推送前跑快速檢查，在 `exit 0` 之前照同一套寫法接上：

```bash
# python-agents：推送前跑快速檢查。make 任何檢查失敗都回 2（不是 1），所以非 0 一律視為沒過
make check-fast-python-agents > /tmp/pre-push-py.txt 2>&1
rc=$?
if [ "$rc" -ne 0 ]; then
  tail -40 /tmp/pre-push-py.txt >&2
  echo "[pre-push] ⛔ check-fast-python-agents 沒過（結束碼 ${rc}），這次推送被擋下；修好再推（make py-fix 可自動修格式）。" >&2
  exit 1
fi
```

落地時核對：模板插槽註解寫「結束碼 1 → 擋；其他非 0 → 印『這次沒有檢查』放行」，指的是被呼叫腳本自己的結束碼；直接呼叫 make 時要照上面寫法，否則 make 的 2 會變成放行。

## 升版號

1. 改原稿檔（skill、config.sh、stack.mk、agents-md.md）。
2. 改 `PACK.md` 的 `version`：只改文字或說明＝patch；加 skill 或目標＝minor；改名、刪檔、目的地變動＝major，改名要在 PACK.md 的〈檔案清單〉加 `rename: <舊原稿> => <新原稿>` 列。
3. 在模板跑包的 lint（config.sh 白名單、stack.mk 命名、skill 名全模板唯一）。
4. 已安裝的專案用 `make stack-sync p=python-agents` 同步；衝突處理、`continue=1`、`abort=1`、base 雜湊不符的復原步驟都由腳本印出並記在 `.stack-packs/`，這裡不重複寫。
