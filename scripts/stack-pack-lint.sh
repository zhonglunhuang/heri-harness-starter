#!/usr/bin/env bash
# 技術棧選項包的 lint（規則見 `stacks/README.md`）。模式由參數決定：
#
#   --mode=project   只檢查已安裝的包（安裝後自檢；安裝、同步、stack-guard 都用這個）：
#                    三種 cwd（根目錄、子資料夾、repo 以外）經 config-loader.sh 讀得到包設定的每一列；
#                    make -n check 跑到 conflict-lint、stack-guard、check-<包>；make -n check-fast 跑到 check-fast-<包>；
#                    frontmatter 與 adapter 一致；包段落結尾位置 ≤ 32,768；已安裝的包設定過靜態規則。
#   --mode=template  模板 repo 用（.template-uninitialized 存在時 stack-guard 選這個，所以模板的 make check 一定跑到）：
#                    靜態檢查（PACK.md 每列 git ls-files --error-unmatch、原稿註記、frontmatter、名稱全模板唯一
#                    ——掃描排除 .stack-packs/、包設定與 mk lint、mk 每個目標都在 NO_PIPE、agents-md.md ≤1,000 bytes、
#                    stacks/<包>/ 有改動而版號沒升（基準：與 origin/stage 的 merge-base；沒有就用本機 stage）、
#                    模板不得有安裝產物），再從目前工作樹（含未提交的改動）建沙盒、移除 .template-uninitialized、
#                    逐一安裝每個包（含安裝後自檢）、PY_UV_RUN 換假指令跑完整 make check。
#   --root <目錄>    要檢查的根目錄（預設：cwd 所在的工作樹）。
#
# 不遞迴：沙盒裡的 make check 帶 STACK_PACK_LINT_SANDBOX=1；在沙盒裡 template 模式只做靜態檢查，
# stack-tools-test.sh 也會略過自己（外層已跑過，內容一樣）。
# 結束碼：0 通過；1 沒過；2 用法錯誤或自己跑不起來。
set -uo pipefail

TAG="[stack-pack-lint]"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
LIB="${HERE}/stack-lib.py"
MAKE_BIN="${STACK_MAKE:-make}"

die() { echo "${TAG} ❌ $1" >&2; exit "${2:-1}"; }

mode="" root=""
while [ $# -gt 0 ]; do
  case "$1" in
    --mode=*) mode="${1#--mode=}" ;;
    --root) shift; root="${1:-}" ;;
    --root=*) root="${1#--root=}" ;;
    *) die "看不懂的參數：$1（用法：stack-pack-lint.sh --mode=template|project [--root <目錄>]）" 2 ;;
  esac
  shift
done
case "$mode" in
  template | project) ;;
  *) die "要指定 --mode=template 或 --mode=project（寫的是「${mode}」）" 2 ;;
esac
command -v python3 >/dev/null 2>&1 || die "找不到 python3" 2
if [ -z "$root" ]; then
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "這裡不是 git 工作樹" 2
fi
root="$(cd "$root" 2>/dev/null && pwd -P)" || die "進不去根目錄 ${root}" 2

if [ "$mode" = project ]; then
  python3 "$LIB" selfcheck "$root"
  exit $?
fi

# ── 模板模式 ──
python3 "$LIB" template-lint "$root"
static_rc=$?

if [ "${STACK_PACK_LINT_SANDBOX:-}" = 1 ]; then
  echo "${TAG} 已在模板模式的沙盒裡：只做靜態檢查，不再建沙盒（不遞迴）"
  exit "$static_rc"
fi

packs="$(python3 "$LIB" list-packs "$root")" || die "列不出 stacks/ 底下的包" 2
if [ -z "$packs" ]; then
  echo "${TAG} stacks/ 沒有選項包：沙盒略過"
  exit "$static_rc"
fi
if [ "$static_rc" -ne 0 ]; then
  echo "${TAG} 靜態檢查沒過，沙盒（安裝＋完整 make check）這次不跑——先修上面的問題" >&2
  exit 1
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/stack-pack-lint.XXXXXX")" || die "建不出沙盒目錄" 2
trap 'rm -rf "$tmp"' EXIT
sb="${tmp}/sandbox"
log="${tmp}/log.txt"
G=(git -c user.name=stack-pack-lint -c user.email=stack-pack-lint@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null)

python3 "$LIB" copy-tree "$root" "$sb" || die "沙盒建不起來（複製工作樹失敗）" 2
rm -f "${sb}/.template-uninitialized"
(
  cd "$sb" || exit 1
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  "${G[@]}" init -q . && "${G[@]}" add -A && "${G[@]}" commit -q --no-verify -m "stack-pack-lint sandbox"
) >"$log" 2>&1 || { sed 's/^/    /' "$log" >&2; die "沙盒建不起來（git init／commit 失敗）" 2; }

fail=0
for p in $packs; do
  if ( cd "$sb" && bash scripts/stack-install.sh "$p" ) >"$log" 2>&1; then
    echo "${TAG} 沙盒：${p} 安裝與安裝後自檢 OK"
    ( cd "$sb" && "${G[@]}" add -A && "${G[@]}" commit -q --no-verify -m "install ${p}" ) >/dev/null 2>&1
  else
    sed 's/^/    /' "$log" >&2
    echo "${TAG} ❌ 沙盒：${p} 安裝失敗（上面是安裝工具的輸出）" >&2
    fail=1
  fi
done
[ "$fail" = 0 ] || exit 1

echo "${TAG} 沙盒：跑完整 make check（PY_UV_RUN 換成假指令；這一步要一點時間）"
(
  cd "$sb" || exit 1
  unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES
  STACK_PACK_LINT_SANDBOX=1 "$MAKE_BIN" check PY_UV_RUN=true
) >"$log" 2>&1
rc=$?
if [ "$rc" -ne 0 ]; then
  tail -40 "$log" | sed 's/^/    /' >&2
  echo "${TAG} ❌ 沙盒（裝好所有包、移除 .template-uninitialized 的模板）裡 make check 沒過（結束碼 ${rc}；上面是最後 40 行）" >&2
  exit 1
fi
echo "${TAG} 模板模式 OK：$(echo $packs) 在沙盒裡安裝、自檢、完整 make check 都通過"
exit 0
