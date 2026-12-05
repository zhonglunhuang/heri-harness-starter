#!/usr/bin/env bash
# agent-status.sh 的測試（FW-5.1 T-F12）：包提示（主目錄＋工作區）、override 清單、載入錯誤、
# AGENTS.md 超過 Codex 上限、mark hook 重開 session 提示（旗標記在主目錄、工作區共用）、各段落互不拖累。
# 沙盒是 mktemp 建的獨立 git repo（路徑含空白與中文）；config-loader 與 stack-lib 用最小替身，
# 真的 stack-lib.py 存在時另跑整合案例（lock／PACK.md 壞掉、版號比對）。
# 最後做變異確認：把簡報弄壞，對應案例一定要紅。
set -u
cd "$(dirname "$0")/.."
SRC="$PWD/scripts/agent-status.sh"
REAL_LIB="$PWD/scripts/stack-lib.py"
FWCFG="$PWD/scripts/framework-config.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
pass=0; fail=0; mut_fail=0; MUT=""
ok() { [ -n "$MUT" ] || pass=$((pass+1)); }
ng() { if [ -n "$MUT" ]; then mut_fail=$((mut_fail+1)); else fail=$((fail+1)); echo "  ✗ $1"; fi; }
has()  { grep -qF -- "$2" <<<"$1"; }                 # has "$out" "字串"
chk()  { if has "$1" "$2"; then ok; else ng "$3"; fi; }
nchk() { if has "$1" "$2"; then ng "$3"; else ok; fi; }

# ── 最小替身（介面照 config-loader.sh、stack-lib.py status）──
STUB_LOADER='#!/usr/bin/env bash
# 替身：照 config-loader.sh 的 source 與 --print 介面
_cl_root="${1:-}"; [ "${_cl_root}" = "--print" ] && _cl_root="${2:-}"
[ -z "${_cl_root}" ] && _cl_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PROJECT_NAME=""; TICKET_PREFIX="TK"; HEALTH_URL=""; PRODUCT_DIRS=()
[ -f "${_cl_root}/scripts/framework-config.sh" ] && . "${_cl_root}/scripts/framework-config.sh"
CONFIG_LOADER_OK=1; CONFIG_ROOT="${_cl_root}"; CONFIG_LOAD_ERRORS=""
[ -f "${_cl_root}/.stub-errors" ] && CONFIG_LOAD_ERRORS="$(cat "${_cl_root}/.stub-errors")"
if [ "${1:-}" = "--print" ]; then
  echo "PRODUCT_DIRS=${PRODUCT_DIRS[*]:-}"; echo "SKILL_PATH_GATES=0"; echo "NO_PIPE_COMMANDS=0"
  echo "ERRORS:"; [ -n "${CONFIG_LOAD_ERRORS}" ] && printf "%s\n" "${CONFIG_LOAD_ERRORS}"
fi
return 0 2>/dev/null || true
'
STUB_LIB='import os, sys, glob
root = sys.argv[2]
if os.path.exists(os.path.join(root, ".stub-fail")):
    sys.stderr.write("stub 失敗\n"); sys.exit(3)
for f in sorted(glob.glob(os.path.join(root, ".stack-packs", "*.pending"))):
    print("%s：同步進行中（pending），請完成或中止" % os.path.basename(f)[:-8])
for f in sorted(glob.glob(os.path.join(root, ".stack-packs", "*.lock"))):
    for line in open(f, encoding="utf-8"):
        if line.startswith("orphan="):
            print("%s：%s 已成孤兒（orphaned）" % (os.path.basename(f)[:-5], line.strip()[7:]))
'

AS="$SRC"
build() {  # 在 $BOX 建「主目錄＋一個工作區」；$AS 是被測的簡報
  BOX="$TMP/box$RANDOM 空白/專案"; WT="$BOX/.claude/worktrees/ft-1"
  mkdir -p "$BOX/scripts" "$BOX/tickets" "$BOX/docs" "$BOX/.claude"
  cp "$AS" "$BOX/scripts/agent-status.sh"; cp "$FWCFG" "$BOX/scripts/"
  echo 'HEALTH_URL=""' >> "$BOX/scripts/framework-config.sh"
  printf '%s' "$STUB_LOADER" > "$BOX/scripts/config-loader.sh"
  { echo "import sys"; printf '%s' "$STUB_LIB"; } > "$BOX/scripts/stack-lib.py"
  echo "框架版本：v0.0.0" > "$BOX/docs/FRAMEWORK.md"; echo "# a" > "$BOX/AGENTS.md"
  printf 'cache/\n.claude/worktrees/\n.stub-*\n' > "$BOX/.gitignore"
  gg() { git -C "$BOX" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@" >/dev/null 2>&1; }
  gg init -q -b stage; gg add -A; gg commit -q -m init
  gg worktree add -q -b feature/TK-1 "$WT"
  cp "$BOX/scripts/stack-lib.py" "$BOX/scripts/config-loader.sh" "$BOX/scripts/agent-status.sh" "$WT/scripts/" 2>/dev/null
}
run_main() { (cd "$BOX" && bash scripts/agent-status.sh 2>&1); }
run_wt()   { (cd "$WT" && bash scripts/agent-status.sh 2>&1); }
HOT="⚠️ hotfix-override 存在（cache/hotfix-override）：無票不開發閘門目前被放行！救火完成請刪除此檔，行為有變要補票"

cases() {
  build
  local out
  # 1. 沒有 override：不印任何「override 存在」；cache/ 不存在與空資料夾（bash 沒開 nullglob）都一樣
  out=$(run_main); nchk "$out" "override 存在" "沒有 override 時不該印 override 存在（cache/ 不存在）"
  mkdir -p "$BOX/cache"; out=$(run_main); nchk "$out" "override 存在" "cache/ 空的時不該印字面的 *-override"
  nchk "$out" '*-override' "不該把沒展開的萬用字元當檔案列出"
  # 2. 字樣一字不改
  : > "$BOX/cache/hotfix-override"; out=$(run_main)
  chk "$out" "$HOT" "hotfix-override 字樣必須逐字不變"
  # 3. 主目錄有、在工作區跑：要點名主目錄
  out=$(run_wt); chk "$out" "⚠️ hotfix-override 存在（主目錄" "工作區簡報要點名主目錄有 hotfix-override"
  rm -f "$BOX/cache/hotfix-override"
  # 4. 工作區有、在主目錄跑：點名工作區；其他種 override 也列
  mkdir -p "$WT/cache"; : > "$WT/cache/hotfix-override"; : > "$WT/cache/ui-design-override"
  out=$(run_main)
  chk "$out" "⚠️ hotfix-override 存在（工作區 ft-1" "主目錄簡報要點名工作區的 hotfix-override"
  chk "$out" "ui-design-override 存在" "其他 *-override 也要列出"
  rm -rf "$WT/cache"
  # 5. 包提示：主目錄與工作區的 pending、orphaned
  mkdir -p "$BOX/.stack-packs" "$WT/.stack-packs"
  : > "$BOX/.stack-packs/py.pending"; : > "$WT/.stack-packs/qq.pending"
  printf 'pack=py\norphan=.agents/skills/x/SKILL.md\n' > "$WT/.stack-packs/py.lock"
  out=$(run_main)
  chk "$out" "[主目錄] py：同步進行中（pending）" "主目錄的 pending 要顯示"
  chk "$out" "[工作區 ft-1] qq：同步進行中（pending）" "工作區的 pending 要顯示"
  chk "$out" "[工作區 ft-1] py：.agents/skills/x/SKILL.md 已成孤兒（orphaned）" "工作區的 orphaned 要顯示"
  # 6. stack-lib 失敗：只標警告，其餘段落照常
  : > "$BOX/.stub-fail"; out=$(run_main)
  chk "$out" "stack-lib 執行失敗" "stack-lib 出錯要講"
  chk "$out" "== tickets ==" "stack-lib 出錯時 tickets 段落要照常"
  chk "$out" "== 閘門 ==" "stack-lib 出錯時閘門段落要照常"
  chk "$out" "== health ==" "stack-lib 出錯時 health 段落要照常"
  rm -f "$BOX/.stub-fail"
  # 7. 載入錯誤與實際值
  printf '%s\n' "$BOX: scripts/stack-config/py.sh: 第 3 行 含 exit" > "$BOX/.stub-errors"
  out=$(run_main)
  chk "$out" "設定載入錯誤" "載入錯誤要顯示標題"
  chk "$out" "scripts/stack-config/py.sh: 第 3 行 含 exit" "載入錯誤的來源與原因要原樣顯示"
  chk "$out" "PRODUCT_DIRS=" "要顯示載入後的實際值（--print）"
  rm -f "$BOX/.stub-errors"; out=$(run_main); nchk "$out" "設定載入錯誤" "沒有錯誤時不該印載入錯誤"
  # 8. AGENTS.md 超過 32,768 bytes
  head -c 32769 /dev/zero | tr '\0' 'a' > "$BOX/AGENTS.md"; out=$(run_main)
  chk "$out" "AGENTS.md 共 32769 bytes，超過 32,768" "超過上限要警告並寫出大小"
  chk "$out" "〈嚴禁〉" "警告要點名〈嚴禁〉會被截掉"
  head -c 32768 /dev/zero | tr '\0' 'a' > "$BOX/AGENTS.md"; out=$(run_main)
  nchk "$out" "超過 32,768" "剛好 32,768 不該警告"
  # 9. mark hook 重開 session 提示：PostToolUse 掛法才提示、只提示一次
  out=$(run_main); nchk "$out" "請重開那些 session" "settings.json 沒掛 PostToolUse 時不該提示重開"
  cat > "$BOX/.claude/settings.json" <<'JSON'
{"hooks":{"PostToolUse":[{"matcher":"Skill","hooks":[{"type":"command","command":"\"$CLAUDE_PROJECT_DIR\"/scripts/ui-design-mark-hook.sh"}]}]}}
JSON
  out=$(run_main); chk "$out" "請重開那些 session" "掛上 PostToolUse 的 mark hook 後要提示重開 session"
  out=$(run_main); nchk "$out" "請重開那些 session" "重開提示只該出現一次"
  # 掛在舊的 PreToolUse：不算
  rm -f "$BOX/cache/.mark-hook-posttooluse-noted"
  echo '{"hooks":{"PreToolUse":[{"hooks":[{"command":"x/ui-design-mark-hook.sh"}]}]}}' > "$BOX/.claude/settings.json"
  out=$(run_main); nchk "$out" "請重開那些 session" "還掛在 PreToolUse 時不該提示"
  # 10. 重開提示的旗標記在主目錄的 cache/：主目錄與所有工作區共用一個，新開的工作區不再各提示一次；
  #     不在 git 裡就照舊記在自己這棵
  local post='{"hooks":{"PostToolUse":[{"matcher":"Skill","hooks":[{"type":"command","command":"\"$CLAUDE_PROJECT_DIR\"/scripts/ui-design-mark-hook.sh"}]}]}}'
  local WT2="$BOX/.claude/worktrees/ft-2" NG="$TMP/nogit$RANDOM 空白/專案"
  printf '%s\n' "$post" > "$BOX/.claude/settings.json"
  mkdir -p "$WT/.claude"; printf '%s\n' "$post" > "$WT/.claude/settings.json"
  rm -f "$BOX/cache/.mark-hook-posttooluse-noted" "$WT/cache/.mark-hook-posttooluse-noted"
  out=$(run_wt); chk "$out" "請重開那些 session" "在工作區第一次跑：要提示重開 session"
  [ -e "$BOX/cache/.mark-hook-posttooluse-noted" ] && ok || ng "在工作區提示過：旗標要記在主目錄的 cache/"
  [ -e "$WT/cache/.mark-hook-posttooluse-noted" ] && ng "旗標不該記在工作區自己的 cache/（收工作區時會被當成要搶救的檔）" || ok
  out=$(run_main); nchk "$out" "請重開那些 session" "在工作區提示過之後，主目錄不該再提示"
  gg worktree add -q -b feature/TK-2 "$WT2"
  cp "$BOX/scripts/stack-lib.py" "$BOX/scripts/config-loader.sh" "$BOX/scripts/agent-status.sh" "$WT2/scripts/" 2>/dev/null
  mkdir -p "$WT2/.claude"; printf '%s\n' "$post" > "$WT2/.claude/settings.json"
  out=$(cd "$WT2" && bash scripts/agent-status.sh 2>&1)
  chk "$out" "== 技術棧包 ==" "（前提）新開的工作區簡報跑得起來"
  nchk "$out" "請重開那些 session" "新開的工作區不該再各提示一次"
  mkdir -p "$NG/scripts" "$NG/.claude"
  cp "$BOX/scripts/agent-status.sh" "$BOX/scripts/config-loader.sh" "$BOX/scripts/stack-lib.py" "$BOX/scripts/framework-config.sh" "$NG/scripts/"
  printf '%s\n' "$post" > "$NG/.claude/settings.json"
  out=$(cd "$NG" && GIT_CEILING_DIRECTORIES="$(cd "$TMP" && pwd -P)" bash scripts/agent-status.sh 2>&1)
  chk "$out" "請重開那些 session" "不在 git 裡：照樣提示重開 session"
  [ -e "$NG/cache/.mark-hook-posttooluse-noted" ] && ok || ng "不在 git 裡：旗標照舊記在自己這棵的 cache/"
}
cases_real() {  # 真的 stack-lib.py 存在時：lock／PACK.md 壞掉其餘段落照常；版號比對
  build; cp "$REAL_LIB" "$BOX/scripts/stack-lib.py"
  local out
  mkdir -p "$BOX/.stack-packs" "$BOX/stacks/p"
  printf '垃圾\x00\xff 不是 lock\n' > "$BOX/.stack-packs/p.lock"; printf '\xff\xfe壞掉\n' > "$BOX/stacks/p/PACK.md"
  out=$(run_main); rc=$?
  chk "$out" "== tickets ==" "lock／PACK.md 壞掉時 tickets 段落要照常"
  chk "$out" "== 閘門 ==" "lock／PACK.md 壞掉時閘門段落要照常"
  # 版號：lock 0.9.0、PACK 0.10.0 → 要提示；同版號但內容變了 → 要提示；一致 → 安靜
  mkdir -p "$BOX/.stack-packs/p/base" "$BOX/stacks/p/skills"
  printf '原稿 v1\n' > "$BOX/stacks/p/skills/a.md"; printf '原稿 v1\n' > "$BOX/.stack-packs/p/base/1.txt"
  local sha; sha=$(shasum -a 256 "$BOX/.stack-packs/p/base/1.txt" | cut -d' ' -f1)
  mk() { printf 'pack=p\nversion=%s\ninstalled_at=2026-12-04T10:00:00+08:00\nentry=1|file|skills/a.md|a.md|%s\n' "$1" "$sha" > "$BOX/.stack-packs/p.lock"
         printf '# p\n\nname: p\nversion: %s\n\n## 檔案清單\n\nskills/a.md => a.md\n' "$2" > "$BOX/stacks/p/PACK.md"; cp "$BOX/stacks/p/skills/a.md" "$BOX/a.md"; }
  mk 0.10.0 0.10.0; out=$(run_main); base_n=$(grep -c '\[主目錄\]' <<<"$out")
  mk 0.9.0 0.10.0; out=$(run_main)
  [ "$(grep -c '\[主目錄\]' <<<"$out")" -gt "$base_n" ] && ok || ng "0.9.0→0.10.0 要提示（字串比對會把 0.10.0 當成小於 0.9.0）"
  mk 0.10.0 0.10.0; printf '原稿 v2\n' > "$BOX/stacks/p/skills/a.md"; out=$(run_main)
  [ "$(grep -c '\[主目錄\]' <<<"$out")" -gt "$base_n" ] && ok || ng "內容變了而版號沒升也要提示"
}
cases
[ -f "$REAL_LIB" ] && cases_real || echo "  （scripts/stack-lib.py 還不存在：略過整合案例）"

# ── 變異確認 ──
mutate() {  # $1＝名稱 $2＝原文 $3＝改成
  local mf="$TMP/mutant.sh"
  python3 - "$SRC" "$mf" "$2" "$3" <<'PY' || { ng "變異「$1」：原文找不到，測試要跟著改"; return; }
import sys
src, dst, old, new = sys.argv[1:]
s = open(src, encoding="utf-8").read()
if old not in s: sys.exit(1)
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
PY
  AS="$mf"; MUT=1; mut_fail=0; cases; [ -f "$REAL_LIB" ] && cases_real; local n=$mut_fail; MUT=""; AS="$SRC"
  [ "$n" -gt 0 ] && ok || ng "變異「$1」沒讓任何案例變紅——測試沒牙"
}
mutate "hotfix 字樣被改" '⚠️ hotfix-override 存在（cache/hotfix-override）' '⚠️ hotfix-override 已存在（cache/hotfix-override）'
mutate "只看自己的 override" 'for f in "$r"/cache/*-override' 'for f in "$here_root"/cache/*-override'
mutate "沒展開的萬用字元也列" '[ -e "$f" ] || continue' 'true'
mutate "只掃自己的包" 'status "$r" 2>&1' 'status "$here_root" 2>&1'
mutate "stack-lib 出錯就中斷" 'if [ "$sl_rc" -ne 0 ]; then' 'if [ "$sl_rc" -ne 0 ]; then exit 9;'
mutate "載入錯誤不顯示" 'if [ -n "${CONFIG_LOAD_ERRORS:-}" ]; then' 'if false; then'
mutate "AGENTS.md 上限拿掉" '-gt 32768' '-gt 99999999'
mutate "不點名嚴禁" '〈嚴禁〉段落若在尾端' '尾端'
mutate "重開提示每次都印" ': > "$noted"' ':'
mutate "重開提示旗標記在自己這棵（不推回主目錄）" 'noted_root="${gcd%/.git}"' 'noted_root="$PWD"'
mutate "重開提示不看 PostToolUse" 'd.get("hooks", {}).get("PostToolUse", [])' 'd.get("hooks", {}).get("PreToolUse", [])'

echo "[agent-status-test] 通過 $pass 條、失敗 $fail 條"
[ $fail -eq 0 ]
