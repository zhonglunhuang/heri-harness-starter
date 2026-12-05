# stacks-original: 這是 stacks/python-agents 的原稿；專案裡請改已安裝的副本 make/stack-python-agents.mk
# stack.mk 原稿（python-agents 包）；安裝後在 make/stack-python-agents.mk，由根 Makefile include。
# 變數一律 PY_ 前綴、用 ?=（測試時可換成假指令）；目標只有 py-*、check-python-agents、check-fast-python-agents。
# 指令一律 uv run --locked：lock 與 pyproject 不一致就失敗，不會偷偷改 lock。
# 輸出不要接管線（NO_PIPE_COMMANDS 已列入）。

PY_UV_RUN      ?= uv run --locked
PY_DIRS        ?= src tests evals migrations
PY_MIGRATIONS  ?= migrations/versions
PY_BASE_REF    ?= origin/stage
PY_SCRIPTS     ?= scripts/python-agents
PY_COMPOSE     ?= docker compose
PY_PG_SERVICE  ?= postgres
PY_PG_USER     ?= postgres
PY_APP          ?= app
PY_CHECKPOINT_DB ?= $(PY_APP)_langgraph

# 骨架之前的判斷（只認根目錄 pyproject.toml）：
#   有 pyproject → 跑指令；沒有且 PY_DIRS 底下沒有 *.py → 印說明、結束碼 0；沒有 pyproject 卻有 *.py → 結束碼 1
# 用法：$(call PY_GUARDED,<指令>)，指令內不要有逗號
PY_GUARDED ?= if [ -f pyproject.toml ]; then $(1); \
	elif [ -n "$$(find $(PY_DIRS) -name '*.py' -type f 2>/dev/null | head -n 1)" ]; then \
	  echo "[python-agents] 有 *.py 但根目錄沒有 pyproject.toml：無法執行 Python 檢查（不安靜放行）。請在根目錄補 pyproject.toml，或把程式搬到根目錄的專案裡" >&2; exit 1; \
	else echo "[python-agents] 尚無 pyproject.toml：Python 檢查未執行（骨架票完成前的正常狀態）"; fi

STACK_CHECKS += check-python-agents
STACK_CHECKS_FAST += check-fast-python-agents

.PHONY: check-python-agents check-fast-python-agents py-lint py-format-check py-typecheck \
        py-migrations-lint py-test py-test-integration py-identity-gate py-eval-stale \
        py-eval py-obs-up py-db-init py-fix

py-lint: ## ruff 靜態檢查
	@$(call PY_GUARDED,$(PY_UV_RUN) ruff check .)

py-format-check: ## ruff 格式檢查，不改檔
	@$(call PY_GUARDED,$(PY_UV_RUN) ruff format --check .)

py-typecheck: ## pyright 型別檢查
	@$(call PY_GUARDED,$(PY_UV_RUN) pyright)

py-migrations-lint: ## 已進 PY_BASE_REF 的 migration 不可被改動、刪除、改名；alembic 只能有一個 head（versions 為空時允許 0 個）
	@$(call PY_GUARDED,bash $(PY_SCRIPTS)/migrations-immutable-lint.sh $(PY_BASE_REF) $(PY_MIGRATIONS) && $(PY_UV_RUN) python $(PY_SCRIPTS)/alembic_single_head.py $(PY_MIGRATIONS))

py-test: ## 單元測試（不碰 DB、不花錢；pytest 沒收到測試＝exit 5＝失敗）
	@$(call PY_GUARDED,$(PY_UV_RUN) pytest)

py-test-integration: ## 整合測試（testcontainers 起 Postgres；不含 identity marker）；沒有 Docker → exit 2，不安靜跳過
	@$(call PY_GUARDED,docker info >/dev/null 2>&1 || { echo "[python-agents] 整合測試需要 Docker：請先啟動 Docker Desktop 或 colima（沒有 Docker 的環境用 make check-fast-python-agents，完整檢查要在有 Docker 的環境或 CI 跑）"; exit 2; }; $(PY_UV_RUN) pytest -m "integration and not identity and not llm")

py-identity-gate: ## 同一個 recipe 內跑 pytest -m identity 並讀報告：每個註冊工具都要有身分測試且實際通過（skip、未涵蓋 → 紅）
	@$(call PY_GUARDED,r=$$(mktemp) && $(PY_UV_RUN) pytest -m "identity and not llm" --junitxml=$$r && $(PY_UV_RUN) python $(PY_SCRIPTS)/identity_gate.py $$r; rc=$$?; rm -f $$r; exit $$rc)

py-eval-stale: ## 提示詞、agents、工具 schema、模型設定（含部署環境型號字串）、套件版本的雜湊找不到基準、基準缺結果、或任一 critical 情境沒過 → 紅（不花錢）
	@$(call PY_GUARDED,$(PY_UV_RUN) python $(PY_SCRIPTS)/eval_stale.py)

check-python-agents: py-lint py-format-check py-typecheck py-migrations-lint py-test py-test-integration py-identity-gate py-eval-stale ## = CI 用的完整 Python 檢查（順序即 fail-fast 順序）
	@echo "[check-python-agents] OK"

check-fast-python-agents: py-lint py-format-check py-typecheck py-test ## 開發迴圈用：不含整合測試與 migration、身分、基準檢查
	@echo "[check-fast-python-agents] OK"

py-fix: ## 自動修：ruff --fix 加 format（會改檔；不是檢查）
	@$(call PY_GUARDED,$(PY_UV_RUN) ruff check --fix . && $(PY_UV_RUN) ruff format .)

py-eval: ## 花錢：會呼叫真實模型 API。只能明確手動執行，絕不放進 check；成功才寫基準，失敗不寫（--write-baseline 的細節落地時核對）
	@$(call PY_GUARDED,$(PY_UV_RUN) pytest -m llm evals && $(PY_UV_RUN) python $(PY_SCRIPTS)/eval_stale.py --write-baseline)

py-obs-up: ## 啟動 Langfuse（compose profile obs；約 16GiB 記憶體）
	$(PY_COMPOSE) --profile obs up -d

py-db-init: ## 冪等建立 checkpoint database（<app>_langgraph；已存在就不動）
	@docker info >/dev/null 2>&1 || { echo "[python-agents] 需要 Docker：請先啟動 Docker Desktop 或 colima" >&2; exit 2; }
	@$(PY_COMPOSE) exec -T $(PY_PG_SERVICE) psql -U $(PY_PG_USER) -tAc "SELECT 1 FROM pg_database WHERE datname='$(PY_CHECKPOINT_DB)'" | grep -q 1 \
	  || $(PY_COMPOSE) exec -T $(PY_PG_SERVICE) createdb -U $(PY_PG_USER) $(PY_CHECKPOINT_DB)
	@echo "[python-agents] checkpoint database $(PY_CHECKPOINT_DB) 就緒"
