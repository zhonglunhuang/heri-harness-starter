#!/usr/bin/env bash
# PreToolUse hook（matcher: Edit|Write|MultiEdit|NotebookEdit）：skill 閘門——「動這些路徑前，先在這個 session 套對應的 skill」。
#
# 檔名沿用 ui-design-gate-hook.sh：框架 v5.1 之前它只管「動 UI 前先套 ui-design」，一般化之後
# 管所有 skill，但改名會讓既有專案的 settings、文件、測試一起斷掉，所以檔名不改。
#
# 哪些路徑要先套哪個 skill（設定一律經 scripts/config-loader.sh 載入）：
#   ・SKILL_PATH_GATES 每筆 "skill名|路徑樣式"（例：包加的 "agent-safety|src/*/agents/*"）；
#   ・UI_PATH_GLOBS 每筆視同 "ui-design|<樣式>"（舊設定照用）。
#   樣式是相對 repo 根目錄的 shell 樣式，`*` 會跨 / 比對整段路徑；比對不分大小寫。
# 放行（不跨 skill）：
#   ・cache/.skill-ok.<skill>.<session key>：ui-design-mark-hook.sh 在 Skill 工具成功之後留的標記，只開那個 skill；
#   ・cache/<skill>-override：使用者同意「這次不是這類工作」後 touch 的逃生門，只開那個 skill；
#   ・舊標記 cache/.ui-design-ok.<key> 與 cache/ui-design-override 只開 ui-design 那幾列。
#   一個檔命中好幾列時，每個 skill 都要各自滿足；擋下的訊息列出缺的 skill 與各自的 override 檔名。
# 工作區：設定、標記、override 都取主目錄 ∪ 工作區（被寫的檔在 .claude/worktrees/<名>/ 底下時）。
# 路徑一律先換成實體路徑再比：閘門自己的根目錄用 `pwd -P`、要寫的檔用 realpath（檔案還不存在時
# 解析最近的已存在父目錄）、合併 //、解析 . 與 ..，再逐段不分大小寫比對。
# 載入失敗（載入器不存在、沒跑完、沒設 CONFIG_LOADER_OK、回報錯誤）或 SKILL_PATH_GATES 有格式不對的筆
# → fail-closed：repo 內的寫入一律擋下（修復例外同 ticket-gate-hook.sh；載入器本身不在例外）。
# 要求的 skill 這個 session 叫不到（只裝在工作區、或根本沒裝）→ 訊息指引到哪裡開 session、或先合流。
#
# 另有設定 lint（給 stack-pack-lint／stack-guard 這類檢查呼叫，不是 hook 用法）：
#   bash scripts/ui-design-gate-hook.sh --lint [根目錄] [--require-hits]
#   查每筆 SKILL_PATH_GATES：一個 |、skill 名稱、樣式格式、skill 已安裝（.claude/skills/<skill>/SKILL.md）；
#   --require-hits（骨架建好之後才加）：每個 skill 至少有一列樣式命中版控裡的檔。
#
# 邊界（誠實聲明）：hook 只能靠路徑判斷，無法真的分辨這次修改是不是「UI 設計」——
# 對畫面層檔案的純邏輯／錯字修正也會被擋，此時經使用者同意後 touch 對應的 override 放行、完事刪除。
# Bash 寫檔不經過這道閘門；子代理與主 session 共用 session id（標記互通）。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

# ── 載入設定：在子 shell 裡 source 載入器（第一個根），再把其他根聯集進來，結果讀回本 shell ──
# 子 shell 隔開：載入器（或它讀的設定）中途 exit、改了 shell 選項，都波及不到閘門本身；
# 載入器的 stderr 照樣印出來（不丟），stdout 只放 NUL 分隔的結果紀錄。
# 這一段與 ticket-gate-hook.sh、check-pipe-gate-hook.sh 的同名段落必須一致。
load_config_child() {  # load_config_child <根…>
  # 區域變數用少見的名字：專案的 framework-config.sh 是在這個函式裡被 source 的（經載入器），
  # 它在最上層設的變數（含 declare 宣告的陣列）落在這個函式的範圍——同名就會互相蓋掉。
  local __lc_first="$1" __lc_a __lc_n __lc_v __lc_r
  shift
  unset CONFIG_LOADER_OK CONFIG_LOAD_ERRORS PRODUCT_DIRS UI_PATH_GLOBS SKILL_PATH_GATES NO_PIPE_COMMANDS
  # shellcheck disable=SC1090,SC1091
  . "$__lc_first/scripts/config-loader.sh" "$__lc_first" >&2
  set +e
  for __lc_r in "$@"; do
    if ! declare -F cfg_union_root >/dev/null; then
      printf 'ERR\t%s\0' "${__lc_first}/scripts/config-loader.sh: 沒有 cfg_union_root（載入器介面不符），合併不了 ${__lc_r} 的設定"
      break
    fi
    cfg_union_root "$__lc_r" >&2
  done
  for __lc_a in PRODUCT_DIRS UI_PATH_GLOBS SKILL_PATH_GATES NO_PIPE_COMMANDS; do
    eval "__lc_n=\${#$__lc_a[@]}"  # 載入器沒定義這個陣列 → set -u 下在這裡中止 → 讀不到 END → 當成失敗
    [ "$__lc_n" -gt 0 ] || continue
    eval "for __lc_v in \"\${$__lc_a[@]}\"; do printf '%s\t%s\0' \"\$__lc_a\" \"\$__lc_v\"; done"
  done
  printf 'OK\t%s\0' "${CONFIG_LOADER_OK:-}"
  printf 'ERR\t%s\0' "${CONFIG_LOAD_ERRORS:-}"
  printf 'END\t\0'
}
load_config() {  # load_config <根…>；讀回四個陣列，LOAD_FAIL＝失敗原因（一行一筆、含位置；空＝成功）
  local loader="$1/scripts/config-loader.sh" rec tag val ended="" ok=""
  PRODUCT_DIRS=(); UI_PATH_GLOBS=(); SKILL_PATH_GATES=(); NO_PIPE_COMMANDS=(); LOAD_FAIL=""
  if [ ! -f "$loader" ]; then
    LOAD_FAIL="${loader}: 載入器不存在"
    return 0
  fi
  while IFS= read -r -d '' rec; do
    tag="${rec%%$'\t'*}"; val="${rec#*$'\t'}"
    case "$tag" in
      PRODUCT_DIRS) PRODUCT_DIRS+=("$val") ;;
      UI_PATH_GLOBS) UI_PATH_GLOBS+=("$val") ;;
      SKILL_PATH_GATES) SKILL_PATH_GATES+=("$val") ;;
      NO_PIPE_COMMANDS) NO_PIPE_COMMANDS+=("$val") ;;
      OK) ok="$val" ;;
      ERR) [ -z "$val" ] || LOAD_FAIL="${LOAD_FAIL}${val}"$'\n' ;;
      END) ended=1 ;;
    esac
  done < <(load_config_child "$@" </dev/null)
  if [ -z "$ended" ]; then
    LOAD_FAIL="${LOAD_FAIL}${loader}: 載入器沒有跑完（語法錯誤、少了變數、或載入途中結束了 shell；細節看上面的錯誤輸出）"$'\n'
  elif [ "$ok" != 1 ]; then
    LOAD_FAIL="${LOAD_FAIL}${loader}: 載入器跑完了，卻沒有設 CONFIG_LOADER_OK=1"$'\n'
  fi
  LOAD_FAIL="${LOAD_FAIL%$'\n'}"
}

# 修復例外（框架 v5.1.0）：設定壞了也要能改的檔。比對不分大小寫。
# 這一段與 ticket-gate-hook.sh 的同名段落必須一致。
pending_lists() {  # pending_lists <樹根> <REL>：同步進行中的 .stack-packs/*.pending 列了這個 .merge（或它的原檔）
  local p
  for p in "$1"/.stack-packs/*.pending; do
    [ -f "$p" ] || continue
    python3 - "$p" "$1" "$2" <<'PYEOF' && return 0
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
tree, rel = sys.argv[2], sys.argv[3]
orig = rel[: -len(".merge")]
for cand in (rel, orig, tree + "/" + rel, tree + "/" + orig):
    if cand and re.search(r"(?:^|[\s|=:,\"'])" + re.escape(cand) + r"(?:$|[\s|=:,\"'])", text, re.M | re.I):
        sys.exit(0)
sys.exit(1)
PYEOF
  done
  return 1
}
is_repair_path() {  # is_repair_path <REL> <樹根>
  local rc=1
  shopt -s nocasematch
  case "$1" in
    scripts/framework-config.sh) rc=0 ;;
    scripts/stack-config/*/*) rc=1 ;;
    scripts/stack-config/*.sh) rc=0 ;;
    .stack-packs/*) rc=0 ;;
    *.merge) pending_lists "$2" "$1" && rc=0 ;;
  esac
  shopt -u nocasematch
  return $rc
}

# ── SKILL_PATH_GATES 一筆的格式（hook 與 --lint 共用）──
gate_entry_problem() {  # gate_entry_problem <一筆>：印出哪裡不對；沒問題什麼都不印
  local e="$1" skill pat c
  case "$e" in
    *"|"*) ;;
    *) echo "少了「|」：每筆寫成 \"skill名|路徑樣式\""; return ;;
  esac
  skill="${e%%|*}"; pat="${e#*|}"
  case "$pat" in *"|"*) echo "「|」只能有一個"; return ;; esac
  case "$skill" in
    "") echo "skill 名稱是空的"; return ;;
    *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) echo "skill 名稱「${skill}」只能用小寫英文、數字與 -"; return ;;
  esac
  case "$pat" in
    "") echo "路徑樣式是空的"; return ;;
    /*) echo "路徑樣式要相對 repo 根目錄，不能以 / 開頭"; return ;;
    */) echo "路徑樣式不能以 / 結尾（要比對到檔案，例：src/*/agents/*）"; return ;;
    " "*|*" ") echo "路徑樣式前後不能有空白"; return ;;
    *$'\n'*|*$'\t'*) echo "路徑樣式不能有換行或 tab"; return ;;
  esac
  case "/$pat/" in
    */./*|*/../*) echo "路徑樣式不能有「.」或「..」這一段"; return ;;
    *//*) echo "路徑樣式不能有連續的 /"; return ;;
  esac
  for c in '\' '$' '`' '"' "'"; do
    case "$pat" in *"$c"*) echo "路徑樣式不能有 ${c}"; return ;; esac
  done
}
locate_entry() {  # locate_entry <一筆>：寫在哪個檔第幾行（給錯誤訊息用）
  local e="$1" r f n out=""
  for r in "${ROOTS[@]}"; do
    for f in "$r/scripts/framework-config.sh" "$r"/scripts/stack-config/*.sh; do
      [ -f "$f" ] || continue
      n="$(grep -nF -- "\"$e\"" "$f" 2>/dev/null | head -1 | cut -d: -f1)"
      [ -n "$n" ] || n="$(grep -nF -- "$e" "$f" 2>/dev/null | head -1 | cut -d: -f1)"
      [ -n "$n" ] && out="${out:+${out}、}${f}:${n}"
    done
  done
  printf '%s' "${out:-找不到寫在哪個檔，用 bash scripts/config-loader.sh --print 看實際值}"
}
path_matches() {  # path_matches <REL> <樣式>：shell 樣式、* 跨 /、不分大小寫
  local rc=1
  shopt -s nocasematch
  # shellcheck disable=SC2254
  case "$1" in $2) rc=0 ;; esac
  shopt -u nocasematch
  return $rc
}

# ── 設定 lint：bash scripts/ui-design-gate-hook.sh --lint [根目錄] [--require-hits] ──
if [ "${1:-}" = "--lint" ]; then
  shift
  lint_root="$ROOT"; require_hits=0
  for a in "$@"; do
    case "$a" in
      --require-hits) require_hits=1 ;;
      *) lint_root="$(cd "$a" 2>/dev/null && pwd -P)" || { echo "[skill-gate-lint] ✗ 找不到根目錄：${a}" >&2; exit 2; } ;;
    esac
  done
  ROOTS=("$lint_root")
  load_config "$lint_root"
  if [ -n "$LOAD_FAIL" ]; then
    printf '[skill-gate-lint] ✗ 設定載入失敗：\n%s\n' "$LOAD_FAIL" | sed '2,$s/^/  /' >&2
    exit 1
  fi
  bad=0; SKILLS=()
  if [ ${#SKILL_PATH_GATES[@]} -gt 0 ]; then
    for e in "${SKILL_PATH_GATES[@]}"; do
      why="$(gate_entry_problem "$e")"
      if [ -n "$why" ]; then
        echo "[skill-gate-lint] ✗ SKILL_PATH_GATES「${e}」：${why}（$(locate_entry "$e")）" >&2
        bad=1; continue
      fi
      s="${e%%|*}"
      seen=0
      if [ ${#SKILLS[@]} -gt 0 ]; then for x in "${SKILLS[@]}"; do [ "$x" = "$s" ] && seen=1; done; fi
      [ "$seen" = 1 ] && continue
      SKILLS+=("$s")
      if [ ! -f "$lint_root/.claude/skills/$s/SKILL.md" ]; then
        echo "[skill-gate-lint] ✗ ${s} 沒有安裝（找不到 .claude/skills/${s}/SKILL.md）：SKILL_PATH_GATES 要求它，這個專案卻啟動不了（$(locate_entry "$e")）" >&2
        bad=1
      fi
    done
  fi
  if [ "$require_hits" = 1 ] && [ ${#SKILLS[@]} -gt 0 ]; then
    FILES=()
    while IFS= read -r f; do FILES+=("$f"); done < <(git -C "$lint_root" ls-files 2>/dev/null)
    for s in "${SKILLS[@]}"; do
      hit=0
      for e in "${SKILL_PATH_GATES[@]}"; do
        [ "${e%%|*}" = "$s" ] || continue
        if [ ${#FILES[@]} -gt 0 ]; then
          for f in "${FILES[@]}"; do path_matches "$f" "${e#*|}" && { hit=1; break 2; }; done
        fi
      done
      [ "$hit" = 1 ] || { echo "[skill-gate-lint] ✗ ${s} 的路徑樣式一個版控裡的檔都沒命中：骨架建好之後每個 skill 至少要有一列命中，不然閘門形同虛設（樣式寫錯、或檔案放錯地方）" >&2; bad=1; }
    done
  fi
  [ "$bad" = 0 ] || exit 1
  echo "[skill-gate-lint] OK（SKILL_PATH_GATES ${#SKILL_PATH_GATES[@]} 筆、skill ${#SKILLS[@]} 個）"
  exit 0
fi

# ── 要寫的檔在哪：python 直接讀 stdin（先把 stdin 讀完再做任何判斷，不然送資料的那一端會收到 broken pipe）──
# 輸出：狀態（none｜outside｜inside｜error）；inside 之後依序是 session key、REL、所在樹根、工作區根、
# 工作區名、主目錄、hook cwd 所在的工作區、要載入設定的根目錄（一行一個，第一個是閘門自己的根）。
# 這一段與 ticket-gate-hook.sh 的同名段落必須一致；session key 的算法與 ui-design-mark-hook.sh 一致。
read -r -d '' PY_WHERE <<'PYEOF' || true
import json, os, re, sys, time, unicodedata

def comps(p):
    return [c for c in p.split("/") if c not in ("", ".")]

def k(s):
    return unicodedata.normalize("NFC", s).casefold()

def under(p, root):
    """p 在 root 底下（不含 root 本身）→ 剩下的元件；否則 None。逐段、不分大小寫。"""
    pc, rc = comps(p), comps(root)
    if len(pc) <= len(rc) or any(k(a) != k(b) for a, b in zip(pc, rc)):
        return None
    return pc[len(rc):]

def main_of(root):
    """閘門自己的根若是工作區（<主目錄>/.claude/worktrees/<名>），主目錄在上三層"""
    rc = comps(root)
    if len(rc) >= 3 and k(rc[-3]) == ".claude" and k(rc[-2]) == "worktrees":
        return "/" + "/".join(rc[:-3])
    return root

def on_disk(parent, name):
    """工作區名稱用磁碟上的寫法：不分大小寫的檔案系統上，大小寫打錯也是同一個資料夾"""
    try:
        for e in os.listdir(parent):
            if k(e) == k(name):
                return e
    except OSError:
        pass
    return name

def worktree(rest, main):
    """rest＝相對主目錄的元件；落在 .claude/worktrees/<名>/ 底下 → (工作區根, 名稱, 工作區內的元件)"""
    if len(rest) >= 3 and k(rest[0]) == ".claude" and k(rest[1]) == "worktrees":
        name = on_disk(main + "/.claude/worktrees", rest[2])
        return main + "/.claude/worktrees/" + name, name, rest[3:]
    return "", "", rest

try:
    d = json.load(sys.stdin)
except Exception:
    print("none")
    sys.exit(0)
ti = d.get("tool_input") if isinstance(d, dict) else None
ti = ti if isinstance(ti, dict) else {}
fp = ti.get("file_path") or ti.get("notebook_path") or ""
if not isinstance(fp, str) or not fp:
    print("none")
    sys.exit(0)
try:
    root = os.path.realpath(sys.argv[1])
    main = main_of(root)
    cwd = d.get("cwd") if isinstance(d.get("cwd"), str) else ""
    p = os.path.realpath(os.path.join(cwd if os.path.isabs(cwd) else os.getcwd(), fp))
    rest = under(p, main)
    if rest is None:
        print("outside")
        sys.exit(0)
    wt, name, rel = worktree(rest, main)
    if not rel:  # 寫的就是工作區資料夾本身
        wt, name, rel = "", "", rest
    cwd_wt = ""
    if cwd:
        crest = under(os.path.realpath(cwd), main)
        if crest is not None:
            cwd_wt = worktree(crest, main)[0]
    sid = d.get("session_id") if isinstance(d.get("session_id"), str) else ""
    sid = re.sub(r"[^A-Za-z0-9._-]", "_", sid.strip())
    roots = []
    for r in (root, main, wt):
        if r and all(k(r) != k(x) for x in roots):
            roots.append(r)
    out = ["inside", sid or "day-" + time.strftime("%Y%m%d"), "/".join(rel), wt or main, wt, name, main, cwd_wt] + roots
    if any("\n" in f or "\r" in f for f in out):
        print("error")
        print("路徑裡有換行字元")
    else:
        print("\n".join(out))
except Exception as e:
    print("error")
    print((type(e).__name__ + ": " + str(e)).replace("\n", " "))
PYEOF

W=()
while IFS= read -r line; do W+=("$line"); done <<EOF
$(python3 -c "$PY_WHERE" "$ROOT" 2>/dev/null)
EOF
case "${W[0]:-none}" in
  inside) ;;
  error)
    echo "[skill-gate] 判斷不了要寫入的路徑（${W[1]:-}）——先擋下；確認路徑沒問題後換個寫法再試。" >&2
    exit 2 ;;
  *) exit 0 ;;  # none：非檔案類工具、讀不懂的輸入；outside：repo 外的檔案不歸這個閘門管
esac
KEY="${W[1]}"; REL="${W[2]}"; TREE="${W[3]}"; MAIN="${W[6]}"; CWD_WT="${W[7]}"
ROOTS=("${W[@]:8}")
[ ${#ROOTS[@]} -gt 0 ] || ROOTS=("$ROOT")

fail_closed() {  # fail_closed <原因（多行）>：修復例外放行，其餘擋下
  is_repair_path "$REL" "$TREE" && exit 0
  cat >&2 <<EOF
[skill-gate] 設定有問題，閘門改成全擋（fail-closed）：${REL} 的修改已被擋下。
原因與位置：
$(printf '%s\n' "$1" | sed 's/^/  /')
修好設定之前，repo 內只准改這些（修復例外）：
  scripts/framework-config.sh、scripts/stack-config/*.sh、.stack-packs/ 底下的檔、
  同步進行中（.stack-packs/*.pending）列出的 *.merge
載入器本身（scripts/config-loader.sh）壞了不在例外：用 git checkout -- scripts/config-loader.sh 還原。
修完用 bash scripts/config-loader.sh --print 確認沒有錯誤。
EOF
  exit 2
}

load_config "${ROOTS[@]}"
[ -z "$LOAD_FAIL" ] || fail_closed "$LOAD_FAIL"

# 每一列＝「skill|樣式」。UI_PATH_GLOBS 視同 ui-design 列（相容舊設定，不檢查格式）；
# SKILL_PATH_GATES 每筆先驗格式，有一筆不對就 fail-closed（不然那一列等於沒有）。
ROWS=(); BAD=""
if [ ${#UI_PATH_GLOBS[@]} -gt 0 ]; then
  for g in "${UI_PATH_GLOBS[@]}"; do ROWS+=("ui-design|$g"); done
fi
if [ ${#SKILL_PATH_GATES[@]} -gt 0 ]; then
  for e in "${SKILL_PATH_GATES[@]}"; do
    why="$(gate_entry_problem "$e")"
    if [ -n "$why" ]; then
      BAD="${BAD}SKILL_PATH_GATES「${e}」：${why}（$(locate_entry "$e")）"$'\n'
    else
      ROWS+=("$e")
    fi
  done
fi
[ -z "$BAD" ] || fail_closed "${BAD%$'\n'}"
[ ${#ROWS[@]} -gt 0 ] || exit 0

# 這個檔命中哪幾列 → 要哪幾個 skill（同一個 skill 的多列只算一次）
NEED=()
for row in "${ROWS[@]}"; do
  s="${row%%|*}"
  path_matches "$REL" "${row#*|}" || continue
  dup=0
  if [ ${#NEED[@]} -gt 0 ]; then for x in "${NEED[@]}"; do [ "$x" = "$s" ] && dup=1; done; fi
  [ "$dup" = 1 ] || NEED+=("$s")
done
[ ${#NEED[@]} -gt 0 ] || exit 0

skill_ok() {  # skill_ok <skill>：這個 session 套過了、或有它自己的 override（不跨 skill）
  local s="$1" r
  for r in "${ROOTS[@]}"; do
    [ -f "$r/cache/${s}-override" ] && return 0
    [ -f "$r/cache/.skill-ok.${s}.${KEY}" ] && return 0
    if [ "$s" = ui-design ] && [ -f "$r/cache/.ui-design-ok.${KEY}" ]; then return 0; fi
  done
  return 1
}
skill_visible() {  # skill_visible <skill>：這個 session 叫得到嗎（與 ui-design-mark-hook.sh 認的地方一致）
  local r
  for r in "$ROOT" "$MAIN" "$CWD_WT"; do
    [ -n "$r" ] && [ -f "$r/.claude/skills/$1/SKILL.md" ] && return 0
  done
  return 1
}
skill_elsewhere() {  # skill_elsewhere <skill>：叫不到的話，它裝在哪裡
  local r out=""
  for r in "${ROOTS[@]}"; do
    [ -f "$r/.claude/skills/$1/SKILL.md" ] && out="${out:+${out}、}${r}"
  done
  printf '%s' "$out"
}

MISSING=()
for s in "${NEED[@]}"; do
  skill_ok "$s" || MISSING+=("$s")
done
[ ${#MISSING[@]} -gt 0 ] || exit 0

{
  echo "🎨 [skill-gate] 寫入 ${REL} 之前要先套 skill，這個 session 還缺：${MISSING[*]}"
  for s in "${MISSING[@]}"; do
    echo "  ・${s}"
    if skill_visible "$s"; then
      echo "      先啟動 Skill: ${s}（照它的清單過一遍）再改。"
    else
      where="$(skill_elsewhere "$s")"
      if [ -n "$where" ]; then
        echo "      這個 session 叫不到 ${s}：它只裝在 ${where}（這個 session 的專案目錄是 ${ROOT}）。"
        echo "      到那個工作區開新的 Claude Code session 再做（cd 進去之後再開），或先把那條分支合流進 stage、主目錄更新後再做。"
      else
        echo "      ${s} 沒有安裝（各處都找不到 .claude/skills/${s}/SKILL.md）：確認 SKILL_PATH_GATES 的 skill 名稱，或先用 make stack-install 裝上提供它的包。"
      fi
    fi
    echo "      確實不是這類工作（例如只改字串錯字），經使用者同意後放行，完事後刪除："
    echo "        mkdir -p cache && touch cache/${s}-override"
  done
  echo "  （哪些路徑要先套哪個 skill：載入後的 SKILL_PATH_GATES，UI_PATH_GLOBS 每筆視同 ui-design；實際值：bash scripts/config-loader.sh --print）"
} >&2
exit 2
