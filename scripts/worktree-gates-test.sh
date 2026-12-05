#!/usr/bin/env bash
# 寫檔閘門（ticket-gate／skill 閘門 ui-design-gate／mockup-text-gate）與 mark hook 的自動化測試
# （；框架 v5.1 擴充）。
#
# 為什麼要有：閘門原本都用主目錄算相對路徑，工作區（.claude/worktrees/<名稱>/）裡的檔案
# 對不上任何規則就一律放行——而規定的開發方式正是在工作區裡做。這種洞不會報錯，
# 只會安靜地什麼都不擋，所以要有會紅的測試釘住。
#
# 框架 v5.1（T-F2a–f；載入失敗 fail-closed）：
#   a 閘門隔離：放行不跨 skill；一個檔命中好幾列，每個 skill 都要各自滿足
#   b 相容：UI_PATH_GLOBS、舊標記 .ui-design-ok.<key>、ui-design-override 照用（只開 ui-design 列）
#   c mark：掛 PostToolUse、tool_response 沒成功不留、adapter 不存在不留、skill 只裝在工作區時仍擋
#   d 工作區聯集：設定、標記、override 取主目錄 ∪ 工作區；任一邊載入失敗 → fail-closed 並講出位置
#   e 設定 lint：SKILL_PATH_GATES 格式不對 → fail-closed；--lint 查格式、已安裝、骨架後至少一列命中
#   f 實體路徑正規化：ROOT 變形、符號連結、//、.、..、大小寫、暫存目錄別名、相對路徑
#   fc 設定載入失敗 → fail-closed；修復例外放行、載入器本身不在例外
# 規則：每一條 exit 2 的測項都同時斷言擋下原因（expect 少給原因＝測試寫錯，直接記紅），
# 並配一條 exit 0 的對照（同一個情境、把造成擋下的那一件事拿掉）。
#
# 全部在沙盒 repo 裡跑（路徑含空白與中文）：把 hook 與 scripts/config-loader.sh 複製進沙盒的 scripts/，
# hook 算出來的 ROOT 就是沙盒，設定、票、cache、override、adapter 都是沙盒自己的——
# 不讀這個專案真的設定、不碰真的工作樹，正在跑的別條 session 不會被這支測試影響。
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
# 從 git hook 裡被叫起來時，環境會帶著 GIT_DIR 這幾個變數，沙盒裡的 git 會打到真的 repo
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

fail=0
err() { echo "[worktree-gates-test] ✗ $1" >&2; fail=1; }
ok() { echo "[worktree-gates-test] ✓ $1"; }

[ -f "$SRC/scripts/config-loader.sh" ] || { err "找不到 scripts/config-loader.sh（閘門靠它載入設定，沒有它這支測試測不了）"; exit 1; }

TMP_RAW="$(mktemp -d)"
trap 'rm -rf "$TMP_RAW"' EXIT
TMP="$(cd "$TMP_RAW" && pwd -P)"  # 實體路徑；TMP_RAW 在 macOS 上是 /var → /private/var 的別名，f 節會用到
R="$TMP/沙盒 repo"
WT="$R/.claude/worktrees"

mkroot() {  # mkroot <根目錄>：放好閘門、mark hook、載入器（測「session 開在那裡」時也用）
  mkdir -p "$1/scripts" "$1/tickets" "$1/cache"
  cp "$SRC/scripts/ticket-gate-hook.sh" "$SRC/scripts/ui-design-gate-hook.sh" "$SRC/scripts/ui-design-mark-hook.sh" \
    "$SRC/scripts/mockup-text-gate-hook.sh" "$SRC/scripts/config-loader.sh" "$1/scripts/"
}
cfg() {  # cfg <根目錄> <framework-config.sh 的內容>
  mkdir -p "$1/scripts"
  printf '%s\n' "$2" > "$1/scripts/framework-config.sh"
}
adapter() {  # adapter <根目錄> <skill>：放一份 .claude/skills/<skill>/SKILL.md（這個根「裝了」這個 skill）
  mkdir -p "$1/.claude/skills/$2"
  printf -- '---\nname: %s\ndescription: 測試用\n---\n' "$2" > "$1/.claude/skills/$2/SKILL.md"
}
ticket() {  # ticket <目錄> <票號> <狀態>
  mkdir -p "$1"
  printf -- '---\nid: %s\nstatus: %s        # 待開發 | 開發中 | 完成 | 作廢\n---\n' "$2" "$3" > "$1/$2-測試.md"
}
payload() {  # payload <file_path> [session_id] [cwd] -> 寫進 $TMP/payload.json
  python3 -c 'import json, sys
d = {"tool_input": {"file_path": sys.argv[1]}, "session_id": sys.argv[2]}
if sys.argv[3]:
    d["cwd"] = sys.argv[3]
print(json.dumps(d))' "$1" "${2:-gate-test}" "${3:-}" > "$TMP/payload.json"
}
HOOKROOT="$R"  # 閘門從哪個根目錄叫起來（測 session 開在工作區、ROOT 變形時會換）
run() {  # run <hook> <file_path> [session_id] [cwd] -> CODE、MSG（stderr 整段留下來比對，不丟）
  # 從檔案餵 stdin、不接管線：接管線的話這支測試開了 pipefail，拿到的會是前一段的結束碼而不是 hook 的
  payload "$2" "${3:-gate-test}" "${4:-}"
  MSG="$(bash "$HOOKROOT/scripts/$1" < "$TMP/payload.json" 2>&1 >/dev/null)"
  CODE=$?
}
expect() {  # expect <期望 exit> <hook> <file_path> <說明> [擋下原因片段（exit 2 必給）] [session_id] [cwd]
  local want="$1" desc="$4" why="${5:-}"
  if [ "$want" = 2 ] && [ -z "$why" ]; then err "${desc}：測試寫錯——exit 2 的測項要同時斷言擋下原因"; return; fi
  run "$2" "$3" "${6:-gate-test}" "${7:-}"
  if [ "$CODE" != "$want" ]; then err "${desc}（期望 exit ${want}，實際 ${CODE}）：${MSG}"; return; fi
  if [ -n "$why" ]; then
    case "$MSG" in *"$why"*) ;; *) err "${desc}（exit 對了，擋下原因卻沒有「${why}」）：${MSG}"; return ;; esac
  fi
  ok "$desc"
}
msg_has() {  # msg_has <片段> <說明>：上一次 expect 的訊息裡要有這段
  case "$MSG" in *"$1"*) ok "$2" ;; *) err "$2（訊息裡沒有「$1」）：${MSG}" ;; esac
}
msg_lacks() {  # msg_lacks <片段> <說明>
  case "$MSG" in *"$1"*) err "$2（訊息裡不該有「$1」）：${MSG}" ;; *) ok "$2" ;; esac
}
mark() {  # mark <skill> <session_id> [tool_response 的 JSON；- 表示沒有這個欄位] [cwd]：模擬 PostToolUse(Skill)
  local resp="${3:-}"
  [ -n "$resp" ] || resp='{"success": true}'
  python3 -c 'import json, sys
d = {"hook_event_name": "PostToolUse", "tool_name": "Skill", "tool_input": {"skill": sys.argv[1]}, "session_id": sys.argv[2]}
if sys.argv[3] != "-":
    d["tool_response"] = json.loads(sys.argv[3])
if sys.argv[4]:
    d["cwd"] = sys.argv[4]
print(json.dumps(d))' "$1" "$2" "$resp" "${4:-}" > "$TMP/skill.json"
  bash "$HOOKROOT/scripts/ui-design-mark-hook.sh" < "$TMP/skill.json" >/dev/null 2>&1
}
no_marks() {  # no_marks <session_id> <說明>：cache/ 裡沒有任何這個 session 的標記
  local found
  found="$(cd "$R/cache" && ls -a | grep -F -- "$1" || true)"
  [ -z "$found" ] && ok "$2" || err "$2（留了：${found}）"
}

mkroot "$R"
MAINCFG='PRODUCT_DIRS=("server" "web/")
UI_PATH_GLOBS=("web/*.tsx" "web/*.jsx" "server/*admin*.py" "server/templates/*.html")'
cfg "$R" "$MAINCFG"
adapter "$R" ui-design
adapter "$R" ux-writing
mkdir -p "$WT/ZZ-1" "$WT/ZZ-2" "$WT/ZZ-3" "$WT/ZZ2-4" "$WT/elegant-test-1234"
for w in ZZ-1 ZZ-2 ZZ-3 ZZ2-4 elegant-test-1234; do cfg "$WT/$w" "$MAINCFG"; done  # 真的工作區一定有自己那份設定
ticket "$WT/ZZ-1/tickets" ZZ-1 開發中
ticket "$WT/ZZ-2/tickets" ZZ-2 完成

# ── 無票閘門 ────────────────────────────────────────────────
G=ticket-gate-hook.sh
NOTICKET='沒有任何「待開發 / 開發中」'
# 主目錄沒有任何開著的票時，舊規則會擋——先確認沙盒的起點
expect 2 $G "$R/server/a.py" "主目錄：全站沒有開著的票 → 擋" "$NOTICKET"
expect 2 $G "$R/web/src/a.ts" "主目錄：設定寫成「web/」（帶斜線）也認得 → 擋" "$NOTICKET"
expect 0 $G "$R/docs/a.md" "主目錄：docs 不在閘門範圍 → 放行"
expect 0 $G "$R/webhooks/a.py" "主目錄：名字只是開頭相同的目錄（webhooks）不算產品目錄 → 放行"
expect 0 $G "$TMP/elsewhere/server/a.py" "repo 外的檔案 → 放行"
expect 0 $G "$WT/ZZ-1/server/a.py" "工作區 ZZ-1：票開發中 → 放行"
expect 2 $G "$WT/ZZ-2/server/a.py" "工作區 ZZ-2：票已完成 → 擋" "狀態是「完成」"
msg_has "ZZ-2" "擋下訊息講出票號"
expect 2 $G "$WT/ZZ-3/web/a.tsx" "工作區 ZZ-3：找不到票 → 擋" "找不到這張票"
expect 2 $G "$WT/elegant-test-1234/server/a.py" "名稱不是票號的工作區、全站沒票 → 擋（舊規則）" "$NOTICKET"
ticket "$R/tickets" ZZ2-4 待開發        # 票只在主目錄、還沒進工作區的分支
expect 0 $G "$WT/ZZ2-4/web/a.ts" "工作區 ZZ2-4：票只在主目錄、待開發 → 放行"
expect 0 $G "$WT/ZZ-2/docs/a.md" "工作區 ZZ-2：docs 不在閘門範圍 → 放行"
expect 0 $G "$WT/elegant-test-1234/server/a.py" "名稱不是票號的工作區、全站有票 → 放行（舊規則）"
expect 0 $G "$R/server/a.py" "主目錄：全站有開著的票 → 放行（對照）"
mkdir -p "$WT/ZZ-2/cache"
touch "$WT/ZZ-2/cache/hotfix-override"
expect 0 $G "$WT/ZZ-2/server/a.py" "工作區裡的 hotfix-override → 放行"
rm -f "$WT/ZZ-2/cache/hotfix-override"
touch "$R/cache/hotfix-override"
expect 0 $G "$WT/ZZ-2/server/a.py" "主目錄的 hotfix-override → 放行"
rm -f "$R/cache/hotfix-override"

# ── 畫面閘門（skill 閘門的 ui-design 列）─────────────────────
U=ui-design-gate-hook.sh
NEEDUI='還缺：ui-design'
expect 2 $U "$R/server/shop/admin.py" "主目錄畫面檔、沒套 ui-design → 擋" "$NEEDUI"
msg_has "cache/ui-design-override" "擋下訊息列出 override 檔名"
expect 2 $U "$WT/ZZ-1/server/shop/admin.py" "工作區畫面檔、沒套 ui-design → 擋" "$NEEDUI"
expect 2 $U "$WT/ZZ-1/web/app/x.tsx" "工作區深層的 tsx、沒套 ui-design → 擋" "$NEEDUI"
expect 2 $U "$WT/ZZ-1/server/templates/shop/list.html" "工作區樣板 html、沒套 ui-design → 擋" "$NEEDUI"
expect 0 $U "$WT/ZZ-1/server/shop/models.py" "工作區非畫面檔 → 放行"
expect 0 $U "$TMP/elsewhere/web/x.tsx" "repo 外的檔案 → 放行"
touch "$R/cache/.ui-design-ok.sid-ok"
expect 0 $U "$WT/ZZ-1/server/shop/admin.py" "工作區畫面檔、已套 ui-design → 放行" "" sid-ok
expect 0 $U "$R/server/shop/admin.py" "主目錄畫面檔、已套 ui-design → 放行" "" sid-ok
expect 2 $U "$R/server/shop/admin.py" "別條 session 套過不算數 → 擋" "$NEEDUI" sid-other
touch "$R/cache/ui-design-override"
expect 0 $U "$WT/ZZ-1/server/shop/admin.py" "主目錄的 ui-design-override → 放行"
rm -f "$R/cache/ui-design-override"
mkdir -p "$WT/ZZ-1/cache"
touch "$WT/ZZ-1/cache/ui-design-override"
expect 0 $U "$WT/ZZ-1/server/shop/admin.py" "工作區裡的 ui-design-override → 放行"
expect 2 $U "$WT/ZZ-2/server/shop/admin.py" "別的工作區的 override 不算數 → 擋" "$NEEDUI"
rm -f "$WT/ZZ-1/cache/ui-design-override"

# 啟動 skill 留下的標記，閘門要認得（兩支 hook 的 session key 算法必須一致）
mark ui-design sid-mark
expect 0 $U "$R/server/shop/admin.py" "透過 Skill 工具啟動 ui-design 之後 → 放行" "" sid-mark
mark ux-writing sid-other-skill
expect 2 $U "$R/server/shop/admin.py" "啟動的是別的 skill → 照擋" "$NEEDUI" sid-other-skill

# ── 示意圖文字閘門 ────────────────────────────────────────────
M=mockup-text-gate-hook.sh
TABLE='示意圖上的每一句話'
expect 2 $M "$R/cache/demos/a.html" "主目錄的示意圖、還沒看過分類表 → 擋" "$TABLE"
expect 2 $M "$WT/ZZ-1/cache/demos/sub/a.html" "工作區的示意圖、還沒看過分類表 → 擋" "$TABLE"
expect 0 $M "$R/cache/demos/a.png" "示意圖資料夾裡的非 html → 放行"
expect 0 $M "$R/docs/a.html" "別處的 html → 放行"
touch "$R/cache/.mockup-text-ok.sid-m"
expect 0 $M "$R/cache/demos/a.html" "主目錄的示意圖、看過了 → 放行" "" sid-m
expect 0 $M "$WT/ZZ-1/cache/demos/a.html" "工作區的示意圖、標記在主目錄 → 放行" "" sid-m
touch "$WT/ZZ-1/cache/.mockup-text-ok.sid-w"
expect 0 $M "$WT/ZZ-1/cache/demos/a.html" "工作區的示意圖、標記在工作區 → 放行" "" sid-w
expect 2 $M "$R/cache/demos/a.html" "別條 session 看過不算數 → 擋" "$TABLE" sid-none

# ══ T-F2a 閘門隔離：放行不跨 skill；命中多列每個都要滿足 ══════════════
adapter "$R" agent-safety
cfg "$R" "$MAINCFG
UI_PATH_GLOBS+=(\"src/*/agents/*.tsx\")
SKILL_PATH_GATES=(\"agent-safety|src/*/agents/*\" \"agent-safety|src/*/tools.py\")"
expect 2 $U "$R/src/pkg/agents/a.py" "a 命中 agent-safety 列、沒套 → 擋" "還缺：agent-safety" sid-a
msg_has "cache/agent-safety-override" "a 擋下訊息列出那個 skill 自己的 override 檔名"
msg_lacks "・ui-design" "a 沒命中的 skill 不列"
touch "$R/cache/.skill-ok.agent-safety.sid-a"
expect 0 $U "$R/src/pkg/agents/a.py" "a 套過 agent-safety → 放行（對照）" "" sid-a
expect 2 $U "$R/web/x.tsx" "a 套過 agent-safety 不開 ui-design 列 → 擋" "$NEEDUI" sid-a
expect 2 $U "$R/src/pkg/agents/chat.tsx" "a 一個檔命中兩個 skill、只套 agent-safety → 擋，只列缺的 ui-design" "$NEEDUI" sid-a
msg_lacks "・agent-safety" "a 已滿足的 skill 不列在缺的裡面"
touch "$R/cache/.skill-ok.ui-design.sid-a"
expect 0 $U "$R/src/pkg/agents/chat.tsx" "a 兩個 skill 都套了 → 放行（對照）" "" sid-a
expect 0 $U "$R/web/x.tsx" "a 新標記 .skill-ok.ui-design 開 ui-design 列（對照）" "" sid-a
expect 2 $U "$R/src/pkg/agents/chat.tsx" "a 兩個 skill 都沒滿足 → 擋，兩個都列出" "還缺：ui-design agent-safety" sid-d
msg_has "cache/ui-design-override" "a 兩個 override 檔名都列出（ui-design）"
msg_has "cache/agent-safety-override" "a 兩個 override 檔名都列出（agent-safety）"
expect 2 $U "$R/src/pkg/agents/a.py" "a 別條 session 的 .skill-ok 不算 → 擋" "還缺：agent-safety" sid-zzz
touch "$R/cache/.ui-design-ok.sid-b"
expect 2 $U "$R/src/pkg/agents/a.py" "a 舊標記 .ui-design-ok 不開 agent-safety 列 → 擋" "還缺：agent-safety" sid-b
expect 0 $U "$R/web/x.tsx" "a 舊標記照開 ui-design 列（對照）" "" sid-b
touch "$R/cache/ui-design-override"
expect 2 $U "$R/src/pkg/tools.py" "a ui-design-override 不開 agent-safety 列 → 擋" "還缺：agent-safety" sid-c
expect 0 $U "$R/web/x.tsx" "a ui-design-override 開 ui-design 列（對照）" "" sid-c
rm -f "$R/cache/ui-design-override"
touch "$R/cache/agent-safety-override"
expect 2 $U "$R/web/x.tsx" "a agent-safety-override 不開 ui-design 列 → 擋" "$NEEDUI" sid-c
expect 0 $U "$R/src/pkg/tools.py" "a agent-safety-override 開 agent-safety 列（對照）" "" sid-c
expect 2 $U "$R/src/pkg/agents/chat.tsx" "a 兩列都命中、只有 agent-safety-override → 擋，缺 ui-design" "$NEEDUI" sid-c
rm -f "$R/cache/agent-safety-override"

# ══ T-F2b 相容：SKILL_PATH_GATES 寫的 ui-design 列也認舊標記；沒有 session_id 退回當日 ══
cfg "$R" "$MAINCFG
SKILL_PATH_GATES=(\"ui-design|app/*.vue\")"
expect 2 $U "$R/app/a.vue" "b SKILL_PATH_GATES 寫的 ui-design 列、沒套 → 擋" "$NEEDUI" sid-e
touch "$R/cache/.ui-design-ok.sid-e"
expect 0 $U "$R/app/a.vue" "b 舊標記也開 SKILL_PATH_GATES 寫的 ui-design 列（對照）" "" sid-e
python3 -c 'import json, sys; print(json.dumps({"tool_input": {"file_path": sys.argv[1]}}))' "$R/app/a.vue" > "$TMP/payload.json"
MSG="$(bash "$R/scripts/$U" < "$TMP/payload.json" 2>&1 >/dev/null)"; CODE=$?
{ [ "$CODE" = 2 ] && case "$MSG" in *"$NEEDUI"*) true ;; *) false ;; esac; } \
  && ok "b 沒有 session_id、也沒有當日標記 → 擋" || err "b 沒有 session_id 時沒擋（exit ${CODE}）：${MSG}"
touch "$R/cache/.ui-design-ok.day-$(date +%Y%m%d)"
bash "$R/scripts/$U" < "$TMP/payload.json" >/dev/null 2>&1 \
  && ok "b 沒有 session_id → 認當日標記（與 mark hook 同一套算法；對照）" || err "b 沒有 session_id 時不認當日標記"
rm -f "$R/cache/.ui-design-ok.day-$(date +%Y%m%d)"

# ══ T-F2c mark（PostToolUse）：沒成功不留、adapter 不存在不留、skill 只裝在工作區時仍擋 ══
cfg "$R" "$MAINCFG
SKILL_PATH_GATES=(\"agent-safety|src/*/agents/*\" \"ghost|notes/*.md\")"
mark ui-design sid-c1 '{"success": false, "commandName": "ui-design"}'
no_marks sid-c1 "c tool_response 是失敗 → 不留標記"
expect 2 $U "$R/web/x.tsx" "c Skill 失敗之後 → 照擋" "$NEEDUI" sid-c1
mark ui-design sid-c1
{ [ -f "$R/cache/.skill-ok.ui-design.sid-c1" ] && [ -f "$R/cache/.ui-design-ok.sid-c1" ]; } \
  && ok "c 成功 → 留 .skill-ok.ui-design 與舊標記 .ui-design-ok" || err "c 成功卻沒留兩種標記：$(ls -a "$R/cache" | tr '\n' ' ')"
expect 0 $U "$R/web/x.tsx" "c Skill 成功之後 → 放行（對照）" "" sid-c1
mark ui-design sid-c2 -
no_marks sid-c2 "c 沒有 tool_response（掛回 PreToolUse 的舊接法）→ 不留"
mark ui-design sid-c3 '{"success": true, "status": "forked", "background": true}'
no_marks sid-c3 "c 背景執行的 forked skill 只是送出 → 不留"
mark ui-design sid-c4 '"{\"success\": true}"'
[ -f "$R/cache/.skill-ok.ui-design.sid-c4" ] && ok "c tool_response 是 JSON 字串也讀得懂" || err "c tool_response 是 JSON 字串時沒留標記"
mark plugin-x:agent-safety sid-c5
mark some/dir/agent-safety sid-c6
{ [ -f "$R/cache/.skill-ok.agent-safety.sid-c5" ] && [ -f "$R/cache/.skill-ok.agent-safety.sid-c6" ]; } \
  && ok "c 名稱取「:」「/」之後最後一段" || err "c 名稱沒取最後一段：$(ls -a "$R/cache" | tr '\n' ' ')"
expect 0 $U "$R/src/pkg/agents/a.py" "c plugin 前綴的名稱留的標記照樣放行" "" sid-c5
for bad in Agent-Safety agent_safety '../x' 'a b' 'agent-safety:' ''; do
  mark "$bad" sid-c7
done
no_marks sid-c7 "c 名稱不合格（大寫、底線、..、空白、空的）→ 不留"
mark ghost sid-c8
[ ! -e "$R/cache/.skill-ok.ghost.sid-c8" ] && ok "c 沒有 .claude/skills/ghost/SKILL.md → 不留" || err "c adapter 不存在卻留了標記"
expect 2 $U "$R/notes/a.md" "c 沒安裝的 skill → 照擋並講明沒有安裝" "沒有安裝" sid-c8
touch "$R/cache/ghost-override"
expect 0 $U "$R/notes/a.md" "c 沒安裝的 skill 只能靠它自己的 override 放行（對照）" "" sid-c8
rm -f "$R/cache/ghost-override"
# skill 只裝在工作區：主目錄開的 session 叫不到它
adapter "$WT/ZZ-1" wt-only
cfg "$WT/ZZ-1" "$MAINCFG
SKILL_PATH_GATES=(\"wt-only|src/*\")"
mark wt-only sid-w1 "" "$R"
[ ! -e "$R/cache/.skill-ok.wt-only.sid-w1" ] && ok "c skill 只裝在工作區、hook cwd 在主目錄 → 不留" || err "c skill 只裝在工作區、cwd 在主目錄卻留了標記"
expect 2 $U "$WT/ZZ-1/src/a.py" "c skill 只裝在工作區、這個 session 叫不到 → 照擋" "只裝在 $WT/ZZ-1" sid-w1 "$R"
msg_has "開新的 Claude Code session" "c 擋下訊息指引到工作區開 session"
msg_has "合流" "c 擋下訊息也給「先合流」的路"
expect 2 $U "$WT/ZZ-1/src/a.py" "c cwd 在裝了它的工作區、還沒套 → 擋，指引直接啟動" "先啟動 Skill: wt-only" sid-w2 "$WT/ZZ-1"
mark wt-only sid-w2 "" "$WT/ZZ-1"
expect 0 $U "$WT/ZZ-1/src/a.py" "c cwd 在裝了它的工作區、Skill 成功 → 放行（對照）" "" sid-w2 "$WT/ZZ-1"
cfg "$WT/ZZ-1" "$MAINCFG"

# ══ T-F2d 工作區聯集：設定取主目錄 ∪ 工作區；任一邊載入失敗 → fail-closed ══
cfg "$R" "$MAINCFG"
cfg "$WT/ZZ-2" "$MAINCFG
PRODUCT_DIRS+=(\"src\")
SKILL_PATH_GATES=(\"agent-safety|src/*/agents/*\")"
expect 2 $U "$WT/ZZ-2/src/pkg/agents/a.py" "d 工作區設定加的列，主目錄的 session 寫工作區的檔 → 擋" "還缺：agent-safety" sid-u
expect 0 $U "$R/src/pkg/agents/a.py" "d 同一個相對路徑在主目錄（主目錄沒這列）→ 放行（對照）" "" sid-u
expect 2 $G "$WT/ZZ-2/src/a.py" "d 工作區設定加的產品目錄也算（ZZ-2 的票已完成）→ 擋" "狀態是「完成」"
expect 0 $G "$WT/ZZ-2/lib/a.py" "d 同一個工作區、不在任何一邊產品目錄的檔 → 放行（對照）"
cfg "$R" "$MAINCFG
SKILL_PATH_GATES=(\"ux-writing|copy/*\")"
expect 2 $U "$WT/ZZ-1/copy/a.md" "d 主目錄設定的列也管工作區的檔 → 擋" "還缺：ux-writing" sid-u
touch "$WT/ZZ-1/cache/.skill-ok.ux-writing.sid-u"
expect 0 $U "$WT/ZZ-1/copy/a.md" "d 標記在工作區的 cache/ 也算（對照）" "" sid-u
rm -f "$WT/ZZ-1/cache/.skill-ok.ux-writing.sid-u"
printf 'if then\n' >> "$WT/ZZ-2/scripts/framework-config.sh"
expect 2 $G "$WT/ZZ-2/docs/a.md" "d 工作區的設定壞了、寫工作區的檔 → ticket-gate fail-closed" "fail-closed"
msg_has "$WT/ZZ-2" "d 擋下訊息講出壞的是哪個工作區"
msg_has "framework-config.sh" "d 擋下訊息講出壞的是哪個檔"
expect 2 $U "$WT/ZZ-2/docs/a.md" "d 工作區的設定壞了、寫工作區的檔 → skill 閘門 fail-closed" "fail-closed"
expect 0 $G "$R/docs/a.md" "d 主目錄的檔不受工作區的壞設定影響（對照）"
expect 0 $U "$R/docs/a.md" "d 主目錄的檔不受工作區的壞設定影響（skill 閘門；對照）"
expect 0 $G "$WT/ZZ-2/scripts/framework-config.sh" "d 修復例外：工作區自己的 framework-config.sh 照樣能改"
cfg "$WT/ZZ-2" "$MAINCFG"
expect 0 $G "$WT/ZZ-2/docs/a.md" "d 工作區的設定修好 → 放行（對照）"
expect 0 $G "$WT/ZZ-2/src/a.py" "d 工作區設定沒加 src 時同一個檔 → 放行（對照：前面的擋下確實來自工作區的設定）"
# session 開在工作區（閘門的根＝工作區）：主目錄的設定照樣算進來
mkroot "$WT/ZZ-1"
adapter "$WT/ZZ-1" ui-design
HOOKROOT="$WT/ZZ-1"
expect 2 $U "$WT/ZZ-1/copy/b.md" "d session 開在工作區：主目錄設定的列照樣算（主目錄 ∪ 工作區）" "還缺：ux-writing" sid-v
expect 0 $U "$WT/ZZ-1/docs/b.md" "d session 開在工作區：不在任何列的檔 → 放行（對照）" "" sid-v
expect 2 $U "$R/copy/c.md" "d session 開在工作區、寫主目錄的檔 → 照主目錄的設定擋（不當成 repo 外）" "還缺：ux-writing" sid-v
expect 2 $G "$WT/ZZ-2/server/a.py" "d session 開在工作區 ZZ-1、寫 ZZ-2 的產品檔 → 照 ZZ-2 的票擋" "狀態是「完成」"
HOOKROOT="$R"

# ══ T-F2e 設定 lint ═════════════════════════════════════════════
bad_entry() {  # bad_entry <這一筆> <原因片段> <說明>
  cfg "$R" "$MAINCFG
SKILL_PATH_GATES=(\"agent-safety|src/*/agents/*\" \"$1\")"
  expect 2 $U "$R/docs/x.md" "e ${3} → fail-closed" "$2"
  msg_has "framework-config.sh:3" "e ${3}：擋下訊息指出寫在哪個檔第幾行"
}
bad_entry 'agent-safety' '少了「|」' "少了 |"
bad_entry 'agent-safety|src/*|x' '「|」只能有一個' "兩個 |"
bad_entry 'Agent-Safety|src/*' '只能用小寫英文' "skill 名稱有大寫"
bad_entry 'agent_safety|src/*' '只能用小寫英文' "skill 名稱有底線"
bad_entry '|src/*' 'skill 名稱是空的' "skill 名稱是空的"
bad_entry 'agent-safety|' '路徑樣式是空的' "樣式是空的"
bad_entry 'agent-safety|/src/*' '不能以 / 開頭' "樣式以 / 開頭"
bad_entry 'agent-safety|src/../x/*' '「..」' "樣式有 .."
bad_entry 'agent-safety|./src/*' '「.」' "樣式以 ./ 開頭"
bad_entry 'agent-safety|src//x' '連續的 /' "樣式有 //"
bad_entry 'agent-safety|src/' '不能以 / 結尾' "樣式以 / 結尾"
expect 0 $U "$R/scripts/framework-config.sh" "e 格式不對時，修復例外照樣能改設定檔（對照）"
cfg "$R" "$MAINCFG
SKILL_PATH_GATES=(\"agent-safety|src/*/agents/*\")"
expect 0 $U "$R/docs/x.md" "e 格式都對 → 不在列裡的檔放行（對照）"
# --lint：給 stack-pack-lint／stack-guard 呼叫的設定檢查
L="$TMP/lint 專案"
mkroot "$L"
git init -q "$L" >/dev/null 2>&1
cfg "$L" 'SKILL_PATH_GATES=("agent-safety|src/*/agents/*")'
lint() { LOUT="$(bash "$L/scripts/$U" --lint "$L" "$@" 2>&1)"; LCODE=$?; }
lint
{ [ "$LCODE" = 1 ] && case "$LOUT" in *"agent-safety 沒有安裝"*) true ;; *) false ;; esac; } \
  && ok "e --lint：skill 沒安裝 → 紅並點名" || err "e --lint 沒抓到沒安裝的 skill（exit ${LCODE}）：${LOUT}"
adapter "$L" agent-safety
lint
[ "$LCODE" = 0 ] && ok "e --lint：裝好了 → 綠（對照）" || err "e --lint 裝好了還是紅（exit ${LCODE}）：${LOUT}"
lint --require-hits
{ [ "$LCODE" = 1 ] && case "$LOUT" in *"一個版控裡的檔都沒命中"*) true ;; *) false ;; esac; } \
  && ok "e --lint --require-hits：骨架後沒有一列命中 → 紅" || err "e --require-hits 沒抓到零命中（exit ${LCODE}）：${LOUT}"
mkdir -p "$L/src/pkg/agents"
echo x > "$L/src/pkg/agents/a.py"
git -C "$L" add src/pkg/agents/a.py >/dev/null 2>&1
lint --require-hits
[ "$LCODE" = 0 ] && ok "e --lint --require-hits：有版控的檔命中 → 綠（對照）" || err "e --require-hits 有命中還是紅（exit ${LCODE}）：${LOUT}"
cfg "$L" 'SKILL_PATH_GATES=("agent-safety")'
lint
{ [ "$LCODE" = 1 ] && case "$LOUT" in *"少了「|」"*framework-config.sh:1*) true ;; *) false ;; esac; } \
  && ok "e --lint：格式不對 → 紅並指出哪個檔第幾行" || err "e --lint 沒抓到格式錯誤（exit ${LCODE}）：${LOUT}"
printf 'if then\n' > "$L/scripts/framework-config.sh"
lint
{ [ "$LCODE" = 1 ] && case "$LOUT" in *"設定載入失敗"*) true ;; *) false ;; esac; } \
  && ok "e --lint：設定載入失敗 → 紅" || err "e --lint 沒抓到載入失敗（exit ${LCODE}）：${LOUT}"

# ══ T-F2f 實體路徑正規化 ════════════════════════════════════════
cfg "$R" "$MAINCFG"
mkdir -p "$R/server" "$R/docs"
ln -s "$R" "$TMP/repo-link"
ln -s ../server "$R/docs/alias"
ln -s "$WT/ZZ-2" "$TMP/zz2-link"
ln -s "$WT/ZZ-1" "$TMP/zz1-link"
expect 2 $U "$TMP/repo-link/server/shop/admin.py" "f 經過符號連結的 repo 路徑 → 照擋" "$NEEDUI" sid-f
expect 2 $U "$R//server/./x/../shop/admin.py" "f 路徑有 //、.、.. → 照擋" "$NEEDUI" sid-f
expect 2 $U "$R/docs/alias/shop/admin.py" "f repo 內的符號連結指到畫面層 → 照擋" "$NEEDUI" sid-f
expect 2 $U "$R/SERVER/Shop/ADMIN.py" "f 大小寫不同 → 照擋" "$NEEDUI" sid-f
expect 2 $U "$R/web/還沒建/更深/x.tsx" "f 還不存在的深層路徑 → 照擋" "$NEEDUI" sid-f
expect 2 $U "$TMP_RAW/沙盒 repo/server/shop/admin.py" "f 暫存目錄的別名（macOS 的 /var → /private/var）→ 照擋" "$NEEDUI" sid-f
expect 2 $U "server/shop/admin.py" "f 相對路徑以 hook 的 cwd 為基準 → 照擋" "$NEEDUI" sid-f "$R"
touch "$R/cache/.skill-ok.ui-design.sid-f2"
expect 0 $U "$TMP/repo-link/server/shop/admin.py" "f 經過符號連結、已套 ui-design → 放行（對照）" "" sid-f2
expect 0 $U "$R/SERVER/Shop/ADMIN.py" "f 大小寫不同、已套 ui-design → 放行（對照）" "" sid-f2
expect 0 $U "$R/docs/alias-not/x.py" "f 不在列裡的檔 → 放行（對照）" "" sid-f
mkdir -p "$TMP/沙盒 repo-other/server/shop"
expect 0 $U "$TMP/沙盒 repo-other/server/shop/admin.py" "f 名字只是開頭相同的資料夾（…repo-other）是 repo 外 → 放行" "" sid-f
expect 2 $G "$TMP/zz2-link/server/a.py" "f 經過符號連結進工作區 ZZ-2 → 認得是 ZZ-2、照它的票擋" "狀態是「完成」"
msg_has "ZZ-2" "f 經過符號連結：擋下訊息講出真正的工作區名"
expect 0 $G "$TMP/zz1-link/server/a.py" "f 經過符號連結進工作區 ZZ-1（票開發中）→ 放行（對照）"
expect 2 $G "$WT/zz-2/server/a.py" "f 工作區名稱大小寫不同 → 用磁碟上的 ZZ-2 找票" "狀態是「完成」"
expect 2 $G "$R/.Claude/Worktrees/ZZ-2/server/a.py" "f .claude/worktrees 大小寫不同也認得是工作區" "狀態是「完成」"
expect 0 $G "$R/.Claude/Worktrees/ZZ-1/server/a.py" "f 大小寫不同的工作區路徑、票開發中 → 放行（對照）"
# 閘門自己被怎麼叫起來（ROOT 變形）都要算出同一個根
for hr in "$TMP/repo-link" "$R/./scripts/.." "$TMP_RAW/沙盒 repo"; do
  HOOKROOT="$hr"
  expect 2 $U "$R/server/shop/admin.py" "f 閘門從「${hr#"$TMP"}」叫起來（ROOT 變形）→ 照擋" "$NEEDUI" sid-f
  expect 0 $U "$R/server/shop/admin.py" "f 閘門從「${hr#"$TMP"}」叫起來、已套 → 放行（對照）" "" sid-f2
done
HOOKROOT="$R"

# ══ fail-closed：設定載入失敗 → repo 內的寫入一律擋，修復例外放行 ═════════════
FC="fail-closed"
cfg "$R" "$MAINCFG
if then"
expect 2 $G "$R/docs/a.md" "fc 設定壞了：ticket-gate 連 docs 也擋" "$FC"
msg_has "framework-config.sh" "fc 擋下訊息講出壞的是哪個檔"
msg_has "$R" "fc 擋下訊息講出壞的是哪個根目錄"
expect 2 $U "$R/docs/a.md" "fc 設定壞了：skill 閘門連 docs 也擋" "$FC"
expect 0 $G "$R/scripts/framework-config.sh" "fc 修復例外：scripts/framework-config.sh（對照）"
expect 0 $U "$R/scripts/framework-config.sh" "fc 修復例外：scripts/framework-config.sh（skill 閘門；對照）"
expect 0 $G "$R/scripts/stack-config/demo.sh" "fc 修復例外：scripts/stack-config/*.sh"
expect 2 $G "$R/scripts/stack-config/sub/demo.sh" "fc stack-config 的子資料夾不在例外 → 擋" "$FC"
expect 0 $G "$R/.stack-packs/demo.lock" "fc 修復例外：.stack-packs/ 底下"
expect 0 $U "$R/.stack-packs/demo/base/1.txt" "fc 修復例外：.stack-packs/ 底下的 base 副本"
expect 2 $G "$R/scripts/config-loader.sh" "fc 載入器本身不在例外 → 擋，指引用 git checkout 還原" "git checkout -- scripts/config-loader.sh"
mkdir -p "$R/.stack-packs"
printf 'conflict=src/pkg/a.py\n' > "$R/.stack-packs/demo.pending"
expect 0 $G "$R/src/pkg/a.py.merge" "fc 修復例外：pending 列出的 .merge"
expect 2 $G "$R/src/pkg/b.py.merge" "fc pending 沒列的 .merge → 擋" "$FC"
expect 2 $G "$R/src/pkg/a.py" "fc pending 列出的原檔本身不是例外 → 擋" "$FC"
rm -f "$R/.stack-packs/demo.pending"
expect 2 $G "$R/src/pkg/a.py.merge" "fc 沒有 pending 時 .merge 不是例外 → 擋" "$FC"
expect 0 $G "$TMP/elsewhere/a.py" "fc repo 外的檔照樣放行"
cfg "$R" "$MAINCFG"
expect 0 $G "$R/docs/a.md" "fc 設定修好 → 恢復放行（對照）"
# 載入器本身出事：不存在、中途 exit、沒設 OK、回報錯誤、語法錯誤、少了 cfg_union_root
cp "$R/scripts/config-loader.sh" "$TMP/loader.bak"
rm -f "$R/scripts/config-loader.sh"
expect 2 $G "$R/docs/a.md" "fc 載入器不存在 → 擋" "載入器不存在"
expect 2 $U "$R/docs/a.md" "fc 載入器不存在 → skill 閘門也擋" "載入器不存在"
expect 2 $G "$R/scripts/config-loader.sh" "fc 載入器不存在時，用寫檔工具重建它不是例外 → 擋" "git checkout -- scripts/config-loader.sh"
printf 'exit 0\n' > "$R/scripts/config-loader.sh"
expect 2 $G "$R/docs/a.md" "fc 載入器中途 exit 0 → 不會變成放行" "沒有跑完"
expect 2 $U "$R/docs/a.md" "fc 載入器中途 exit 0 → skill 閘門也不會放行" "沒有跑完"
printf 'if then\n' > "$R/scripts/config-loader.sh"
expect 2 $G "$R/docs/a.md" "fc 載入器語法錯誤 → 擋" "沒有跑完"
printf 'PRODUCT_DIRS=(); UI_PATH_GLOBS=(); SKILL_PATH_GATES=(); NO_PIPE_COMMANDS=()\ncfg_union_root() { :; }\n' > "$R/scripts/config-loader.sh"
expect 2 $G "$R/docs/a.md" "fc 載入器沒設 CONFIG_LOADER_OK → 擋" "CONFIG_LOADER_OK"
printf 'PRODUCT_DIRS=(); UI_PATH_GLOBS=(); SKILL_PATH_GATES=(); NO_PIPE_COMMANDS=()\ncfg_union_root() { :; }\nCONFIG_LOADER_OK=1\nCONFIG_LOAD_ERRORS="/某處: scripts/stack-config/demo.sh: 測試用的錯誤"\n' > "$R/scripts/config-loader.sh"
expect 2 $G "$R/docs/a.md" "fc 載入器回報錯誤 → 擋並照抄原因與位置" "scripts/stack-config/demo.sh: 測試用的錯誤"
printf 'PRODUCT_DIRS=(); UI_PATH_GLOBS=(); SKILL_PATH_GATES=(); NO_PIPE_COMMANDS=()\nCONFIG_LOADER_OK=1\nCONFIG_LOAD_ERRORS=""\n' > "$R/scripts/config-loader.sh"
expect 0 $G "$R/docs/a.md" "fc 精簡的假載入器、只寫主目錄 → 放行（對照：假載入器本身是好的）"
expect 2 $G "$WT/ZZ-1/docs/a.md" "fc 載入器少了 cfg_union_root、要合併工作區 → 擋" "cfg_union_root"
printf 'PRODUCT_DIRS=(); UI_PATH_GLOBS=(); SKILL_PATH_GATES=()\ncfg_union_root() { :; }\nCONFIG_LOADER_OK=1\nCONFIG_LOAD_ERRORS=""\n' > "$R/scripts/config-loader.sh"
expect 2 $G "$R/docs/a.md" "fc 載入器少定義一個陣列 → 擋" "沒有跑完"
cp "$TMP/loader.bak" "$R/scripts/config-loader.sh"
expect 0 $G "$R/docs/a.md" "fc 換回真的載入器 → 放行（對照）"

# 設定檔用 declare 宣告陣列：閘門是在函式裡經載入器 source 的，宣告會落在函式的範圍——照樣要讀得到
cfg "$R" 'declare -a PRODUCT_DIRS=("server")
declare -a UI_PATH_GLOBS=("server/*admin*.py")'
expect 2 $U "$R/server/shop/admin.py" "設定檔用 declare -a 宣告陣列 → skill 閘門照樣讀得到 → 擋" "$NEEDUI" sid-decl
expect 0 $U "$R/server/shop/models.py" "設定檔用 declare -a → 不在列裡的檔放行（對照）" "" sid-decl
ticket "$R/tickets" ZZ2-4 完成         # 暫時讓主目錄沒有開著的票，才看得出產品目錄有沒有讀到
expect 2 $G "$R/server/a.py" "設定檔用 declare -a 宣告陣列 → 無票閘門照樣讀得到產品目錄 → 擋" "$NOTICKET"
expect 0 $G "$R/lib/a.py" "設定檔用 declare -a → 不在產品目錄的檔放行（對照）"
ticket "$R/tickets" ZZ2-4 待開發

# ── 還沒設定的專案：兩個可設定的閘門都不擋（初始化前不能把人卡死）────────
cfg "$R" 'PRODUCT_DIRS=()
UI_PATH_GLOBS=()'
expect 0 $G "$R/server/a.py" "PRODUCT_DIRS 是空的 → 無票閘門不擋"
expect 0 $U "$R/server/shop/admin.py" "UI_PATH_GLOBS 是空的 → 畫面閘門不擋" "" sid-empty
# 設定檔裡根本沒有這兩個變數（從舊版升級、還沒補）：要安靜放行，不是報錯——
# hook 以 1 結束時工具照樣會跑，但每次寫檔都會噴一行錯誤
cfg "$R" 'PROJECT_NAME="舊設定檔"'
expect 0 $G "$R/server/a.py" "設定檔沒有 PRODUCT_DIRS → 無票閘門安靜放行"
[ -z "$MSG" ] && ok "設定檔沒有 PRODUCT_DIRS → 不印任何錯誤" || err "設定檔沒有 PRODUCT_DIRS 時印了東西：${MSG}"
expect 0 $U "$R/server/shop/admin.py" "設定檔沒有 UI_PATH_GLOBS → 畫面閘門安靜放行" "" sid-empty
[ -z "$MSG" ] && ok "設定檔沒有 UI_PATH_GLOBS → 不印任何錯誤" || err "設定檔沒有 UI_PATH_GLOBS 時印了東西：${MSG}"
# 連設定檔都沒有：算不算載入錯誤由載入器決定；閘門照載入器的判斷走——有錯就 fail-closed，沒錯就安靜放行
rm -f "$R/scripts/framework-config.sh"
missing_err="$( . "$R/scripts/config-loader.sh" "$R" >/dev/null 2>&1; printf '%s' "${CONFIG_LOAD_ERRORS:-}" )"
if [ -n "$missing_err" ]; then
  expect 2 $G "$R/server/a.py" "連設定檔都沒有（載入器判為錯誤）→ 無票閘門 fail-closed" "$FC"
  expect 2 $U "$R/server/shop/admin.py" "連設定檔都沒有（載入器判為錯誤）→ 畫面閘門 fail-closed" "$FC" sid-empty
  expect 0 $G "$R/scripts/framework-config.sh" "連設定檔都沒有 → 可以把設定檔寫回來（修復例外；對照）"
else
  expect 0 $G "$R/server/a.py" "連設定檔都沒有（載入器判為沒設定）→ 無票閘門安靜放行"
  expect 0 $U "$R/server/shop/admin.py" "連設定檔都沒有（載入器判為沒設定）→ 畫面閘門安靜放行" "" sid-empty
fi

[ "$fail" = 0 ] && echo "[worktree-gates-test] 全部通過" || exit 1
