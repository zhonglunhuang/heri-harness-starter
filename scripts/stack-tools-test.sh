#!/usr/bin/env bash
# 技術棧選項包工具的測試（框架 v5.1.0）：scripts/stack-lib.py、stack-install.sh、stack-sync.sh、
# stack-pack-lint.sh，以及根 Makefile 的框架附加區塊（stack-guard、conflict-lint、check／check-fast 接線）。
#
# 在暫存的 git repo 裡真的裝包、合併、同步（身分用環境變數帶進去，不依賴這台機器的 git 設定）；不碰真的 repo、不連網路。
# 工具一律用 macOS 內建的：PATH 以 /usr/bin 優先（git 2.39.5、make 3.81、python3 3.9）；make check 走 /bin/bash 3.2。
# 沙盒路徑含空白與中文。
#
# 涵蓋（〈5.1〉的編號）：
#   T-F4  安裝前置檢查（每一種都「不動任何檔」）、原子性（寫到一半失敗、自檢沒過都全部還原）、逐檔 git add 涵蓋所有產物
#   T-F5  產物格式（lock、平面序號 base 檔、去註記、adapter 逐字）、錨點三種情況、名稱唯一 lint 不掃 .stack-packs/
#   T-F6  Makefile：樣本 (1)(2)(3)(4)、(1)+(4)、.PHONY 第一行、另一個專案的實例，各以「一次合到最新」「逐版合併」
#         「模板沒改 help」合併 → 0 衝突；裝包 → skill 閘門 exit 2 → make -n check／check-fast 接線且保留專案 recipe
#         → 完整 make check 綠 → 包段落位置 ≤ 32,768
#   T-F7  同步矩陣、continue 五步、abort、keep-ours、force、255、改名／orphaned／新檔撞名、history、base 雜湊不符的復原步驟、
#         有衝突時第一階段已寫回的檔（停下時印出、continue 的逐檔 git add 涵蓋）
#   T-F8  副本客製 → 同步 → gc --prune=now → pull --rebase → clone --no-local → sync 取得到 base
#   T-F9  兩個假包、兩條分支（只在 AGENTS.md 段落處衝突，兩段都留就綠、漏一段就紅）；make 3.81（有 4.x 也跑）；mk lint
#   T-F10 骨架之前（真實 python-agents）
#   T-F11 從 make -pn 抽出包的所有目標，逐一餵 check-pipe-gate：接管線要擋、合法管線放行
#   T-F13 stack-pack-lint 模板模式：make check 經 stack-guard 跑到、沙盒從工作樹建且移除標記、不遞迴、植入錯誤會紅；
#         setup 期間（標記還在）安裝自檢走專案模式
#   T-F14 conflict-lint
#   T-F15 stack-guard（跑真的 make check）
# 驗證本身：STACK_LIB_UNDER_TEST=<別版 stack-lib.py> 會換掉沙盒裡的 stack-lib.py（例：把「再合一次檢查」改成永遠通過），應有案例變紅。
# 在 stack-pack-lint 模板模式的沙盒裡（STACK_PACK_LINT_SANDBOX=1）整支略過：外層的 make check 已經跑過同一份，不遞迴。
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
T="[stack-tools-test]"
if [ "${STACK_PACK_LINT_SANDBOX:-}" = 1 ]; then
  echo "${T} 略過：在 stack-pack-lint 模板模式的沙盒裡（外層的 make check 已跑過同一份測試，不遞迴）"
  exit 0
fi
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES STACK_MAKE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export PATH="/usr/bin:/bin:${PATH}"
LIB_SRC="${STACK_LIB_UNDER_TEST:-${SRC}/scripts/stack-lib.py}"
START=$(date +%s)

fail=0
pass=0
ok() { echo "${T} ✓ $1"; pass=$((pass + 1)); }
err() { echo "${T} ✗ $1" >&2; fail=1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd "$TMP" && pwd -P)"
export GIT_CEILING_DIRECTORIES="$TMP"
W="${TMP}/沙盒 工作區"
mkdir -p "$W"
OUT="${TMP}/out.txt"
H="${TMP}/h.py"

for f in stack-lib.py stack-install.sh stack-sync.sh stack-pack-lint.sh framework-config.sh; do
  [ -f "${SRC}/scripts/${f}" ] || { echo "${T} ✗ 找不到 scripts/${f}" >&2; exit 1; }
done

# ════════════════════════════ 共用小工具 ════════════════════════════
# inr <目錄> <指令…>：在目錄裡跑、輸出存到 $OUT、印結束碼
inr() { local d="$1"; shift; ( cd "$d" && "$@" ) >"$OUT" 2>&1; echo $?; }
check() {  # check <說明> <期望結束碼> <實際結束碼>
  if [ "$3" = "$2" ]; then ok "$1"; else err "${1}（期望 ${2}、實際 ${3}）"; sed 's/^/      /' "$OUT" | tail -15 >&2; fi
}
checknz() {  # checknz <說明> <實際結束碼>：要非 0
  if [ "$2" != 0 ]; then ok "$1"; else err "${1}（期望非 0、實際 0）"; sed 's/^/      /' "$OUT" | tail -15 >&2; fi
}
said() {  # said <說明> <$OUT 裡要有的字>
  if grep -qF -- "$2" "$OUT"; then ok "$1"; else err "${1}（輸出裡找不到「${2}」）"; sed 's/^/      /' "$OUT" | tail -15 >&2; fi
}
notsaid() {
  if grep -qF -- "$2" "$OUT"; then err "${1}（輸出裡不該有「${2}」）"; sed 's/^/      /' "$OUT" | tail -15 >&2; else ok "$1"; fi
}
same() {  # same <說明> <檔 A> <檔 B>
  if cmp -s "$2" "$3"; then ok "$1"; else err "${1}（兩份不同：${2##*/} vs ${3##*/}）"; diff "$2" "$3" | head -10 | sed 's/^/      /' >&2; fi
}
truthy() {  # truthy <說明> <指令…>
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$d"; else err "$d"; fi
}
falsy() {
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then err "$d"; else ok "$d"; fi
}
gitc() { ( cd "$1" && shift && git "$@" ); }
commit_all() { ( cd "$1" && git add -A && git commit -qm "$2" --no-verify ) >/dev/null 2>&1; }
snap() { python3 "$H" snap "$1"; }
# 動作前後整棵工作樹（不含 .git）的內容要一模一樣
unchanged() {  # unchanged <說明> <repo> <之前的 snap 檔>
  snap "$2" >"${TMP}/snap.after"
  if cmp -s "$3" "${TMP}/snap.after"; then ok "$1"; else err "${1}（工作樹被動到了）"; diff "$3" "${TMP}/snap.after" | head -8 | sed 's/^/      /' >&2; fi
}
copyrepo() { rm -rf "$2"; cp -R "$1" "$2"; }

# ════════════════════════════ Python 小幫手（夾具文字） ════════════════════════════
cat >"$H" <<'PY'
import hashlib, json, os, re, sys

def rd(p):
    with open(p, 'rb') as f:
        return f.read().decode('utf-8')

def wr(p, s):
    d = os.path.dirname(p)
    if d:
        os.makedirs(d, exist_ok=True)
    with open(p, 'wb') as f:
        f.write(s.encode('utf-8'))

def rep(s, old, new):
    n = s.count(old)
    if n != 1:
        sys.exit('replace：%r 出現 %d 次' % (old[:60], n))
    return s.replace(old, new)

OLD_MK = (
    "# Makefile — 統一指令入口。\n"
    "# 模板初始只有框架檢查；setup / framework 入口依技術棧把專案的\n"
    "# lint / test / build / 起環境指令補進來（並同步 AGENTS.md「最小驗證」與 run-checks skill）。\n"
    "\n"
    ".PHONY: help check ticket-lint dup-lint new-ticket next-framework-version \\\n"
    "        worktree worktree-list worktree-clean ticket-handoff \\\n"
    "        walkthrough-lint confirm-lint confirm-lint-prod hooks\n"
    "\n"
    "help: ## 列出所有指令\n"
    "\t@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = \":.*?## \"}; {printf \"  %-24s %s\\n\", $$1, $$2}'\n"
    "\n"
    "check: ticket-lint dup-lint ## 跑所有檢查（= CI；setup 後應包含專案的 lint/test）。輸出不要接管線\n"
    "\t@echo \"[check] OK（目前僅框架檢查；專案檢查由 setup 補上）\"\n"
    "\n"
    "# ── 票務 ──────────────────────────────────────────────────────────────\n"
    "\n"
    "new-ticket: ## 開新票（測試夾具）\n"
    "\t@echo \"[new-ticket] fixture\"\n"
    "\n"
    "ticket-lint: ## 票務格式與一致性檢查＋框架工具自己的測試（測試夾具：只印字）\n"
    "\t@echo \"[ticket-lint] fixture\"\n"
    "\t@echo \"[ticket-lint] tests fixture\"\n"
    "\n"
    "dup-lint: ## 抓版控裡的複製檔（測試夾具）\n"
    "\t@echo \"[dup-lint] fixture\"\n"
    "\n"
    "walkthrough-lint: ## 合流前先查（測試夾具）\n"
    "\t@echo \"[walkthrough-lint] fixture\"\n"
    "\n"
    "confirm-lint: ## 合流前先查（測試夾具）\n"
    "\t@echo \"[confirm-lint] fixture\"\n"
    "\n"
    "confirm-lint-prod: ## 上 prod 前查（測試夾具）\n"
    "\t@echo \"[confirm-lint-prod] fixture\"\n"
    "\n"
    "# ── 平行多 session：一 session 一工作區 ─────────────────────────────────\n"
    "\n"
    "worktree: ## 開隔離工作區（測試夾具）\n"
    "\t@echo \"[worktree] fixture\"\n"
    "\n"
    "worktree-list: ## 列出工作區（測試夾具）\n"
    "\t@echo \"[worktree-list] fixture\"\n"
    "\n"
    "worktree-clean: ## 收工作區（測試夾具）\n"
    "\t@echo \"[worktree-clean] fixture\"\n"
    "\n"
    "ticket-handoff: ## 把票搬進工作區（測試夾具）\n"
    "\t@echo \"[ticket-handoff] fixture\"\n"
    "\n"
    "# ── 框架 ──────────────────────────────────────────────────────────────\n"
    "\n"
    "next-framework-version: ## 框架版號取號（測試夾具）\n"
    "\t@echo \"[next-framework-version] fixture\"\n"
    "\n"
    "hooks: ## 啟用版控裡的 git hooks（測試夾具）\n"
    "\t@echo \"[hooks] fixture\"\n"
)
CHECK_LINE = 'check: ticket-lint dup-lint ## 跑所有檢查（= CI；setup 後應包含專案的 lint/test）。輸出不要接管線\n'
CHECK_RECIPE = '\t@echo "[check] OK（目前僅框架檢查；專案檢查由 setup 補上）"\n'
PHONY1 = '.PHONY: help check ticket-lint dup-lint new-ticket next-framework-version \\\n'
PHONY3 = '        walkthrough-lint confirm-lint confirm-lint-prod hooks\n'
PYCHECK = '\npy-check: ## 專案檢查（setup 加的）\n\t@echo "[py-check] OK"\n'
END_MARK = '# ── 框架附加結束 ──\n'

AG_HEAD = ('# AGENTS.md — 工程契約（測試夾具）\n\n'
           '> `{{…}}` 是模板佔位符，由 `setup` 入口初始化時填寫。\n\n')
AG_ANCHOR = ('<!-- stack-packs:anchor -->\n'
             '> 已安裝的技術棧選項包段落會插在這一行之後（`make stack-install`）；細節見 `stacks/README.md`。\n\n')
AG_PLACEHOLDER = '{{專案一句話定位：叫什麼、給誰用、解決什麼問題。（setup 填寫）}}'
AG_BODY = ('## 這是什麼\n\n' + AG_PLACEHOLDER + '\n\n'
           '## 技術棧（不要擅自更換）\n\n{{技術棧（setup 填寫）}}\n\n## 嚴禁\n\n- ❌ 測試夾具的最後一條\n')

def help_and_block(src_mk):
    s = rd(src_mk)
    m = re.search(r'^help:.*\n(\t.*\n)', s, re.M)
    b = re.search(r'^# ── 框架附加（.*?^# ── 框架附加結束 ──\n', s, re.M | re.S)
    if not m or not b:
        sys.exit('根 Makefile 找不到 help 的 recipe 或框架附加區塊')
    return m.group(1), b.group(0)

def mk_new(old, src_mk, nohelp=False):
    help_recipe, block = help_and_block(src_mk)
    m = re.search(r'^(help:.*\n)(\t.*\n)', old, re.M)
    recipe = m.group(2) if nohelp else help_recipe
    new = old[:m.start(2)] + recipe + block + old[m.end(2):]
    # 模板同一版也在 ticket-lint 加了一行測試（I6）
    return rep(new, '\t@echo "[ticket-lint] tests fixture"\n',
               '\t@echo "[ticket-lint] tests fixture"\n\t@echo "[ticket-lint] new framework tests"\n')

def mk_v2(new):
    return rep(new, END_MARK, 'fw-extra: ## 之後的模板版本加的框架目標（測試用）\n\t@echo "[fw-extra] OK"\n' + END_MARK)

def sample(n, s):
    if n in ('s1', 's14'):
        s = rep(s, CHECK_LINE, 'check: ticket-lint dup-lint py-check ## 跑所有檢查（框架＋專案）。輸出不要接管線\n')
    if n == 's2':
        s = rep(s, CHECK_RECIPE, '\t@echo "[project-check] 專案自己的 recipe"\n')
    if n in ('s3', 's6'):
        s = rep(s, PHONY3, '        walkthrough-lint confirm-lint confirm-lint-prod hooks py-check\n')
    if n == 's5':
        s = rep(s, PHONY1, '.PHONY: help check py-check ticket-lint dup-lint new-ticket next-framework-version \\\n')
    if n in ('s4', 's14', 's6'):
        s = rep(s, CHECK_RECIPE, CHECK_RECIPE + PYCHECK)
    if n in ('s1', 's3', 's5'):
        s = s + PYCHECK
    if n == 's6':  # 實際案例：另一個專案的初始化 commit（在 help 與 check 之間插變數、改 check、check 後接專案目標）
        s = rep(s, CHECK_LINE, 'PYTHON ?= python\n\ncheck: ticket-lint dup-lint py-check ## 跑所有檢查（框架＋ruff＋pytest）。輸出不要接管線\n')
        s = rep(s, CHECK_RECIPE, '\t@echo "[check] OK"\n')
    return s

def snap(root):
    out = []
    for d, ds, fs in os.walk(root):
        if '.git' in ds:
            ds.remove('.git')
        ds.sort()
        for f in sorted(fs):
            p = os.path.join(d, f)
            h = 'link:' + os.readlink(p) if os.path.islink(p) else hashlib.sha256(open(p, 'rb').read()).hexdigest()
            out.append(os.path.relpath(p, root) + ' ' + h)
    print('\n'.join(out))

def keep_both(path):
    """合併衝突兩邊都留（先 ours 再 theirs）。"""
    out, state = [], None
    ours, theirs = [], []
    for line in rd(path).splitlines(True):
        if line.startswith('<' * 7):
            state, ours, theirs = 'o', [], []
        elif state == 'o' and line.startswith('=' * 7):
            state = 't'
        elif state == 't' and line.startswith('>' * 7):
            out += ours + theirs
            state = None
        elif state == 'o':
            ours.append(line)
        elif state == 't':
            theirs.append(line)
        else:
            out.append(line)
    wr(path, ''.join(out))

def make_targets_from(db, mkfile):
    """make -pn 的資料庫：挑出 recipe 來自 mkfile 的目標。"""
    tg, cur = [], None
    for line in db.splitlines():
        m = re.match(r'^([A-Za-z0-9_.-]+):', line)
        if m and not line.startswith('#'):
            cur = m.group(1)
            continue
        m = re.match(r"^#\s+(?:commands|recipe) to execute \(from [`'](.+?)', line", line)
        if m and cur and m.group(1).endswith(mkfile):
            tg.append(cur)
    print('\n'.join(sorted(set(tg))))

cmd, a = sys.argv[1], sys.argv[2:]
if cmd == 'snap':
    snap(a[0])
elif cmd == 'replace':
    wr(a[0], rep(rd(a[0]), a[1], a[2]))
elif cmd == 'replace_all':
    wr(a[0], rd(a[0]).replace(a[1], a[2]))
elif cmd == 'append':
    wr(a[0], rd(a[0]) + a[1])
elif cmd == 'write':
    wr(a[0], a[1])
elif cmd == 'old_mk':
    wr(a[0], OLD_MK)
elif cmd == 'new_mk':
    wr(a[1], mk_new(OLD_MK, a[0], nohelp=(len(a) > 2 and a[2] == 'nohelp')))
elif cmd == 'v2_mk':
    wr(a[1], mk_v2(mk_new(OLD_MK, a[0])))
elif cmd == 'sample_mk':
    wr(a[1], sample(a[0], OLD_MK))
elif cmd == 'old_agents':
    wr(a[0], AG_HEAD + AG_BODY)
elif cmd == 'new_agents':
    wr(a[0], AG_HEAD + AG_ANCHOR + AG_BODY)
elif cmd == 'fill_agents':
    wr(a[0], rep(rd(a[0]), AG_PLACEHOLDER, '**測試專案**——給測試用的假專案。'))
elif cmd == 'keep_both':
    keep_both(a[0])
elif cmd == 'pad':  # pad <檔> before-anchor|end <bytes>
    s = rd(a[0])
    filler = ''.join('> 填充用的說明文字，讓 AGENTS.md 變大（第 %04d 行）。\n' % i for i in range(int(a[2]) // 60 + 1))
    if a[1] == 'before-anchor':
        s = rep(s, '<!-- stack-packs:anchor -->\n', filler + '\n<!-- stack-packs:anchor -->\n')
    else:
        s = s + '\n' + filler
    wr(a[0], s)
elif cmd == 'payload_write':  # <根> <相對路徑> <session>
    print(json.dumps({'hook_event_name': 'PreToolUse', 'tool_name': 'Write', 'session_id': a[2], 'cwd': a[0],
                      'tool_input': {'file_path': os.path.join(a[0], a[1]), 'content': 'x\n'}}))
elif cmd == 'payload_bash':  # <cwd> <指令>
    print(json.dumps({'hook_event_name': 'PreToolUse', 'tool_name': 'Bash', 'session_id': 'tf11', 'cwd': a[0],
                      'tool_input': {'command': a[1]}}))
elif cmd == 'make_targets':
    make_targets_from(sys.stdin.read(), a[0])
elif cmd == 'block_end':  # <AGENTS.md> <包> → 印出段落結尾位置
    b = open(a[0], 'rb').read()
    i = b.find(('<!-- stack:%s:end -->' % a[1]).encode())
    print(-1 if i < 0 else b.find(b'\n', i) + 1)
elif cmd == 'lock_ok':  # <lock>：每行都合安裝紀錄格式
    ok = True
    for line in rd(a[0]).splitlines():
        if not re.match(r'^(pack=[a-z0-9-]+|version=\d+\.\d+\.\d+|installed_at=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d'
                        r'|entry=[1-9]\d*\|(file|block)\|[^|]+\|[^|]+\|[0-9a-f]{64}|deleted=[^|]+|orphan=[^|]+)$', line):
            print('壞行：' + line)
            ok = False
    sys.exit(0 if ok else 1)
else:
    sys.exit('h.py 不認得 ' + cmd)
PY

# 夾具改檔一律經過這裡：改不到（要換的字不在、出現不只一次）就記一筆失敗——不然測項會在錯的前提下空過
hp() { python3 "$H" "$@" || err "夾具改檔失敗（h.py ${1}）：前提不成立，相關測項不可信"; }

# ════════════════════════════ 夾具 ════════════════════════════
# 設定載入器：用 A 的 scripts/config-loader.sh；不在時放一支照 config-loader.sh 行為的最小替身（只給這支測試用）
install_loader() {
  if [ -f "${SRC}/scripts/config-loader.sh" ]; then
    cp "${SRC}/scripts/config-loader.sh" "$1/scripts/config-loader.sh"
    return
  fi
  cat >"$1/scripts/config-loader.sh" <<'LOADER'
#!/usr/bin/env bash
# 最小替身（stack-tools-test 用；正式版是 A 的 scripts/config-loader.sh）
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  [ "${1:-}" = --lint-pack-config ] || { echo "用法：--lint-pack-config <檔>" >&2; exit 2; }
  [ -f "${2:-}" ] || exit 2
  bad=0; n=0
  while IFS= read -r l || [ -n "$l" ]; do
    n=$((n + 1))
    case "$l" in ''|'#'*) continue ;; esac
    printf '%s\n' "$l" | grep -Eq '^(PRODUCT_DIRS|SKILL_PATH_GATES|NO_PIPE_COMMANDS|WORKTREE_COPY_GLOBS)\+=\(( *"[^"$`\\]+")+ *\)$' \
      || { echo "${2}: 第 ${n} 行：不合靜態規則（這一行：${l}）" >&2; bad=1; }
  done <"$2"
  exit "$bad"
fi
__r="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}"
PROJECT_NAME=""; TICKET_PREFIX="TK"; TICKET_RULES_SINCE=""; HEALTH_URL=""
PRODUCT_DIRS=(); UI_PATH_GLOBS=(); SKILL_PATH_GATES=(); WORKTREE_COPY_GLOBS=(); NO_PIPE_COMMANDS=()
CONFIG_LOAD_ERRORS=""
CONFIG_ROOT="$(cd "$__r" && pwd -P)"
[ -f "$__r/scripts/framework-config.sh" ] && . "$__r/scripts/framework-config.sh"
for __l in "$__r"/.stack-packs/*.lock; do
  [ -f "$__l" ] || continue
  __p="$(sed -n 's/^pack=//p' "$__l")"
  [ -f "$__r/scripts/stack-config/${__p}.sh" ] && . "$__r/scripts/stack-config/${__p}.sh"
done
NO_PIPE_COMMANDS+=("make check-fast" "make stack-install" "make stack-sync" "make stack-pack-lint" "make conflict-lint" "make stack-guard")
CONFIG_LOADER_OK=1
LOADER
  LOADER_NOTE="（A 的 scripts/config-loader.sh 不在：用最小替身）"
}
LOADER_NOTE=""

# mkpack <根目錄> <包名> <前綴（小寫）> <版號>：寫一個假包的原稿（照 I3）
mkpack() {
  local r="$1" p="$2" x="$3" v="$4" X d i
  X="$(printf '%s' "$x" | tr 'a-z' 'A-Z')"
  d="${r}/stacks/${p}"
  mkdir -p "${d}/skills/${x}-guide" "${d}/agents"
  {
    printf '# %s\n\nname: %s\nversion: %s\nrequires: bash\n' "$p" "$p" "$v"
    printf 'status-hint: missing-root-file %s.marker => %s 骨架未建立：檢查未執行\n\n' "$x" "$p"
    printf '測試用假包（說明文字放在清單之前）。\n\n## 檔案清單\n\n'
    printf 'skills/%s-guide/SKILL.md => .agents/skills/%s-guide/SKILL.md\n' "$x" "$x"
    printf 'agents/%s-reviewer.md => .claude/agents/%s-reviewer.md\n' "$x" "$x"
    printf 'config.sh => scripts/stack-config/%s.sh\n' "$p"
    printf 'stack.mk => make/stack-%s.mk\n' "$p"
    printf 'agents-md.md => AGENTS.md#stack:%s\n' "$p"
  } >"${d}/PACK.md"
  {
    printf -- '---\nname: %s-guide\ndescription: %s 的測試 skill，改 src 的 core 前先讀。\n---\n' "$x" "$p"
    printf '<!-- stacks-original: 這是 stacks/%s 的原稿；專案裡請改已安裝的副本 .agents/skills/%s-guide/SKILL.md -->\n\n' "$p" "$x"
    printf '# %s guide\n\n' "$x"
    for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20; do printf 'L%s 第 %s 條規則：原文。\n' "$i" "$i"; done
  } >"${d}/skills/${x}-guide/SKILL.md"
  {
    printf -- '---\nname: %s-reviewer\ndescription: %s 的測試 subagent，只讀不改。\ntools: Read, Grep\nmodel: opus\n---\n' "$x" "$p"
    printf '<!-- stacks-original: 這是 stacks/%s 的原稿；專案裡請改已安裝的副本 .claude/agents/%s-reviewer.md -->\n\n' "$p" "$x"
    printf '# reviewer\n\nA 行\nB 行\nC 行\n'
  } >"${d}/agents/${x}-reviewer.md"
  {
    printf '# stacks-original: 這是 stacks/%s 的原稿；專案裡請改已安裝的副本 scripts/stack-config/%s.sh\n' "$p" "$p"
    printf '# 測試用包設定\nPRODUCT_DIRS+=("src")\n'
    printf 'SKILL_PATH_GATES+=("%s-guide|src/*/core/*")\n' "$x"
    printf 'SKILL_PATH_GATES+=("%s-guide|src/*/%s.py")\n' "$x" "$x"
    printf 'NO_PIPE_COMMANDS+=("make check-%s" "make check-fast-%s" "make %s-lint" "make %s-test")\n' "$p" "$p" "$x" "$x"
  } >"${d}/config.sh"
  {
    printf '# stacks-original: 這是 stacks/%s 的原稿；專案裡請改已安裝的副本 make/stack-%s.mk\n' "$p" "$p"
    printf '# 測試用 mk\n%s_RUN ?= true\n\n' "$X"
    printf 'STACK_CHECKS += check-%s\nSTACK_CHECKS_FAST += check-fast-%s\n\n' "$p" "$p"
    printf '.PHONY: check-%s check-fast-%s %s-lint \\\n        %s-test\n\n' "$p" "$p" "$x" "$x"
    printf '%s-lint: ## %s 的 lint（測試用）\n\t@$(%s_RUN) && echo "[%s-lint] OK"\n\n' "$x" "$p" "$X" "$x"
    printf '%s-test: ## %s 的 test（測試用）\n\t@echo "[%s-test] OK"\n\n' "$x" "$p" "$x"
    printf 'check-%s: %s-lint %s-test ## %s 完整檢查\n\t@echo "[check-%s] OK"\n\n' "$p" "$x" "$x" "$p" "$p"
    printf 'check-fast-%s: %s-lint ## %s 快速檢查\n\t@echo "[check-fast-%s] OK"\n' "$p" "$x" "$p" "$p"
  } >"${d}/stack.mk"
  {
    printf '<!-- stacks-original: 這是 stacks/%s 的原稿；專案裡請改已安裝的副本 AGENTS.md 的包段落 -->\n' "$p"
    printf '### %s：嚴禁\n- ❌ %s 規則一\n- ❌ %s 規則二\n- ❌ %s 規則三\n' "$p" "$p" "$p" "$p"
  } >"${d}/agents-md.md"
}

# mkproj <根目錄> [marker]：專案夾具（模板的新版 Makefile 形狀＋AGENTS.md 錨點＋工具），還沒 commit
mkproj() {
  local r="$1" f
  mkdir -p "${r}/scripts" "${r}/.agents/skills/existing" "${r}/.claude/skills/existing" "${r}/.claude/agents" "${r}/docs"
  cp "$LIB_SRC" "${r}/scripts/stack-lib.py"
  for f in stack-install.sh stack-sync.sh stack-pack-lint.sh framework-config.sh; do cp "${SRC}/scripts/${f}" "${r}/scripts/${f}"; done
  for f in ui-design-gate-hook.sh check-pipe-gate-hook.sh; do [ -f "${SRC}/scripts/${f}" ] && cp "${SRC}/scripts/${f}" "${r}/scripts/${f}"; done
  install_loader "$r"
  hp new_mk "${SRC}/Makefile" "${r}/Makefile" || exit 1
  hp new_agents "${r}/AGENTS.md"
  printf -- '---\nname: existing\ndescription: 專案本來就有的 skill。\n---\n\n# existing\n' >"${r}/.agents/skills/existing/SKILL.md"
  printf -- '---\nname: existing\ndescription: 專案本來就有的 skill。\n---\n\n# Claude Adapter\n' >"${r}/.claude/skills/existing/SKILL.md"
  printf 'cache/\n*.log\n' >"${r}/.gitignore"
  printf '# 測試專案\n' >"${r}/README.md"
  [ "${2:-}" = marker ] && printf '模板尚未初始化（測試夾具）\n' >"${r}/.template-uninitialized"
  ( cd "$r" && git init -q . ) || exit 1
}

# 金樣：一個包（demo，前綴 dm）的專案，已 commit、還沒裝
GOLD="${W}/金樣 專案"
mkproj "$GOLD"
mkpack "$GOLD" demo dm 1.0.0
commit_all "$GOLD" "base" || { echo "${T} ✗ 夾具建不起來" >&2; exit 1; }
[ -n "$LOADER_NOTE" ] && echo "${T} ${LOADER_NOTE}"

# 金樣＋已安裝 demo 並 commit
INST="${W}/已安裝 demo"
copyrepo "$GOLD" "$INST"
rc=$(inr "$INST" bash scripts/stack-install.sh demo)
if [ "$rc" != 0 ]; then
  echo "${T} ✗ 夾具：demo 裝不起來（後面的測試都不可信）" >&2
  sed 's/^/      /' "$OUT" >&2
  exit 1
fi
cp "$OUT" "${TMP}/install-demo.txt"
commit_all "$INST" "install demo"

# ════════════════════════════ T-F4 安裝前置檢查與原子性 ════════════════════════════
echo "${T} ── T-F4 安裝前置檢查與原子性 ──"
refused() {  # refused <說明> <repo> <期望訊息> <指令…>：拒絕、訊息對、工作樹沒動
  local d="$1" r="$2" msg="$3" rc
  shift 3
  snap "$r" >"${TMP}/snap.before"
  rc=$(inr "$r" "$@")
  checknz "${d}：拒絕" "$rc"
  said "${d}：訊息講出原因" "$msg"
  unchanged "${d}：不動任何檔" "$r" "${TMP}/snap.before"
}
R="${W}/tf4 前置"
# 沒有任何 commit
rm -rf "$R"; mkdir -p "$R"; mkproj "$R"; mkpack "$R" demo dm 1.0.0
refused "沒有 commit" "$R" "還沒有任何 commit" bash scripts/stack-install.sh demo
# stacks/<包>/ 沒進版控
rm -rf "$R"; mkdir -p "$R"; mkproj "$R"; commit_all "$R" base; mkpack "$R" demo dm 1.0.0
refused "stacks/<包>/ 沒進版控" "$R" "還沒進版控" bash scripts/stack-install.sh demo
# stacks/<包>/ 有未提交的改動
copyrepo "$GOLD" "$R"; printf '\n多一行\n' >>"${R}/stacks/demo/agents-md.md"
refused "stacks/<包>/ 不乾淨" "$R" "有未提交的改動" bash scripts/stack-install.sh demo
# AGENTS.md 不乾淨
copyrepo "$GOLD" "$R"; printf '\n改了\n' >>"${R}/AGENTS.md"
refused "AGENTS.md 不乾淨" "$R" "AGENTS.md 有未提交的改動" bash scripts/stack-install.sh demo
# MERGE_HEAD（真的做一次衝突合併）
copyrepo "$GOLD" "$R"
(
  cd "$R" && git checkout -q -b side && printf 'side\n' >README.md && git commit -qam side \
    && git checkout -q - && printf 'main\n' >README.md && git commit -qam main && git merge -q side
) >/dev/null 2>&1
refused "有 MERGE_HEAD" "$R" "MERGE_HEAD" bash scripts/stack-install.sh demo
# 已經裝過
copyrepo "$INST" "$R"
refused "已經安裝過" "$R" "已經安裝過" bash scripts/stack-install.sh demo
# p 不合法
copyrepo "$GOLD" "$R"
for bad in "../demo" "Demo" "demo/x" "-demo"; do
  rc=$(inr "$R" bash scripts/stack-install.sh "$bad")
  check "包名「${bad}」不合法 → 用法錯誤" 2 "$rc"
done
rc=$(inr "$R" bash scripts/stack-install.sh "")
check "沒給包名 → 用法錯誤" 2 "$rc"
rc=$(inr "$R" bash scripts/stack-install.sh nosuch)
checknz "沒有這個包 → 拒絕" "$rc"
# 目的地已存在（檔、adapter）
copyrepo "$GOLD" "$R"; mkdir -p "${R}/.agents/skills/dm-guide"; printf -- '---\nname: dm-guide\ndescription: x\n---\n' >"${R}/.agents/skills/dm-guide/SKILL.md"; commit_all "$R" pre
refused "目的地已存在" "$R" "目的地已經有檔案" bash scripts/stack-install.sh demo
copyrepo "$GOLD" "$R"; mkdir -p "${R}/.claude/skills/dm-guide"; printf 'x\n' >"${R}/.claude/skills/dm-guide/SKILL.md"; commit_all "$R" pre
refused "adapter 的目的地已存在" "$R" "（adapter）" bash scripts/stack-install.sh demo
# 錨點不在
copyrepo "$GOLD" "$R"; hp replace "${R}/AGENTS.md" "<!-- stack-packs:anchor -->"$'\n' ""; commit_all "$R" noanchor
refused "AGENTS.md 沒有錨點" "$R" "沒有錨點" bash scripts/stack-install.sh demo
# 段落已存在
copyrepo "$GOLD" "$R"; hp append "${R}/AGENTS.md" $'\n<!-- stack:demo:begin -->\n舊的\n<!-- stack:demo:end -->\n'; commit_all "$R" block
refused "AGENTS.md 已有這個包的段落" "$R" "已經有 demo 的段落" bash scripts/stack-install.sh demo
# 名稱撞到（別的資料夾、同一個 frontmatter name）
copyrepo "$GOLD" "$R"; mkdir -p "${R}/.agents/skills/other"; printf -- '---\nname: dm-guide\ndescription: 撞名\n---\n' >"${R}/.agents/skills/other/SKILL.md"; commit_all "$R" clash
refused "skill 名稱撞到" "$R" "名稱撞到" bash scripts/stack-install.sh demo
# PACK.md 壞列、絕對路徑、..、.git/、框架保留的位置（說明|訊息|加進清單的那一列）
for c in "壞列|是壞列|這一行不是清單列" "絕對路徑|是絕對路徑|skills/dm-guide/SKILL.md => /etc/x.md" \
         "..|含 \`.\` 或 \`..\`|../evil.md => docs/evil.md" ".git/|指到 \`.git/\`|config.sh => .git/hooks/pre-commit" \
         "保留位置|框架保留的位置|config.sh => .claude/skills/x/SKILL.md"; do
  label="${c%%|*}"; rest="${c#*|}"; want="${rest%%|*}"; line="${rest#*|}"
  copyrepo "$GOLD" "$R"; hp append "${R}/stacks/demo/PACK.md" "${line}"$'\n'; commit_all "$R" badrow
  refused "PACK.md ${label}" "$R" "$want" bash scripts/stack-install.sh demo
done
# 包設定不合靜態規則
copyrepo "$GOLD" "$R"; printf 'PRODUCT_DIRS=("x")\n' >>"${R}/stacks/demo/config.sh"; commit_all "$R" badcfg
refused "包設定不合靜態規則" "$R" "config.sh" bash scripts/stack-install.sh demo
# 原子性：寫到一半失敗（make 是一般檔，make/stack-demo.mk 建不出來；這時 skill、adapter、subagent、設定已經寫進去了）
copyrepo "$GOLD" "$R"; printf 'not a dir\n' >"${R}/make"; commit_all "$R" makefile-is-file
refused "寫到一半失敗 → 全部還原" "$R" "已全部還原" bash scripts/stack-install.sh demo
# 原子性：安裝後自檢沒過（Makefile 沒有框架附加區塊）→ 全部還原
copyrepo "$GOLD" "$R"; hp old_mk "${R}/Makefile"; commit_all "$R" oldmk
refused "安裝後自檢沒過 → 全部還原" "$R" "安裝後自檢沒過" bash scripts/stack-install.sh demo
said "自檢沒過的原因：make -n check 沒跑到 stack-guard" "沒跑到 stack-guard"
# 成功：印出的 git add 涵蓋所有安裝產物（含每份 base 副本與 lock）
copyrepo "$GOLD" "$R"
rc=$(inr "$R" bash scripts/stack-install.sh demo)
check "安裝成功" 0 "$rc"
sed -n 's/^  git add //p' "$OUT" | sort >"${TMP}/added.txt"
( cd "$R" && git status --porcelain --untracked-files=all | sed 's/^...//' | sort ) >"${TMP}/status.txt"
same "逐檔 git add ＝ git status 的所有變動（一個都不漏、不多）" "${TMP}/added.txt" "${TMP}/status.txt"
truthy "git add 清單含 lock" grep -qx '.stack-packs/demo.lock' "${TMP}/added.txt"
nb=$(grep -c '^\.stack-packs/demo/base/[0-9]*\.txt$' "${TMP}/added.txt")
check "git add 清單含每一份 base 副本（5 份）" 5 "$nb"
falsy "git add 清單沒有資料夾（每行都是檔案）" grep -q '/$' "${TMP}/added.txt"
said "印出待辦：先合進 stage 再開骨架票" "合進 stage，再開骨架票"
said "印出待辦：確認 AGENTS.md〈技術棧〉〈目錄分層〉與包一致（指向包的 README）" "確認 AGENTS.md〈技術棧〉〈目錄分層〉與包一致（包的技術棧見 stacks/demo/README.md）"
said "印出待辦：Claude Code 重開 session" "重開 session"
said "印出待辦：AGENTS.md 大小與 Codex 上限，超過時怎麼辦" "整份超過時 make check 會警告，到時請縮短或調整段落順序"
notsaid "待辦不引用提案（提案不隨包出貨，專案裡沒有那份）" "提案"
# 照印出的指令 git add 之後：沒有未追蹤、也沒有沒加進暫存區的改動
( cd "$R" && sed -n 's/^  git add //p' "$OUT" | while IFS= read -r f; do git add -- "$f"; done )
left=$(cd "$R" && git status --porcelain --untracked-files=all | grep -v '^[AM]  ')
check "照印出的 git add 做完，沒有漏掉的檔" "" "$left"

# ════════════════════════════ T-F5 產物格式 ════════════════════════════
echo "${T} ── T-F5 產物格式 ──"
truthy "lock 每一行都合安裝紀錄格式" python3 "$H" lock_ok "${INST}/.stack-packs/demo.lock"
ne=$(grep -c '^entry=' "${INST}/.stack-packs/demo.lock")
check "lock 的 entry 數＝PACK.md 的列數（5）" 5 "$ne"
bad=$(cd "${INST}/.stack-packs" && find . -name '*:*' | wc -l | tr -d ' ')
check "base 檔名不含 :" 0 "$bad"
sub=$(cd "${INST}/.stack-packs/demo/base" && find . -mindepth 1 -type d | wc -l | tr -d ' ')
check "base 是平面檔（不重建 skill 路徑）" 0 "$sub"
nm=$(cd "${INST}/.stack-packs/demo/base" && ls | grep -cv '^[1-9][0-9]*\.txt$')
check "base 檔名都是 <序號>.txt" 0 "$nm"
python3 - "$INST" <<'PY' >"$OUT" 2>&1
import hashlib, os, sys
r = sys.argv[1]
bad = []
for line in open(os.path.join(r, '.stack-packs/demo.lock'), encoding='utf-8'):
    if not line.startswith('entry='):
        continue
    seq, kind, src, dest, sha = line.strip()[6:].split('|')
    base = open(os.path.join(r, '.stack-packs/demo/base/%s.txt' % seq), 'rb').read()
    orig = open(os.path.join(r, 'stacks/demo', src), 'rb').read()
    stripped = b''.join(l for l in orig.splitlines(True) if not l.startswith((b'<!-- stacks-original:', b'# stacks-original:')))
    if hashlib.sha256(base).hexdigest() != sha: bad.append('雜湊不符 ' + seq)
    if base != stripped: bad.append('base 不是去註記的原稿 ' + seq)
    if b'stacks-original' in base: bad.append('base 還有註記 ' + seq)
    if kind == 'file':
        inst = open(os.path.join(r, dest), 'rb').read()
        if inst != stripped: bad.append('副本不是去註記的原稿 ' + dest)
    else:
        ag = open(os.path.join(r, 'AGENTS.md'), 'rb').read()
        if b'<!-- stack:demo:begin -->\n' + stripped + b'<!-- stack:demo:end -->\n' not in ag: bad.append('段落內容不對')
print('\n'.join(bad) or 'OK')
PY
said "base 副本＝去註記原稿、sha256 對得上、副本與段落都去了註記" "OK"
{
  printf -- '---\nname: dm-guide\ndescription: demo 的測試 skill，改 src 的 core 前先讀。\n---\n\n# Claude Adapter\n\n'
  printf 'Canonical instructions live at:\n\n`../../../.agents/skills/dm-guide/SKILL.md`\n\n'
  printf 'Read that file completely and follow it. This file exists only so Claude Code can discover the skill.\n'
} >"${TMP}/adapter.expect"
same "adapter 逐字照 setup adapter 的格式（name、description 取自已安裝副本）" "${TMP}/adapter.expect" "${INST}/.claude/skills/dm-guide/SKILL.md"
# 錨點三種情況：只有錨點、錨點後已有別的包、錨點不在（T-F4 已測拒絕）；另加「錨點沒有說明行」
python3 - "${INST}/AGENTS.md" <<'PY' >"$OUT" 2>&1
import sys
s = open(sys.argv[1], encoding='utf-8').read()
want = ('<!-- stack-packs:anchor -->\n> 已安裝的技術棧選項包段落會插在這一行之後（`make stack-install`）；細節見 `stacks/README.md`。\n'
        '\n<!-- stack:demo:begin -->\n### demo：嚴禁\n')
print('OK' if want in s and s.index('<!-- stack:demo:end -->') < s.index('## 這是什麼') else 'BAD')
PY
said "錨點情況 1（只有錨點）：段落插在說明行之後、〈這是什麼〉之前，前面空一行" "OK"
R="${W}/tf5 兩個包"
copyrepo "$INST" "$R"; mkpack "$R" alpha al 1.0.0; commit_all "$R" alpha
rc=$(inr "$R" bash scripts/stack-install.sh alpha)
check "錨點情況 2（錨點後已有 demo 段落）：再裝 alpha 成功" 0 "$rc"
python3 - "${R}/AGENTS.md" <<'PY' >"$OUT" 2>&1
import sys
s = open(sys.argv[1], encoding='utf-8').read()
a, b, c = s.index('<!-- stack:demo:end -->'), s.index('<!-- stack:alpha:begin -->'), s.index('## 這是什麼')
print('OK' if a < b < c else 'BAD')
PY
said "錨點情況 2：新段落接在既有段落之後" "OK"
copyrepo "$GOLD" "$R"; hp replace "${R}/AGENTS.md" "> 已安裝的技術棧選項包段落會插在這一行之後（\`make stack-install\`）；細節見 \`stacks/README.md\`。"$'\n' ""; commit_all "$R" noexpl
rc=$(inr "$R" bash scripts/stack-install.sh demo)
check "錨點情況 3（錨點沒有說明行）：照樣裝得上" 0 "$rc"
truthy "錨點情況 3：段落緊接在錨點之後" grep -A2 -F '<!-- stack-packs:anchor -->' "${R}/AGENTS.md"
# 名稱唯一 lint 不掃 .stack-packs/（正向對照：docs/ 底下的重複會被抓到）
R="${W}/tf5 名稱"
copyrepo "$GOLD" "$R"; printf 'x\n' >"${R}/.template-uninitialized"
mkdir -p "${R}/.stack-packs/x"; printf -- '---\nname: dm-guide\ndescription: 重複\n---\n' >"${R}/.stack-packs/x/SKILL.md"
commit_all "$R" dup-in-stack-packs
rc=$(inr "$R" python3 scripts/stack-lib.py template-lint .)
said "（前提）lint 有跑完（報了 .stack-packs/ 是安裝產物）" "模板不得有安裝產物：.stack-packs/"
notsaid "名稱唯一 lint 不掃 .stack-packs/（那裡的重複不報）" "名稱「dm-guide」重複"
rm -rf "${R}/.stack-packs"; mkdir -p "${R}/docs/x"; printf -- '---\nname: dm-guide\ndescription: 重複\n---\n' >"${R}/docs/x/SKILL.md"; commit_all "$R" dup-in-docs
rc=$(inr "$R" python3 scripts/stack-lib.py template-lint .)
said "名稱唯一 lint：.stack-packs/ 以外的重複會報（對照組）" "名稱「dm-guide」重複"

# ════════════════════════════ T-F14 conflict-lint ════════════════════════════
echo "${T} ── T-F14 conflict-lint ──"
MO='<<<<<<<'; MM='======='; MC='>>>>>>>'
R="${W}/tf14 衝突標記"
copyrepo "$INST" "$R"
rc=$(inr "$R" make conflict-lint)
check "乾淨 → 0" 0 "$rc"
printf 'a\n%s HEAD\nx\n%s\ny\n%s side\n' "$MO" "$MM" "$MC" >"${R}/docs/tracked.md"; commit_all "$R" markers
rc=$(inr "$R" make conflict-lint)
checknz "追蹤中的檔有標記 → 紅" "$rc"
said "指出檔案與行號" "docs/tracked.md:2"
git -C "$R" rm -q docs/tracked.md >/dev/null 2>&1; commit_all "$R" rm
mkdir -p "${R}/docs"   # git rm 會把變空的 docs/ 一起拿掉；後面的檔要寫得進去，不然測項會空過
printf '%s x\n' "$MO" >"${R}/docs/untracked.md"
truthy "（前提）未追蹤的檔真的寫進去了" test -s "${R}/docs/untracked.md"
rc=$(inr "$R" make conflict-lint)
checknz "未追蹤（沒被忽略）的檔有標記 → 紅" "$rc"
rm -f "${R}/docs/untracked.md"; mkdir -p "${R}/cache"; printf '%s x\n' "$MO" >"${R}/cache/ignored.md"
rc=$(inr "$R" make conflict-lint)
check "被 .gitignore 忽略的檔 → 不看" 0 "$rc"
printf 'Title\n%s\n\n  %s indented\n' "$MM" "$MO" >"${R}/docs/ok.md"
truthy "（前提）markdown 樣本寫進去了" test -s "${R}/docs/ok.md"
rc=$(inr "$R" make conflict-lint)
check "markdown 的 ======= 底線、縮排的標記 → 不誤報" 0 "$rc"
printf '\0\001%s bin\n' "$MO" >"${R}/docs/blob.bin"
truthy "（前提）二進位樣本寫進去了" test -s "${R}/docs/blob.bin"
rc=$(inr "$R" make conflict-lint)
check "二進位檔 → 不看" 0 "$rc"
rm -f "${R}/docs/blob.bin"
printf '%s ours\n' "$MO" >"${R}/docs/stray.md.merge"
truthy "（前提）.merge 樣本寫進去了" test -s "${R}/docs/stray.md.merge"
rc=$(inr "$R" make conflict-lint)
checknz "pending 沒列的 *.merge 有標記 → 紅" "$rc"
printf 'pack=demo\nmerge=docs/stray.md.merge|1\n' >"${R}/.stack-packs/demo.pending"
rc=$(inr "$R" make conflict-lint)
check "pending 列出的 *.merge → 排除" 0 "$rc"
rc=$(inr "$R" python3 scripts/stack-lib.py pending-merges .)
said "pending-merges 印出 pending 列出的 .merge（給閘門的修復例外）" "docs/stray.md.merge"
rc=$(inr "$TMP" python3 "${SRC}/scripts/stack-lib.py" conflict-lint "$TMP")
check "不是 git 版本庫 → 2（不能當成沒有標記）" 2 "$rc"

# ════════════════════════════ T-F15 stack-guard ════════════════════════════
echo "${T} ── T-F15 stack-guard（跑真的 make check）──"
R="${W}/tf15 guard"
copyrepo "$INST" "$R"
rc=$(inr "$R" make check)
check "裝好 demo 的專案：make check 綠" 0 "$rc"
said "make check 跑到 conflict-lint" "[conflict-lint] OK"
said "make check 跑到 stack-guard" "[stack-guard] OK"
said "make check 跑到 check-demo" "[check-demo] OK"
said "make check 保留專案原本的 recipe" "[check] OK（目前僅框架檢查"
said "stack-guard 的 (e)：沒有模板標記 → 專案模式" "專案模式 OK"
rc=$(inr "$R" make check-fast)
check "make check-fast 綠" 0 "$rc"
said "check-fast 跑到 check-fast-demo" "[check-fast-demo] OK"
# -include 移到 _AT_CHECK 之後 → 紅
copyrepo "$INST" "$R"
hp replace "${R}/Makefile" "-include make/stack-*.mk"$'\n' ""
hp replace "${R}/Makefile" "STACK_CHECKS_FAST_AT_CHECK := \$(STACK_CHECKS_FAST)"$'\n' "STACK_CHECKS_FAST_AT_CHECK := \$(STACK_CHECKS_FAST)"$'\n'"-include make/stack-*.mk"$'\n'
rc=$(inr "$R" make check)
checknz "-include 移到 _AT_CHECK 之後 → make check 紅" "$rc"
said "原因：check 沒接到 check-demo" "check 沒接到 check-demo"
# 只有 check-fast 的值錯（FAST 的 _AT_CHECK 在 -include 之前）→ 紅
copyrepo "$INST" "$R"
hp replace "${R}/Makefile" "STACK_CHECKS_FAST_AT_CHECK := \$(STACK_CHECKS_FAST)"$'\n' ""
hp replace "${R}/Makefile" "-include make/stack-*.mk"$'\n' "STACK_CHECKS_FAST_AT_CHECK := \$(STACK_CHECKS_FAST)"$'\n'"-include make/stack-*.mk"$'\n'
rc=$(inr "$R" make check)
checknz "check-fast 的值受檢：FAST 的 _AT_CHECK 在 -include 之前 → 紅" "$rc"
said "原因：check-fast 沒接到 check-fast-demo" "check-fast 沒接到 check-fast-demo"
# 包段落位置超過上限 → 紅；整份超過但段落在上限內 → 只警告
copyrepo "$INST" "$R"; hp pad "${R}/AGENTS.md" before-anchor 33000; commit_all "$R" pad
rc=$(inr "$R" make check)
checknz "包段落結尾超過 32,768 → 紅" "$rc"
said "原因：段落結尾位置" "包段落結尾在第"
rc=$(inr "$R" python3 scripts/stack-lib.py guard . check-demo check-fast-demo)
checknz "stack-guard 的 (b) 自己就擋（不靠後面的自檢）" "$rc"
said "(b) 的原因：段落結尾位置" "(b) demo：AGENTS.md 的包段落結尾在第"
rc=$(inr "$R" bash scripts/stack-pack-lint.sh --mode=project)
checknz "安裝後自檢（專案模式）自己也查段落位置 → 紅" "$rc"
said "自檢的原因：段落結尾位置" "包段落結尾在第"
# 裝包前錨點就已經太後面 → 安裝前置檢查就擋下（還沒寫任何檔，不是寫完再還原）
copyrepo "$GOLD" "$R"; hp pad "${R}/AGENTS.md" before-anchor 33000; commit_all "$R" pad
refused "裝完段落會超過 32,768" "$R" "裝完後 demo 的段落結尾在第" bash scripts/stack-install.sh demo
notsaid "裝完段落會超過：在寫入前就擋（沒有走到還原）" "已還原"
copyrepo "$INST" "$R"; hp pad "${R}/AGENTS.md" end 33000; commit_all "$R" pad
rc=$(inr "$R" make check)
check "整份超過 32 KiB、段落在上限內 → 只警告（綠）" 0 "$rc"
said "整份超過 → 警告點名〈嚴禁〉會被截" "尾端（〈嚴禁〉）會被截"
# base 雜湊不符 → 紅＋復原步驟
copyrepo "$INST" "$R"; printf '被改了\n' >>"${R}/.stack-packs/demo/base/1.txt"; commit_all "$R" tamper
rc=$(inr "$R" make check)
checknz "base 副本雜湊與 lock 不符 → 紅" "$rc"
said "印出復原步驟（git checkout <commit> -- …）" "git checkout <commit> -- .stack-packs/demo/ .stack-packs/demo.lock"
said "復原步驟：禁止直接改 lock 的雜湊" "禁止直接改 lock 裡的雜湊"
said "自動找出 lock 與 base 一致的 commit" "自動找到的候選"
# 副本刪列（SKILL_PATH_GATES、PRODUCT_DIRS）無 overrides → 紅；有理由 → 綠；沒理由 → 紅
copyrepo "$INST" "$R"
hp replace "${R}/scripts/stack-config/demo.sh" 'SKILL_PATH_GATES+=("dm-guide|src/*/dm.py")'$'\n' ""
commit_all "$R" drift
rc=$(inr "$R" make check)
checknz "副本拿掉 SKILL_PATH_GATES 一列、沒記 overrides → 紅" "$rc"
said "原因：副本漂移，點名那一列" 'SKILL_PATH_GATES「dm-guide|src/*/dm.py」'
printf 'SKILL_PATH_GATES|dm-guide|src/*/dm.py|這個專案沒有單檔 dm.py\n' >"${R}/.stack-packs/demo.overrides"; commit_all "$R" ov
rc=$(inr "$R" make check)
check "記在 overrides（附理由）→ 綠" 0 "$rc"
printf 'SKILL_PATH_GATES|dm-guide|src/*/dm.py|\n' >"${R}/.stack-packs/demo.overrides"; commit_all "$R" ov2
rc=$(inr "$R" make check)
checknz "overrides 沒寫理由 → 紅" "$rc"
copyrepo "$INST" "$R"; hp replace "${R}/scripts/stack-config/demo.sh" 'PRODUCT_DIRS+=("src")'$'\n' ""; commit_all "$R" drift2
rc=$(inr "$R" make check)
checknz "副本拿掉 PRODUCT_DIRS 一列 → 紅" "$rc"
# 沒有安裝紀錄的 make/stack-*.mk → 紅
copyrepo "$INST" "$R"; printf 'STACK_CHECKS += check-ghost\ncheck-ghost:\n\t@true\n' >"${R}/make/stack-ghost.mk"; commit_all "$R" ghost
rc=$(inr "$R" make stack-guard)
checknz "沒有安裝紀錄的 make/stack-ghost.mk → 紅" "$rc"

# ════════════════════════════ T-F7 同步 ════════════════════════════
echo "${T} ── T-F7 同步矩陣 ──"
SK=".agents/skills/dm-guide/SKILL.md"
OSK="stacks/demo/skills/dm-guide/SKILL.md"
bump() { hp replace "$1/stacks/demo/PACK.md" "version: $2" "version: $3"; }
# 上游改、專案沒改 → 直接更新
R="${W}/tf7 直接更新"; copyrepo "$INST" "$R"
hp replace "${R}/${OSK}" "L05 第 05 條規則：原文。" "L05 第 05 條規則：上游改過。"; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "上游改、專案沒改 → 同步成功" 0 "$rc"
truthy "副本已是新內容" grep -qF "L05 第 05 條規則：上游改過。" "${R}/${SK}"
truthy "lock 版號更新為 1.1.0" grep -qx "version=1.1.0" "${R}/.stack-packs/demo.lock"
truthy "base 副本＝新原稿（去註記）" grep -qF "上游改過" "${R}/.stack-packs/demo/base/1.txt"
truthy "寫了 history.md（受版控、不用 .log）" grep -qF "直接更新" "${R}/.stack-packs/demo.history.md"
said "印出自動合併的檔與三方差異摘要" "上游 +1 −1"
sed -n 's/^  git add //p' "$OUT" | sort >"${TMP}/added.txt"
( cd "$R" && git status --porcelain --untracked-files=all | sed 's/^...//' | sort ) >"${TMP}/status.txt"
same "同步後印出的逐檔 git add ＝ 所有變動" "${TMP}/added.txt" "${TMP}/status.txt"
commit_all "$R" synced
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "再跑一次 → 已是最新（0）" 0 "$rc"
said "已是最新" "已是最新"
# 專案客製、上游改別處 → 自動合併（客製保留）
R="${W}/tf7 自動合併"; copyrepo "$INST" "$R"
hp replace "${R}/${SK}" "L15 第 15 條規則：原文。" "L15 第 15 條規則：專案客製。"; commit_all "$R" custom
hp replace "${R}/${OSK}" "L03 第 03 條規則：原文。" "L03 第 03 條規則：上游改過。"; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "專案客製＋上游改別處 → 無衝突" 0 "$rc"
truthy "合併結果有上游的改動" grep -qF "L03 第 03 條規則：上游改過。" "${R}/${SK}"
truthy "合併結果保留專案客製" grep -qF "L15 第 15 條規則：專案客製。" "${R}/${SK}"
said "摘要寫出專案客製的行數" "專案客製 +1 −1（保留）"
# 上游改 description → adapter 由合併後的 SKILL.md 重產
R="${W}/tf7 adapter"; copyrepo "$INST" "$R"
hp replace "${R}/${OSK}" "description: demo 的測試 skill，改 src 的 core 前先讀。" "description: demo 的測試 skill（新版說明）。"; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "上游改 description → 同步成功" 0 "$rc"
truthy "adapter 跟著重產" grep -qF "description: demo 的測試 skill（新版說明）。" "${R}/.claude/skills/dm-guide/SKILL.md"

# 衝突 → .merge＋pending；原檔不動
mkconflict() {  # mkconflict <repo>：L10 兩邊都改（衝突）；上游另外刪 L05（獨立）、刪 L18＋改短 L19（同一個 hunk）、agent 改 B 行（乾淨合併）
  copyrepo "$INST" "$1"
  hp replace "$1/${SK}" "L10 第 10 條規則：原文。" "L10 第 10 條規則：專案的版本。"
  commit_all "$1" custom
  hp replace "$1/${OSK}" "L10 第 10 條規則：原文。" "L10 第 10 條規則：上游的版本。"
  hp replace "$1/${OSK}" "L05 第 05 條規則：原文。"$'\n' ""
  hp replace "$1/${OSK}" "L18 第 18 條規則：原文。"$'\n' ""
  hp replace "$1/${OSK}" "L19 第 19 條規則：原文。" "L19 第 19 條規則"
  hp replace "$1/stacks/demo/agents/dm-reviewer.md" "B 行" "B 行（上游改）"
  bump "$1" 1.0.0 1.1.0
  commit_all "$1" up
}
R="${W}/tf7 衝突"; mkconflict "$R"
cp "${R}/${SK}" "${TMP}/ours.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "衝突 → 結束碼 3" 3 "$rc"
said "列出 .merge" "${SK}.merge"
same "衝突原檔不動" "${TMP}/ours.before" "${R}/${SK}"
truthy ".merge 有衝突標記" grep -q "^${MO} " "${R}/${SK}.merge"
truthy "沒衝突的列已寫回（agent 的 B 行）" grep -qF "B 行（上游改）" "${R}/.claude/agents/dm-reviewer.md"
truthy "pending 存在" test -f "${R}/.stack-packs/demo.pending"
truthy "pending 記 merge=" grep -q "^merge=${SK}.merge|" "${R}/.stack-packs/demo.pending"
truthy "pending 記 theirs 快照與雜湊" grep -q '^theirs=1|.stack-packs/demo/pending/theirs/1.txt|[0-9a-f]\{64\}$' "${R}/.stack-packs/demo.pending"
truthy "pending 記衝突原檔的雜湊" grep -q "^conflict=${SK}|" "${R}/.stack-packs/demo.pending"
truthy "pending 記寫過的檔（同步後雜湊＋同步前備份）" grep -q '^written=.claude/agents/dm-reviewer.md|[0-9a-f]\{64\}|.stack-packs/demo/pending/orig/' "${R}/.stack-packs/demo.pending"
truthy "lock 沒動（還是 1.0.0）" grep -qx "version=1.0.0" "${R}/.stack-packs/demo.lock"
rc=$(inr "$R" python3 scripts/stack-lib.py status .)
said "status 顯示同步進行中" "同步進行中"
rc=$(inr "$R" make conflict-lint)
check "conflict-lint 排除 pending 列出的 .merge" 0 "$rc"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
checknz "pending 期間再跑 sync → 拒絕" "$rc"
said "原因：同步進行中" "同步進行中"
cp -R "$R" "${W}/tf7 衝突 備份"
# continue 第 2 步：還有標記 → 拒絕、什麼都沒寫
snap "$R" >"${TMP}/snap.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
checknz "continue：.merge 還有標記 → 拒絕" "$rc"
unchanged "continue 被拒：什麼都沒寫" "$R" "${TMP}/snap.before"
# 正確解法：收進上游在非衝突區的刪除與改短、原衝突區用人工解法 → 不誤報
resolve_good() {  # 以「再合一次」的正確結果為底，衝突區留專案＋上游的意思
  python3 - "$1/${SK}.merge" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
s = re.sub(r'<{7} [^\n]*\n.*?>{7} [^\n]*\n', 'L10 第 10 條規則：專案的版本（已併入上游的意思）。\n', s, flags=re.S)
open(p, 'w', encoding='utf-8').write(s)
PY
}
resolve_good "$R"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
check "正確解法（含原衝突區的人工解法）→ continue 成功、不誤報" 0 "$rc"
truthy "原檔換成 .merge 的內容" grep -qF "專案的版本（已併入上游的意思）" "${R}/${SK}"
falsy ".merge 刪掉了" test -e "${R}/${SK}.merge"
falsy "pending 刪掉了" test -e "${R}/.stack-packs/demo.pending"
falsy "pending 資料夾刪掉了" test -e "${R}/.stack-packs/demo/pending"
truthy "lock 更新到 1.1.0" grep -qx "version=1.1.0" "${R}/.stack-packs/demo.lock"
same "base 副本＝pending 的 theirs 快照（新原稿去註記）" "${R}/.stack-packs/demo/base/1.txt" <(grep -v '^<!-- stacks-original:' "${R}/${OSK}")
truthy "history 記「衝突已人工解決」" grep -qF "衝突已人工解決：${SK}" "${R}/.stack-packs/demo.history.md"
rc=$(inr "$R" make check)
check "continue 之後 make check 綠" 0 "$rc"
# 原衝突區以外：上游刪了一行（獨立的 hunk），.merge 又把它加回來 → 拒絕；keep-ours 放行
R="${W}/tf7 再合一次"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
resolve_good "$R"
hp replace "${R}/${SK}.merge" "L04 第 04 條規則：原文。"$'\n' "L04 第 04 條規則：原文。"$'\n'"L05 第 05 條規則：原文。"$'\n'
snap "$R" >"${TMP}/snap.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
checknz "上游在非衝突區刪的行被 .merge 加回來 → 拒絕（再合一次檢查 --ours 不等）" "$rc"
said "原因：再合一次檢查" "再合一次檢查"
said "原因列出再合一次補回來的差異" "-L05 第 05 條規則：原文。"
unchanged "拒絕時什麼都沒寫" "$R" "${TMP}/snap.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1 "keep-ours=${SK}")
check "明確帶 keep-ours=<路徑> → 放行" 0 "$rc"
truthy "history 記 keep-ours" grep -qF "keep-ours" "${R}/.stack-packs/demo.history.md"
# 同一個上游 hunk（刪 L18＋改短 L19）只收一半：.merge 把 L18 加回來、L19 照收 → --ours 會被重疊蓋過，由 --theirs 補強抓到
R="${W}/tf7 半個 hunk"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
resolve_good "$R"
hp replace "${R}/${SK}.merge" "L17 第 17 條規則：原文。"$'\n' "L17 第 17 條規則：原文。"$'\n'"L18 第 18 條規則：原文。"$'\n'
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
checknz "同一個上游 hunk 只收一半（刪掉的 L18 被加回來）→ 拒絕" "$rc"
said "原因點名又出現的上游刪除行" "上游刪掉的行又出現：L18 第 18 條規則：原文。"
# 上游把一行改短（新文字是舊文字的子字串），.merge 留舊的長版 → 同樣被抓
R="${W}/tf7 改短"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
resolve_good "$R"
hp replace "${R}/${SK}.merge" "L19 第 19 條規則"$'\n' "L19 第 19 條規則：原文。"$'\n'
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
checknz "上游改短的行、.merge 留舊的長版 → 拒絕" "$rc"
said "原因點名沒進來的上游行" "上游的這行沒進來：L19 第 19 條規則"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1 keep-ours=not/in/list.md)
check "keep-ours 指到不在衝突清單的路徑 → 用法錯誤" 2 "$rc"
# 原衝突區內：上游改了相鄰的行、解法只留專案的客製 → 再合一次等於 .merge（E17 的限制）→ 列在摘要與 history
R="${W}/tf7 衝突區內"; copyrepo "$INST" "$R"
hp replace "${R}/${SK}" "L10 第 10 條規則：原文。" "L10 第 10 條規則：專案的版本。"; commit_all "$R" custom
hp replace "${R}/${OSK}" "L10 第 10 條規則：原文。"$'\n'"L11 第 11 條規則：原文。" "L10 第 10 條規則：上游的版本。"$'\n'"L11 第 11 條規則：上游新增的要求。"
bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "衝突區含相鄰兩行 → 3" 3 "$rc"
python3 - "${R}/${SK}.merge" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
s = re.sub(r'<{7} [^\n]*\n.*?>{7} [^\n]*\n', 'L10 第 10 條規則：專案的版本。\nL11 第 11 條規則：原文。\n', s, flags=re.S)
open(p, 'w', encoding='utf-8').write(s)
PY
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
check "只留專案客製的解法 → 再合一次驗不到（照設計放行）" 0 "$rc"
said "摘要列出原衝突區內上游有、解法沒有的行" "L11 第 11 條規則：上游新增的要求。"
truthy "history 也列出這些行、要人確認" grep -qF "上游新增的要求" "${R}/.stack-packs/demo.history.md"
# pending 期間 stacks/ 又更新 → continue 仍用快照；之後 base＝快照；status 仍顯示落後
R="${W}/tf7 快照"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
cp "${R}/.stack-packs/demo/pending/theirs/1.txt" "${TMP}/snapshot1.txt"
hp replace "${R}/${OSK}" "L02 第 02 條規則：原文。" "L02 第 02 條規則：pending 期間又改。"; bump "$R" 1.1.0 1.2.0; commit_all "$R" up2
resolve_good "$R"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
check "pending 期間 stacks/ 又更新 → continue 照樣以快照收尾" 0 "$rc"
same "continue 後 base＝pending 的 theirs 快照（不是目前的 stacks/）" "${TMP}/snapshot1.txt" "${R}/.stack-packs/demo/base/1.txt"
truthy "lock 是快照的版號 1.1.0" grep -qx "version=1.1.0" "${R}/.stack-packs/demo.lock"
rc=$(inr "$R" python3 scripts/stack-lib.py status .)
said "status 仍顯示落後（1.1.0 → 1.2.0）" "已安裝 1.1.0，stacks/ 是 1.2.0"
# 衝突原檔在 pending 期間被改 → 拒絕；force=1 放行
R="${W}/tf7 原檔被改"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
resolve_good "$R"
printf '手改原檔\n' >>"${R}/${SK}"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
checknz "衝突原檔在 pending 期間被改 → continue 拒絕" "$rc"
said "原因點名那個檔" "${SK}（衝突原檔）"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1 force=1)
check "force=1 → 放行" 0 "$rc"
# 暫存副本上的自檢沒過 → 什麼都不寫（mk 的 .merge 把 TAB 換成空白）
R="${W}/tf7 自檢"; copyrepo "$INST" "$R"
hp replace "${R}/make/stack-demo.mk" '@echo "[dm-test] OK"' '@echo "[dm-test] 專案版"'; commit_all "$R" custom
hp replace "${R}/stacks/demo/stack.mk" '@echo "[dm-test] OK"' '@echo "[dm-test] 上游版"'; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "mk 衝突 → 3" 3 "$rc"
python3 - "${R}/make/stack-demo.mk.merge" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
s = re.sub(r'<{7} [^\n]*\n.*?>{7} [^\n]*\n', '    @echo "[dm-test] 兩邊合併（錯用空白縮排）"\n', s, flags=re.S)
open(p, 'w', encoding='utf-8').write(s)
PY
snap "$R" >"${TMP}/snap.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
checknz "continue 第 4 步：暫存副本上 make -n check 失敗 → 拒絕" "$rc"
said "原因：第 4 步" "第 4 步"
unchanged "第 4 步沒過：什麼都沒寫" "$R" "${TMP}/snap.before"
# abort：只還原這次寫過的檔、刪 .merge 與 pending；lock 不動；寫過的檔被改過 → 拒絕，force=1 才放行
R="${W}/tf7 放棄"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
printf '同步後又手改\n' >>"${R}/.claude/agents/dm-reviewer.md"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo abort=1)
checknz "abort：寫過的檔被改過 → 拒絕" "$rc"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo abort=1 force=1)
check "abort force=1 → 放行" 0 "$rc"
left=$(cd "$R" && git status --porcelain --untracked-files=all)
check "abort 後回到同步前（工作樹乾淨）" "" "$left"
R="${W}/tf7 放棄2"; rm -rf "$R"; cp -R "${W}/tf7 衝突 備份" "$R"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo abort=1)
check "abort → 成功" 0 "$rc"
left=$(cd "$R" && git status --porcelain --untracked-files=all)
check "abort：還原寫過的檔、刪 .merge 與 pending，lock 沒動" "" "$left"
# 段落列衝突 → .stack-packs/<包>/AGENTS-block.merge；continue 寫回標記之間
R="${W}/tf7 段落"; copyrepo "$INST" "$R"
hp replace "${R}/AGENTS.md" "- ❌ demo 規則二" "- ❌ demo 規則二（專案改）"; commit_all "$R" custom
hp replace "${R}/stacks/demo/agents-md.md" "- ❌ demo 規則二" "- ❌ demo 規則二（上游改）"; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "段落衝突 → 3" 3 "$rc"
truthy "寫到 .stack-packs/demo/AGENTS-block.merge" test -f "${R}/.stack-packs/demo/AGENTS-block.merge"
python3 - "${R}/.stack-packs/demo/AGENTS-block.merge" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
s = re.sub(r'<{7} [^\n]*\n.*?>{7} [^\n]*\n', '- ❌ demo 規則二（兩邊合併）\n', s, flags=re.S)
open(p, 'w', encoding='utf-8').write(s)
PY
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
check "段落 continue → 成功" 0 "$rc"
truthy "AGENTS.md 的段落換成解完的內容（標記之間）" grep -qF "demo 規則二（兩邊合併）" "${R}/AGENTS.md"
rc=$(inr "$R" make stack-guard)
check "段落寫回後 stack-guard 綠" 0 "$rc"
# tf7：有衝突的同步，第一階段已經寫回的檔（pending 的 written：直接更新的副本、重產的 adapter、改名後移除的檔）
# 停在衝突時要印出來，continue 印的 git add 清單也要有——漏了，照清單提交只會提交一半的同步。
addlist() {  # addlist <說明> <repo>：$OUT 印的逐檔 git add ＝ 所有變動；照清單逐檔 git add（每個都要成功）、提交之後 git status 是空的
  local d="$1" r="$2" f nbad=0 left
  sed -n 's/^  git add //p' "$OUT" | sort >"${TMP}/added.txt"
  ( cd "$r" && git status --porcelain --untracked-files=all | sed 's/^...//' | sort ) >"${TMP}/status.txt"
  same "${d}：continue 印出的逐檔 git add ＝ git status 的所有變動（一個都不漏、不多）" "${TMP}/added.txt" "${TMP}/status.txt"
  while IFS= read -r f; do
    ( cd "$r" && git add -- "$f" ) >/dev/null 2>&1 || nbad=$((nbad + 1))
  done <"${TMP}/added.txt"
  check "${d}：清單上每個路徑都 git add 得了" 0 "$nbad"
  ( cd "$r" && git commit -qm "照清單提交" --no-verify ) >/dev/null 2>&1
  left=$(cd "$r" && git status --porcelain --untracked-files=all)
  check "${d}：照清單逐檔 git add、提交之後 git status --porcelain 是空的" "" "$left"
}
resolve_merge() {  # resolve_merge <.merge 檔> <取代每個衝突區的一行>：檔裡沒有衝突區就記一筆失敗（前提不成立）
  python3 - "$1" "$2" <<'PY' || err "夾具：${1##*/} 裡沒有衝突區（前提不成立，相關測項不可信）"
import re, sys
p, line = sys.argv[1], sys.argv[2]
s = open(p, encoding='utf-8').read()
pat = re.compile(r'<{7} [^\n]*\n.*?>{7} [^\n]*\n', re.S)
if not pat.search(s):
    sys.exit(1)
open(p, 'w', encoding='utf-8').write(pat.sub(lambda m: line + '\n', s))
PY
}
AD=".claude/skills/dm-guide/SKILL.md"
AG=".claude/agents/dm-reviewer.md"
# 上游一次改兩個檔：skill（改 description → adapter 重產；專案沒改過 → 直接更新）、agent（兩邊都改 B 行 → 衝突）
R="${W}/tf7 衝突加直接更新"; copyrepo "$INST" "$R"
hp replace "${R}/${AG}" "B 行" "B 行（專案改）"; commit_all "$R" custom
hp replace "${R}/stacks/demo/agents/dm-reviewer.md" "B 行" "B 行（上游改）"
hp replace "${R}/${OSK}" "description: demo 的測試 skill，改 src 的 core 前先讀。" "description: demo 的測試 skill（tf7 新版說明）。"
hp replace "${R}/${OSK}" "L07 第 07 條規則：原文。" "L07 第 07 條規則：上游改過。"
bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "tf7 上游改兩個檔、只有 agent 衝突 → 3" 3 "$rc"
truthy "tf7（前提）沒衝突的 skill 已寫回、adapter 已重產" grep -qF "tf7 新版說明" "${R}/${AD}"
said "tf7 停在衝突時：印出「已寫回、之後要一起提交的檔」" "已寫回、之後要一起提交的檔"
said "tf7 停在衝突時：已寫回的檔列出直接更新的副本" "    ${SK}"
said "tf7 停在衝突時：已寫回的檔列出重產的 adapter" "    ${AD}"
resolve_merge "${R}/${AG}.merge" "B 行（兩邊合併）"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
check "tf7 解完衝突 → continue 成功" 0 "$rc"
addlist "tf7 衝突＋直接更新" "$R"
truthy "tf7 清單含沒衝突、第一階段已寫回的副本" grep -qxF "$SK" "${TMP}/added.txt"
truthy "tf7 清單含第一階段重產的 adapter" grep -qxF "$AD" "${TMP}/added.txt"
truthy "tf7 清單含解完衝突的檔" grep -qxF "$AG" "${TMP}/added.txt"
# 改名列沒衝突、另一個檔衝突：第一階段已經搬過去的新副本、新 adapter、跟著更新的包設定，與移除的舊副本、舊 adapter
R="${W}/tf7 衝突加改名"; copyrepo "$INST" "$R"
hp replace "${R}/${AG}" "B 行" "B 行（專案改）"; commit_all "$R" custom
hp replace "${R}/stacks/demo/agents/dm-reviewer.md" "B 行" "B 行（上游改）"
( cd "$R" && git mv stacks/demo/skills/dm-guide stacks/demo/skills/dm-handbook ) >/dev/null 2>&1
hp replace_all "${R}/stacks/demo/skills/dm-handbook/SKILL.md" "dm-guide" "dm-handbook"
hp replace "${R}/stacks/demo/PACK.md" "skills/dm-guide/SKILL.md => .agents/skills/dm-guide/SKILL.md" "skills/dm-handbook/SKILL.md => .agents/skills/dm-handbook/SKILL.md"
hp append "${R}/stacks/demo/PACK.md" "rename: skills/dm-guide/SKILL.md => skills/dm-handbook/SKILL.md"$'\n'
hp replace_all "${R}/stacks/demo/config.sh" "dm-guide|" "dm-handbook|"
bump "$R" 1.0.0 2.0.0; commit_all "$R" rename
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "tf7 改名列＋另一個檔衝突 → 3" 3 "$rc"
falsy "tf7（前提）第一階段已經移除改名前的副本" test -e "${R}/${SK}"
said "tf7 停在衝突時：已寫回的檔列出改名後移除的舊 adapter" "    ${AD}（已移除）"
resolve_merge "${R}/${AG}.merge" "B 行（兩邊合併）"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
check "tf7 改名＋衝突：解完 → continue 成功" 0 "$rc"
addlist "tf7 衝突＋改名" "$R"
for f in "$SK" "$AD" ".agents/skills/dm-handbook/SKILL.md" ".claude/skills/dm-handbook/SKILL.md" "scripts/stack-config/demo.sh"; do
  truthy "tf7 清單含第一階段寫回或移除的 ${f}" grep -qxF "$f" "${TMP}/added.txt"
done
# 255：目的地不存在＝專案刻意刪除（記 deleted=、不重建）；其他原因 → 中止
R="${W}/tf7 刪除"; copyrepo "$INST" "$R"
git -C "$R" rm -q .claude/agents/dm-reviewer.md; commit_all "$R" del
hp replace "${R}/stacks/demo/agents/dm-reviewer.md" "B 行" "B 行（上游改）"; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "目的地不存在 → 視為專案刻意刪除、同步成功" 0 "$rc"
falsy "刪掉的檔沒有被重建" test -e "${R}/.claude/agents/dm-reviewer.md"
truthy "lock 記 deleted=" grep -qx "deleted=.claude/agents/dm-reviewer.md" "${R}/.stack-packs/demo.lock"
truthy "history 記專案刻意刪除" grep -qF "專案刻意刪除" "${R}/.stack-packs/demo.history.md"
rc=$(inr "$R" make stack-guard)
check "deleted 之後 stack-guard 綠" 0 "$rc"
R="${W}/tf7 255"; copyrepo "$INST" "$R"
rm -f "${R}/.claude/agents/dm-reviewer.md"; mkdir -p "${R}/.claude/agents/dm-reviewer.md"; printf 'x\n' >"${R}/.claude/agents/dm-reviewer.md/x"; commit_all "$R" dir
hp replace "${R}/stacks/demo/agents/dm-reviewer.md" "B 行" "B 行（上游改）"; bump "$R" 1.0.0 1.1.0; commit_all "$R" up
snap "$R" >"${TMP}/snap.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
checknz "255 的其他原因（目的地是資料夾）→ 中止" "$rc"
said "原因講 255 規則" "255"
unchanged "中止時什麼都沒寫" "$R" "${TMP}/snap.before"
# 新版移除的檔 → orphaned（專案的檔保留）；新版新增的檔 → 建立（含 adapter）
R="${W}/tf7 移除與新增"; copyrepo "$INST" "$R"
hp replace "${R}/stacks/demo/PACK.md" "agents/dm-reviewer.md => .claude/agents/dm-reviewer.md"$'\n' ""
mkdir -p "${R}/stacks/demo/skills/dm-extra"
printf -- '---\nname: dm-extra\ndescription: 新版新增的 skill。\n---\n<!-- stacks-original: 原稿 -->\n\n# extra\n' >"${R}/stacks/demo/skills/dm-extra/SKILL.md"
hp append "${R}/stacks/demo/PACK.md" "skills/dm-extra/SKILL.md => .agents/skills/dm-extra/SKILL.md"$'\n'
bump "$R" 1.0.0 2.0.0; commit_all "$R" up
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
check "移除一列＋新增一列 → 同步成功" 0 "$rc"
truthy "移除的檔：專案的副本保留" test -f "${R}/.claude/agents/dm-reviewer.md"
truthy "lock 記 orphan=" grep -qx "orphan=.claude/agents/dm-reviewer.md" "${R}/.stack-packs/demo.lock"
truthy "新增的 skill 建立了" test -f "${R}/.agents/skills/dm-extra/SKILL.md"
truthy "新增的 skill 有 adapter" grep -qF "../../../.agents/skills/dm-extra/SKILL.md" "${R}/.claude/skills/dm-extra/SKILL.md"
truthy "新增的列有 base 副本" grep -q '^entry=6|file|skills/dm-extra/SKILL.md|' "${R}/.stack-packs/demo.lock"
falsy "orphan 的 base 副本刪掉了" test -e "${R}/.stack-packs/demo/base/2.txt"
rc=$(inr "$R" python3 scripts/stack-lib.py status .)
said "status 印 orphaned" "orphaned"
# 新檔撞名 → 中止、什麼都沒寫
R="${W}/tf7 撞名"; copyrepo "$INST" "$R"
mkdir -p "${R}/.agents/skills/dm-extra" "${R}/stacks/demo/skills/dm-extra"
printf -- '---\nname: dm-extra\ndescription: 專案自己的同名 skill。\n---\n' >"${R}/.agents/skills/dm-extra/SKILL.md"
printf -- '---\nname: dm-extra\ndescription: 新版新增的 skill。\n---\n<!-- stacks-original: 原稿 -->\n' >"${R}/stacks/demo/skills/dm-extra/SKILL.md"
hp append "${R}/stacks/demo/PACK.md" "skills/dm-extra/SKILL.md => .agents/skills/dm-extra/SKILL.md"$'\n'
bump "$R" 1.0.0 1.1.0; commit_all "$R" up
snap "$R" >"${TMP}/snap.before"
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
checknz "新版新增的檔撞到專案既有的檔 → 中止" "$rc"
said "原因：新檔撞名" "撞名"
unchanged "撞名中止：什麼都沒寫" "$R" "${TMP}/snap.before"
# 改名列：原稿改路徑（目的地也改）→ 專案的客製跟著搬過去、舊的 adapter 移走
R="${W}/tf7 改名"; copyrepo "$INST" "$R"
hp replace "${R}/${SK}" "L15 第 15 條規則：原文。" "L15 第 15 條規則：專案客製。"; commit_all "$R" custom
( cd "$R" && git mv stacks/demo/skills/dm-guide stacks/demo/skills/dm-handbook ) >/dev/null 2>&1
hp replace_all "${R}/stacks/demo/skills/dm-handbook/SKILL.md" "dm-guide" "dm-handbook"
hp replace "${R}/stacks/demo/PACK.md" "skills/dm-guide/SKILL.md => .agents/skills/dm-guide/SKILL.md" "skills/dm-handbook/SKILL.md => .agents/skills/dm-handbook/SKILL.md"
hp append "${R}/stacks/demo/PACK.md" "rename: skills/dm-guide/SKILL.md => skills/dm-handbook/SKILL.md"$'\n'
hp replace_all "${R}/stacks/demo/config.sh" "dm-guide|" "dm-handbook|"
bump "$R" 1.0.0 2.0.0; commit_all "$R" rename
rc=$(inr "$R" bash scripts/stack-sync.sh p=demo)
if [ "$rc" = 3 ]; then
  # name: 那一行兩邊都動了（專案沒動，應該不會衝突）；保險起見照正確解法收尾
  resolve_good "$R"; rc=$(inr "$R" bash scripts/stack-sync.sh p=demo continue=1)
fi
check "改名列（目的地也改）→ 同步成功" 0 "$rc"
truthy "新目的地有檔、帶著專案客製" grep -qF "L15 第 15 條規則：專案客製。" "${R}/.agents/skills/dm-handbook/SKILL.md"
falsy "舊目的地移走了" test -e "${R}/${SK}"
falsy "舊 adapter 移走了" test -e "${R}/.claude/skills/dm-guide/SKILL.md"
truthy "新 adapter 建立了" test -f "${R}/.claude/skills/dm-handbook/SKILL.md"
truthy "lock 沿用同一個序號（1）" grep -q '^entry=1|file|skills/dm-handbook/SKILL.md|.agents/skills/dm-handbook/SKILL.md|' "${R}/.stack-packs/demo.lock"
said "摘要寫出改名" "改名：${SK} → .agents/skills/dm-handbook/SKILL.md"
# 前置檢查：包管理的檔、AGENTS.md、stacks/<包>/ 不乾淨；lock 不完整；MERGE_HEAD；base 雜湊不符（印復原步驟）
R="${W}/tf7 前置"; copyrepo "$INST" "$R"; printf 'x\n' >>"${R}/${SK}"
refused "同步：包管理的檔不乾淨" "$R" "未提交的改動" bash scripts/stack-sync.sh p=demo
copyrepo "$INST" "$R"; printf 'x\n' >>"${R}/AGENTS.md"
refused "同步：AGENTS.md 不乾淨" "$R" "未提交的改動" bash scripts/stack-sync.sh p=demo
copyrepo "$INST" "$R"; printf 'x\n' >>"${R}/stacks/demo/agents-md.md"
refused "同步：stacks/<包>/ 不乾淨" "$R" "未提交的改動" bash scripts/stack-sync.sh p=demo
copyrepo "$INST" "$R"; hp replace "${R}/.stack-packs/demo.lock" "version=1.0.0"$'\n' ""; commit_all "$R" badlock
refused "同步：lock 不完整" "$R" "不完整" bash scripts/stack-sync.sh p=demo
copyrepo "$INST" "$R"
( cd "$R" && git checkout -q -b side && printf 'side\n' >README.md && git commit -qam side && git checkout -q - \
  && printf 'main\n' >README.md && git commit -qam main && git merge -q side ) >/dev/null 2>&1
refused "同步：有 MERGE_HEAD" "$R" "MERGE_HEAD" bash scripts/stack-sync.sh p=demo
copyrepo "$INST" "$R"; printf '被改了\n' >>"${R}/.stack-packs/demo/base/3.txt"; commit_all "$R" tamper
refused "同步：base 雜湊不符 → 中止" "$R" "base 副本與 lock 不符" bash scripts/stack-sync.sh p=demo
said "同步中止時印出復原步驟" "git checkout <commit> -- .stack-packs/demo/ .stack-packs/demo.lock"
rc=$(inr "$INST" bash scripts/stack-sync.sh p=demo continue=1)
checknz "沒有 pending 卻 continue → 拒絕" "$rc"
rc=$(inr "$INST" bash scripts/stack-sync.sh p=demo continue=1 abort=1)
check "continue 與 abort 同時用 → 用法錯誤" 2 "$rc"
rc=$(inr "$INST" bash scripts/stack-sync.sh p=demo continue=yes)
check "continue= 不是 1 → 用法錯誤" 2 "$rc"

# ════════════════════════════ T-F8 gc＋rebase＋clone --no-local ════════════════════════════
echo "${T} ── T-F8 base 副本經得起 gc、rebase、clone --no-local ──"
ORIGIN="${W}/tf8 origin.git"
A="${W}/tf8 甲"; B="${W}/tf8 乙"; C="${W}/tf8 丙"
git init -q --bare "$ORIGIN"
copyrepo "$INST" "$A"
( cd "$A" && git remote add origin "$ORIGIN" && git push -q origin HEAD:refs/heads/main && git branch -q -u origin/main ) >/dev/null 2>&1
git clone -q "$ORIGIN" "$B" >/dev/null 2>&1
hp replace "${A}/${SK}" "L15 第 15 條規則：原文。" "L15 第 15 條規則：專案客製。"; commit_all "$A" custom
hp replace "${A}/${OSK}" "L03 第 03 條規則：原文。" "L03 第 03 條規則：上游 v1.1。"; bump "$A" 1.0.0 1.1.0; commit_all "$A" up
rc=$(inr "$A" bash scripts/stack-sync.sh p=demo)
check "甲：副本客製後同步" 0 "$rc"
commit_all "$A" synced
rc=$(inr "$A" git push -q origin HEAD:refs/heads/main)
check "甲：推上 origin" 0 "$rc"
printf 'b\n' >"${B}/b.txt"; commit_all "$B" "b local"
rc=$(inr "$B" git pull -q --rebase origin main)
check "乙：pull --rebase 帶回同步" 0 "$rc"
( cd "$A" && git gc -q --prune=now ) >/dev/null 2>&1
git clone -q --no-local "$A" "$C" >/dev/null 2>&1
for X in "$B" "$C"; do
  hp replace "${X}/${OSK}" "L05 第 05 條規則：原文。" "L05 第 05 條規則：上游 v1.2。"; bump "$X" 1.1.0 1.2.0; commit_all "$X" up12
  rc=$(inr "$X" bash scripts/stack-sync.sh p=demo)
  check "${X##*/}：gc／rebase／clone --no-local 之後 sync 取得到 base（雜湊對、合併成功）" 0 "$rc"
  truthy "${X##*/}：專案客製還在" grep -qF "L15 第 15 條規則：專案客製。" "${X}/${SK}"
  truthy "${X##*/}：上游兩版的改動都在" grep -qF "上游 v1.2" "${X}/${SK}"
done

# ════════════════════════════ T-F9 兩個包、兩條分支、mk lint ════════════════════════════
echo "${T} ── T-F9 兩個假包、兩條分支、mk lint ──"
R="${W}/tf9 兩個包"; copyrepo "$GOLD" "$R"; mkpack "$R" alpha al 1.0.0; commit_all "$R" alpha
( cd "$R" && git checkout -q -b x && git checkout -q -b y ) >/dev/null 2>&1
rc=$(inr "$R" bash scripts/stack-install.sh alpha); check "分支 y 裝 alpha" 0 "$rc"; commit_all "$R" "install alpha"
git -C "$R" checkout -q x
rc=$(inr "$R" bash scripts/stack-install.sh demo); check "分支 x 裝 demo" 0 "$rc"; commit_all "$R" "install demo"
( cd "$R" && git merge --no-edit y ) >"$OUT" 2>&1
conf=$(cd "$R" && git diff --name-only --diff-filter=U | tr '\n' ' ')
check "兩條分支合併：只有 AGENTS.md 的段落處衝突（lock、base、mk、設定各自一份）" "AGENTS.md " "$conf"
cp "${R}/AGENTS.md" "${TMP}/agents.conflict"
hp keep_both "${R}/AGENTS.md"; commit_all "$R" "merge y"
rc=$(inr "$R" make check)
check "兩段都留 → make check 綠（make 3.81）" 0 "$rc"
said "check 跑到 check-demo" "[check-demo] OK"
said "check 跑到 check-alpha" "[check-alpha] OK"
rc=$(inr "$R" make check-fast)
said "check-fast 跑到 check-fast-demo" "[check-fast-demo] OK"
said "check-fast 跑到 check-fast-alpha" "[check-fast-alpha] OK"
M4="${STACK_TEST_MAKE4:-}"
[ -z "$M4" ] && for c in gmake /opt/homebrew/bin/gmake /usr/local/bin/gmake; do command -v "$c" >/dev/null 2>&1 && { M4="$c"; break; }; done
if [ -n "$M4" ] && "$M4" --version 2>/dev/null | head -1 | grep -q 'GNU Make [4-9]'; then
  rc=$(cd "$R" && STACK_MAKE="$M4" "$M4" check >"$OUT" 2>&1; echo $?)
  check "兩段都留 → make check 綠（$("$M4" --version | head -1)）" 0 "$rc"
else
  echo "${T} （略過 make 4.x：這台沒有；要測設 STACK_TEST_MAKE4=<路徑>）"
fi
cp "${TMP}/agents.conflict" "${R}/AGENTS.md"
python3 - "${R}/AGENTS.md" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
s = re.sub(r'<{7} [^\n]*\n(.*?)={7}\n.*?>{7} [^\n]*\n', r'\1', s, flags=re.S)
open(p, 'w', encoding='utf-8').write(s)
PY
commit_all "$R" "wrong resolution"
rc=$(inr "$R" make stack-guard)
checknz "解衝突時漏掉一個包的段落 → stack-guard 紅" "$rc"
# mk lint（模板模式的靜態檢查）
TPL="${W}/tf9 模板"; rm -rf "$TPL"; mkdir -p "$TPL"; mkproj "$TPL" marker; mkpack "$TPL" demo dm 1.0.0; mkpack "$TPL" alpha al 1.0.0; commit_all "$TPL" base
rc=$(inr "$TPL" python3 scripts/stack-lib.py template-lint .)
check "兩個包的模板：靜態檢查 OK" 0 "$rc"
mklint() {  # mklint <說明> <期望訊息> <python 改 stacks/alpha/stack.mk 的程式>
  copyrepo "$TPL" "${W}/tf9 mk"
  python3 - "${W}/tf9 mk/stacks/alpha/stack.mk" "$3" <<'PY'
import sys
p, code = sys.argv[1], sys.argv[2]
s = open(p, encoding='utf-8').read()
exec(code)
open(p, 'w', encoding='utf-8').write(s)
PY
  commit_all "${W}/tf9 mk" mk
  rc=$(inr "${W}/tf9 mk" python3 scripts/stack-lib.py template-lint .)
  checknz "mk lint：${1} → 紅" "$rc"
  said "mk lint：${1} → 訊息" "$2"
}
mklint "兩個包定義同一個目標" "在多個包的 mk 裡定義" "s = s + '\ndm-lint:\n\t@true\n'"
mklint "目標沒列在 NO_PIPE" "沒列在包設定的 NO_PIPE_COMMANDS" "s = s.replace('al-test: ##', 'al-test al-new: ##')"
mklint "recipe 用空白縮排" "以空白開頭" "s = s.replace('\t@echo \"[al-test] OK\"', '    @echo \"[al-test] OK\"')"
mklint "變數不用 ?=" "只准用 ?=" "s = s.replace('AL_RUN ?= true', 'AL_RUN := true')"
mklint "STACK_CHECKS 加別的目標" "STACK_CHECKS += check-alpha" "s = s.replace('STACK_CHECKS += check-alpha', 'STACK_CHECKS += check-alpha al-test')"
mklint "變數前綴與目標前綴不一致" "不對應" "s = s.replace('AL_RUN', 'ZZ_RUN')"
mklint "用 include" "不准用 include" "s = s + '\ninclude other.mk\n'"
mklint "目標與根 Makefile 同名" "與根 Makefile 的目標同名" "s = s + '\nhooks:\n\t@true\n'"

# ════════════════════════════ T-F6 Makefile 合併 ════════════════════════════
echo "${T} ── T-F6 Makefile：setup 樣本 × 合併方式 → 0 衝突；裝包後的接線 ──"
R="${W}/tf6 模板合併"; rm -rf "$R"; mkdir -p "${R}/scripts"
cp "${SRC}/scripts/framework-config.sh" "${R}/scripts/"
hp old_mk "${R}/Makefile"; hp old_agents "${R}/AGENTS.md"
printf '模板尚未初始化\n' >"${R}/.template-uninitialized"; printf 'cache/\n' >"${R}/.gitignore"
( cd "$R" && git init -q . ) && commit_all "$R" "template v5.0"
C0=$(git -C "$R" rev-parse HEAD)
add_tools() {  # 新模板帶進來的檔（工具、包、錨點）
  local r="$1" f
  cp "$LIB_SRC" "${r}/scripts/stack-lib.py"
  for f in stack-install.sh stack-sync.sh stack-pack-lint.sh; do cp "${SRC}/scripts/${f}" "${r}/scripts/${f}"; done
  for f in ui-design-gate-hook.sh check-pipe-gate-hook.sh; do [ -f "${SRC}/scripts/${f}" ] && cp "${SRC}/scripts/${f}" "${r}/scripts/${f}"; done
  install_loader "$r"
  hp new_agents "${r}/AGENTS.md"
  mkpack "$r" demo dm 1.0.0
  mkdir -p "${r}/.claude/skills"
}
( cd "$R" && git checkout -q -b tpl ) ; add_tools "$R"; hp new_mk "${SRC}/Makefile" "${R}/Makefile"; commit_all "$R" "template v5.1"
C1=$(git -C "$R" rev-parse HEAD)
hp v2_mk "${SRC}/Makefile" "${R}/Makefile"; commit_all "$R" "template v5.2（結尾標記前多一個框架目標）"
C2=$(git -C "$R" rev-parse HEAD)
( cd "$R" && git checkout -q -b tplnh "$C0" ); add_tools "$R"; hp new_mk "${SRC}/Makefile" "${R}/Makefile" nohelp; commit_all "$R" "template v5.1（help 沒改）"
C1N=$(git -C "$R" rev-parse HEAD)
merged_clean() {  # merged_clean <說明> <commit…>：依序合併，每次都不能有衝突
  local d="$1" c u
  shift
  for c in "$@"; do
    ( cd "$R" && git merge -q --no-edit "$c" ) >"$OUT" 2>&1
    u=$(cd "$R" && git diff --name-only --diff-filter=U)
    if [ -n "$u" ]; then err "${d}：衝突（${u}）"; ( cd "$R" && git merge --abort ) >/dev/null 2>&1; return 1; fi
  done
  ok "$d"
}
for s in s1 s2 s3 s4 s14 s5 s6; do
  case "$s" in
    s1) label="(1) 設 HEALTH_URL＋改 check 前置條件" ;;
    s2) label="(2) 換掉 check 的 recipe" ;;
    s3) label="(3) 檔尾加目標並改 .PHONY" ;;
    s4) label="(4) 專案目標緊接在 check 規則之後" ;;
    s14) label="(1)+(4)" ;;
    s5) label="setup 把專案目標加在 .PHONY 第一行" ;;
    s6) label="另一個專案的實例（help 與 check 之間插變數）" ;;
  esac
  ( cd "$R" && git checkout -q -f -b "$s" "$C0" && git clean -fdq ) >/dev/null 2>&1
  hp sample_mk "$s" "${R}/Makefile"
  hp fill_agents "${R}/AGENTS.md"
  rm -f "${R}/.template-uninitialized"
  [ "$s" = s1 ] && hp replace "${R}/scripts/framework-config.sh" 'HEALTH_URL=""' 'HEALTH_URL="http://localhost:8000/health"'
  commit_all "$R" "setup ${s}"
  ( cd "$R" && git checkout -q -b "${s}-step" "$s" ); merged_clean "${label}：逐版合併（v5.1 → v5.2）0 衝突" "$C1" "$C2"
  ( cd "$R" && git checkout -q -b "${s}-nohelp" "$s" ); merged_clean "${label}：這次模板沒改 help 也 0 衝突" "$C1N"
  ( cd "$R" && git checkout -q -b "${s}-direct" "$s" ); merged_clean "${label}：一次合到最新 0 衝突" "$C2" || continue
  rc=$(inr "$R" bash scripts/stack-install.sh demo)
  check "${label}：合併後裝包成功（安裝後自檢含 make -n check 接線）" 0 "$rc"
  if [ -f "${R}/scripts/ui-design-gate-hook.sh" ] && grep -q SKILL_PATH_GATES "${R}/scripts/ui-design-gate-hook.sh"; then
    python3 "$H" payload_write "$R" "src/app/core/x.py" "tf6-${s}" >"${TMP}/payload.json"
    rc=$(cd "$R" && bash scripts/ui-design-gate-hook.sh <"${TMP}/payload.json" >"$OUT" 2>&1; echo $?)
    check "${label}：裝包後 skill 閘門擋下 src/app/core/x.py（exit 2）" 2 "$rc"
    said "${label}：擋下原因點名 dm-guide" "dm-guide"
  else
    err "${label}：scripts/ui-design-gate-hook.sh 不支援 SKILL_PATH_GATES，閘門這一步測不到"
  fi
  rc=$(cd "$R" && make -n --debug=b check >"$OUT" 2>&1; echo $?)
  check "${label}：make -n check 可以跑" 0 "$rc"
  for t in conflict-lint stack-guard check-demo; do said "${label}：make -n check 跑到 ${t}" "target \`${t}'"; done
  case "$s" in
    s2) said "${label}：保留專案原本的 recipe" '[project-check] 專案自己的 recipe' ;;
    s6) said "${label}：保留專案原本的 recipe" 'echo "[check] OK"' ;;
    *) said "${label}：保留原本的 recipe" '[check] OK（目前僅框架檢查' ;;
  esac
  case "$s" in s1 | s14 | s6) said "${label}：保留專案加的前置條件 py-check" "target \`py-check'" ;; esac
  rc=$(cd "$R" && make -n --debug=b check-fast >"$OUT" 2>&1; echo $?)
  said "${label}：make -n check-fast 跑到 check-fast-demo" "target \`check-fast-demo'"
  commit_all "$R" "install demo"
  rc=$(inr "$R" make check)
  check "${label}：完整 make check 綠" 0 "$rc"
  pos=$(python3 "$H" block_end "${R}/AGENTS.md" demo)
  if [ "$pos" -gt 0 ] && [ "$pos" -le 32768 ]; then ok "${label}：包段落結尾位置 ${pos} ≤ 32,768"; else err "${label}：包段落結尾位置 ${pos}"; fi
done
rc=$(inr "$INST" make)
check ".DEFAULT_GOAL：make 不帶目標＝help（裝了包也一樣，不會變成包的第一個目標）" 0 "$rc"
said ".DEFAULT_GOAL：印的是 help" "列出所有指令"
said "help 用 grep -h：include 進來的 mk 目標也列出" "  dm-lint "
notsaid "help 用 grep -h：沒有檔名前綴" "stack-demo.mk:"

# ════════════════════════════ T-F10／T-F11 真實 python-agents ════════════════════════════
echo "${T} ── T-F10 骨架之前／T-F11 包的目標都不准接管線 ──"
gate_pipe() {  # gate_pipe <根> <指令>：印 check-pipe-gate 的結束碼
  python3 "$H" payload_bash "$1" "$2" >"${TMP}/payload.json"
  ( cd "$1" && bash scripts/check-pipe-gate-hook.sh <"${TMP}/payload.json" >"$OUT" 2>&1; echo $? )
}
pipe_matrix() {  # pipe_matrix <根> <包> <說明>
  local r="$1" p="$2" lbl="$3" tg n=0 bad="" t rc
  ( cd "$r" && make -pn help 2>/dev/null ) >"${TMP}/db.txt"
  tg=$(python3 "$H" make_targets "make/stack-${p}.mk" <"${TMP}/db.txt")
  [ -n "$tg" ] || { err "${lbl}：從 make -pn 抽不出 make/stack-${p}.mk 的目標"; return; }
  for t in $tg; do
    n=$((n + 1))
    rc=$(gate_pipe "$r" "make ${t} 2>&1 | tail -3")
    [ "$rc" = 2 ] || bad="${bad} ${t}(${rc})"
  done
  if [ -z "$bad" ]; then ok "${lbl}：make -pn 抽出的 ${n} 個目標接管線全部擋下"; else err "${lbl}：這些目標接管線沒擋：${bad}"; fi
  rc=$(gate_pipe "$r" "make ${t} > /tmp/o.txt 2>&1; tail -3 /tmp/o.txt")
  check "${lbl}：導到檔案再讀 → 放行" 0 "$rc"
  rc=$(gate_pipe "$r" "grep -n \"make ${t}\" Makefile | head -3")
  check "${lbl}：只是提到目標名的管線 → 放行" 0 "$rc"
}
if [ -f "${SRC}/scripts/check-pipe-gate-hook.sh" ]; then
  pipe_matrix "$INST" demo "假包 demo"
fi
if [ -f "${SRC}/stacks/python-agents/PACK.md" ]; then
  R="${W}/tf10 python-agents"; copyrepo "$GOLD" "$R"
  rm -rf "${R}/stacks/demo"; cp -R "${SRC}/stacks/python-agents" "${R}/stacks/python-agents"; commit_all "$R" real
  rc=$(inr "$R" bash scripts/stack-install.sh python-agents)
  check "真實 python-agents：安裝成功（自檢通過）" 0 "$rc"
  commit_all "$R" install
  rc=$(inr "$R" make check-python-agents PY_UV_RUN=true)
  check "骨架之前（沒有 pyproject、沒有 *.py）：check-python-agents → 0" 0 "$rc"
  said "骨架之前：印出尚無 pyproject.toml" "尚無 pyproject.toml"
  rc=$(inr "$R" make check-fast-python-agents PY_UV_RUN=true)
  check "骨架之前：check-fast-python-agents → 0" 0 "$rc"
  rc=$(inr "$R" python3 scripts/stack-lib.py status .)
  said "骨架之前：status 印 status-hint" "骨架未建立"
  mkdir -p "${R}/src/app"; printf 'x = 1\n' >"${R}/src/app/main.py"
  rc=$(inr "$R" make check-python-agents PY_UV_RUN=true)
  checknz "有 *.py 卻沒有根目錄 pyproject → 非 0（不安靜放行）" "$rc"
  : >"${R}/pyproject.toml"
  rc=$(inr "$R" python3 scripts/stack-lib.py status .)
  check "有 pyproject 之後 status 一行提示都沒有（status-hint 消失）" "" "$(cat "$OUT")"
  rm -rf "${R}/src" "${R}/pyproject.toml"
  rc=$(inr "$R" make check PY_UV_RUN=true)
  check "真實 python-agents：完整 make check 綠（骨架之前）" 0 "$rc"
  [ -f "${SRC}/scripts/check-pipe-gate-hook.sh" ] && pipe_matrix "$R" python-agents "真實 python-agents"
else
  err "找不到 stacks/python-agents/PACK.md：T-F10、T-F11 的真實包測不到"
fi

# ════════════════════════════ T-F13 stack-pack-lint 模板模式 ════════════════════════════
echo "${T} ── T-F13 stack-pack-lint 模板模式 ──"
TPL="${W}/tf13 模板"; rm -rf "$TPL"; mkdir -p "$TPL"; mkproj "$TPL" marker; mkpack "$TPL" demo dm 1.0.0
# 包的 check 目標在沙盒裡驗「模板標記已移除」
hp replace "${TPL}/stacks/demo/stack.mk" '@echo "[check-demo] OK"' '@test ! -f .template-uninitialized && echo "[check-demo] OK（沙盒裡沒有模板標記）"'
commit_all "$TPL" base
( cd "$TPL" && git branch -q stage ) >/dev/null 2>&1
rc=$(cd "$TPL" && make -n --debug=b check >"$OUT" 2>&1; echo $?)
said "模板的 make check 會跑到 stack-guard" "target \`stack-guard'"
rc=$(inr "$TPL" make check)
check "模板的 make check（含模板模式：沙盒安裝＋完整 make check）綠" 0 "$rc"
said "stack-guard 在模板裡選模板模式" "模板模式 OK"
said "沙盒裡安裝與自檢" "沙盒：demo 安裝與安裝後自檢 OK"
# 沙盒從目前工作樹建（含未提交的改動）：未提交地把 check-demo 改成失敗 → 紅
R="${W}/tf13 未提交"; copyrepo "$TPL" "$R"
hp replace "${R}/stacks/demo/stack.mk" '@test ! -f .template-uninitialized' '@exit 7; test ! -f .template-uninitialized'
hp replace "${R}/stacks/demo/PACK.md" "version: 1.0.0" "version: 1.0.1"
rc=$(inr "$R" bash scripts/stack-pack-lint.sh --mode=template)
checknz "未提交的包改動也進沙盒：沙盒 make check 失敗 → 紅" "$rc"
said "原因：沙盒裡 make check 沒過" "沙盒"
# 不遞迴
rc=$(cd "$TPL" && STACK_PACK_LINT_SANDBOX=1 bash scripts/stack-pack-lint.sh --mode=template >"$OUT" 2>&1; echo $?)
check "STACK_PACK_LINT_SANDBOX=1：模板模式只做靜態檢查" 0 "$rc"
said "不遞迴的訊息" "不遞迴"
rc=$(STACK_PACK_LINT_SANDBOX=1 bash "${SRC}/scripts/stack-tools-test.sh" >"$OUT" 2>&1; echo $?)
check "STACK_PACK_LINT_SANDBOX=1：這支測試自己略過（不遞迴）" 0 "$rc"
said "略過的訊息" "略過"
# 植入錯誤會紅
tlint() {  # tlint <說明> <期望訊息> <準備動作（函式名）>
  copyrepo "$TPL" "${W}/tf13 植入"
  "$3" "${W}/tf13 植入"
  rc=$(inr "${W}/tf13 植入" bash scripts/stack-pack-lint.sh --mode=template)
  checknz "模板模式：${1} → 紅" "$rc"
  said "模板模式：${1} → 訊息" "$2"
}
p_big() { hp append "$1/stacks/demo/agents-md.md" "$(python3 -c "print('- ❌ 很長的規則。' * 60)")"$'\n'; hp replace "$1/stacks/demo/PACK.md" "version: 1.0.0" "version: 1.1.0"; commit_all "$1" big; }
p_nobump() { hp replace "$1/stacks/demo/agents-md.md" "- ❌ demo 規則一" "- ❌ demo 規則一（改了）"; commit_all "$1" nobump; }
p_artifact() { mkdir -p "$1/make"; printf 'x:\n' >"$1/make/stack-demo.mk"; commit_all "$1" artifact; }
p_untracked() { printf 'x\n' >"$1/stacks/demo/new.md"; hp append "$1/stacks/demo/PACK.md" "new.md => docs/new.md"$'\n'; }
p_annot() { hp replace "$1/stacks/demo/config.sh" "# stacks-original:" "# 原稿："; hp replace "$1/stacks/demo/PACK.md" "version: 1.0.0" "version: 1.0.1"; commit_all "$1" annot; }
p_dupname() { mkdir -p "$1/.agents/skills/dm-guide-copy"; printf -- '---\nname: dm-guide\ndescription: 撞名\n---\n' >"$1/.agents/skills/dm-guide-copy/SKILL.md"; commit_all "$1" dup; }
p_fm() { hp replace "$1/stacks/demo/skills/dm-guide/SKILL.md" "description: demo 的測試 skill，改 src 的 core 前先讀。" "description: 用法: 冒號後面接空白會讓 YAML 解析失敗"; hp replace "$1/stacks/demo/PACK.md" "version: 1.0.0" "version: 1.0.1"; commit_all "$1" fm; }
tlint "agents-md.md 超過 1,000 bytes" "超過 1000" p_big
tlint "stacks/<包>/ 有改動而版號沒升（基準：本機 stage 的 merge-base）" "版號沒升" p_nobump
tlint "模板有安裝產物" "模板不得有安裝產物" p_artifact
tlint "PACK.md 的列沒進版控" "沒進版控" p_untracked
tlint "原稿註記不在規定位置" "原稿註記" p_annot
tlint "skill 名稱重複" "名稱「dm-guide」重複" p_dupname
tlint "frontmatter 無法解析" "無法當成 YAML" p_fm
# setup 期間（標記還在）安裝自檢走專案模式：裝得上；之後模板模式才會報「安裝產物」
R="${W}/tf13 setup 期間"; copyrepo "$TPL" "$R"
rc=$(inr "$R" bash scripts/stack-install.sh demo)
check "setup 期間（.template-uninitialized 還在）安裝：自檢走專案模式、成功" 0 "$rc"
rc=$(inr "$R" bash scripts/stack-pack-lint.sh --mode=template)
checknz "對照：同一棵樹跑模板模式會報安裝產物" "$rc"

# ════════════════════════════ 結果 ════════════════════════════
el=$(( $(date +%s) - START ))
if [ "$fail" -ne 0 ]; then
  echo "${T} ❌ 有失敗（通過 ${pass} 項；耗時 ${el} 秒）" >&2
  exit 1
fi
echo "${T} OK（${pass} 項全過；耗時 ${el} 秒）"
exit 0
