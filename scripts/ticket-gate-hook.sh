#!/usr/bin/env bash
# PreToolUse hook：「無票不開發」的機制化閘門。
# 當 agent 要 Edit/Write 產品程式碼（載入後的 PRODUCT_DIRS）時，
# 檢查 tickets/ 是否存在「待開發 / 開發中」的功能票；沒有就擋下（exit 2）。
# 由 .claude/settings.json 的 hooks.PreToolUse 呼叫。
#
# 設定（框架 v5.1）：一律經 scripts/config-loader.sh 載入——framework-config.sh＋已安裝包的
# scripts/stack-config/<包>.sh。載入器不存在、沒跑完、沒設 CONFIG_LOADER_OK、或回報錯誤 → fail-closed：
# repo 內的寫入一律擋下，訊息講出原因與位置。修復例外（設定壞了也要能改的檔）：
# scripts/framework-config.sh、scripts/stack-config/*.sh、.stack-packs/ 底下、同步中（.stack-packs/*.pending）
# 列出的 *.merge。**載入器本身不在例外**——它壞了用 `git checkout -- scripts/config-loader.sh` 還原。
#
# 工作區：開發規定在 .claude/worktrees/<名稱>/ 裡做。先把那段路徑去掉再判斷，
# 否則從主目錄開的 session 寫工作區的檔案時，路徑對不上任何產品目錄，一律放行——
# 這種洞不會報錯，只會安靜地什麼都不擋（由 scripts/worktree-gates-test.sh 釘住）。
#   - 設定取主目錄 ∪ 工作區（框架 v5.1）：包可能只裝在工作區的分支上，它加的產品目錄也要算；
#   - 工作區名稱是票號（make worktree n=<票號> 開的）→ 看**那一張票**是不是待開發／開發中；
#   - 名稱不是票號（harness 自動開的、或一次做多張的）→ 退回舊規則
#     「全站有任何待開發／開發中的票就放行」（擋下會卡死正在跑的別條 session，
#     而這類工作區沒有可以對照的單一票）。
# 路徑一律先換成實體路徑再比（框架 v5.1）：閘門自己的根目錄用 `pwd -P`、要寫的檔用 realpath
# （檔案還不存在時解析最近的已存在父目錄）、合併 //、解析 . 與 ..，再逐段不分大小寫比對——
# 經過符號連結、/tmp 與 /private/tmp 這類別名、大小寫不同的寫法，都指到同一個檔。
# 邊界（誠實聲明）：舊規則那一支只能檢查「有沒有可開發的票」，無法判斷本次修改屬於哪張票；
# Bash 寫檔（echo > 檔、sed -i）不經過這道閘門。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

# ── 要寫的檔在哪：python 直接讀 stdin（先把 stdin 讀完再做任何判斷，不然送資料的那一端會收到 broken pipe）──
# 輸出：狀態（none｜outside｜inside｜error）；inside 之後依序是 session key、REL、所在樹根、工作區根、
# 工作區名、主目錄、hook cwd 所在的工作區、要載入設定的根目錄（一行一個，第一個是閘門自己的根）。
# 這一段與 ui-design-gate-hook.sh 的同名段落必須一致（測試兩支都跑同一組路徑）。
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
    echo "[ticket-gate] 判斷不了要寫入的路徑（${W[1]:-}）——先擋下；確認路徑沒問題後換個寫法再試。" >&2
    exit 2 ;;
  *) exit 0 ;;  # none：非檔案類工具、讀不懂的輸入；outside：repo 外的檔案
esac
REL="${W[2]}"; TREE="${W[3]}"; WT="${W[4]}"; WT_NAME="${W[5]}"
ROOTS=("${W[@]:8}")
[ ${#ROOTS[@]} -gt 0 ] || ROOTS=("$ROOT")

# ── 載入設定：在子 shell 裡 source 載入器（第一個根），再把其他根聯集進來，結果讀回本 shell ──
# 子 shell 隔開：載入器（或它讀的設定）中途 exit、改了 shell 選項，都波及不到閘門本身；
# 載入器的 stderr 照樣印出來（不丟），stdout 只放 NUL 分隔的結果紀錄。
# 這一段與 ui-design-gate-hook.sh、check-pipe-gate-hook.sh 的同名段落必須一致。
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
# 這一段與 ui-design-gate-hook.sh 的同名段落必須一致。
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

load_config "${ROOTS[@]}"
if [ -n "$LOAD_FAIL" ]; then
  is_repair_path "$REL" "$TREE" && exit 0
  cat >&2 <<EOF
[ticket-gate] 設定載入失敗，閘門改成全擋（fail-closed）：${REL} 的修改已被擋下。
原因與位置：
$(printf '%s\n' "$LOAD_FAIL" | sed 's/^/  /')
修好設定之前，repo 內只准改這些（修復例外）：
  scripts/framework-config.sh、scripts/stack-config/*.sh、.stack-packs/ 底下的檔、
  同步進行中（.stack-packs/*.pending）列出的 *.merge
載入器本身（scripts/config-loader.sh）壞了不在例外：用 git checkout -- scripts/config-loader.sh 還原。
修完用 bash scripts/config-loader.sh --print 確認沒有錯誤。
EOF
  exit 2
fi

# 尚未設定產品目錄（初始化前）→ 閘門不擋
[ ${#PRODUCT_DIRS[@]} -eq 0 ] && exit 0

# 只閘產品程式碼目錄；框架檔、docs、tickets、cache、scripts 一律放行（不分大小寫）
hit=0
shopt -s nocasematch
for d in "${PRODUCT_DIRS[@]}"; do
  d="${d#./}"; d="${d%/}"
  [ -n "$d" ] || continue
  case "$REL" in
    "$d"/*) hit=1; break ;;
  esac
done
shopt -u nocasematch
[ "$hit" -eq 0 ] && exit 0

# 紅燈救火豁免：使用者明確同意後 touch cache/hotfix-override（不進 git），
# 修完必須刪除該檔，行為有變要補票（規則見 AGENTS.md「Ticket 工作流」）。
# 主目錄、工作區裡 touch 的都算（agent 的所在目錄常常就是工作區）。
for r in "${ROOTS[@]}"; do
  [ -f "$r/cache/hotfix-override" ] && exit 0
done

# 工作區名稱是票號 → 只看那一張票（票可能還只在主目錄、沒進工作區的分支，兩邊都找）
if [ -n "$WT_NAME" ] && grep -qE '^[A-Z]+[0-9]*-[0-9]+$' <<<"$WT_NAME"; then
  tf=""
  for r in "$WT" "${ROOTS[@]}"; do
    for f in "$r/tickets/$WT_NAME"-*.md; do
      [ -f "$f" ] && { tf="$f"; break 2; }
    done
  done
  if [ -z "$tf" ]; then
    state="找不到這張票"
  else
    state="$(sed -n 's/^status: *\([^ #]*\).*/\1/p' "$tf" | head -1)"
    case "$state" in 待開發 | 開發中) exit 0 ;; esac
    state="狀態是「${state:-空白}」"
  fi
  cat >&2 <<EOF
[ticket-gate] 無票不開發：這個工作區（${WT_NAME}）對應的票${state}，
產品程式碼（${REL}）的修改已被擋下。
- 同一張票還要繼續改 → 先跟使用者確認，把票的 status 改回「開發中」。
- 是另一件事 → 走 /pm 開新票，再用 make worktree n=<新票號> 開工作區。
- 紅燈救火（不改行為）→ 經使用者明確同意後執行
  \`mkdir -p cache && touch cache/hotfix-override\` 暫時放行；修完刪除該檔。
EOF
  exit 2
fi

# 其他情況（主目錄、名稱不是票號的工作區）→ 舊規則：有任何「待開發 / 開發中」的票就放行
for r in "${ROOTS[@]}"; do
  if grep -lE '^status: *(待開發|開發中)' "$r"/tickets/*-*.md >/dev/null 2>&1; then
    exit 0
  fi
done

cat >&2 <<EOF
[ticket-gate] 無票不開發：tickets/ 目前沒有任何「待開發 / 開發中」的功能票，
產品程式碼（${REL}；產品目錄：${PRODUCT_DIRS[*]}）的修改已被擋下。
- 新功能 / 行為修改 → 先走 /pm 確認角色與目的、開票，再從 /dev 依票開發。
- 紅燈救火（不改行為）→ 經使用者明確同意後執行
  \`mkdir -p cache && touch cache/hotfix-override\` 暫時放行；修完刪除該檔，行為有變要補票。
EOF
exit 2
