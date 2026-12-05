#!/usr/bin/env bash
# config-loader.sh — 框架設定的唯一入口（框架 v5.1：技術棧選項包）。
#
# 讀 scripts/framework-config.sh（專案層設定）與已安裝技術棧包的設定（scripts/stack-config/<包>.sh），
# **驗證過才載入**；載入不了的一律記進 CONFIG_LOAD_ERRORS，讓閘門 fail-closed——
# 設定壞掉時「安靜地什麼都不擋」是這支要防的事（設定檔被合併衝突弄壞、包設定被改成 =、留了 exit……）。
# 模板不改 framework-config.sh 的內容與結構；包的設定只准「只增不減」地附加。
#
# ── 被 source（框架腳本都這樣用）──────────────────────────────────────────────────
#   . "<repo>/scripts/config-loader.sh" "<根目錄>"    # 根目錄可省略＝這支載入器所在 repo 的根
#   ⚠️ 呼叫端自己有位置參數（$1…）時，一定要明確傳根目錄：沒傳的話 source 會沿用呼叫端的 $1，被當成根目錄。
#   ⚠️ 在腳本最上層 source，不要包在函式裡（framework-config.sh 若用 declare，在函式裡會變成區域變數）。
#   載入後的變數：
#     PROJECT_NAME TICKET_PREFIX TICKET_RULES_SINCE HEALTH_URL            （先給預設值：""、TK、""、""）
#     PRODUCT_DIRS UI_PATH_GLOBS SKILL_PATH_GATES WORKTREE_COPY_GLOBS NO_PIPE_COMMANDS（陣列，預設空）
#     CONFIG_LOADER_OK=1   走完流程就設（不論有沒有錯）。沒設＝載入器不在或壞了：呼叫端要當成載入失敗。
#     CONFIG_LOAD_ERRORS   換行分隔，每行「<來源根目錄>: <檔>: <原因>」；沒有錯＝空字串。
#     CONFIG_ROOT          載入的根目錄（實體路徑）。
#   回傳 0（走完流程；有沒有錯看 CONFIG_LOAD_ERRORS）。不會 exit；呼叫端的 shell 狀態
#   （set -e／-u／-f 等旗標、pipefail、glob 類 shopt、IFS、目前目錄）原樣還原。
#   source 之後可用的函式：
#     cfg_union_root <另一個根目錄>
#         在子 shell 載入那個根目錄的設定，把它的 PRODUCT_DIRS、UI_PATH_GLOBS、SKILL_PATH_GATES、
#         NO_PIPE_COMMANDS 裡目前沒有的元素附加進來（聯集）；它的載入錯誤附加到 CONFIG_LOAD_ERRORS
#         （每行開頭就是那個根目錄）。那邊有錯回 1、沒錯回 0。CONFIG_ROOT 不變。
#     cfg_conservative_no_pipe [根目錄]
#         設定載入失敗時 check-pipe-gate 用的保守清單，每行一筆（逐一列名、不用萬用字元）：
#         模板 framework-config.sh 的預設、框架預設、常見檢查工具本名、Makefile 與 make/stack-*.mk 的每個目標
#         （make <目標>），再加上 framework-config.sh 與 scripts/stack-config/*.sh 裡 NO_PIPE_COMMANDS 寫到的字面值。
#         根目錄省略＝CONFIG_ROOT。
#
# ── 被執行（CLI）────────────────────────────────────────────────────────────────
#   bash scripts/config-loader.sh --lint-pack-config <檔>
#       用下面的靜態規則檢查一份包設定：合格 exit 0（不印東西）；不合格 exit 1，stderr 每行
#       「<檔>: 第 N 行：<原因>（這一行：<內容>）」；檔案不在或讀不到 exit 2。
#   bash scripts/config-loader.sh --print [根目錄]
#       印出載入後的實際值與錯誤（agent-status 用），exit 0（有沒有錯看 ERRORS: 之後）：
#         CONFIG_ROOT=<實體路徑>
#         PRODUCT_DIRS=<以空白分隔>
#         UI_PATH_GLOBS=<以空白分隔>
#         SKILL_PATH_GATES=<筆數>
#           <每筆一行，前面兩個空白>
#         NO_PIPE_COMMANDS=<筆數>：<逐筆，以「｜」分隔>
#         WORKTREE_COPY_GLOBS=<以空白分隔>
#         ERRORS:
#         <每個錯誤一行，沒有錯就沒有>
#
# ── 載入步驟 ──────────────────────────────────────────────────────────────────────
#   1. 所有設定變數先設成預設值。
#   2. framework-config.sh：掃衝突標記 → bash -n → 子 shell `bash -u -c '. <檔>; echo <哨兵>'`
#      （用 `;` 不用 `&&`：專案最後一行是 `[ -f x ] && . x` 時不誤判）；拿不到哨兵＝載入錯誤、整份不載入。
#      通過才在本行程 source（目前目錄暫時切到根目錄，讓檔內的相對路徑跟呼叫端在哪裡無關）。
#      驗證與載入都用 PATH 上的 bash（不寫死 /bin/bash）。
#   3. 包設定：只讀 .stack-packs/*.lock 登記過（entry= 第 4 欄、orphan=）的 scripts/stack-config/<包>.sh；
#      那個資料夾裡其他 *.sh ＝載入錯誤；*.merge 一律不看（同步衝突由 pending 管）。
#      entry= 登記了、檔案卻不在（也沒記 deleted=）＝載入錯誤。lock 有衝突標記＝載入錯誤。
#      每份包設定：
#        a. 靜態規則（載入當下、--lint-pack-config、裝包、同步同一套）：每行只能是空行、整行註解，或
#           `<白名單陣列>+=(` 一個以上雙引號字面值 `)`；白名單＝PRODUCT_DIRS、SKILL_PATH_GATES、
#           NO_PIPE_COMMANDS、WORKTREE_COPY_GLOBS；字面值內不准 $、反引號、反斜線、雙引號，也不准空字串
#           （| = * 都可以）；字面值以外不准任何字元（含行尾註解）。靜態規則沒過的檔**不執行**。
#        b. 只增不減：子 shell 裡 source，前後比對四個陣列——舊元素必須是新陣列的前綴，其他設定不能變。
#        c. 兩道都過才在本行程 source。一份壞了不影響其他包。
#   4. 附加框架的 NO_PIPE 預設（已經有的不重複加）。
#   5. CONFIG_LOADER_OK=1，還原呼叫端的 shell 狀態。
# 修復例外（設定壞掉時哪些檔還能改）由閘門判斷，不在這裡。
#
# 測試：scripts/config-loader-test.sh（已知壞設定必須產生錯誤、真實包設定必須通過；
# 這支被改成「永遠成功」時那支會紅）。

# 第一件事：拿掉（可能從外面帶進來的）OK 旗標——這支本身壞掉、半路停下時，呼叫端才看得出來沒載入
unset CONFIG_LOADER_OK

# ── 常數 ─────────────────────────────────────────────────────────────────────────
# 框架自己的 NO_PIPE 預設：由載入器附加，不寫進 framework-config.sh（避免跟 setup 改的那一行衝突）
_CFG_FW_NO_PIPE=("make check-fast" "make stack-install" "make stack-sync" "make stack-pack-lint"
  "make conflict-lint" "make stack-guard" "make dup-lint" "make walkthrough-lint"
  "make confirm-lint" "make confirm-lint-prod")
# 保守清單的「工具本名」：設定載入不了時，這些常見檢查工具接管線照樣擋
_CFG_TOOL_NAMES=("pytest" "ruff check" "ruff format" "pyright" "mypy" "ty check"
  "alembic check" "alembic upgrade" "alembic downgrade" "uv sync" "uv lock"
  "npm test" "pnpm test" "yarn test" "go test" "cargo test")
_CFG_RE_ASSIGN='^([A-Za-z_][A-Za-z0-9_]*)(\+?=)(.*)$'
_CFG_RE_MAKE_RULE='^([A-Za-z0-9_][A-Za-z0-9_.-]*([[:blank:]]+[A-Za-z0-9_][A-Za-z0-9_.-]*)*)[[:blank:]]*::?([^=]|$)'
_CFG_SHOPTS="failglob nullglob nocaseglob nocasematch dotglob extglob expand_aliases xpg_echo globstar lastpipe"

# ── 呼叫端 shell 狀態：記下、改成載入器要的、還原 ─────────────────────────────────
# 記在 _cfg_sv_*。公開函式先把這些名字宣告成 local，記錄就不會互相蓋掉。
_cfg_shell_enter() {
  _cfg_sv_flags="$-"
  set +e
  if [ -n "${IFS+x}" ]; then _cfg_sv_ifs_set=1; _cfg_sv_ifs="$IFS"; else _cfg_sv_ifs_set=0; _cfg_sv_ifs=""; fi
  IFS=$' \t\n'  # 先換回預設，下面的 for 才會照空白拆
  _cfg_sv_pipefail=0
  if shopt -qo pipefail; then _cfg_sv_pipefail=1; fi
  _cfg_sv_posix=0
  if shopt -qo posix; then _cfg_sv_posix=1; fi
  _cfg_sv_shopt=" "
  local o
  for o in $_CFG_SHOPTS; do
    if shopt -q "$o" 2>/dev/null; then _cfg_sv_shopt="${_cfg_sv_shopt}${o} "; fi
  done
  _cfg_shell_normal
}

_cfg_shell_normal() {  # 載入器自己要的狀態（framework-config.sh 改過也拉回來）
  set +e +u +f +C +a +k
  set +o posix
  shopt -u failglob nullglob nocaseglob nocasematch dotglob 2>/dev/null
  IFS=$' \t\n'
}

_cfg_shell_leave() {
  # 順序有講究：所有 case 比對都在還原 nocasematch 之前做完（不然 *E* 會對到小寫的 e）；
  # set -e 放最後（還原之後不再跑任何可能失敗的指令）。
  local o L want_e=0 on="" off=""
  case "$_cfg_sv_flags" in *e*) want_e=1 ;; esac
  for L in a b f h k u v x B C E H P T; do
    case "$_cfg_sv_flags" in
      *"$L"*) case "$-" in *"$L"*) ;; *) set "-$L" ;; esac ;;
      *) case "$-" in *"$L"*) set "+$L" ;; esac ;;
    esac
  done
  for o in $_CFG_SHOPTS; do
    case "$_cfg_sv_shopt" in
      *" $o "*) on="$on $o" ;;
      *) off="$off $o" ;;
    esac
  done
  for o in $off; do shopt -u "$o" 2>/dev/null; done
  for o in $on; do shopt -s "$o" 2>/dev/null; done
  if [ "$_cfg_sv_pipefail" = 1 ]; then set -o pipefail; else set +o pipefail; fi
  if [ "$_cfg_sv_posix" = 1 ]; then set -o posix; else set +o posix; fi
  if [ "$_cfg_sv_ifs_set" = 1 ]; then IFS="$_cfg_sv_ifs"; else unset IFS; fi
  if [ "$want_e" = 1 ]; then set -e; else set +e; fi
}

# ── 小工具 ───────────────────────────────────────────────────────────────────────
_cfg_err() {  # _cfg_err <相對根目錄的檔> <原因>
  local nl=$'\n'
  CONFIG_LOAD_ERRORS="${CONFIG_LOAD_ERRORS:-}${CONFIG_LOAD_ERRORS:+$nl}${CONFIG_ROOT}: $1: $2"
}

_cfg_oneline() {  # _cfg_oneline <文字> [檔名] → _cfg_1l：拿掉「檔名: 」前綴、換行併成一行、太長截斷
  local t="$1" f="${2:-}"
  [ -n "$f" ] && t="${t//"$f": /}"
  t="${t//$'\r'/}"
  t="${t//$'\n'/ ／ }"
  [ "${#t}" -gt 300 ] && t="${t:0:300}…"
  _cfg_1l="$t"
}

_cfg_has() {  # _cfg_has <值> <元素…>：值在元素裡回 0
  local v="$1" e
  shift
  for e in "$@"; do
    [ "$e" = "$v" ] && return 0
  done
  return 1
}

_cfg_ensure_vars() {  # 設定變數一定在（framework-config.sh 把它 unset 掉也補回預設）
  declare -p PRODUCT_DIRS >/dev/null 2>&1 || PRODUCT_DIRS=()
  declare -p UI_PATH_GLOBS >/dev/null 2>&1 || UI_PATH_GLOBS=()
  declare -p SKILL_PATH_GATES >/dev/null 2>&1 || SKILL_PATH_GATES=()
  declare -p WORKTREE_COPY_GLOBS >/dev/null 2>&1 || WORKTREE_COPY_GLOBS=()
  declare -p NO_PIPE_COMMANDS >/dev/null 2>&1 || NO_PIPE_COMMANDS=()
  [ -n "${PROJECT_NAME+x}" ] || PROJECT_NAME=""
  [ -n "${TICKET_PREFIX+x}" ] || TICKET_PREFIX="TK"
  [ -n "${TICKET_RULES_SINCE+x}" ] || TICKET_RULES_SINCE=""
  [ -n "${HEALTH_URL+x}" ] || HEALTH_URL=""
}

_cfg_locate() {  # 這支載入器的實體路徑（_CFG_SELF）與它所在 repo 的根（_CFG_HOME_ROOT）
  local src="${BASH_SOURCE[0]}" dir base
  dir="${src%/*}"
  [ "$dir" = "$src" ] && dir="."
  [ -z "$dir" ] && dir="/"
  base="${src##*/}"
  dir="$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd -P)" || dir=""
  if [ -n "$dir" ]; then
    _CFG_SELF="${dir%/}/$base"
    _CFG_HOME_ROOT="${dir%/*}"
    [ -z "$_CFG_HOME_ROOT" ] && _CFG_HOME_ROOT="/"
  else
    _CFG_SELF="$src"
    _CFG_HOME_ROOT=""
  fi
}

# ── 包設定的靜態規則 ─────────────────────────────────────────────────────────────
_cfg_lint_line() {  # _cfg_lint_line <一行> → 合格回 0；不合格回 1，原因放 _cfg_why
  local line="$1" rest name op body lit content word tail n=0 ws=$' \t'
  _cfg_why=""
  case "$line" in
    *$'\r'*) _cfg_why="含 CR 字元（Windows 換行）：請存成 LF 換行"; return 1 ;;
  esac
  rest="${line#"${line%%[!$ws]*}"}"
  [ -z "$rest" ] && return 0
  case "$rest" in
    '#'*) return 0 ;;
  esac
  case "$line" in
    '<<<<<<<'|'<<<<<<< '*|'>>>>>>>'|'>>>>>>> '*|'|||||||'|'||||||| '*|'=======')
      _cfg_why="沒解掉的 git 衝突標記"; return 1 ;;
  esac
  if [[ $rest =~ $_CFG_RE_ASSIGN ]]; then
    name="${BASH_REMATCH[1]}"
    op="${BASH_REMATCH[2]}"
    body="${BASH_REMATCH[3]}"
  else
    word="${rest%%[$ws;]*}"
    case "$word" in
      unset) _cfg_why="不准 unset（包設定只准 +=，只增不減）" ;;
      exit|return) _cfg_why="不准 ${word}" ;;
      declare|typeset|local|export|readonly) _cfg_why="不准 ${word}（只准 <白名單陣列>+=( \"…\" )）" ;;
      source|.) _cfg_why="不准載入其他檔案（${word}）" ;;
      *) _cfg_why="只准空行、整行註解，或 <白名單陣列>+=( \"…\" )" ;;
    esac
    return 1
  fi
  case "$name" in
    PRODUCT_DIRS|SKILL_PATH_GATES|NO_PIPE_COMMANDS|WORKTREE_COPY_GLOBS) ;;
    *)
      _cfg_why="${name} 不在白名單（包設定只准對 PRODUCT_DIRS、SKILL_PATH_GATES、NO_PIPE_COMMANDS、WORKTREE_COPY_GLOBS 用 +=）"
      return 1 ;;
  esac
  if [ "$op" = "=" ]; then
    _cfg_why="不准用 = 覆寫 ${name}（只准 +=，只增不減）"; return 1
  fi
  case "$body" in
    '('*) ;;
    *) _cfg_why="不准字串 +=（要寫成 ${name}+=( \"…\" )）"; return 1 ;;
  esac
  rest="${body#(}"
  while :; do
    rest="${rest#"${rest%%[!$ws]*}"}"
    case "$rest" in
      '')
        _cfg_why="缺少收尾的 )（每一行要自成完整的 ${name}+=( \"…\" )，不能跨行）"; return 1 ;;
      ')'*)
        tail="${rest#)}"
        tail="${tail#"${tail%%[!$ws]*}"}"
        if [ -n "$tail" ]; then
          case "$tail" in
            '#'*) _cfg_why="字面值以外不准任何字元：行尾註解（註解請寫成獨立一行）" ;;
            *) _cfg_why="字面值以外不准任何字元：) 後面還有「${tail}」" ;;
          esac
          return 1
        fi
        if [ "$n" -eq 0 ]; then _cfg_why="至少要有一個雙引號字面值"; return 1; fi
        return 0 ;;
      '"'*)
        lit="${rest#\"}"
        case "$lit" in
          *'"'*) ;;
          *) _cfg_why="雙引號沒有收尾（字面值不能跨行）"; return 1 ;;
        esac
        content="${lit%%\"*}"
        case "$content" in
          *'$'*) _cfg_why="字面值內不准 \$（變數、\$( ) 都不行）：\"${content}\""; return 1 ;;
          *'`'*) _cfg_why="字面值內不准反引號：\"${content}\""; return 1 ;;
          *'\'*) _cfg_why="字面值內不准反斜線（含跳脫的雙引號）：\"${content}\""; return 1 ;;
          '') _cfg_why="不准空字串字面值 \"\""; return 1 ;;
        esac
        rest="${lit#*\"}"
        case "$rest" in
          ''|[$ws]*|')'*) ;;
          *) _cfg_why="字面值之間要用空白隔開：\"${content}\" 後面直接接了「${rest%%[$ws)]*}」"; return 1 ;;
        esac
        n=$((n + 1)) ;;
      "'"*)
        _cfg_why="只准雙引號字面值（不准單引號）"; return 1 ;;
      '$'*)
        _cfg_why="字面值以外不准 \$（變數、\$( ) 都不行）"; return 1 ;;
      '`'*)
        _cfg_why="字面值以外不准反引號"; return 1 ;;
      *)
        word="${rest%%[$ws)]*}"
        _cfg_why="字面值以外不准任何字元：未加引號的「${word}」（萬用字元、路徑都要放進雙引號）"; return 1 ;;
    esac
  done
}

_cfg_lint_file() {  # _cfg_lint_file <檔> → 合格回 0；不合格回 1，_cfg_lint_errs＝每行「第 N 行：<原因>（這一行：<內容>）」
  local LC_ALL=C line n=0 nl=$'\n'
  _cfg_lint_errs=""
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    _cfg_lint_line "$line" && continue
    _cfg_lint_errs="${_cfg_lint_errs}${_cfg_lint_errs:+$nl}第 ${n} 行：${_cfg_why}（這一行：${line//$'\r'/}）"
  done < "$1"
  [ -z "$_cfg_lint_errs" ]
}

# ── framework-config.sh 的驗證 ────────────────────────────────────────────────────
_cfg_check_fw() {  # 通過設 _cfg_fw_ok=1
  local f="$CONFIG_ROOT/scripts/framework-config.sh" rel="scripts/framework-config.sh"
  local line n=0 hits="" out rc sentinel
  _cfg_fw_ok=0
  if [ ! -e "$f" ]; then
    _cfg_err "$rel" "檔案不存在（框架設定一定要有這一份；從版控還原：git checkout -- ${rel}）"
    return 1
  fi
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    _cfg_err "$rel" "不是可讀的一般檔案"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "${line%$'\r'}" in
      '<<<<<<<'|'<<<<<<< '*|'>>>>>>>'|'>>>>>>> '*|'|||||||'|'||||||| '*|'=======')
        hits="${hits}${hits:+、}${n}" ;;
    esac
  done < "$f"
  if [ -n "$hits" ]; then
    _cfg_err "$rel" "第 ${hits} 行有沒解掉的 git 衝突標記（<<<<<<<、=======、>>>>>>>；整份沒有載入）"
    return 1
  fi
  if ! command -v bash >/dev/null 2>&1; then
    _cfg_err "$rel" "PATH 上找不到 bash，沒辦法驗證（整份沒有載入）"
    return 1
  fi
  # bash -n 有任何輸出都算語法錯誤：macOS 內建的 bash 3.2 遇到「括號沒收尾」只印訊息、結束碼仍是 0，
  # source 時也一樣印完就往下走（哨兵照樣印得出來），整份設定就這樣安靜地沒有載入。
  out="$(command bash -n "$f" 2>&1 </dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ] || [ -n "$out" ]; then
    _cfg_oneline "$out" "$f"
    _cfg_err "$rel" "語法錯誤（bash -n；整份沒有載入）：${_cfg_1l:-結束碼 ${rc}}"
    return 1
  fi
  sentinel="__CONFIG_LOADER_SENTINEL_${RANDOM}${RANDOM}__"
  out="$(CDPATH='' cd -- "$CONFIG_ROOT" 2>/dev/null \
    && command env -u SHELLOPTS -u BASHOPTS -u BASH_ENV -u ENV -u POSIXLY_CORRECT \
      bash -u -c ". \"\$1\"; echo ${sentinel}" config-loader "$f" </dev/null 2>&1)"
  case "$out" in
    *"$sentinel") ;;
    *)
      _cfg_oneline "$out" "$f"
      _cfg_err "$rel" "載入沒有跑完（exit、用到沒定義的變數、或 set -e 之下有指令失敗；整份沒有載入）：${_cfg_1l:-沒有錯誤訊息}"
      return 1 ;;
  esac
  _cfg_fw_ok=1
}

# ── 包設定：找出登記過的、套靜態規則 ───────────────────────────────────────────────
_cfg_collect_packs() {  # 結果：_cfg_packs＝通過靜態規則、要載入的包設定（絕對路徑）
  local root="$CONFIG_ROOT" lock lrel line n t k field dest f rel conflict nl=$'\n'
  local reg="$nl" ent="$nl" del="$nl" seen="$nl"
  _cfg_packs=()
  [ "${_cfg_root_ok:-0}" = 1 ] || return 0
  for lock in "$root"/.stack-packs/*.lock; do
    [ -f "$lock" ] || continue
    lrel=".stack-packs/${lock##*/}"
    n=0
    conflict=""
    while IFS= read -r line || [ -n "$line" ]; do
      n=$((n + 1))
      line="${line%$'\r'}"
      dest=""
      case "$line" in
        '<<<<<<<'|'<<<<<<< '*|'>>>>>>>'|'>>>>>>> '*|'|||||||'|'||||||| '*|'=======')
          conflict="${conflict}${conflict:+、}${n}"
          continue ;;
        entry=*)
          t="${line#entry=}"
          k=0
          while :; do
            k=$((k + 1))
            field="${t%%|*}"
            [ "$k" -eq 4 ] && dest="$field"
            case "$t" in *'|'*) t="${t#*|}" ;; *) break ;; esac
          done
          if [ "$k" -lt 4 ]; then
            _cfg_err "$lrel" "第 ${n} 行 entry= 欄位不足（格式：序號|file 或 block|原稿|目的地|sha256）"
            continue
          fi ;;
        orphan=*) dest="${line#orphan=}" ;;
        deleted=*) del="${del}${line#deleted=}${nl}"; continue ;;
        *) continue ;;
      esac
      case "$dest" in
        scripts/stack-config/*/*) ;;
        scripts/stack-config/*.sh)
          reg="${reg}${dest}${nl}"
          case "$line" in entry=*) ent="${ent}${dest}${nl}" ;; esac ;;
      esac
    done < "$lock"
    [ -n "$conflict" ] && _cfg_err "$lrel" "第 ${conflict} 行有沒解掉的 git 衝突標記（安裝紀錄要先解完）"
  done
  for f in "$root"/scripts/stack-config/*.sh; do
    [ -e "$f" ] || continue
    rel="scripts/stack-config/${f##*/}"
    case "$reg" in
      *"$nl$rel$nl"*) ;;
      *)
        _cfg_err "$rel" "沒有在 .stack-packs/*.lock 登記：只載入安裝紀錄登記過的包設定（這份沒有載入；不是包的設定就搬走，是的話重跑 make stack-install 或 make stack-sync）"
        continue ;;
    esac
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then
      _cfg_err "$rel" "不是可讀的一般檔案"
      continue
    fi
    if ! _cfg_lint_file "$f"; then
      t="$_cfg_lint_errs"
      while [ -n "$t" ]; do
        _cfg_err "$rel" "${t%%"$nl"*}（整份沒有載入）"
        case "$t" in *"$nl"*) t="${t#*"$nl"}" ;; *) t="" ;; esac
      done
      continue
    fi
    _cfg_packs+=("$f")
  done
  t="${ent#"$nl"}"
  while [ -n "$t" ]; do
    dest="${t%%"$nl"*}"
    t="${t#*"$nl"}"
    case "$seen" in *"$nl$dest$nl"*) continue ;; esac
    seen="${seen}${dest}${nl}"
    [ -e "$root/$dest" ] && continue
    case "$del" in *"$nl$dest$nl"*) continue ;; esac
    _cfg_err "$dest" "安裝紀錄登記了這份包設定，檔案卻不存在（從版控還原，或重跑 make stack-sync）"
  done
}

# ── 包設定：只增不減（子 shell 裡 source 前後比對）────────────────────────────────
_cfg_snapshot() {  # 四個陣列各串成一個字串（D/U＝有沒有宣告），其他設定串成 _cfg_snap_x
  local e s=$'\037'
  _cfg_snap_p="U"; declare -p PRODUCT_DIRS >/dev/null 2>&1 && _cfg_snap_p="D"
  for e in ${PRODUCT_DIRS[@]+"${PRODUCT_DIRS[@]}"}; do _cfg_snap_p="${_cfg_snap_p}${e}${s}"; done
  _cfg_snap_s="U"; declare -p SKILL_PATH_GATES >/dev/null 2>&1 && _cfg_snap_s="D"
  for e in ${SKILL_PATH_GATES[@]+"${SKILL_PATH_GATES[@]}"}; do _cfg_snap_s="${_cfg_snap_s}${e}${s}"; done
  _cfg_snap_n="U"; declare -p NO_PIPE_COMMANDS >/dev/null 2>&1 && _cfg_snap_n="D"
  for e in ${NO_PIPE_COMMANDS[@]+"${NO_PIPE_COMMANDS[@]}"}; do _cfg_snap_n="${_cfg_snap_n}${e}${s}"; done
  _cfg_snap_w="U"; declare -p WORKTREE_COPY_GLOBS >/dev/null 2>&1 && _cfg_snap_w="D"
  for e in ${WORKTREE_COPY_GLOBS[@]+"${WORKTREE_COPY_GLOBS[@]}"}; do _cfg_snap_w="${_cfg_snap_w}${e}${s}"; done
  _cfg_snap_x="U"; declare -p UI_PATH_GLOBS >/dev/null 2>&1 && _cfg_snap_x="D"
  for e in ${UI_PATH_GLOBS[@]+"${UI_PATH_GLOBS[@]}"}; do _cfg_snap_x="${_cfg_snap_x}${e}${s}"; done
  _cfg_snap_x="${_cfg_snap_x}|${PROJECT_NAME-<未設>}${s}${TICKET_PREFIX-<未設>}${s}${TICKET_RULES_SINCE-<未設>}${s}${HEALTH_URL-<未設>}"
}

_cfg_pack_dyn_child() (  # 子 shell：source 前後比對，印哨兵或「沒過」標記（case 不能直接寫在 $( ) 裡：bash 3.2 會解析錯）
  _cfg_snapshot
  b_p="$_cfg_snap_p"; b_s="$_cfg_snap_s"; b_n="$_cfg_snap_n"; b_w="$_cfg_snap_w"; b_x="$_cfg_snap_x"
  set -u
  . "$1" </dev/null 2>&1
  set +u
  _cfg_snapshot
  bad=""
  case "$_cfg_snap_p" in "$b_p"*) ;; *) bad="${bad} PRODUCT_DIRS" ;; esac
  case "$_cfg_snap_s" in "$b_s"*) ;; *) bad="${bad} SKILL_PATH_GATES" ;; esac
  case "$_cfg_snap_n" in "$b_n"*) ;; *) bad="${bad} NO_PIPE_COMMANDS" ;; esac
  case "$_cfg_snap_w" in "$b_w"*) ;; *) bad="${bad} WORKTREE_COPY_GLOBS" ;; esac
  [ "$_cfg_snap_x" = "$b_x" ] || bad="${bad} 其他設定（UI_PATH_GLOBS、PROJECT_NAME、TICKET_PREFIX、TICKET_RULES_SINCE、HEALTH_URL）"
  if [ -n "$bad" ]; then printf '\n%s%s' "$3" "$bad"; else printf '\n%s' "$2"; fi
)

_cfg_pack_dyn_ok() {  # _cfg_pack_dyn_ok <包設定> → 過了回 0；沒過記錯、回 1
  local f="$1" rel="scripts/stack-config/${1##*/}" out
  local sentinel="__CONFIG_LOADER_PACK_${RANDOM}${RANDOM}__" mark="__CONFIG_LOADER_SHRINK__"
  out="$(_cfg_pack_dyn_child "$f" "$sentinel" "$mark")"
  case "$out" in
    *"$sentinel") return 0 ;;
    *"$mark"*)
      _cfg_err "$rel" "只增不減檢查沒過：${out##*"$mark" } 原有的值被改掉、拿掉或重設（包設定只准 +=；整份沒有載入）"
      return 1 ;;
    *)
      _cfg_oneline "$out" "$f"
      _cfg_err "$rel" "在子 shell 載入沒有跑完（exit、用到沒定義的變數…；整份沒有載入）：${_cfg_1l:-沒有錯誤訊息}"
      return 1 ;;
  esac
}

# ── 載入流程（source 時依序呼叫；載入檔案的那幾步在最上層做，不包在函式裡）────────────
_cfg_begin() {  # _cfg_begin <根目錄，可空>
  _cfg_shell_enter
  _cfg_sv_pwd="$PWD"
  if [ -n "${OLDPWD+x}" ]; then _cfg_sv_oldpwd_set=1; _cfg_sv_oldpwd="$OLDPWD"; else _cfg_sv_oldpwd_set=0; fi
  unset CONFIG_LOADER_OK
  CONFIG_LOAD_ERRORS=""
  CONFIG_ROOT=""
  PROJECT_NAME=""
  TICKET_PREFIX="TK"
  TICKET_RULES_SINCE=""
  HEALTH_URL=""
  PRODUCT_DIRS=()
  UI_PATH_GLOBS=()
  SKILL_PATH_GATES=()
  WORKTREE_COPY_GLOBS=()
  NO_PIPE_COMMANDS=()
  _cfg_fw_ok=0
  _cfg_root_ok=0
  _cfg_packs=()
  _cfg_locate
  if [ -n "${1:-}" ]; then
    CONFIG_ROOT="$(CDPATH='' cd -- "$1" 2>/dev/null && pwd -P)" || CONFIG_ROOT=""
    if [ -z "$CONFIG_ROOT" ]; then
      CONFIG_ROOT="$1"
      _cfg_err "（根目錄）" "指定的根目錄不存在或進不去（從有位置參數的腳本 source 時要明確傳根目錄）"
      return 0
    fi
  else
    CONFIG_ROOT="$_CFG_HOME_ROOT"
    if [ -z "$CONFIG_ROOT" ]; then
      CONFIG_ROOT="${BASH_SOURCE[0]}"
      _cfg_err "（根目錄）" "找不到載入器所在的 repo 根目錄"
      return 0
    fi
  fi
  _cfg_root_ok=1
  _cfg_check_fw
  return 0
}

_cfg_restore_pwd() {  # framework-config.sh 載入完（它自己 cd 過也一樣）回到呼叫端的目錄
  [ "$PWD" = "$_cfg_sv_pwd" ] || CDPATH='' cd -- "$_cfg_sv_pwd" 2>/dev/null
  if [ "$_cfg_sv_oldpwd_set" = 1 ]; then OLDPWD="$_cfg_sv_oldpwd"; else unset OLDPWD; fi
}

_cfg_after_fw() {
  _cfg_shell_normal
  _cfg_restore_pwd
  _cfg_ensure_vars
  _cfg_collect_packs
}

_cfg_end() {
  local c
  _cfg_shell_normal
  _cfg_ensure_vars
  for c in "${_CFG_FW_NO_PIPE[@]}"; do
    _cfg_has "$c" ${NO_PIPE_COMMANDS[@]+"${NO_PIPE_COMMANDS[@]}"} || NO_PIPE_COMMANDS+=("$c")
  done
  CONFIG_LOADER_OK=1
  _cfg_shell_leave
  unset _cfg_f _cfg_packs _cfg_fw_ok _cfg_root_ok _cfg_why _cfg_1l _cfg_lint_errs \
    _cfg_sv_flags _cfg_sv_pipefail _cfg_sv_posix _cfg_sv_shopt _cfg_sv_ifs_set _cfg_sv_ifs \
    _cfg_sv_pwd _cfg_sv_oldpwd_set _cfg_sv_oldpwd \
    _cfg_snap_p _cfg_snap_s _cfg_snap_n _cfg_snap_w _cfg_snap_x
}

# ── 公開函式 ─────────────────────────────────────────────────────────────────────
_cfg_dump() (  # _cfg_dump <根目錄>：子 shell 載入另一個根目錄，結果以 NUL 分隔印出（cfg_union_root 用）
  . "$_CFG_SELF" "$1" </dev/null >/dev/null 2>&1
  for _cfg_e in ${PRODUCT_DIRS[@]+"${PRODUCT_DIRS[@]}"}; do printf 'P:%s\0' "$_cfg_e"; done
  for _cfg_e in ${UI_PATH_GLOBS[@]+"${UI_PATH_GLOBS[@]}"}; do printf 'U:%s\0' "$_cfg_e"; done
  for _cfg_e in ${SKILL_PATH_GATES[@]+"${SKILL_PATH_GATES[@]}"}; do printf 'S:%s\0' "$_cfg_e"; done
  for _cfg_e in ${NO_PIPE_COMMANDS[@]+"${NO_PIPE_COMMANDS[@]}"}; do printf 'N:%s\0' "$_cfg_e"; done
  _cfg_t="${CONFIG_LOAD_ERRORS:-}"
  while [ -n "$_cfg_t" ]; do
    printf 'E:%s\0' "${_cfg_t%%$'\n'*}"
    case "$_cfg_t" in *$'\n'*) _cfg_t="${_cfg_t#*$'\n'}" ;; *) _cfg_t="" ;; esac
  done
  [ "${CONFIG_LOADER_OK:-}" = 1 ] && printf 'K:\0'
  return 0
)

cfg_union_root() {  # cfg_union_root <另一個根目錄>
  local _cfg_sv_flags _cfg_sv_pipefail _cfg_sv_posix _cfg_sv_shopt _cfg_sv_ifs_set _cfg_sv_ifs
  _cfg_shell_enter
  local other="${1:-}" rec tag val got=0 rc=0 nl=$'\n'
  local before="${CONFIG_LOAD_ERRORS:-}"
  if [ -z "$other" ]; then
    CONFIG_LOAD_ERRORS="${CONFIG_LOAD_ERRORS:-}${CONFIG_LOAD_ERRORS:+$nl}${CONFIG_ROOT:-?}: （cfg_union_root）: 沒有給要聯集的根目錄"
  elif [ -z "${_CFG_SELF:-}" ] || [ ! -f "$_CFG_SELF" ]; then
    CONFIG_LOAD_ERRORS="${CONFIG_LOAD_ERRORS:-}${CONFIG_LOAD_ERRORS:+$nl}${other}: （載入器）: 找不到載入器本身（${_CFG_SELF:-未知}），沒辦法載入這個根目錄"
  else
    while IFS= read -r -d '' rec; do
      tag="${rec%%:*}"
      val="${rec#*:}"
      case "$tag" in
        P) _cfg_has "$val" ${PRODUCT_DIRS[@]+"${PRODUCT_DIRS[@]}"} || PRODUCT_DIRS+=("$val") ;;
        U) _cfg_has "$val" ${UI_PATH_GLOBS[@]+"${UI_PATH_GLOBS[@]}"} || UI_PATH_GLOBS+=("$val") ;;
        S) _cfg_has "$val" ${SKILL_PATH_GATES[@]+"${SKILL_PATH_GATES[@]}"} || SKILL_PATH_GATES+=("$val") ;;
        N) _cfg_has "$val" ${NO_PIPE_COMMANDS[@]+"${NO_PIPE_COMMANDS[@]}"} || NO_PIPE_COMMANDS+=("$val") ;;
        E)
          case "$nl${CONFIG_LOAD_ERRORS:-}$nl" in
            *"$nl$val$nl"*) ;;
            *) CONFIG_LOAD_ERRORS="${CONFIG_LOAD_ERRORS:-}${CONFIG_LOAD_ERRORS:+$nl}${val}" ;;
          esac ;;
        K) got=1 ;;
      esac
    done < <(_cfg_dump "$other")
    if [ "$got" != 1 ]; then
      CONFIG_LOAD_ERRORS="${CONFIG_LOAD_ERRORS:-}${CONFIG_LOAD_ERRORS:+$nl}${other}: （載入器）: 在子 shell 載入這個根目錄沒有跑完"
    fi
  fi
  [ "${CONFIG_LOAD_ERRORS:-}" = "$before" ] || rc=1
  _cfg_shell_leave
  return "$rc"
}

_cfg_emit() {  # 保守清單：印一筆（重複的不印；_cfg_seen 由呼叫端初始化）
  [ -n "$1" ] || return 0
  case "$_cfg_seen" in *$'\n'"$1"$'\n'*) return 0 ;; esac
  _cfg_seen="${_cfg_seen}${1}"$'\n'
  printf '%s\n' "$1"
}

_cfg_make_targets() {  # _cfg_make_targets <mk 檔>：每個目標印成「make <目標>」
  local line t
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ $_CFG_RE_MAKE_RULE ]] || continue
    for t in ${BASH_REMATCH[1]}; do _cfg_emit "make $t"; done
  done < "$1"
}

_cfg_np_literals() {  # _cfg_np_literals <設定檔>：NO_PIPE_COMMANDS 指定式裡的引號字面值（不執行、只看文字）
  local line rest lit inarr=0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [ "$inarr" = 0 ]; then
      rest="${line#"${line%%[![:blank:]]*}"}"
      case "$rest" in
        'NO_PIPE_COMMANDS=('*|'NO_PIPE_COMMANDS+=('*) inarr=1; rest="${rest#*(}" ;;
        *) continue ;;
      esac
    else
      rest="$line"
    fi
    while [ -n "$rest" ]; do
      case "$rest" in
        '"'*)
          rest="${rest#\"}"
          case "$rest" in *'"'*) lit="${rest%%\"*}"; rest="${rest#*\"}"; _cfg_emit "$lit" ;; *) rest="" ;; esac ;;
        "'"*)
          rest="${rest#\'}"
          case "$rest" in *"'"*) lit="${rest%%\'*}"; rest="${rest#*\'}"; _cfg_emit "$lit" ;; *) rest="" ;; esac ;;
        ')'*) inarr=0; rest="" ;;
        '#'*) rest="" ;;
        *) rest="${rest#?}" ;;
      esac
    done
  done < "$1"
}

cfg_conservative_no_pipe() (  # cfg_conservative_no_pipe [根目錄]
  _cfg_shell_normal
  _cfg_root="${1:-${CONFIG_ROOT:-${_CFG_HOME_ROOT:-}}}"
  _cfg_seen=$'\n'
  for _cfg_c in "make check" "make ticket-lint" "${_CFG_FW_NO_PIPE[@]}" "${_CFG_TOOL_NAMES[@]}"; do
    _cfg_emit "$_cfg_c"
  done
  [ -n "$_cfg_root" ] || return 0
  for _cfg_f in "$_cfg_root/Makefile" "$_cfg_root"/make/stack-*.mk; do
    [ -f "$_cfg_f" ] && [ -r "$_cfg_f" ] && _cfg_make_targets "$_cfg_f"
  done
  for _cfg_f in "$_cfg_root/scripts/framework-config.sh" "$_cfg_root"/scripts/stack-config/*.sh; do
    [ -f "$_cfg_f" ] && [ -r "$_cfg_f" ] && _cfg_np_literals "$_cfg_f"
  done
  return 0
)

# ── CLI ──────────────────────────────────────────────────────────────────────────
_cfg_usage() {
  cat <<'USAGE'
用法：
  bash scripts/config-loader.sh --lint-pack-config <檔>   用包設定的靜態規則檢查一份檔（合格 0、不合格 1、檔案不在 2）
  bash scripts/config-loader.sh --print [根目錄]          印出載入後的實際值與錯誤
  . scripts/config-loader.sh [根目錄]                    （給腳本 source：載入設定）
USAGE
}

_cfg_print() {
  local e np="" sep=""
  printf 'CONFIG_ROOT=%s\n' "${CONFIG_ROOT:-}"
  printf 'PRODUCT_DIRS=%s\n' "${PRODUCT_DIRS[*]+${PRODUCT_DIRS[*]}}"
  printf 'UI_PATH_GLOBS=%s\n' "${UI_PATH_GLOBS[*]+${UI_PATH_GLOBS[*]}}"
  printf 'SKILL_PATH_GATES=%s\n' "${#SKILL_PATH_GATES[@]}"
  for e in ${SKILL_PATH_GATES[@]+"${SKILL_PATH_GATES[@]}"}; do printf '  %s\n' "$e"; done
  # 逐筆用全形「｜」串成一行（指令本身常含空白，用空白分隔會分不出每一筆的邊界）
  for e in ${NO_PIPE_COMMANDS[@]+"${NO_PIPE_COMMANDS[@]}"}; do np="${np}${sep}${e}"; sep="｜"; done
  printf 'NO_PIPE_COMMANDS=%s：%s\n' "${#NO_PIPE_COMMANDS[@]}" "$np"
  printf 'WORKTREE_COPY_GLOBS=%s\n' "${WORKTREE_COPY_GLOBS[*]+${WORKTREE_COPY_GLOBS[*]}}"
  printf 'ERRORS:\n'
  [ -n "${CONFIG_LOAD_ERRORS:-}" ] && printf '%s\n' "$CONFIG_LOAD_ERRORS"
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${_cfg_cli_active:-}" != 1 ]; then
  _cfg_cli_active=1
  case "${1:-}" in
    --lint-pack-config)
      if [ "$#" -ne 2 ] || [ -z "$2" ]; then _cfg_usage >&2; exit 2; fi
      if [ ! -f "$2" ] || [ ! -r "$2" ]; then
        echo "[config-loader] 找不到或讀不到：$2" >&2
        exit 2
      fi
      if _cfg_lint_file "$2"; then exit 0; fi
      _cfg_t="$_cfg_lint_errs"
      while [ -n "$_cfg_t" ]; do
        printf '%s: %s\n' "$2" "${_cfg_t%%$'\n'*}" >&2
        case "$_cfg_t" in *$'\n'*) _cfg_t="${_cfg_t#*$'\n'}" ;; *) _cfg_t="" ;; esac
      done
      exit 1 ;;
    --print)
      if [ "$#" -gt 2 ]; then _cfg_usage >&2; exit 2; fi
      . "${BASH_SOURCE[0]}" "${2:-}"
      _cfg_print
      exit 0 ;;
    -h|--help)
      _cfg_usage
      exit 0 ;;
    *)
      _cfg_usage >&2
      exit 2 ;;
  esac
fi

# ── source 模式 ──────────────────────────────────────────────────────────────────
_cfg_begin "${1:-}"
if [ "${_cfg_fw_ok:-0}" = 1 ]; then
  # 目前目錄暫時切到根目錄（跟驗證時一樣）；呼叫端的目錄已經不在了就不切（切了回不去）
  if [ ! -d "$_cfg_sv_pwd" ]; then
    . "$CONFIG_ROOT/scripts/framework-config.sh" </dev/null >/dev/null 2>&1
  elif CDPATH='' cd -- "$CONFIG_ROOT" 2>/dev/null; then
    . "$CONFIG_ROOT/scripts/framework-config.sh" </dev/null >/dev/null 2>&1
  else
    _cfg_err "scripts/framework-config.sh" "進不了根目錄，沒有載入"
  fi
fi
_cfg_after_fw
for _cfg_f in ${_cfg_packs[@]+"${_cfg_packs[@]}"}; do
  if _cfg_pack_dyn_ok "$_cfg_f"; then
    . "$_cfg_f" </dev/null >/dev/null 2>&1
  fi
done
_cfg_end
return 0
