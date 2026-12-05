# stacks/：技術棧選項包

一個「包」是一組可選的技術棧內容（skill、subagent、檢查目標、設定、AGENTS.md 段落），放在 `stacks/<包>/`。模板本身與技術棧無關；要用某個技術棧，才把對應的包裝進專案。

- 安裝：`make stack-install p=<包>`
- 同步（包更新後、或解衝突）：`make stack-sync p=<包>`
- 其餘（安裝紀錄、衝突檔、pending、復原步驟）一律以這兩個指令的腳本與輸出為準，本檔不重複寫。

目前的包：`python-agents`（Python 3.11+ 的 AI agent 服務；內容見 `stacks/python-agents/README.md`）。

## 包的結構

```
stacks/<包>/
  PACK.md                  名稱、版號、需求、檔案清單
  skills/<名>/SKILL.md     原稿
  agents/<名>.md           subagent 原稿
  config.sh                設定原稿（靜態規則見下）
  stack.mk                 檢查目標原稿
  agents-md.md             AGENTS.md 的包段落原稿
  README.md                給人看的說明（不安裝）
```

## PACK.md 格式

```
# <包>

name: <包>
version: 0.1.0
requires: python>=3.11, docker
status-hint: missing-root-file pyproject.toml => <提示文字>

（任意說明文字）

## 檔案清單

skills/<名>/SKILL.md => .agents/skills/<名>/SKILL.md
agents/<名>.md => .claude/agents/<名>.md
config.sh => scripts/stack-config/<包>.sh
stack.mk => make/stack-<包>.mk
agents-md.md => AGENTS.md#stack:<包>
```

- 欄位行是 `key: value`（半形冒號加空白）：`name`、`version`（semver）、`requires`、選用的 `status-hint`。`status-hint` 讓簡報在條件成立時提示（例：根目錄沒有 `pyproject.toml`）。
- 〈檔案清單〉之後每個非空行是 `<原稿> => <目的地>`（半形 `=>`），或 `rename: <舊原稿> => <新原稿>`。說明文字一律放在〈檔案清單〉之前。
- 原稿路徑相對於 `stacks/<包>/`，目的地相對於專案根。不准絕對路徑、`..`、`.git/`。
- 目的地 `AGENTS.md#stack:<包>` 是段落列：`agents-md.md` 不複製成檔，而是插進 AGENTS.md 錨點之後，以 `<!-- stack:<包>:begin -->`、`<!-- stack:<包>:end -->` 包住。
- 每個 skill 的 `.claude/skills/<名>/` adapter 由安裝器產生，不寫進清單。
- 原稿必須是文字檔。
- 路徑每一段只准英數、中文與 `. _ @ + -`，不准空白、引號與 `| : # $ *`，也不准以 `-` 開頭。
- 保留的目的地不能用：`.stack-packs/`、`stacks/`、`.claude/skills/`、`.claude/worktrees/`、`cache/`、`.githooks/` 底下，以及 `Makefile`、`AGENTS.md`、`CLAUDE.md`、`scripts/framework-config.sh`、`scripts/config-loader.sh`、`.claude/settings.json`、`.template-uninitialized`（`AGENTS.md#stack:<包>` 段落列除外）。

## 命名

skill 與 subagent 的名稱在整個模板內唯一（含模板自己的 skill、其他包、`.claude/` 的 adapter；`.stack-packs/` 不計）。新名稱不准撞名；名稱要等於資料夾或檔名。`make stack-pack-lint` 會驗。

## SKILL.md 與 agents/*.md

- 第一行是 `---`；frontmatter 只准白名單欄位（skill：`name`、`description`、`license`、`compatibility`、`allowed-tools`；subagent：`name`、`description`、`tools`、`model`、`color`），`description` 是單行（或 `>-` 區塊），要能被解析。skill 的 frontmatter 只放 `name`（等於資料夾名）與 `description`。
- 每個 SKILL.md 不超過 250 行（目前靠 review，lint 沒擋；見 `docs/harness/sensors-backlog.md`）。

## 原稿註記

原稿開頭要有「這是原稿、專案裡請改安裝後的副本」的註記，安裝與同步時去掉（base、ours、theirs 三方都去）。**去註記＝刪掉以 `<!-- stacks-original:` 或 `# stacks-original:` 開頭的整行。**

| 檔 | 註記位置與格式 |
|---|---|
| `SKILL.md`、`agents/*.md` | frontmatter 結束的 `---` 的下一行：`<!-- stacks-original: 這是 stacks/<包> 的原稿；專案裡請改已安裝的副本 <目的地> -->` |
| `config.sh`、`stack.mk` | 檔頭第一行：`# stacks-original: …` |
| `agents-md.md` | 第一行：`<!-- stacks-original: … -->` |

## config.sh 的靜態規則

載入、lint、安裝、同步用同一套規則（`bash scripts/config-loader.sh --lint-pack-config <檔>` 可單獨檢查）：

- 每行只能是空行、整行註解，或 `<陣列>+=(` 一個以上雙引號字面值 `)`。
- 陣列只准 `PRODUCT_DIRS`、`SKILL_PATH_GATES`、`NO_PIPE_COMMANDS`、`WORKTREE_COPY_GLOBS`，且只能用 `+=`（只增不減）。
- 字面值內不准 `$`、反引號、反斜線、雙引號（`|`、`=`、`*` 可以）；字面值以外不准任何字元，行尾註解也不行。
- `NO_PIPE_COMMANDS` 要列出 `stack.mk` 的每個目標（`"make <目標>"`，make 的目標比對整個詞）與工具本名。

## stack.mk 的規則

- 目標前綴與變數前綴要對應：目標是 `<x>-<名稱>`（小寫），變數是 `<X>_<名稱>`（大寫，例：`py-lint` 對 `PY_UV_RUN`）；一個包只用一個前綴。另外一定要有 `check-<包>` 與 `check-fast-<包>` 兩個目標。
- 前綴跨包唯一：兩個包不能用同一個前綴（目前靠 review，lint 沒擋；見 `docs/harness/sensors-backlog.md`）。
- 變數只准 `?=`（讓測試能換成假指令），不准 `=`、`:=`、`::=`、`+=`、`!=`；唯一例外是掛 check 的 `STACK_CHECKS +=`、`STACK_CHECKS_FAST +=`，各剛好一行：`STACK_CHECKS += check-<包>`、`STACK_CHECKS_FAST += check-fast-<包>`。
- 不准 `include`、`-include`、`sinclude`、`define`、`export`、`unexport`、`override`、`vpath`、`undefine`，也不准雙冒號規則。
- 只透過上面兩行掛進根 Makefile 的 `check`、`check-fast`；不准自己改框架的目標。
- recipe 用 TAB（`.editorconfig` 有 `[*.mk] indent_style = tab`）。花錢或有副作用的目標不進任何 check。

## agents-md.md

- 標題用 `###` 以下；以「去掉原稿註記那一行之後」計算，不超過 1,000 bytes（`sed '/^<!-- stacks-original:/d' agents-md.md | wc -c` 量）。AGENTS.md 整份太大時會被某些工具截斷，所以只放最核心的硬規則並指向 skill。

## 升版號

改了包的內容就要改 `PACK.md` 的 `version`，已安裝的專案才看得到「落後」：

- 只改文字或說明＝patch
- 加 skill、加目標＝minor
- 改名、刪檔、目的地變動＝major；改名要在〈檔案清單〉加 `rename:` 列

改完在模板跑 `make stack-pack-lint`，再由已安裝專案用 `make stack-sync p=<包>` 取得更新。
