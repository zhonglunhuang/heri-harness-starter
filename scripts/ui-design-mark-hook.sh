#!/usr/bin/env bash
# PostToolUse hook（matcher: Skill）：skill **真的啟動成功**之後，留下本 session 的標記
# cache/.skill-ok.<skill>.<session key>，供 skill 閘門（ui-design-gate-hook.sh）判斷「動這些路徑前有沒有先套 skill」。
# 由 .claude/settings.json 的 hooks.PostToolUse 呼叫。職責單純：只寫標記、印 banner，永不擋（exit 0）。
#
# 檔名沿用 ui-design-mark-hook.sh（框架 v5.1 之前只認 ui-design；一般化之後認所有 skill，檔名不改）。
# 為什麼從 PreToolUse 改到 PostToolUse（框架 v5.1）：PreToolUse 在 skill 載入「之前」就留標記，
# 名稱打錯、skill 不存在、載入失敗也照樣解鎖閘門。現在要同時滿足：
#   ・tool_response 顯示成功（success 為 true；背景執行的 forked skill 只是「已送出」，不算）；
#   ・名稱取 tool_input.skill 在最後一個「:」或「/」之後的那一段（plugin 前綴、路徑都去掉），
#     只准小寫英文、數字、-（它會變成檔名的一部分）；
#   ・閘門的根目錄、主目錄、或 hook cwd 所在的工作區有 .claude/skills/<名>/SKILL.md（專案自己的 skill）。
# ui-design 另外留舊標記 cache/.ui-design-ok.<key>，相容還沒升級的閘門。
# session key 的算法與 skill 閘門一致：session_id 只留 [A-Za-z0-9._-]（其他字元換成 _），沒有就退回當日。
#
# 邊界（誠實聲明）：只認得「透過 Skill 工具啟動」這個事實；用別的方式讀 skill 內容偵測不到
# （閘門會擋，需透過 Skill 工具套用，或經同意用 override）。升級前就開著的 session 還掛著舊設定，要重開才生效。
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

# python 直接讀 stdin（先讀完再判斷）。輸出：mark、名稱、session key、主目錄、hook cwd 所在的工作區；不留就不印。
read -r -d '' PY <<'PYEOF' || true
import json, os, re, sys, time, unicodedata

def comps(p):
    return [c for c in p.split("/") if c not in ("", ".")]

def k(s):
    return unicodedata.normalize("NFC", s).casefold()

def under(p, root):
    pc, rc = comps(p), comps(root)
    if len(pc) <= len(rc) or any(k(a) != k(b) for a, b in zip(pc, rc)):
        return None
    return pc[len(rc):]

def main_of(root):
    rc = comps(root)
    if len(rc) >= 3 and k(rc[-3]) == ".claude" and k(rc[-2]) == "worktrees":
        return "/" + "/".join(rc[:-3])
    return root

def on_disk(parent, name):
    try:
        for e in os.listdir(parent):
            if k(e) == k(name):
                return e
    except OSError:
        pass
    return name

try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not isinstance(d, dict):
    sys.exit(0)
ti = d.get("tool_input") if isinstance(d.get("tool_input"), dict) else {}
tr = d.get("tool_response")
if isinstance(tr, str):
    try:
        tr = json.loads(tr)
    except Exception:
        tr = None
if not isinstance(tr, dict) or tr.get("success") is not True or tr.get("background"):
    sys.exit(0)  # 沒有成功（或只是背景送出）→ 不留
raw = ti.get("skill") or ti.get("name") or tr.get("commandName") or ""
if not isinstance(raw, str):
    sys.exit(0)
name = re.split(r"[:/]", raw.strip())[-1].strip()
if not re.fullmatch(r"[a-z0-9-]+", name):
    sys.exit(0)
sid = d.get("session_id") if isinstance(d.get("session_id"), str) else ""
sid = re.sub(r"[^A-Za-z0-9._-]", "_", sid.strip())
root = os.path.realpath(sys.argv[1])
main = main_of(root)
cwd_wt = ""
cwd = d.get("cwd") if isinstance(d.get("cwd"), str) else ""
if cwd:
    rest = under(os.path.realpath(cwd), main)
    if rest is not None and len(rest) >= 3 and k(rest[0]) == ".claude" and k(rest[1]) == "worktrees":
        cwd_wt = main + "/.claude/worktrees/" + on_disk(main + "/.claude/worktrees", rest[2])
out = ["mark", name, sid or "day-" + time.strftime("%Y%m%d"), main, cwd_wt]
if not any("\n" in f or "\r" in f for f in out):
    print("\n".join(out))
PYEOF

M=()
while IFS= read -r line; do M+=("$line"); done <<EOF
$(python3 -c "$PY" "$ROOT" 2>/dev/null)
EOF
[ "${M[0]:-}" = mark ] || exit 0
NAME="${M[1]}"; KEY="${M[2]}"; MAIN="${M[3]}"; CWD_WT="${M[4]:-}"

# 專案自己的 skill 才算：閘門的根、主目錄、或 hook cwd 所在的工作區要有 adapter（與閘門的 skill_visible 一致）
found=0
for r in "$ROOT" "$MAIN" "$CWD_WT"; do
  [ -n "$r" ] && [ -f "$r/.claude/skills/$NAME/SKILL.md" ] && { found=1; break; }
done
[ "$found" = 1 ] || exit 0

mkdir -p "$ROOT/cache" 2>/dev/null || true
touch "$ROOT/cache/.skill-ok.${NAME}.${KEY}" 2>/dev/null || true
[ "$NAME" = ui-design ] && { touch "$ROOT/cache/.ui-design-ok.${KEY}" 2>/dev/null || true; }

# 可視化：讓「skill 已啟動」在工作過程中看得到
echo "🎨 [skill-gate] ${NAME} 已啟動——本 session 要先套 ${NAME} 的路徑已解鎖。" >&2
exit 0
