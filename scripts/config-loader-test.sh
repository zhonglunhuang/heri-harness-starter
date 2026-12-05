#!/usr/bin/env bash
# 設定載入器 scripts/config-loader.sh 的自我測試（框架 v5.1.0：技術棧選項包；T-F1a、T-F1b、T-F1d，
# 以及 T-F1c 裡載入器那一半：載入後 NO_PIPE_COMMANDS 含框架預設、保守清單逐一列名）。
#
# 為什麼要有：載入器是閘門的單點——它說「沒有錯」，閘門就照它給的值放行。所以這支要證明：
#   ・已知壞設定（包設定的各種違規、framework-config.sh 的各種壞法、沒登記的檔）一定產生載入錯誤，
#     壞掉的那一份一個值都不載入，而且壞的指令不會被執行；
#   ・真實的包設定（stacks/python-agents/config.sh，字面值含 | 與 *；= 由另一份樣本補）一定通過，
#     四種目前目錄（根目錄、src/、工作區、/）都讀得到每一列——用另一支獨立的解析器（python3）對答案；
#   ・呼叫端的 shell 狀態（set -e／-u／-f、pipefail、shopt、IFS、目前目錄、stdin）載入前後一樣。
#   最後（T-F1d）把載入器改成「永遠成功」的幾種樣子，用改壞的版本重跑這支的核心段：每一種都必須紅。
#
# 全程在 mktemp 沙盒（路徑含空白與中文）；呼叫端與載入器內部呼叫的 PATH 上的 bash 都強制用 /bin/bash
# （macOS 內建 3.2）。CONFIG_LOADER_UNDER_TEST=<別版載入器> 可換成故意弄壞的版本。
#
# 改這支測試時別踩的事：這支自己也會被 conflict-marker-lint 與 bash32-var-lint 掃到——
# 衝突標記一律放在變數（MK_OPEN 等）裡現場組出來，錢字號後面接中文一律寫成 ${變數}。
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SELF="$REPO/scripts/$(basename "$0")"
LOADER="${CONFIG_LOADER_UNDER_TEST:-$REPO/scripts/config-loader.sh}"
NESTED="${CONFIG_LOADER_TEST_NESTED:-}"   # T-F1d 用改壞的載入器重跑時設；只跑核心段、不再往下改
T="[config-loader-test]"
fail=0
err() { echo "${T} ✗ $1" >&2; fail=1; }
ok() { [ -n "$NESTED" ] || echo "${T} ✓ $1"; }

# 從 git hook 裡被叫起來時，git 的環境變數會讓沙盒裡的 git 打到真的版本庫；呼叫端的設定變數也不能帶進來
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX ROOT CONFIG_LOADER_OK CONFIG_LOAD_ERRORS CONFIG_ROOT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

[ -f "$LOADER" ] || { echo "${T} ✗ 找不到要測的載入器：${LOADER}" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd "$TMP" && pwd -P)"   # macOS 的 /var → /private/var：統一成實體路徑，比對 CONFIG_ROOT 才對得起來
export GIT_CEILING_DIRECTORIES="$TMP"
BOX="$TMP/沙盒 空白"
mkdir -p "$BOX"

# /bin/bash（macOS 內建 3.2）：呼叫端用它；載入器內部呼叫的「PATH 上的 bash」也指到它
TBASH=/bin/bash
[ -x "$TBASH" ] || TBASH="$(command -v bash)"
mkdir -p "$TMP/bin" && ln -s "$TBASH" "$TMP/bin/bash"
export PATH="$TMP/bin:$PATH"

MK_OPEN='<<<<<<<'; MK_MID='======='; MK_CLOSE='>>>>>>>'
D='$'; BQ='`'
FAKESHA=0000000000000000000000000000000000000000000000000000000000000000
FW_NP_DEFAULTS=("make check-fast" "make stack-install" "make stack-sync" "make stack-pack-lint"
  "make conflict-lint" "make stack-guard" "make dup-lint" "make walkthrough-lint"
  "make confirm-lint" "make confirm-lint-prod")

# ── 呼叫端替身：source 載入器，再把結果一行一行印出來 ─────────────────────────────
# bash caller.sh <載入器路徑> <根目錄（空＝不傳）> <載入前要跑的指令> <載入後要跑的指令>
cat > "$TMP/caller.sh" <<'CALLER'
_L="$1"; _R="$2"; _PRE="$3"; _POST="$4"
shift 4
set -uo pipefail
eval "$_PRE"
# $- 要在 $( ) 外面取：bash 3.2 的命令替換裡會把 e 拿掉，set -e 被改掉就看不出來
_state() { printf '%s|%s|%q|%s|%s' "$(shopt -p | tr '\n' ' ')" "$(set +o | tr '\n' ' ')" "${IFS-<unset>}" "$PWD" "${OLDPWD-<unset>}"; }
_f="$-"; _s0="${_f}|$(_state)"
if [ -n "$_R" ]; then . "$_L" "$_R"; else . "$_L"; fi
_rc=$?
_f="$-"; _s1="${_f}|$(_state)"
eval "$_POST"
_f="$-"; _s2="${_f}|$(_state)"
echo "RC=${_rc}"
echo "OK=${CONFIG_LOADER_OK-<unset>}"
echo "ROOT=${CONFIG_ROOT-<unset>}"
if [ "$_s0" = "$_s1" ]; then echo "STATE_LOAD=same"; else echo "STATE_LOAD=diff"; echo "S0=${_s0}"; echo "S1=${_s1}"; fi
if [ "$_s0" = "$_s2" ]; then echo "STATE_POST=same"; else echo "STATE_POST=diff"; echo "S0=${_s0}"; echo "S2=${_s2}"; fi
for _e in ${PRODUCT_DIRS[@]+"${PRODUCT_DIRS[@]}"}; do echo "P=${_e}"; done
for _e in ${UI_PATH_GLOBS[@]+"${UI_PATH_GLOBS[@]}"}; do echo "U=${_e}"; done
for _e in ${SKILL_PATH_GATES[@]+"${SKILL_PATH_GATES[@]}"}; do echo "S=${_e}"; done
for _e in ${WORKTREE_COPY_GLOBS[@]+"${WORKTREE_COPY_GLOBS[@]}"}; do echo "W=${_e}"; done
for _e in ${NO_PIPE_COMMANDS[@]+"${NO_PIPE_COMMANDS[@]}"}; do echo "N=${_e}"; done
echo "PROJECT_NAME=${PROJECT_NAME-<unset>}"
echo "TICKET_PREFIX=${TICKET_PREFIX-<unset>}"
echo "TICKET_RULES_SINCE=${TICKET_RULES_SINCE-<unset>}"
echo "HEALTH_URL=${HEALTH_URL-<unset>}"
printf 'ERRS<<\n%s\n>>ERRS\n' "${CONFIG_LOAD_ERRORS-<unset>}"
CALLER

# load <名稱> <目前目錄> <載入器路徑> <根目錄參數（空＝不傳）> [載入前] [載入後] [stdin 檔]
load() {
  ( cd "$2" && env -u ROOT "$TBASH" "$TMP/caller.sh" "$3" "$4" "${5:-}" "${6:-}" ) \
    <"${7:-/dev/null}" >"$TMP/$1.out" 2>"$TMP/$1.err"
}
show() { { sed 's/^/      out│ /' "$TMP/$1.out"; sed 's/^/      err│ /' "$TMP/$1.err"; } 2>/dev/null | head -40 >&2; }
errs() { sed -n '/^ERRS<<$/,/^>>ERRS$/p' "$TMP/$1.out" | sed '1d;$d'; }
vals() { grep "^$2=" "$TMP/$1.out" | sed "s/^$2=//"; }   # vals <名稱> <類>：那一類的值，依序

expect() {  # expect <說明> <名稱> <整行…>：每一行都要出現在輸出裡
  local d="$1" n="$2" l miss=""
  shift 2
  for l in "$@"; do grep -qxF -- "$l" "$TMP/$n.out" || miss="${miss}「${l}」"; done
  if [ -z "$miss" ]; then ok "$d"; else err "${d}——輸出少了 ${miss}"; show "$n"; fi
}
expect_not() {  # expect_not <說明> <名稱> <整行…>：每一行都不能出現
  local d="$1" n="$2" l hit=""
  shift 2
  for l in "$@"; do grep -qxF -- "$l" "$TMP/$n.out" && hit="${hit}「${l}」"; done
  if [ -z "$hit" ]; then ok "$d"; else err "${d}——輸出不該有 ${hit}"; show "$n"; fi
}
expect_err() {  # expect_err <說明> <名稱> <子字串…>：要有一行載入錯誤同時含全部子字串
  local d="$1" n="$2" lines s
  shift 2
  lines="$(errs "$n")"
  for s in "$@"; do lines="$(printf '%s\n' "$lines" | grep -F -- "$s")"; done
  if [ -n "$lines" ]; then ok "$d"; else err "${d}——找不到同時含「$*」的載入錯誤"; show "$n"; fi
}
expect_clean() {  # expect_clean <說明> <名稱>：回傳 0、OK=1、沒有載入錯誤、stderr 空、呼叫端狀態沒變
  local d="$1" n="$2" why=""
  grep -qxF "RC=0" "$TMP/$n.out" || why="${why}回傳值不是 0；"
  grep -qxF "OK=1" "$TMP/$n.out" || why="${why}沒設 CONFIG_LOADER_OK=1；"
  [ -z "$(errs "$n")" ] || why="${why}有載入錯誤；"
  [ ! -s "$TMP/$n.err" ] || why="${why}stderr 不是空的；"
  grep -qxF "STATE_LOAD=same" "$TMP/$n.out" || why="${why}呼叫端的 shell 狀態被改了；"
  if [ -z "$why" ]; then ok "$d"; else err "${d}——${why}"; show "$n"; fi
}
expect_loaded_with_errors() {  # 有錯時：照樣走完（回傳 0、OK=1）、stderr 空、狀態沒變
  local d="$1" n="$2" why=""
  grep -qxF "RC=0" "$TMP/$n.out" || why="${why}回傳值不是 0；"
  grep -qxF "OK=1" "$TMP/$n.out" || why="${why}沒設 CONFIG_LOADER_OK=1；"
  [ -n "$(errs "$n")" ] || why="${why}沒有任何載入錯誤；"
  [ ! -s "$TMP/$n.err" ] || why="${why}stderr 不是空的；"
  grep -qxF "STATE_LOAD=same" "$TMP/$n.out" || why="${why}呼叫端的 shell 狀態被改了；"
  if [ -z "$why" ]; then ok "$d"; else err "${d}——${why}"; show "$n"; fi
}
expect_seq() {  # expect_seq <說明> <名稱> <類> <預期檔>：那一類的值與順序一字不差
  local got
  got="$(vals "$2" "$3")"
  if [ "$got" = "$(cat "$4")" ]; then ok "$1"; else
    err "$1——${3} 的值或順序不對（左：預期，右：實際）"
    printf '%s\n' "$got" > "$TMP/seq.got"
    diff "$4" "$TMP/seq.got" | head -20 | sed 's/^/      /' >&2
  fi
}
uniq_vals() {  # uniq_vals <名稱> <類>：沒有重複的值回 0
  [ -z "$(vals "$1" "$2" | sort | uniq -d)" ]
}

# ── 沙盒根目錄 ──────────────────────────────────────────────────────────────────
FW_GOOD='# 沙盒的專案設定
PROJECT_NAME="測試專案"
TICKET_PREFIX="ZZ"
TICKET_RULES_SINCE="2025-06-01"
PRODUCT_DIRS=("server" "web app")
UI_PATH_GLOBS=("web app/*.tsx")
WORKTREE_COPY_GLOBS=(".env.local")
NO_PIPE_COMMANDS=("make check" "make ticket-lint")
HEALTH_URL=""'

mkroot() {  # mkroot <目錄> [framework-config.sh 的內容（預設 FW_GOOD）] [載入器（預設被測的那一支）]
  mkdir -p "$1/scripts" "$1/src"
  cp "${3:-$LOADER}" "$1/scripts/config-loader.sh"
  printf '%s\n' "${2-$FW_GOOD}" > "$1/scripts/framework-config.sh"
}
add_pack() {  # add_pack <根目錄> <包名> <設定檔來源>：照安裝紀錄的格式（entry=序號|種類|原稿|目的地|sha256）登記
  mkdir -p "$1/.stack-packs" "$1/scripts/stack-config"
  cp "$3" "$1/scripts/stack-config/$2.sh"
  printf 'pack=%s\nversion=0.1.0\ninstalled_at=2026-12-04T10:00:00+08:00\n' "$2" > "$1/.stack-packs/$2.lock"
  printf 'entry=1|file|skills/x/SKILL.md|.agents/skills/x/SKILL.md|%s\n' "$FAKESHA" >> "$1/.stack-packs/$2.lock"
  printf 'entry=2|file|config.sh|scripts/stack-config/%s.sh|%s\n' "$2" "$FAKESHA" >> "$1/.stack-packs/$2.lock"
  printf 'entry=3|block|agents-md.md|AGENTS.md#stack:%s|%s\n' "$2" "$FAKESHA" >> "$1/.stack-packs/$2.lock"
}
phys() { (cd "$1" && pwd -P); }

# 獨立的解析器（python3，不經載入器）：包設定裡某一類的字面值，依序
oracle() {  # oracle <設定檔> <P|S|N|W>
  python3 -I - "$1" "$2" <<'PY'
import re, sys
path, tag = sys.argv[1], sys.argv[2]
want = {"P": "PRODUCT_DIRS", "S": "SKILL_PATH_GATES", "N": "NO_PIPE_COMMANDS", "W": "WORKTREE_COPY_GLOBS"}[tag]
for line in open(path, encoding="utf-8"):
    m = re.match(r'^\s*(\w+)\+=\((.*)\)\s*$', line.rstrip("\n"))
    if m and m.group(1) == want:
        for lit in re.findall(r'"([^"]*)"', m.group(2)):
            print(lit)
PY
}

# 真實的包設定：模板裡的 stacks/python-agents/config.sh（去掉原稿註記＝安裝後的樣子）
PACK_SRC="$REPO/stacks/python-agents/config.sh"
if [ -f "$PACK_SRC" ]; then
  grep -v '^# stacks-original:' "$PACK_SRC" > "$TMP/pack-real.sh"
  PACK_FROM="stacks/python-agents/config.sh"
else
  cat > "$TMP/pack-real.sh" <<'PACK'
# python-agents 包設定的樣本（模板裡找不到 stacks/python-agents/config.sh 時用）
PRODUCT_DIRS+=("src" "tests" "evals" "migrations")
SKILL_PATH_GATES+=("agent-safety|src/*/agents/*")
SKILL_PATH_GATES+=("agent-safety|src/*/tools.py")
WORKTREE_COPY_GLOBS+=(".env")
NO_PIPE_COMMANDS+=("pytest" "ruff check" "ruff format" "pyright" "ty check")
NO_PIPE_COMMANDS+=("make check-python-agents" "make check-fast-python-agents" "make py-test")
PACK
  PACK_FROM="測試內建的樣本（模板裡找不到 stacks/python-agents/config.sh）"
fi
# 第二份包設定：補上 = 與其他會被誤會成語法的字元（都在雙引號裡，照字面）；行首空白、tab、行尾空白、空行都合法
{
  echo '# 第二個包：字面值內的 | = * # ) '"'"' ; & < > 都照字面，不展開'
  echo '  PRODUCT_DIRS+=("產品 目錄" "app")   '
  echo 'SKILL_PATH_GATES+=("agent-safety|src/*/tools.py")'
  echo ''
  printf 'NO_PIPE_COMMANDS+=(\t"make check fix=1"\t"env A=1 pytest" )\n'
  echo 'WORKTREE_COPY_GLOBS+=("config/local.*.json" "a#b" "x)y" "it'"'"'s" "a;b&c<d>e")'
} > "$TMP/pack-extra.sh"

for tag in P S N W; do
  oracle "$TMP/pack-real.sh" "$tag" > "$TMP/oracle-real.$tag"
  oracle "$TMP/pack-extra.sh" "$tag" > "$TMP/oracle-extra.$tag"
done
# 對答案的前提：樣本本身要有料（不然「每一列都讀得到」是空話）
if [ -s "$TMP/oracle-real.P" ] && [ -s "$TMP/oracle-real.S" ] && [ -s "$TMP/oracle-real.N" ] \
  && grep -qF '|' "$TMP/oracle-real.S" && grep -qF '*' "$TMP/oracle-real.S" \
  && grep -qF '=' "$TMP/oracle-extra.N" && grep -qF '|' "$TMP/oracle-extra.S"; then
  ok "前提：真實包設定（${PACK_FROM}）各類都有值、含 | 與 *；第二份樣本含 ="
else
  err "前提：真實包設定（${PACK_FROM}）或第二份樣本缺料，對答案的案例沒有意義"
fi

# 預期值：framework-config.sh 的值 → 各包（依檔名排序，原樣附加、不去重）→（只有 NO_PIPE）框架預設裡還沒有的
expect_file() {  # expect_file <輸出檔> <framework 那段（每行一個，可空）> <包的 oracle 檔…>
  local out="$1" fw="$2"
  shift 2
  { if [ -n "$fw" ]; then printf '%s\n' "$fw"; fi; cat "$@"; } > "$out"
}
add_defaults() {  # add_defaults <預期檔>：框架 NO_PIPE 預設裡還沒有的接在後面
  local c
  for c in "${FW_NP_DEFAULTS[@]}"; do grep -qxF -- "$c" "$1" || printf '%s\n' "$c" >> "$1"; done
}
expect_file "$TMP/exp-A.P" "$(printf 'server\nweb app')" "$TMP/oracle-real.P"
expect_file "$TMP/exp-A.S" "" "$TMP/oracle-real.S"
expect_file "$TMP/exp-A.W" ".env.local" "$TMP/oracle-real.W"
expect_file "$TMP/exp-A.N" "$(printf 'make check\nmake ticket-lint')" "$TMP/oracle-real.N"
add_defaults "$TMP/exp-A.N"
expect_file "$TMP/exp-X.P" "$(printf 'server\nweb app')" "$TMP/oracle-real.P" "$TMP/oracle-extra.P"
expect_file "$TMP/exp-X.S" "" "$TMP/oracle-real.S" "$TMP/oracle-extra.S"
expect_file "$TMP/exp-X.W" ".env.local" "$TMP/oracle-real.W" "$TMP/oracle-extra.W"
expect_file "$TMP/exp-X.N" "$(printf 'make check\nmake ticket-lint')" "$TMP/oracle-real.N" "$TMP/oracle-extra.N"
add_defaults "$TMP/exp-X.N"

# 主沙盒 A：專案設定＋真實的包；裡面放一個「假工作區」，它有自己的設定與一份沒登記的包設定——
# 從那裡 source 主目錄的載入器時，讀的必須是主目錄，不是目前目錄
A="$BOX/主目錄 A"
mkroot "$A"
add_pack "$A" python-agents "$TMP/pack-real.sh"
AWT="$A/.claude/worktrees/工作區 1"
mkdir -p "$AWT/scripts/stack-config" "$AWT/src"
printf 'PRODUCT_DIRS=("wt-only")\n' > "$AWT/scripts/framework-config.sh"
printf 'PRODUCT_DIRS+=("wt-stray")\n' > "$AWT/scripts/stack-config/stray.sh"
AP="$(phys "$A")"
AL="$A/scripts/config-loader.sh"

# ═════════ T-F1a：四種目前目錄、真實包設定、呼叫端沒有 ROOT、沒裝包 ═════════
if [ -z "$NESTED" ]; then
  i=0
  for spec in "根目錄|$A" "子資料夾 src|$A/src" "工作區|$AWT" "/|/"; do
    i=$((i + 1))
    label="${spec%%|*}"
    cwd="${spec#*|}"
    load "a$i" "$cwd" "$AL" ""
    expect_clean "T-F1a 目前目錄＝${label}：回傳 0、OK=1、沒有載入錯誤、stderr 空、呼叫端狀態沒變" "a$i"
    expect "T-F1a 目前目錄＝${label}：CONFIG_ROOT＝載入器所在的根（實體路徑），不看目前目錄" "a$i" "ROOT=${AP}"
    for tag in P S W N; do
      expect_seq "T-F1a 目前目錄＝${label}：${tag} 類每一列都讀到、順序對（跟獨立解析器對答案）" "a$i" "$tag" "$TMP/exp-A.$tag"
    done
    expect "T-F1a 目前目錄＝${label}：framework-config.sh 的單值設定讀到" "a$i" \
      "PROJECT_NAME=測試專案" "TICKET_PREFIX=ZZ" "TICKET_RULES_SINCE=2025-06-01" "U=web app/*.tsx"
  done
  expect_not "T-F1a 在工作區裡 source 主目錄的載入器：不會讀到工作區自己的設定" "a3" "P=wt-only" "P=wt-stray"

  load a5 "$A/src" "../scripts/config-loader.sh" ""
  expect_clean "T-F1a 從 src/ 用相對路徑 source：照樣載入" a5
  expect "T-F1a 從 src/ 用相對路徑 source：CONFIG_ROOT 仍是根目錄" a5 "ROOT=${AP}"

  load a6 / "$AL" "" "export ROOT=/no-such-root-for-loader-test"
  expect_clean "T-F1a 呼叫端有一個指錯地方的 ROOT：不理它" a6
  expect "T-F1a 呼叫端有一個指錯地方的 ROOT：CONFIG_ROOT 仍是載入器所在的根" a6 "ROOT=${AP}"

  load a7 / "$AL" "$AWT"
  expect "T-F1a 明確傳根目錄（工作區）：讀那個根的設定" a7 "ROOT=$(phys "$AWT")" "P=wt-only"
  expect_not "T-F1a 明確傳根目錄（工作區）：不混進原本那個根的值" a7 "P=server"
  expect_err "T-F1a 明確傳根目錄（工作區）：那邊沒登記的包設定照樣點名" a7 "$(phys "$AWT"): scripts/stack-config/stray.sh: " "沒有在 .stack-packs"

  B="$BOX/沒裝包 B"
  mkroot "$B"
  load b1 "$B" "$B/scripts/config-loader.sh" ""
  expect_clean "T-F1a 沒裝包：回傳 0、stderr 空、沒有載入錯誤" b1
  expect "T-F1a 沒裝包：framework-config.sh 的值照讀" b1 "P=server" "P=web app" "W=.env.local"
  B2="$BOX/模板原樣 B2"
  mkroot "$B2" "$(cat "$REPO/scripts/framework-config.sh")"
  load b2 / "$B2/scripts/config-loader.sh" ""
  expect_clean "T-F1a 模板（或這個專案）自己的 framework-config.sh 原樣：沒有載入錯誤" b2

  X="$BOX/兩個包 X"
  mkroot "$X"
  add_pack "$X" python-agents "$TMP/pack-real.sh"
  add_pack "$X" zz-extra "$TMP/pack-extra.sh"
  mkdir -p "$X/config" && : > "$X/config/local.dev.json"   # 字面值裡的 * 若被展開，就會變成這個檔名
  load x1 "$X" "$X/scripts/config-loader.sh" ""
  expect_clean "T-F1a 兩個包（第二份含 = 與各種符號）：回傳 0、沒有錯誤" x1
  for tag in P S W N; do
    expect_seq "T-F1a 兩個包：${tag} 類照「設定檔 → 各包（檔名排序）→ 框架預設」排、每一列都在" x1 "$tag" "$TMP/exp-X.$tag"
  done
  expect "T-F1a 字面值裡的 | = * 照字面（* 沒被展開成檔名）" x1 \
    "N=make check fix=1" "S=agent-safety|src/*/tools.py" "W=config/local.*.json" "W=a#b" "W=x)y" "W=it's"
fi

# ═════════ T-F1b：framework-config.sh 的各種壞法 ═════════
F="$BOX/設定壞了 F"
mkroot "$F"
add_pack "$F" python-agents "$TMP/pack-real.sh"
FP="$(phys "$F")"
fw_case() {  # fw_case <說明> <原因關鍵字> <framework-config.sh 內容>
  printf '%s\n' "$3" > "$F/scripts/framework-config.sh"
  load fw "$F" "$F/scripts/config-loader.sh" ""
  expect_loaded_with_errors "T-F1b framework-config.sh ${1}：照樣走完、stderr 空" fw
  expect_err "T-F1b framework-config.sh ${1}：錯誤點名來源根目錄、檔案與原因" fw "${FP}: scripts/framework-config.sh: " "$2"
  expect_not "T-F1b framework-config.sh ${1}：整份不載入（裡面的值一個都不採用）" fw "P=fw-marker" "TICKET_PREFIX=QQ"
  expect "T-F1b framework-config.sh ${1}：其他設定照常（預設值、包、框架 NO_PIPE 預設）" fw \
    "TICKET_PREFIX=TK" "P=src" "N=make check-fast"
}
fw_case "有衝突標記" "第 2、4、6 行有沒解掉的 git 衝突標記" "PRODUCT_DIRS=(\"fw-marker\")
${MK_OPEN} HEAD
TICKET_PREFIX=\"QQ\"
${MK_MID}
TICKET_PREFIX=\"RR\"
${MK_CLOSE} other"
fw_case "語法錯誤" "語法錯誤" 'PRODUCT_DIRS=("fw-marker"
TICKET_PREFIX="QQ"'
fw_case "有 exit" "載入沒有跑完" 'PRODUCT_DIRS=("fw-marker")
TICKET_PREFIX="QQ"
exit 0'
fw_case "用到沒定義的變數" "NOT_DEFINED_ANYWHERE_X" "PRODUCT_DIRS=(\"fw-marker\" \"${D}{NOT_DEFINED_ANYWHERE_X}\")
TICKET_PREFIX=\"QQ\""
fw_case "set -e 之下有指令失敗" "載入沒有跑完" 'set -e
PRODUCT_DIRS=("fw-marker")
TICKET_PREFIX="QQ"
false'
rm -f "$F/scripts/framework-config.sh"
load fw "$F" "$F/scripts/config-loader.sh" ""
expect_loaded_with_errors "T-F1b framework-config.sh 不存在：照樣走完、stderr 空" fw
expect_err "T-F1b framework-config.sh 不存在：當成載入錯誤（不是安靜用預設值）" fw "${FP}: scripts/framework-config.sh: " "不存在"
expect "T-F1b framework-config.sh 不存在：包與框架預設照常" fw "P=src" "N=make check-fast"

if [ -z "$NESTED" ]; then
  # 最後一行 `[ -f x ] && . x`（x 不在時這一行回 1）不算錯——哨兵用 `;` 接，不用 `&&`
  printf '%s\n[ -f scripts/local-config.sh ] && . scripts/local-config.sh\n' "$FW_GOOD" > "$F/scripts/framework-config.sh"
  load fw1 "$F" "$F/scripts/config-loader.sh" ""
  expect_clean "T-F1b framework-config.sh 最後一行 [ -f x ] && . x（x 不在）：不算錯" fw1
  expect "T-F1b framework-config.sh 最後一行 [ -f x ] && . x（x 不在）：值照讀" fw1 "P=server" "TICKET_PREFIX=ZZ"
  load fw1e "$F" "$F/scripts/config-loader.sh" "" "set -e" "echo ALIVE"
  expect "T-F1b 呼叫端開著 set -e、設定最後一行回 1：呼叫端不會跟著結束" fw1e "ALIVE" "RC=0"
  printf 'PRODUCT_DIRS+=("local-extra")\n' > "$F/scripts/local-config.sh"
  for spec in "根目錄|$F" "子資料夾 src|$F/src" "/|/"; do
    load fw2 "${spec#*|}" "$F/scripts/config-loader.sh" ""
    expect_clean "T-F1b 最後一行 . 一份本機設定（相對路徑）、目前目錄＝${spec%%|*}：照樣載入" fw2
    expect "T-F1b 最後一行 . 一份本機設定（相對路徑）、目前目錄＝${spec%%|*}：相對路徑以根目錄為準" fw2 "P=local-extra"
  done
  rm -f "$F/scripts/local-config.sh"

  # framework-config.sh 改了 shell 狀態（set -e、failglob、IFS、cd）、印東西、讀 stdin：值照樣正確，呼叫端一切照舊
  printf 'set -e\nshopt -s failglob\nIFS=,\ncd /\necho noise-out\necho noise-err >&2\nread -r _x || true\n%s\n' "$FW_GOOD" > "$F/scripts/framework-config.sh"
  printf 'payload-line\n' > "$TMP/stdin.txt"
  load fw3 "$F/src" "$F/scripts/config-loader.sh" "" "" 'IFS= read -r _in || _in="<空>"; echo "STDIN=${_in}"' "$TMP/stdin.txt"
  expect_clean "T-F1b framework-config.sh 含 set -e、shopt -s failglob、改 IFS、cd：載入成功、呼叫端狀態（含目前目錄）沒變" fw3
  for tag in P S W N; do
    expect_seq "T-F1b framework-config.sh 含 set -e、failglob、IFS：${tag} 類照樣正確" fw3 "$tag" "$TMP/exp-A.$tag"
  done
  expect "T-F1b framework-config.sh 讀 stdin：呼叫端的 stdin 沒被吃掉（閘門的輸入還在）" fw3 "STDIN=payload-line"
  expect_not "T-F1b framework-config.sh 印東西：不會混進呼叫端的輸出" fw3 "noise-out"
  mkroot "$BOX/failglob 沒裝包" "$(printf 'shopt -s failglob\nset -e\n%s' "$FW_GOOD")"
  load fw4 / "$BOX/failglob 沒裝包/scripts/config-loader.sh" ""
  expect_clean "T-F1b framework-config.sh 開 failglob、又沒裝任何包（找包設定的萬用字元對不到檔）：不報錯" fw4
fi

# ═════════ T-F1b：包設定的各種違規（靜態規則；壞的那份整份不載入、不執行）═════════
PK="$BOX/包設定違規 PK"
mkroot "$PK"
add_pack "$PK" python-agents "$TMP/pack-real.sh"
add_pack "$PK" zz-bad "$TMP/pack-extra.sh"   # 內容下面每個案例重寫
PKP="$(phys "$PK")"
PWN="$TMP/pwned"   # 壞設定裡的指令若被執行，就會建出這個檔
pack_case() {  # pack_case <說明> <原因關鍵字> <壞的那一行>
  printf '# 壞包\nPRODUCT_DIRS+=("bad-marker")\n%s\nNO_PIPE_COMMANDS+=("bad-np")\n' "$3" > "$PK/scripts/stack-config/zz-bad.sh"
  rm -f "$PWN"
  load pc "$PK" "$PK/scripts/config-loader.sh" ""
  expect_loaded_with_errors "T-F1b 包設定${1}：照樣走完、stderr 空" pc
  expect_err "T-F1b 包設定${1}：錯誤點名檔案、第 3 行與原因" pc "${PKP}: scripts/stack-config/zz-bad.sh: 第 3 行：" "$2"
  expect_not "T-F1b 包設定${1}：整份不載入（同一份裡合格的行也不採用）" pc "P=bad-marker" "N=bad-np" "P=evil"
  expect "T-F1b 包設定${1}：其他包照常載入" pc "P=src" "P=server"
  if [ -e "$PWN" ]; then err "T-F1b 包設定${1}：壞設定裡的指令被執行了"; fi
  "$TBASH" "$LOADER" --lint-pack-config "$PK/scripts/stack-config/zz-bad.sh" >"$TMP/lint.out" 2>"$TMP/lint.err"
  local rc=$?
  if [ "$rc" = 1 ] && grep -qF "第 3 行" "$TMP/lint.err" && grep -qF -- "$2" "$TMP/lint.err" && [ ! -s "$TMP/lint.out" ]; then
    ok "T-F1b 包設定${1}：--lint-pack-config 結束碼 1、stderr 講出第 3 行與原因"
  else
    err "T-F1b 包設定${1}：--lint-pack-config 應該結束碼 1 並講出第 3 行與「${2}」，實得 ${rc}：$(head -2 "$TMP/lint.err")"
  fi
}
pack_case "用到沒定義的變數" "字面值內不准 ${D}" "PRODUCT_DIRS+=(\"${D}UNDEFINED_VAR_X\")"
pack_case "有 exit" "不准 exit" 'exit 0'
pack_case "有衝突標記" "衝突標記" "${MK_OPEN} HEAD"
pack_case "用 = 覆寫" "不准用 = 覆寫" 'PRODUCT_DIRS=("evil")'
pack_case "有 unset" "不准 unset" 'unset PRODUCT_DIRS'
pack_case "字串 +=" "不准字串 +=" 'PRODUCT_DIRS+="evil"'
pack_case "字面值裡有 ${D}( )" "字面值內不准 ${D}" "PRODUCT_DIRS+=(\"${D}(touch ${PWN})\")"
pack_case "字面值外有 ${D}( )" "字面值以外不准 ${D}" "PRODUCT_DIRS+=(${D}(touch ${PWN}))"
pack_case "字面值裡有反引號" "字面值內不准反引號" "PRODUCT_DIRS+=(\"${BQ}touch ${PWN}${BQ}\")"
pack_case "字面值外有反引號" "字面值以外不准反引號" "PRODUCT_DIRS+=(${BQ}touch ${PWN}${BQ})"
pack_case "跳脫引號" "字面值內不准反斜線" 'PRODUCT_DIRS+=("a\"b")'
pack_case "未加引號的萬用字元" "未加引號" 'PRODUCT_DIRS+=(src/*)'
pack_case "行尾註解" "行尾註解" 'PRODUCT_DIRS+=("src") # 產品目錄'
pack_case "不在白名單的陣列" "不在白名單" 'UI_PATH_GLOBS+=("x/*")'
pack_case "單引號" "單引號" "PRODUCT_DIRS+=('x')"
pack_case "空的 +=( )" "至少要有一個" 'PRODUCT_DIRS+=()'
pack_case "兩個字面值黏在一起" "空白隔開" 'PRODUCT_DIRS+=("a""b")'
pack_case "陣列跨行" "缺少收尾" 'PRODUCT_DIRS+=('
pack_case "空字串" "空字串" 'PRODUCT_DIRS+=("")'
pack_case "Windows 換行" "CR" "$(printf 'PRODUCT_DIRS+=("x")\r')"
pack_case "後面接著別的指令" "字面值以外不准任何字元" "PRODUCT_DIRS+=(\"x\"); touch ${PWN}"
pack_case "接管線" "字面值以外不准任何字元" 'PRODUCT_DIRS+=("x") | cat'
pack_case "載入別的檔" "不准載入" '. /etc/profile'
pack_case "declare" "不准 declare" 'declare -a PRODUCT_DIRS=("evil")'
pack_case "指定單一元素" "只准空行" 'PRODUCT_DIRS[0]="evil"'

# ═════════ T-F1b：只讀登記過的包設定 ═════════
RG="$BOX/登記 RG"
mkroot "$RG"
add_pack "$RG" python-agents "$TMP/pack-real.sh"
RGP="$(phys "$RG")"
printf 'PRODUCT_DIRS+=("stray-marker")\n' > "$RG/scripts/stack-config/stray.sh"
load rg1 "$RG" "$RG/scripts/config-loader.sh" ""
expect_err "T-F1b scripts/stack-config/ 裡沒登記的 *.sh：載入錯誤" rg1 "${RGP}: scripts/stack-config/stray.sh: " "沒有在 .stack-packs/*.lock 登記"
expect_not "T-F1b 沒登記的 *.sh：內容不載入" rg1 "P=stray-marker"
expect "T-F1b 沒登記的 *.sh：登記過的包照常" rg1 "P=src"
rm -f "$RG/scripts/stack-config/stray.sh"
{ echo "${MK_OPEN} HEAD"; echo 'exit 1'; echo 'PRODUCT_DIRS=("merge-marker")'; echo "${MK_CLOSE} theirs"; } > "$RG/scripts/stack-config/python-agents.sh.merge"
mkdir -p "$RG/scripts/stack-config/sub"
printf 'PRODUCT_DIRS=("sub-marker")\n' > "$RG/scripts/stack-config/sub/evil.sh"
load rg2 "$RG" "$RG/scripts/config-loader.sh" ""
expect_clean "T-F1b 同步留下的 *.merge 與子資料夾裡的檔：一律不看、不報錯" rg2
expect_not "T-F1b 同步留下的 *.merge 與子資料夾裡的檔：內容不載入" rg2 "P=merge-marker" "P=sub-marker"
printf 'entry=9|file|gone.sh|scripts/stack-config/gone.sh|%s\n' "$FAKESHA" >> "$RG/.stack-packs/python-agents.lock"
load rg3 "$RG" "$RG/scripts/config-loader.sh" ""
expect_err "T-F1b 安裝紀錄登記了、檔案卻不在：載入錯誤" rg3 "${RGP}: scripts/stack-config/gone.sh: " "檔案卻不存在"
printf 'deleted=scripts/stack-config/gone.sh\n' >> "$RG/.stack-packs/python-agents.lock"
printf 'orphan=scripts/stack-config/old.sh\n' >> "$RG/.stack-packs/python-agents.lock"
printf 'PRODUCT_DIRS+=("orphan-row")\n' > "$RG/scripts/stack-config/old.sh"
load rg4 "$RG" "$RG/scripts/config-loader.sh" ""
expect_clean "T-F1b 記了 deleted= 的不在不算錯；orphan= 的照樣載入" rg4
expect "T-F1b orphan= 的包設定照樣載入" rg4 "P=orphan-row"
{ echo "pack=python-agents"; echo "${MK_OPEN} HEAD"; echo "entry=2|file|config.sh|scripts/stack-config/python-agents.sh|${FAKESHA}"
  echo "${MK_MID}"; echo "entry=2|file|config.sh|scripts/stack-config/python-agents.sh|${FAKESHA}1"; echo "${MK_CLOSE} other"
  echo "entry=7|file|x"; } > "$RG/.stack-packs/python-agents.lock"
load rg5 "$RG" "$RG/scripts/config-loader.sh" ""
expect_err "T-F1b 安裝紀錄有衝突標記：載入錯誤" rg5 "${RGP}: .stack-packs/python-agents.lock: " "衝突標記"
expect_err "T-F1b 安裝紀錄的 entry= 欄位不足：載入錯誤" rg5 "${RGP}: .stack-packs/python-agents.lock: 第 7 行" "欄位不足"
mv "$RG/.stack-packs" "$TMP/rg-packs-away"
load rg6 "$RG" "$RG/scripts/config-loader.sh" ""
expect_err "T-F1b 連 .stack-packs/ 都沒有、卻有包設定：每一份都是沒登記" rg6 "scripts/stack-config/python-agents.sh: " "沒有在 .stack-packs/*.lock 登記"
expect_not "T-F1b 連 .stack-packs/ 都沒有：包設定不載入" rg6 "P=src"

# ═════════ T-F1b：載入器本身語法錯 → 呼叫端拿不到 CONFIG_LOADER_OK=1（閘門據此 fail-closed）═════════
LB="$BOX/載入器壞了 LB"
mkroot "$LB"
awk '{ print } /^_CFG_SHOPTS=/ { print "if then fi" }' "$LOADER" > "$LB/scripts/config-loader.sh"
if grep -qx 'if then fi' "$LB/scripts/config-loader.sh"; then
  load lb1 "$LB" "$LB/scripts/config-loader.sh" "" "export CONFIG_LOADER_OK=1"
  expect "T-F1b 載入器本身語法錯（呼叫端環境裡原本就帶著 CONFIG_LOADER_OK=1）：source 完拿不到 OK=1" lb1 "OK=<unset>"
else
  err "T-F1b 做不出「語法錯的載入器」（找不到 _CFG_SHOPTS= 那一行；這支測試要跟著改）"
fi

# ═════════ 只增不減（第二道）：靜態規則被拿掉時，子 shell 比對照樣擋得到 ═════════
if [ -z "$NESTED" ]; then
  MUT_NOSTATIC="$TMP/mut-nostatic.sh"
  sed 's/^_cfg_lint_line() {.*/_cfg_lint_line() { return 0/' "$LOADER" > "$MUT_NOSTATIC"
  if ! grep -q '^_cfg_lint_line() { return 0$' "$MUT_NOSTATIC"; then
    err "只增不減：做不出「靜態規則全放行」的載入器（_cfg_lint_line 改名了？這支測試要跟著改）"
  else
    M="$BOX/只增不減 M"
    mkroot "$M" "$FW_GOOD" "$MUT_NOSTATIC"
    add_pack "$M" python-agents "$TMP/pack-real.sh"
    add_pack "$M" zz-bad "$TMP/pack-extra.sh"
    MP="$(phys "$M")"
    shrink_case() {  # shrink_case <說明> <原因關鍵字> <包設定內容>
      printf '%s\n' "$3" > "$M/scripts/stack-config/zz-bad.sh"
      load sh "$M" "$M/scripts/config-loader.sh" ""
      expect_err "只增不減（靜態規則拿掉後）${1}：子 shell 比對擋下" sh "${MP}: scripts/stack-config/zz-bad.sh: " "$2"
      expect_not "只增不減（靜態規則拿掉後）${1}：整份不載入" sh "P=evil" "PROJECT_NAME=hijack" "U=evil/*"
      expect "只增不減（靜態規則拿掉後）${1}：原本的值都還在" sh "P=server" "P=src" "PROJECT_NAME=測試專案" "N=pytest"
    }
    shrink_case "用 = 覆寫 PRODUCT_DIRS" "只增不減檢查沒過：PRODUCT_DIRS" 'PRODUCT_DIRS=("evil")'
    shrink_case "unset SKILL_PATH_GATES" "SKILL_PATH_GATES" 'unset SKILL_PATH_GATES'
    shrink_case "清空 NO_PIPE_COMMANDS" "NO_PIPE_COMMANDS" 'NO_PIPE_COMMANDS=()'
    shrink_case "改掉 WORKTREE_COPY_GLOBS 的舊值" "WORKTREE_COPY_GLOBS" 'WORKTREE_COPY_GLOBS=("evil" ".env")'
    shrink_case "改 PROJECT_NAME" "其他設定" 'PROJECT_NAME="hijack"'
    shrink_case "加 UI_PATH_GLOBS" "其他設定" 'UI_PATH_GLOBS+=("evil/*")'
    shrink_case "有 exit" "在子 shell 載入沒有跑完" 'exit 0'
    shrink_case "用到沒定義的變數" "UNDEFINED_SHRINK_Y" "PRODUCT_DIRS+=(\"${D}UNDEFINED_SHRINK_Y\")"
    printf 'PRODUCT_DIRS+=("fine-row")\n' > "$M/scripts/stack-config/zz-bad.sh"
    load sh "$M" "$M/scripts/config-loader.sh" ""
    expect_clean "只增不減：合格的 += 不誤擋" sh
    expect "只增不減：合格的 += 照樣載入" sh "P=fine-row"
  fi
fi

# ═════════ T-F1c（載入器那一半）：框架 NO_PIPE 預設 ═════════
load np1 "$A" "$AL" ""
np_miss=""
for c in "${FW_NP_DEFAULTS[@]}" "make check" "make ticket-lint"; do
  grep -qxF "N=${c}" "$TMP/np1.out" || np_miss="${np_miss}「${c}」"
done
if [ -z "$np_miss" ]; then ok "T-F1c 載入後 NO_PIPE_COMMANDS 含框架預設 10 筆＋設定檔原有的"; else err "T-F1c NO_PIPE_COMMANDS 少了 ${np_miss}"; show np1; fi
if uniq_vals np1 N; then ok "T-F1c NO_PIPE_COMMANDS 沒有重複"; else err "T-F1c NO_PIPE_COMMANDS 有重複：$(vals np1 N | sort | uniq -d | head -3)"; fi
printf '%s\n' "PRODUCT_DIRS=(\"server\")" > "$F/scripts/framework-config.sh"
printf 'NO_PIPE_COMMANDS=("make check-fast" "make check")\n' >> "$F/scripts/framework-config.sh"
load np2 "$F" "$F/scripts/config-loader.sh" ""
if [ "$(vals np2 N | grep -cxF 'make check-fast')" = 1 ] && uniq_vals np2 N; then
  ok "T-F1c 設定檔自己已經列了框架預設：不重複附加"
else
  err "T-F1c 設定檔自己已經列了 make check-fast：附加後應該只有一筆"; show np2
fi
printf '%s\n' "${MK_OPEN} HEAD" > "$F/scripts/framework-config.sh"
load np3 "$F" "$F/scripts/config-loader.sh" ""
np_miss=""
for c in "${FW_NP_DEFAULTS[@]}"; do grep -qxF "N=${c}" "$TMP/np3.out" || np_miss="${np_miss}「${c}」"; done
if [ -z "$np_miss" ]; then ok "T-F1c framework-config.sh 載入失敗時，框架預設 10 筆照樣附加"; else err "T-F1c 設定載入失敗時 NO_PIPE_COMMANDS 少了 ${np_miss}"; show np3; fi

# ═════════ CLI ═════════
clirun() {  # clirun <目前目錄> <參數…>：結果在 $TMP/cli.out、$TMP/cli.err、$cli_rc
  ( cd "$1" && shift && "$TBASH" "$@" ) >"$TMP/cli.out" 2>"$TMP/cli.err"
  cli_rc=$?
}
clirun / "$LOADER" --lint-pack-config "$TMP/pack-real.sh"
if [ "$cli_rc" = 0 ] && [ ! -s "$TMP/cli.out" ] && [ ! -s "$TMP/cli.err" ]; then ok "CLI --lint-pack-config 真實包設定：結束碼 0、不印東西"; else err "CLI --lint-pack-config 真實包設定應該合格，實得 ${cli_rc}：$(head -3 "$TMP/cli.err")"; fi
clirun / "$LOADER" --lint-pack-config "$TMP/pack-extra.sh"
if [ "$cli_rc" = 0 ]; then ok "CLI --lint-pack-config 含 = | * # ) 的字面值：合格"; else err "CLI --lint-pack-config 第二份樣本應該合格，實得 ${cli_rc}：$(head -3 "$TMP/cli.err")"; fi
clirun / "$LOADER" --lint-pack-config "$TMP/no-such-file.sh"
if [ "$cli_rc" = 2 ]; then ok "CLI --lint-pack-config 檔案不在：結束碼 2（不是合格）"; else err "CLI --lint-pack-config 檔案不在應該結束碼 2，實得 ${cli_rc}"; fi
clirun / "$LOADER" --lint-pack-config
if [ "$cli_rc" = 2 ]; then ok "CLI --lint-pack-config 沒給檔：結束碼 2"; else err "CLI --lint-pack-config 沒給檔應該結束碼 2，實得 ${cli_rc}"; fi

if [ -z "$NESTED" ]; then
  clirun / "$AL" --print "$A"
  np_n="$(wc -l < "$TMP/exp-A.N" | tr -d ' ')"
  s_n="$(wc -l < "$TMP/exp-A.S" | tr -d ' ')"
  p_line="PRODUCT_DIRS=$(paste -sd' ' "$TMP/exp-A.P")"
  w_line="WORKTREE_COPY_GLOBS=$(paste -sd' ' "$TMP/exp-A.W")"
  # NO_PIPE_COMMANDS：筆數＋逐筆（全形「｜」分隔）。BSD paste -d 不吃多位元組分隔字，用 bash 自己串
  np_list=""; np_sep=""
  while IFS= read -r np_l; do np_list="${np_list}${np_sep}${np_l}"; np_sep="｜"; done < "$TMP/exp-A.N"
  np_line="NO_PIPE_COMMANDS=${np_n}：${np_list}"
  if [ "$cli_rc" = 0 ] && grep -qxF "CONFIG_ROOT=${AP}" "$TMP/cli.out" && grep -qxF "$p_line" "$TMP/cli.out" \
    && grep -qxF "UI_PATH_GLOBS=web app/*.tsx" "$TMP/cli.out" \
    && grep -qxF "SKILL_PATH_GATES=${s_n}" "$TMP/cli.out" && grep -qxF "  $(head -1 "$TMP/exp-A.S")" "$TMP/cli.out" \
    && grep -qxF "$np_line" "$TMP/cli.out" && [ "$(tail -1 "$TMP/cli.out")" = "ERRORS:" ]; then
    ok "CLI --print：CONFIG_ROOT、PRODUCT_DIRS（空白分隔）、SKILL_PATH_GATES 筆數與逐筆、NO_PIPE_COMMANDS 筆數與逐筆（｜分隔、依序）、ERRORS:（沒錯時是最後一行）"
  else
    err "CLI --print 的格式不對（結束碼 ${cli_rc}；NO_PIPE_COMMANDS 預期：${np_line}）"; sed 's/^/      /' "$TMP/cli.out" | head -20 >&2
  fi
  # 「以 agent-status 印出為準」的值要真的印得出來：WORKTREE_COPY_GLOBS 跟 UI_PATH_GLOBS 同格式（空白分隔、依序）
  if grep -qxF "$w_line" "$TMP/cli.out" && [ "$(grep -c '^WORKTREE_COPY_GLOBS=' "$TMP/cli.out")" = 1 ]; then
    ok "CLI --print：WORKTREE_COPY_GLOBS 一行、空白分隔（設定檔的＋包附加的，依序）"
  else
    err "CLI --print 少了或印錯 WORKTREE_COPY_GLOBS（預期：${w_line}）"; sed 's/^/      /' "$TMP/cli.out" | head -20 >&2
  fi
  clirun / "$PK/scripts/config-loader.sh" --print
  if [ "$cli_rc" = 0 ] && grep -qxF "CONFIG_ROOT=${PKP}" "$TMP/cli.out" \
    && sed -n '/^ERRORS:$/,$p' "$TMP/cli.out" | grep -qF "${PKP}: scripts/stack-config/zz-bad.sh: "; then
    ok "CLI --print 不給根目錄＝載入器所在的根；有錯時 ERRORS: 之後逐行列出、結束碼仍是 0"
  else
    err "CLI --print（不給根目錄、有錯）不對（結束碼 ${cli_rc}）"; sed 's/^/      /' "$TMP/cli.out" | head -20 >&2
  fi
  clirun "$A" scripts/config-loader.sh --print
  if [ "$cli_rc" = 0 ] && grep -qxF "CONFIG_ROOT=${AP}" "$TMP/cli.out"; then ok "CLI 用相對路徑執行 --print：照樣載入"; else err "CLI 用相對路徑執行 --print 失敗（${cli_rc}）：$(head -3 "$TMP/cli.err")"; fi
  clirun / "$AL"
  if [ "$cli_rc" = 2 ] && grep -qF -- "--lint-pack-config" "$TMP/cli.err"; then ok "CLI 沒給參數：結束碼 2、印用法"; else err "CLI 沒給參數應該結束碼 2 並印用法，實得 ${cli_rc}"; fi
  clirun / "$AL" --bogus
  if [ "$cli_rc" = 2 ]; then ok "CLI 不認得的參數：結束碼 2"; else err "CLI 不認得的參數應該結束碼 2，實得 ${cli_rc}"; fi

  # ═════════ 呼叫端的 shell 狀態：載入前後一樣 ═════════
  load st1 "$A/src" "$AL" "" 'set -ef -o pipefail; set -C; shopt -s failglob nullglob nocasematch nocaseglob dotglob extglob; IFS=","' 'echo ALIVE'
  expect_clean "呼叫端開著 set -euf、noclobber、failglob、nullglob、nocasematch、extglob、IFS=,：載入成功、狀態原樣還原" st1
  for tag in P S W N; do
    expect_seq "呼叫端狀態很怪時：${tag} 類照樣正確" st1 "$tag" "$TMP/exp-A.$tag"
  done
  expect "呼叫端開著 set -e：載入後照樣往下跑" st1 "ALIVE"
  load st2 "$A" "$AL" "" 'unset IFS'
  expect_clean "呼叫端把 IFS unset 掉：載入後仍是 unset" st2

  # ═════════ cfg_union_root：工作區取聯集 ═════════
  C="$BOX/工作區 C"
  mkroot "$C" 'PRODUCT_DIRS=("server" "c-only")
UI_PATH_GLOBS=("c/*.vue")
SKILL_PATH_GATES=("ui-design|c/*.vue")
NO_PIPE_COMMANDS=("make check" "npm test")'
  add_pack "$C" zz-bad "$TMP/pack-extra.sh"
  printf 'PRODUCT_DIRS=("evil")\n' > "$C/scripts/stack-config/zz-bad.sh"
  CP="$(phys "$C")"
  export UNION_ROOT="$C"
  load un1 "$A" "$AL" "" 'set -e' 'cfg_union_root "$UNION_ROOT" && _urc=0 || _urc=$?; echo "URC=${_urc}"'
  expect "cfg_union_root：另一個根有錯 → 回 1、CONFIG_ROOT 不變" un1 "URC=1" "ROOT=${AP}" "STATE_POST=same"
  expect_err "cfg_union_root：另一個根的載入錯誤附加進來（開頭是那個根目錄）" un1 "${CP}: scripts/stack-config/zz-bad.sh: " "不准用 = 覆寫"
  expect "cfg_union_root：另一個根有、這邊沒有的元素附加進來" un1 "P=c-only" "U=c/*.vue" "S=ui-design|c/*.vue" "N=npm test" "U=web app/*.tsx"
  expect_not "cfg_union_root：另一個根壞掉的包不採用" un1 "P=evil"
  if uniq_vals un1 P && uniq_vals un1 N; then ok "cfg_union_root：兩邊都有的元素不重複"; else err "cfg_union_root：聯集後有重複的元素"; show un1; fi
  a_n="$(wc -l < "$TMP/exp-A.P" | tr -d ' ')"
  if [ "$(vals un1 P | head -n "$a_n")" = "$(cat "$TMP/exp-A.P")" ]; then ok "cfg_union_root：原本的值與順序不動，新的接在後面"; else err "cfg_union_root：原本的值或順序被動到"; show un1; fi
  rm -f "$C/scripts/stack-config/zz-bad.sh" "$C/.stack-packs/zz-bad.lock"
  load un2 "$A" "$AL" "" "" 'cfg_union_root "$UNION_ROOT" && _urc=0 || _urc=$?; echo "URC=${_urc}"'
  expect "cfg_union_root：另一個根沒錯 → 回 0" un2 "URC=0" "P=c-only" "STATE_POST=same"
  if [ -z "$(errs un2)" ]; then ok "cfg_union_root：另一個根沒錯 → 不多出錯誤"; else err "cfg_union_root：另一個根沒錯卻多了錯誤"; show un2; fi
  export UNION_ROOT="$BOX/不存在的工作區"
  load un3 "$A" "$AL" "" "" 'cfg_union_root "$UNION_ROOT" && _urc=0 || _urc=$?; echo "URC=${_urc}"'
  expect "cfg_union_root：根目錄不存在 → 回 1" un3 "URC=1"
  expect_err "cfg_union_root：根目錄不存在 → 錯誤點名那個路徑" un3 "$BOX/不存在的工作區: " "不存在"
  load un4 "$A" "$AL" "" "" 'cfg_union_root "" && _urc=0 || _urc=$?; echo "URC=${_urc}"'
  expect "cfg_union_root：沒給根目錄 → 回 1" un4 "URC=1"
  unset UNION_ROOT

  # ═════════ cfg_conservative_no_pipe：保守清單逐一列名（T-F1c 的「保守清單模式下包目標也擋」靠這份）═════════
  K="$BOX/保守清單 K"
  mkroot "$K" "NO_PIPE_COMMANDS=(\"make check\"
  \"npm run lint\")
${MK_OPEN} HEAD
PRODUCT_DIRS=(\"x\")
${MK_CLOSE} other"
  add_pack "$K" python-agents "$TMP/pack-real.sh"
  cp "$REPO/Makefile" "$K/Makefile"
  mkdir -p "$K/make"
  if [ -f "$REPO/stacks/python-agents/stack.mk" ]; then
    grep -v '^# stacks-original:' "$REPO/stacks/python-agents/stack.mk" > "$K/make/stack-python-agents.mk"
  else
    printf 'STACK_CHECKS += check-python-agents\npy-test: ## t\n\t@true\ncheck-python-agents: py-test\n\t@true\ncheck-fast-python-agents: py-test\n\t@true\n' > "$K/make/stack-python-agents.mk"
  fi
  export CONS_ROOT="$K"
  load cn1 / "$K/scripts/config-loader.sh" "" "" 'cfg_conservative_no_pipe "$CONS_ROOT" | sed "s/^/C=/"; cfg_conservative_no_pipe | sed "s/^/D=/"'
  expect_err "保守清單的前提：這個根的設定確實載入失敗" cn1 "scripts/framework-config.sh: " "衝突標記"
  expect "保守清單：框架預設、模板設定檔的預設、工具本名都在" cn1 \
    "C=make check" "C=make ticket-lint" "C=make check-fast" "C=make stack-sync" "C=make walkthrough-lint" \
    "C=make confirm-lint" "C=make confirm-lint-prod" "C=pytest" "C=ruff check" "C=npm test"
  expect "保守清單：包的目標（make/stack-*.mk）逐一列名" cn1 "C=make py-test" "C=make check-python-agents" "C=make check-fast-python-agents"
  expect "保守清單：壞掉的 framework-config.sh 裡 NO_PIPE_COMMANDS 寫到的字面值也列進來（跨行也抓得到）" cn1 "C=npm run lint"
  mk_miss=""
  for mk in "$K/Makefile" "$K/make/stack-python-agents.mk"; do
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      grep -qxF "C=make ${t}" "$TMP/cn1.out" || mk_miss="${mk_miss}「${t}」"
    done < <(grep -E '^[A-Za-z0-9_][A-Za-z0-9_.-]*([[:blank:]]+[A-Za-z0-9_][A-Za-z0-9_.-]*)*[[:blank:]]*:([^=]|$)' "$mk" \
      | sed 's/[[:blank:]]*:.*//' | tr -s ' \t' '\n\n')
  done
  if [ -z "$mk_miss" ]; then ok "保守清單：Makefile 與 make/stack-*.mk 的每個目標都在（跟 grep 抽出來的對答案）"; else err "保守清單少了這些目標：${mk_miss}"; fi
  if ! vals cn1 C | grep -q '[*?$]' && uniq_vals cn1 C; then ok "保守清單：沒有萬用字元、沒有重複"; else err "保守清單有萬用字元或重複"; show cn1; fi
  if [ "$(vals cn1 C)" = "$(vals cn1 D)" ]; then ok "保守清單：不給根目錄＝CONFIG_ROOT"; else err "保守清單：不給根目錄時跟給 CONFIG_ROOT 的結果不一樣"; fi
  unset CONS_ROOT

  # ═════════ 呼叫端整合：ticket-lint、new-worktree 經載入器讀設定 ═════════
  TL="$BOX/票務 lint"
  mkdir -p "$TL/scripts" "$TL/tickets"
  cp "$REPO/scripts/ticket-lint.sh" "$TL/scripts/"
  mkroot "$TL" "${MK_OPEN} HEAD"
  TL_OUT="$(TICKETS_DIR="$TL/tickets" TICKET_LINT_BASE=__no_such_ref__ "$TBASH" "$TL/scripts/ticket-lint.sh" 2>&1)"
  tl_rc=$?
  if [ "$tl_rc" = 0 ] && grep -qF "[ticket-lint][warn] 設定載入有錯" <<<"$TL_OUT" && grep -qF "scripts/framework-config.sh" <<<"$TL_OUT"; then
    ok "ticket-lint：設定檔壞掉 → 提醒（講出哪一份），結束碼不變"
  else
    err "ticket-lint：設定檔壞掉應該提醒且結束碼 0，實得 ${tl_rc}：$(head -3 <<<"$TL_OUT")"
  fi
  rm -f "$TL/scripts/config-loader.sh"
  TL_OUT="$(TICKETS_DIR="$TL/tickets" TICKET_LINT_BASE=__no_such_ref__ "$TBASH" "$TL/scripts/ticket-lint.sh" 2>&1)"
  tl_rc=$?
  if [ "$tl_rc" = 1 ] && grep -qF "config-loader.sh（設定載入器）不在" <<<"$TL_OUT"; then
    ok "ticket-lint：載入器不在 → 紅燈並講出原因"
  else
    err "ticket-lint：載入器不在應該紅燈，實得 ${tl_rc}：$(head -3 <<<"$TL_OUT")"
  fi

  NW="$BOX/開工作區 NW"
  mkroot "$NW"
  cp "$REPO/scripts/new-worktree.sh" "$NW/scripts/"
  printf 'PRODUCT_DIRS+=("src")\nWORKTREE_COPY_GLOBS+=(".env")\n' > "$TMP/pack-wt.sh"
  add_pack "$NW" wtpack "$TMP/pack-wt.sh"
  printf '.env\n.env.local\n.claude/worktrees/\n' > "$NW/.gitignore"
  printf 'SECRET=1\n' > "$NW/.env"
  printf 'LOCAL=1\n' > "$NW/.env.local"
  gq() { git -C "$NW" -c user.name=t -c user.email=t@t.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
  if gq init -q && gq symbolic-ref HEAD refs/heads/stage && gq config core.hooksPath /dev/null \
    && gq add -A && gq commit -q -m base; then
    NW_OUT="$(cd "$NW" && "$TBASH" scripts/new-worktree.sh T-1 2>&1)"
    nw_rc=$?
    if [ "$nw_rc" = 0 ] && [ -f "$NW/.claude/worktrees/T-1/.env" ] && [ -f "$NW/.claude/worktrees/T-1/.env.local" ]; then
      ok "new-worktree：設定檔的 WORKTREE_COPY_GLOBS 與包附加的都複製過去"
    else
      err "new-worktree：應該複製 .env（包）與 .env.local（設定檔），結束碼 ${nw_rc}：$(tail -5 <<<"$NW_OUT")"
    fi
    printf '%s\n' "${MK_OPEN} HEAD" > "$NW/scripts/framework-config.sh"
    NW_OUT="$(cd "$NW" && "$TBASH" scripts/new-worktree.sh T-2 2>&1)"
    nw_rc=$?
    if [ "$nw_rc" = 0 ] && grep -qF "設定載入有錯" <<<"$NW_OUT" && [ -f "$NW/.claude/worktrees/T-2/.env" ] \
      && [ ! -e "$NW/.claude/worktrees/T-2/.env.local" ]; then
      ok "new-worktree：設定檔壞掉 → 講出來；壞掉那份的不複製、包附加的照樣複製"
    else
      err "new-worktree：設定檔壞掉時的行為不對，結束碼 ${nw_rc}：$(tail -5 <<<"$NW_OUT")"
    fi
  else
    err "new-worktree：沙盒 repo 建不起來"
  fi

  # ═════════ 這個 repo 自己的設定 ═════════
  load repo "$REPO" "$REPO/scripts/config-loader.sh" ""
  expect_clean "這個 repo 自己的設定（framework-config.sh＋已安裝的包）載入沒有錯誤" repo
fi

# ═════════ T-F1d：載入器被改成「永遠成功」→ 這支必須紅 ═════════
if [ -z "$NESTED" ]; then
  mutant() {  # mutant <說明> <sed 運算式> <改完一定會出現的字串>
    local m="$TMP/mutant.$RANDOM.sh" rc
    sed "$2" "$LOADER" > "$m"
    if cmp -s "$LOADER" "$m" || ! grep -qF -- "$3" "$m"; then
      err "T-F1d ${1}：改壞的版本沒做出來（sed 沒對到；載入器改過寫法的話，這支測試要跟著改）"
      return
    fi
    CONFIG_LOADER_UNDER_TEST="$m" CONFIG_LOADER_TEST_NESTED=1 "$TBASH" "$SELF" >"$TMP/mutant.out" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      ok "T-F1d 載入器被改成${1} → 自我測試紅（$(grep -c '✗' "$TMP/mutant.out") 條失敗）"
    else
      err "T-F1d 載入器被改成${1}，自我測試卻是綠的"
    fi
  }
  # 對照組：原本的載入器跑同一組核心案例必須是綠的——下面每一種變紅，才能歸因於「改壞」
  CONFIG_LOADER_UNDER_TEST="$LOADER" CONFIG_LOADER_TEST_NESTED=1 "$TBASH" "$SELF" >"$TMP/mutant.out" 2>&1
  if [ $? -eq 0 ]; then
    ok "T-F1d 對照組：原本的載入器跑核心案例是綠的"
  else
    err "T-F1d 對照組：原本的載入器跑核心案例就紅了：$(grep '✗' "$TMP/mutant.out" | head -3)"
  fi
  mutant "「錯誤一律不記」（永遠成功）" 's/^_cfg_err() {.*/_cfg_err() { return 0/' '_cfg_err() { return 0'
  mutant "「載入完把錯誤清空」（永遠成功）" '$s/^return 0$/CONFIG_LOAD_ERRORS=""; return 0/' 'CONFIG_LOAD_ERRORS=""; return 0'
  mutant "「framework-config.sh 不驗證就載入」" 's/^_cfg_check_fw() {.*/_cfg_check_fw() { _cfg_fw_ok=1; return 0/' '_cfg_check_fw() { _cfg_fw_ok=1; return 0'
  mutant "「包設定的靜態規則一律放行」" 's/^_cfg_lint_line() {.*/_cfg_lint_line() { return 0/' '_cfg_lint_line() { return 0'
  mutant "「不附加框架 NO_PIPE 預設」" 's/for c in "\${_CFG_FW_NO_PIPE\[@\]}"; do/for c in; do/' 'for c in; do'
fi

if [ "$fail" = 0 ]; then
  [ -n "$NESTED" ] || echo "${T} 全部通過"
else
  echo "${T} ❌ 有失敗" >&2
  exit 1
fi
