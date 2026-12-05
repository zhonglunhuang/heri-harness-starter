#!/usr/bin/env bash
# 安裝技術棧選項包：make stack-install p=<包>（框架 v5.1.0）。
#
# 根目錄＝呼叫時 cwd 所在的工作樹（主目錄或工作區都可以；不是這支腳本所在的 repo）。
# 前置檢查全部過了才動檔，失敗不動任何檔：
#   至少一個 commit；沒有進行中的 merge／rebase／cherry-pick（MERGE_HEAD 等）；p 合法；
#   stacks/<包>/ 已追蹤且乾淨；AGENTS.md 已追蹤且整份乾淨；還沒安裝過；
#   目的地（含 adapter）都不存在；AGENTS.md 有錨點、還沒有這個包的段落；skill／subagent 名稱不撞；
#   PACK.md 沒有壞列、絕對路徑、`..`、`.git/`；包設定過靜態規則（config-loader.sh --lint-pack-config）。
# 寫法：先把所有產物寫到暫存目錄（在 .git 裡，不在工作樹），全部成功才搬進工作樹；搬到一半失敗就還原。
# 搬完跑安裝後自檢（stack-pack-lint --mode=project，setup 期間也是專案模式）；沒過 → 全部還原、非 0 結束。
# 成功後印出逐檔 `git add`（git-scope 閘門不准 git add 資料夾）與待辦。
#
# 安裝產物：skill → .agents/skills/<名>/SKILL.md＋.claude/skills/<名>/SKILL.md（adapter）；
#   subagent → .claude/agents/；config.sh → scripts/stack-config/<包>.sh；stack.mk → make/stack-<包>.mk；
#   agents-md.md → AGENTS.md 錨點後的包段落；安裝紀錄 .stack-packs/<包>.lock＋base 副本 .stack-packs/<包>/base/<序號>.txt。
# 結束碼：0 安裝完成；1 前置檢查沒過或安裝失敗（工作樹沒有變動）；2 用法錯誤。
set -uo pipefail

TAG="[stack-install]"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
LIB="${HERE}/stack-lib.py"
LINT="${HERE}/stack-pack-lint.sh"

die() { echo "${TAG} ❌ $1" >&2; exit "${2:-1}"; }

p="${1:-}"
[ -n "$p" ] || die "沒有指定包名：make stack-install p=<包>（stacks/ 底下的資料夾名，例：p=python-agents）" 2
# 字元集合逐字列出：中文語系下 [a-z] 會把大寫也算進去
case "$p" in
  *[!abcdefghijklmnopqrstuvwxyz0123456789-]* | -* | *- | *--*) die "包名「${p}」不合法：只能用小寫英數與 -（stacks/ 底下的資料夾名）" 2 ;;
esac
command -v python3 >/dev/null 2>&1 || die "找不到 python3（安裝工具用 python3 3.9 標準庫）" 2

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "這裡不是 git 工作樹：在專案根目錄（或工作區）裡跑 make stack-install"
root="$(cd "$root" && pwd -P)" || die "進不去 ${root}"
cd "$root" || die "進不去 ${root}"

# ── 前置檢查（git 狀態；內容層面的檢查在 install-stage） ──
git rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 \
  || die "前置檢查：這個 repo 還沒有任何 commit——先做第一次 commit 再安裝（setup 的安裝步驟〈3b〉排在第一次 commit 之後）"
for ref in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
  git rev-parse -q --verify "$ref" >/dev/null 2>&1 && die "前置檢查：有進行中的 git 操作（${ref}）——先完成或放棄，再安裝"
done
for d in rebase-merge rebase-apply; do
  gp="$(git rev-parse --git-path "$d" 2>/dev/null)"
  [ -n "$gp" ] && [ -d "$gp" ] && die "前置檢查：有進行中的 rebase（${d}）——先完成或放棄，再安裝"
done
[ -f "stacks/${p}/PACK.md" ] || die "前置檢查：找不到 stacks/${p}/PACK.md（沒有這個包；可用的包：$(ls stacks 2>/dev/null | tr '\n' ' ')）"
git ls-files --error-unmatch -- "stacks/${p}/PACK.md" >/dev/null 2>&1 \
  || die "前置檢查：stacks/${p}/ 還沒進版控——安裝只裝已提交的原稿"
dirty="$(git status --porcelain --untracked-files=all -- "stacks/${p}" 2>/dev/null)"
[ -z "$dirty" ] || die "前置檢查：stacks/${p}/ 有未提交的改動（安裝只裝已提交的原稿）：
$(printf '%s\n' "$dirty" | sed 's/^/    /')"
git ls-files --error-unmatch -- AGENTS.md >/dev/null 2>&1 || die "前置檢查：AGENTS.md 不在版控裡"
dirty="$(git status --porcelain -- AGENTS.md 2>/dev/null)"
[ -z "$dirty" ] || die "前置檢查：AGENTS.md 有未提交的改動——安裝會在錨點後插入包段落，先 commit 或還原 AGENTS.md"

gtmp="$(git rev-parse --git-path stack-pack-tmp 2>/dev/null)" || die "算不出暫存位置（git rev-parse --git-path）" 2
case "$gtmp" in /*) ;; *) gtmp="${root}/${gtmp}" ;; esac
mkdir -p "$gtmp" || die "建不出暫存目錄 ${gtmp}" 2
work="$(mktemp -d "${gtmp}/install.XXXXXX")" || die "建不出暫存目錄" 2

applied=0
finish() {
  rc=$?
  if [ "$applied" = 1 ] && [ "$rc" -ne 0 ]; then
    python3 "$LIB" rollback "$root" "${work}/journal.json" >&2 || echo "${TAG} ⚠️ 還原沒有完全成功，請照上面的訊息手動處理" >&2
  fi
  rm -rf "$work"
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

# ── 內容檢查＋產物寫到暫存目錄（不碰工作樹） ──
python3 "$LIB" install-stage "$root" "$p" "$work" || exit 1

# ── 搬進工作樹（失敗由 install-apply 自己還原） ──
applied=1
python3 "$LIB" install-apply "$root" "$work" || { applied=0; exit 1; }

# ── 安裝後自檢（一律專案模式；setup 期間 .template-uninitialized 還在也一樣） ──
if ! bash "$LINT" --mode=project --root "$root" > "${work}/selfcheck.txt" 2>&1; then
  sed 's/^/    /' "${work}/selfcheck.txt" >&2
  echo "${TAG} ❌ 安裝後自檢沒過（上面是原因）——這次寫進去的檔全部還原。" >&2
  exit 1
fi
applied=0

python3 "$LIB" install-report "$root" "$work"
exit 0
