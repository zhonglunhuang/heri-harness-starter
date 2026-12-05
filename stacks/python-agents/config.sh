# stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 scripts/stack-config/python-agents.sh
# python-agents 技術棧包的設定「原稿」（stacks/python-agents/config.sh）。
# 安裝後的副本在 scripts/stack-config/python-agents.sh，由 scripts/config-loader.sh 載入。
# 本檔只准：空行、註解、對白名單陣列（PRODUCT_DIRS、SKILL_PATH_GATES、NO_PIPE_COMMANDS、WORKTREE_COPY_GLOBS）的 +=( 一個以上雙引號字面值 )。
# 字面值內不准 $、反引號、反斜線、雙引號；字面值以外不准任何字元。

# 產品程式碼目錄：「無票不開發」閘門的守備範圍
PRODUCT_DIRS+=("src" "tests" "evals" "migrations")

# 動到這些路徑前要先載入 agent-safety skill（src/<套件名>/ 底下）
SKILL_PATH_GATES+=("agent-safety|src/*/agents/*")
SKILL_PATH_GATES+=("agent-safety|src/*/agents.py")
SKILL_PATH_GATES+=("agent-safety|src/*/tools/*")
SKILL_PATH_GATES+=("agent-safety|src/*/tools.py")
SKILL_PATH_GATES+=("agent-safety|src/*/api/channels/*")
SKILL_PATH_GATES+=("agent-safety|src/*/conversation/*")
SKILL_PATH_GATES+=("agent-safety|src/*/observability/*")

# 開新工作區時從主目錄複製的不進版控檔（API key、資料庫連線）
WORKTREE_COPY_GLOBS+=(".env")

# 檢查指令不准接管線。工具寫本名（會穿透 uv run、uvx、docker exec、python -m），不要寫 "uv run pytest"
NO_PIPE_COMMANDS+=("pytest" "ruff check" "ruff format" "pyright" "ty check")
NO_PIPE_COMMANDS+=("alembic check" "alembic upgrade" "alembic downgrade" "uv sync" "uv lock")
# make 的目標比對整個詞，stack.mk 的每個目標各列一筆
NO_PIPE_COMMANDS+=("make check-python-agents" "make check-fast-python-agents")
NO_PIPE_COMMANDS+=("make py-lint" "make py-format-check" "make py-typecheck" "make py-migrations-lint")
NO_PIPE_COMMANDS+=("make py-test" "make py-test-integration" "make py-identity-gate" "make py-eval-stale")
NO_PIPE_COMMANDS+=("make py-eval" "make py-fix" "make py-obs-up" "make py-db-init")
