# python-agents

name: python-agents
version: 0.1.0
requires: python>=3.11, docker
status-hint: missing-root-file pyproject.toml => 骨架未建立：Python 檢查未執行（見 add-backend-api〈骨架〉）

Python 3.11+ 的 AI agent 服務技術棧（FastAPI、LangGraph、SQLAlchemy async、Alembic、Postgres、Langfuse）：檢查目標、設定、8 個 skill、1 個 subagent、AGENTS.md 段落。整合測試與本機資料庫要 Docker；沒有 Docker 時只能跑 `make check-fast-python-agents`。

說明（不是檔案清單；〈檔案清單〉以上的文字都會被解析器忽略）：

- 段落列：`agents-md.md` 不是複製成檔，而是插入 AGENTS.md 錨點（獨立一行的 `<!-- stack-packs:anchor -->`）之後、所有既有包段落之後，以 `<!-- stack:python-agents:begin -->` 與 `<!-- stack:python-agents:end -->` 包住。
- adapter：每個 skill 安裝時另產生 `.claude/skills/<名>/` 的 adapter（由安裝器產生，不在清單內）。
- 骨架票要提供的腳本（`stack.mk` 以 `$(PY_SCRIPTS)/<名>` 呼叫，預設 `PY_SCRIPTS=scripts/python-agents`；包本身不附，在骨架票之前這些目標都走「尚無 pyproject.toml」的 exit 0 分支，不會呼叫到它們）：
  - `migrations-immutable-lint.sh <PY_BASE_REF> <PY_MIGRATIONS>`：已進基準分支的 migration 不可改、刪、改名。
  - `alembic_single_head.py <PY_MIGRATIONS>`：只能一個 head；`migrations/versions` 為空時允許 0 個 head。
  - `identity_gate.py`：讀 `py-identity-gate` 同一個 recipe 剛跑完 `pytest -m identity` 產出的 junitxml 報告；每個註冊的工具（未標註的當寫入＋讀個資）都要有身分測試且實際通過，執行期 skip 或有工具沒被涵蓋 → 非 0。
  - `eval_stale.py`：雜湊範圍＝`prompts/`、`agents/` 程式、`tools/` schema、模型設定（含所有部署環境設定裡的型號字串）、`uv.lock` 中 langchain*、langgraph*、anthropic、mcp、langfuse、traceloop*、agentevals、openevals 版本（清單同 agent-eval〈何時用〉）；找不到 `evals/baselines/<雜湊>.json`、基準缺結果、或任一 critical 情境沒過 → 非 0，訊息指向 `make py-eval`。
- 安裝與同步的步驟、安裝紀錄、pending、base 雜湊不符的復原，都只在 `make stack-install`、`make stack-sync` 的腳本與輸出；格式規格見 `stacks/README.md`。

## 檔案清單

skills/add-agent/SKILL.md => .agents/skills/add-agent/SKILL.md
skills/add-tool/SKILL.md => .agents/skills/add-tool/SKILL.md
skills/agent-conversation/SKILL.md => .agents/skills/agent-conversation/SKILL.md
skills/agent-eval/SKILL.md => .agents/skills/agent-eval/SKILL.md
skills/agent-safety/SKILL.md => .agents/skills/agent-safety/SKILL.md
skills/add-backend-api/SKILL.md => .agents/skills/add-backend-api/SKILL.md
skills/deploy-agent-service/SKILL.md => .agents/skills/deploy-agent-service/SKILL.md
skills/troubleshoot-agents/SKILL.md => .agents/skills/troubleshoot-agents/SKILL.md
agents/agent-red-team.md => .claude/agents/agent-red-team.md
config.sh => scripts/stack-config/python-agents.sh
stack.mk => make/stack-python-agents.mk
agents-md.md => AGENTS.md#stack:python-agents
