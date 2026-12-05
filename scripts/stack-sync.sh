#!/usr/bin/env bash
# 把已安裝的技術棧選項包同步到 stacks/<包>/ 的新版：make stack-sync p=<包>（框架 v5.1.0）。
#
#   make stack-sync p=<包>                       三方合併（base＝受版控的 base 副本、ours＝專案副本、theirs＝新原稿去註記）
#   make stack-sync p=<包> continue=1            解完 .merge 後收尾（先驗證五步、全過才寫入）
#   make stack-sync p=<包> continue=1 keep-ours=<路徑>    再合一次檢查不等時，明確保留專案版本（多個用逗號分隔）
#   make stack-sync p=<包> continue=1 force=1    pending 記的檔在同步後被改過，仍要以現況收尾
#   make stack-sync p=<包> abort=1 [force=1]     放棄：只還原這次寫過的檔、刪 .merge 與 pending；lock 不動
#
# 根目錄＝呼叫時 cwd 所在的工作樹。細節（前置檢查、255 規則、改名、orphaned、新檔撞名、pending 格式、
# history、base 雜湊不符的復原步驟）都在 scripts/stack-lib.py 的 sync 子命令。
# 結束碼：0 完成或已是最新；1 拒絕或失敗（沒有寫入任何檔）；2 用法錯誤；3 有衝突（已寫 .merge 與 pending）。
set -uo pipefail

TAG="[stack-sync]"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
LIB="${HERE}/stack-lib.py"

die() { echo "${TAG} ❌ $1" >&2; exit "${2:-1}"; }
usage() { die "用法：make stack-sync p=<包> [continue=1 [keep-ours=<路徑>] [force=1] | abort=1 [force=1]]" 2; }

p="" cont="" abrt="" force="" keep=""
for a in "$@"; do
  case "$a" in
    p=*) p="${a#p=}" ;;
    continue=*) cont="${a#continue=}" ;;
    abort=*) abrt="${a#abort=}" ;;
    force=*) force="${a#force=}" ;;
    keep-ours=*) keep="${a#keep-ours=}" ;;
    -h | --help) usage ;;
    *) die "看不懂的參數：${a}" 2 ;;
  esac
done
for pair in "continue:$cont" "abort:$abrt" "force:$force"; do
  v="${pair#*:}"
  [ -z "$v" ] || [ "$v" = 1 ] || die "${pair%%:*}= 只能是 1（寫的是「${v}」）" 2
done
[ -n "$p" ] || usage
# 字元集合逐字列出：中文語系下 [a-z] 會把大寫也算進去
case "$p" in
  *[!abcdefghijklmnopqrstuvwxyz0123456789-]* | -* | *- | *--*) die "包名「${p}」不合法：只能用小寫英數與 -" 2 ;;
esac
[ "$cont" = 1 ] && [ "$abrt" = 1 ] && die "continue=1 與 abort=1 不能同時用" 2
command -v python3 >/dev/null 2>&1 || die "找不到 python3" 2

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "這裡不是 git 工作樹：在專案根目錄（或工作區）裡跑"
root="$(cd "$root" && pwd -P)" || die "進不去 ${root}"
cd "$root" || die "進不去 ${root}"

args=("$root" "$p")
[ "$cont" = 1 ] && args+=(--continue)
[ "$abrt" = 1 ] && args+=(--abort)
[ "$force" = 1 ] && args+=(--force)
if [ -n "$keep" ]; then
  IFS=',' read -r -a keeps <<<"$keep"
  for k in "${keeps[@]}"; do
    k="${k#"${k%%[![:space:]]*}"}"; k="${k%"${k##*[![:space:]]}"}"
    [ -n "$k" ] && args+=(--keep-ours "$k")
  done
fi
python3 "$LIB" sync "${args[@]}"
exit $?
