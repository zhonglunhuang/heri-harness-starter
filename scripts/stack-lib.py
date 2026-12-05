#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""stack-lib.py —— 技術棧選項包（stack packs）的共用程式庫與命令列工具。

規範：`stacks/README.md`（包的結構、PACK.md 格式、原稿註記、config.sh 與 stack.mk 的規則）與 `docs/FRAMEWORK.md` v5.1.0；
安裝紀錄（`.stack-packs/`）、adapter、AGENTS.md 錨點與包段落的格式以本檔的讀寫函式為準（gen_adapter、find_anchor、insert_block…）。
只用 python3 3.9 標準庫（macOS 內建的 /usr/bin/python3；沒有 PyYAML、tomllib）。
三方合併用 `git merge-file`（暫存檔；相容 git 2.39：只用 -p、-L、--ours、--diff3）。

子命令（由 stack-install.sh、stack-sync.sh、stack-pack-lint.sh 與 Makefile 呼叫；一般不用直接跑）：
  status <根目錄>                 給 agent-status：每個已安裝的包印 0 到多行提示；永遠 exit 0
  pending-merges <根目錄>         每行一個 pending 列出的 *.merge（相對根目錄；閘門的修復例外用）
  conflict-lint <根目錄>          make conflict-lint：掃整棵工作樹的衝突標記（pending 列出的 *.merge 除外）
  guard <根目錄> <STACK_CHECKS_AT_CHECK> <STACK_CHECKS_FAST_AT_CHECK>   make stack-guard 的 (a)–(d)
  install-stage <根目錄> <包> <工作目錄>     檢查並把安裝產物寫到工作目錄（不碰工作樹）
  install-apply <根目錄> <工作目錄>          搬進工作樹；失敗自己還原
  install-report <根目錄> <工作目錄>         印逐檔 git add 與待辦
  rollback <根目錄> <journal.json>          照紀錄還原（安裝後自檢沒過時用）
  selfcheck <根目錄> [包…]        安裝後自檢（stack-pack-lint --mode=project）
  template-lint <根目錄>          stack-pack-lint --mode=template 的靜態部分
  list-packs <根目錄>             每行一個 stacks/ 底下有 PACK.md 的包名
  copy-tree <來源根目錄> <目的>   把工作樹（追蹤中＋未追蹤且未忽略、存在的檔）複製到沙盒
  sync <根目錄> <包> [--continue|--abort] [--force] [--keep-ours <路徑>]…
結束碼：0 通過／完成；1 檢查沒過或拒絕（沒有寫入任何檔）；2 用法錯誤或自己跑不起來；3 同步有衝突（已寫 pending）。
"""

import datetime
import difflib
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile

LIMIT = 32768                 # Codex 讀 AGENTS.md 的上限（bytes）
AGENTS_MD_MAX = 1000          # 包段落（去註記後）上限
ANCHOR_MAX = 240              # 錨點兩行的上限（I5）
ANCHOR = b'<!-- stack-packs:anchor -->'
ANNOT_PREFIXES = (b'<!-- stacks-original:', b'# stacks-original:')
PACK_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
SEMVER_RE = re.compile(r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')
SEG_RE = re.compile(r'^[\w.@+-]+$')
SHA_RE = re.compile(r'^[0-9a-f]{64}$')
SKILL_DEST_RE = re.compile(r'^\.agents/skills/([^/]+)/SKILL\.md$')
AGENT_DEST_RE = re.compile(r'^\.claude/agents/([^/]+)\.md$')
MARKER_RE = re.compile(rb'^(<{7}|>{7})( |\r?$)')
MERGE_MARKER_RE = re.compile(rb'^(<{7}|\|{7}|>{7})( |\r?$)')
SEP_RE = re.compile(rb'^={7}\r?$')
NAME_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
CONFIG_ARRAYS = ('PRODUCT_DIRS', 'SKILL_PATH_GATES', 'NO_PIPE_COMMANDS', 'WORKTREE_COPY_GLOBS')
DRIFT_ARRAYS = ('SKILL_PATH_GATES', 'PRODUCT_DIRS')
RESERVED_PREFIXES = ('.stack-packs/', 'stacks/', '.claude/skills/', '.claude/worktrees/', 'cache/', '.githooks/')
RESERVED_FILES = ('makefile', 'agents.md', 'claude.md', 'scripts/framework-config.sh',
                  'scripts/config-loader.sh', '.claude/settings.json', '.template-uninitialized')
SKILL_FIELDS = ('name', 'description', 'license', 'compatibility', 'allowed-tools')
AGENT_FIELDS = ('name', 'description', 'tools', 'model', 'color')
ADAPTER_TAIL = ('\n# Claude Adapter\n\nCanonical instructions live at:\n\n'
                '`../../../.agents/skills/{name}/SKILL.md`\n\n'
                'Read that file completely and follow it. This file exists only so Claude Code can discover the skill.\n')
NAME_SCAN_PRUNE = ('.git', '.stack-packs', 'cache', 'node_modules', '.venv', 'venv', '__pycache__')
NAME_SCAN_PRUNE_REL = ('.claude/worktrees', '.claude/skills')
TMP_TAG = '.stack-tmp'


class StackError(Exception):
    def __init__(self, msg, code=1):
        Exception.__init__(self, msg)
        self.code = code


def die(msg, code=1):
    raise StackError(msg, code)


# ───────────────────────────── 小工具 ─────────────────────────────

def sha256(data):
    return hashlib.sha256(data).hexdigest()


def now_iso():
    return datetime.datetime.now().astimezone().replace(microsecond=0).isoformat()


def phys(path):
    return os.path.realpath(os.path.abspath(path))


def ap(root, rel):
    """根目錄＋以 / 分隔的相對路徑 → 絕對路徑。"""
    return os.path.join(root, *rel.split('/'))


def read_bytes(path):
    with open(path, 'rb') as f:
        return f.read()


def read_rel(root, rel):
    return read_bytes(ap(root, rel))


def sha_or_absent(root, rel):
    p = ap(root, rel)
    if not os.path.lexists(p):
        return 'absent'
    if os.path.isdir(p) and not os.path.islink(p):
        return 'directory'
    return sha256(read_bytes(p))


def strip_annotation(data):
    """去註記：刪掉以 `<!-- stacks-original:` 或 `# stacks-original:` 開頭的整行（I3）。"""
    lines = data.splitlines(True)
    return b''.join(l for l in lines if not l.startswith(ANNOT_PREFIXES))


def norm_ws(data):
    """「忽略空白」的比較基準：拿掉所有空白字元。"""
    return re.sub(rb'\s+', b'', data)


def is_text(data):
    if b'\0' in data:
        return False
    try:
        data.decode('utf-8')
    except UnicodeDecodeError:
        return False
    return True


def semver_tuple(v):
    m = SEMVER_RE.match(v or '')
    return tuple(int(x) for x in m.groups()) if m else None


def diffstat(a, b):
    sm = difflib.SequenceMatcher(None, a.splitlines(), b.splitlines(), autojunk=False)
    add = rem = 0
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag in ('replace', 'delete'):
            rem += i2 - i1
        if tag in ('replace', 'insert'):
            add += j2 - j1
    return add, rem


def bullet(items, indent='    '):
    return '\n'.join(indent + x for x in items)


def check_pack_name(p):
    if not p:
        die('沒有指定包名：make stack-install p=<包>（stacks/ 底下的資料夾名，例：p=python-agents）', 2)
    if not PACK_RE.match(p):
        die('包名「%s」不合法：只能用小寫英數與 -（stacks/ 底下的資料夾名）' % p, 2)


def scrubbed_env(extra=None):
    env = dict(os.environ)
    for k in ('MAKEFLAGS', 'MFLAGS', 'MAKELEVEL', 'MAKEOVERRIDES', 'GNUMAKEFLAGS'):
        env.pop(k, None)
    if extra:
        env.update(extra)
    return env


def make_bin():
    return os.environ.get('STACK_MAKE') or 'make'


# ───────────────────────────── git ─────────────────────────────

def git(root, args, input_data=None):
    cmd = ['git', '-c', 'core.quotepath=off', '-C', root] + list(args)
    return subprocess.run(cmd, input=input_data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def git_ok(root, args):
    return git(root, args).returncode == 0


def git_toplevel(path):
    r = subprocess.run(['git', '-C', path, 'rev-parse', '--show-toplevel'],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode != 0:
        return None
    return r.stdout.decode('utf-8', 'surrogateescape').strip()


def ls_files(root, others=True):
    args = ['ls-files', '-z', '--cached']
    if others:
        args += ['--others', '--exclude-standard']
    r = git(root, args)
    if r.returncode != 0:
        die('列不出工作樹的檔案（git ls-files 失敗）：%s' % r.stderr.decode('utf-8', 'replace').strip(), 2)
    seen, out = set(), []
    for x in r.stdout.split(b'\0'):
        if not x:
            continue
        s = x.decode('utf-8', 'surrogateescape')
        if s not in seen:
            seen.add(s)
            out.append(s)
    return out


def dirty_paths(root, rels):
    """這些路徑（檔或資料夾）有沒有未提交的改動（含未追蹤）。回傳 porcelain 行。"""
    if not rels:
        return []
    r = subprocess.run(['git', '-c', 'core.quotepath=off', '--literal-pathspecs', '-C', root, 'status',
                        '--porcelain=v1', '--untracked-files=all', '--'] + list(rels),
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode != 0:
        die('git status 失敗：%s' % r.stderr.decode('utf-8', 'replace').strip(), 2)
    return [l for l in r.stdout.decode('utf-8', 'surrogateescape').splitlines() if l.strip()]


def operation_in_progress(root):
    for ref in ('MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD'):
        if git_ok(root, ['rev-parse', '-q', '--verify', ref]):
            return ref
    for d in ('rebase-merge', 'rebase-apply'):
        r = git(root, ['rev-parse', '--git-path', d])
        if r.returncode == 0:
            p = r.stdout.decode('utf-8', 'surrogateescape').strip()
            if not os.path.isabs(p):
                p = os.path.join(root, p)
            if os.path.isdir(p):
                return d
    return None


def git_precheck_common(root, what):
    if not git_ok(root, ['rev-parse', '-q', '--verify', 'HEAD^{commit}']):
        die('%s前置檢查：這個 repo 還沒有任何 commit——先做第一次 commit 再%s。' % (what, what))
    op = operation_in_progress(root)
    if op:
        die('%s前置檢查：有進行中的 git 操作（%s）——先完成或放棄那個 merge／rebase／cherry-pick 再%s。'
            % (what, op, what))


def git_tmp_dir(root):
    r = git(root, ['rev-parse', '--git-path', 'stack-pack-tmp'])
    if r.returncode == 0:
        p = r.stdout.decode('utf-8', 'surrogateescape').strip()
        if not os.path.isabs(p):
            p = os.path.join(root, p)
        try:
            os.makedirs(p, exist_ok=True)
            return p
        except OSError:
            pass
    return None


def make_workdir(root, prefix):
    base = git_tmp_dir(root)
    return tempfile.mkdtemp(prefix=prefix, dir=base)


# ───────────────────────────── 路徑規則 ─────────────────────────────

def check_relpath(p, what):
    """壞路徑（絕對路徑、`..`、`.git/`、怪字元）→ StackError。"""
    if not p:
        die('%s是空的' % what)
    if p.startswith('/') or p.startswith('\\') or re.match(r'^[A-Za-z]:', p) or '\\' in p:
        die('%s「%s」是絕對路徑或含反斜線：只准相對路徑' % (what, p))
    for seg in p.split('/'):
        if seg == '':
            die('%s「%s」有空的路徑段（// 或結尾 /）' % (what, p))
        if seg in ('.', '..'):
            die('%s「%s」含 `.` 或 `..`：不准跳出或繞路' % (what, p))
        if seg.lower() == '.git':
            die('%s「%s」指到 `.git/`：不准' % (what, p))
        if not SEG_RE.match(seg) or seg.startswith('-'):
            die('%s「%s」含不允許的字元（只准英數、中文、`. _ @ + -`，不准空白、引號、`| : # $ *` 等；段落不得以 - 開頭）'
                % (what, p))


# ───────────────────────────── PACK.md（I3） ─────────────────────────────

class Row(object):
    def __init__(self, src, dest, kind, lineno):
        self.src, self.dest, self.kind, self.lineno = src, dest, kind, lineno

    @property
    def skill(self):
        m = SKILL_DEST_RE.match(self.dest)
        return m.group(1) if m else None

    @property
    def agent(self):
        m = AGENT_DEST_RE.match(self.dest)
        return m.group(1) if m else None

    @property
    def adapter(self):
        return adapter_path(self.dest)


def adapter_path(dest):
    m = SKILL_DEST_RE.match(dest)
    return '.claude/skills/%s/SKILL.md' % m.group(1) if m else None


def block_dest(p):
    return 'AGENTS.md#stack:%s' % p


class Pack(object):
    def __init__(self, name, version, requires, hints, rows, renames, pack_dir):
        self.name, self.version, self.requires = name, version, requires
        self.hints, self.rows, self.renames, self.dir = hints, rows, renames, pack_dir


def parse_pack_text(text, p, pack_dir='', where='PACK.md'):
    fields = {}
    hints = []
    rows, renames = [], []
    in_list = False
    seen_header = False
    for i, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip()
        if not in_list:
            if line == '## 檔案清單':
                in_list = seen_header = True
                continue
            m = re.match(r'^(name|version|requires|status-hint): (.+)$', line)
            if m:
                k, v = m.group(1), m.group(2).strip()
                if k == 'status-hint':
                    hm = re.match(r'^missing-root-file (\S+) => (.+)$', v)
                    if not hm:
                        die('%s 第 %d 行：status-hint 看不懂（只支援 `missing-root-file <檔> => <訊息>`）' % (where, i))
                    check_relpath(hm.group(1), '%s 第 %d 行 status-hint 的檔名' % (where, i))
                    hints.append(('missing-root-file', hm.group(1), hm.group(2).strip()))
                else:
                    if k in fields:
                        die('%s 第 %d 行：欄位 %s 重複' % (where, i, k))
                    fields[k] = v
            continue
        if not line.strip():
            continue
        if line.startswith('## '):
            die('%s 第 %d 行：〈檔案清單〉之後不能再有標題（說明文字放在清單之前）' % (where, i))
        m = re.match(r'^rename: (\S+) => (\S+)$', line)
        if m:
            check_relpath(m.group(1), '%s 第 %d 行 rename 的舊原稿' % (where, i))
            check_relpath(m.group(2), '%s 第 %d 行 rename 的新原稿' % (where, i))
            renames.append((m.group(1), m.group(2), i))
            continue
        m = re.match(r'^(\S+) => (\S+)$', line)
        if not m:
            die('%s 第 %d 行是壞列：「%s」（每列要是 `<原稿> => <目的地>` 或 `rename: <舊原稿> => <新原稿>`）'
                % (where, i, line))
        src, dest = m.group(1), m.group(2)
        check_relpath(src, '%s 第 %d 行的原稿' % (where, i))
        if src.lower() == 'pack.md':
            die('%s 第 %d 行：PACK.md 本身不能當原稿' % (where, i))
        if '#' in dest:
            if dest != block_dest(p):
                die('%s 第 %d 行：段落列的目的地只能是 `%s`（寫的是「%s」）' % (where, i, block_dest(p), dest))
            kind = 'block'
        else:
            check_relpath(dest, '%s 第 %d 行的目的地' % (where, i))
            low = dest.lower()
            if low in RESERVED_FILES or any(low.startswith(x) for x in RESERVED_PREFIXES):
                die('%s 第 %d 行：目的地「%s」是框架保留的位置（AGENTS.md 只能用段落列；adapter 由安裝器產生）'
                    % (where, i, dest))
            if low.startswith('scripts/stack-config/') and dest != 'scripts/stack-config/%s.sh' % p:
                die('%s 第 %d 行：包設定的目的地只能是 scripts/stack-config/%s.sh' % (where, i, p))
            if low.startswith('make/stack-') and dest != 'make/stack-%s.mk' % p:
                die('%s 第 %d 行：mk 的目的地只能是 make/stack-%s.mk' % (where, i, p))
            kind = 'file'
        rows.append(Row(src, dest, kind, i))
    if not seen_header:
        die('%s 沒有〈## 檔案清單〉這一行' % where)
    for k in ('name', 'version'):
        if k not in fields:
            die('%s 缺欄位 `%s: …`' % (where, k))
    if fields['name'] != p:
        die('%s 的 name「%s」與資料夾名「%s」不同' % (where, fields['name'], p))
    if not SEMVER_RE.match(fields['version']):
        die('%s 的 version「%s」不是 semver（例：0.1.0）' % (where, fields['version']))
    if not rows:
        die('%s 的〈檔案清單〉是空的' % where)
    seen_src, seen_dest = {}, {}
    for r in rows:
        if r.src in seen_src:
            die('%s 第 %d 行：原稿 %s 重複（第 %d 行已列）' % (where, r.lineno, r.src, seen_src[r.src]))
        seen_src[r.src] = r.lineno
        d = r.dest.lower()
        if d in seen_dest:
            die('%s 第 %d 行：目的地 %s 重複（第 %d 行已列）' % (where, r.lineno, r.dest, seen_dest[d]))
        seen_dest[d] = r.lineno
        a = r.adapter
        if a:
            seen_dest[a.lower()] = r.lineno
    if sum(1 for r in rows if r.kind == 'block') > 1:
        die('%s：段落列只能有一列' % where)
    olds = set()
    for old, new, i in renames:
        if old in seen_src:
            die('%s 第 %d 行：rename 的舊原稿 %s 還在清單裡' % (where, i, old))
        if new not in seen_src:
            die('%s 第 %d 行：rename 的新原稿 %s 不在清單裡' % (where, i, new))
        if old in olds:
            die('%s 第 %d 行：rename 的舊原稿 %s 重複' % (where, i, old))
        olds.add(old)
    return Pack(fields['name'], fields['version'], fields.get('requires', ''), hints, rows,
                [(o, n) for o, n, _ in renames], pack_dir)


def load_pack(root, p):
    pack_dir = ap(root, 'stacks/%s' % p)
    path = os.path.join(pack_dir, 'PACK.md')
    if not os.path.isfile(path):
        die('找不到 stacks/%s/PACK.md（沒有這個包？）' % p)
    try:
        text = read_bytes(path).decode('utf-8')
    except UnicodeDecodeError:
        die('stacks/%s/PACK.md 不是 UTF-8 文字檔' % p)
    return parse_pack_text(text, p, pack_dir, 'stacks/%s/PACK.md' % p)


def load_originals(pack):
    out = {}
    for r in pack.rows:
        path = ap(pack.dir, r.src)
        if not os.path.lexists(path):
            die('stacks/%s/%s 不存在（PACK.md 第 %d 行）' % (pack.name, r.src, r.lineno))
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            die('stacks/%s/%s 不是一般檔案（不准符號連結或資料夾）' % (pack.name, r.src))
        data = read_bytes(path)
        if not is_text(data):
            die('stacks/%s/%s 不是 UTF-8 文字檔（原稿必須是文字檔）' % (pack.name, r.src))
        out[r.src] = data
    return out


def list_packs(root):
    d = ap(root, 'stacks')
    if not os.path.isdir(d):
        return []
    return sorted(n for n in os.listdir(d)
                  if os.path.isdir(os.path.join(d, n)) and os.path.isfile(os.path.join(d, n, 'PACK.md')))


# ───────────────────────────── frontmatter 與 adapter（I4） ─────────────────────────────

def yaml_plain_ok(v):
    if v == '' or '\t' in v:
        return False
    if v[0] in '\'"':
        q = v[0]
        if len(v) < 2 or v[-1] != q:
            return False
        inner = v[1:-1]
        if q == "'":
            return "'" not in inner.replace("''", '')
        return re.match(r'^(?:[^"\\]|\\.)*$', inner) is not None
    if v[0] in '[]{}#&*!|>%@`,':
        return False
    if v[0] in '-?:' and (len(v) == 1 or v[1] == ' '):
        return False
    if ': ' in v or ' #' in v or v.endswith(':'):
        return False
    return True


def parse_frontmatter(text, where):
    """回傳 (欄位 → 原始行清單, frontmatter 結束那行的索引)。只認標準寫法：單行值，或 description 的 `>-` 區塊。"""
    lines = text.splitlines(True)
    if not lines or lines[0].rstrip('\r\n') != '---':
        die('%s：第一行要是 frontmatter 的 `---`' % where)
    end = None
    for i in range(1, len(lines)):
        if lines[i].rstrip('\r\n') == '---':
            end = i
            break
    if end is None:
        die('%s：frontmatter 沒有結束的 `---`' % where)
    fields, order, cur = {}, [], None
    for i in range(1, end):
        line = lines[i]
        body = line.rstrip('\r\n')
        m = re.match(r'^([A-Za-z][A-Za-z0-9_-]*):(?: (.*))?$', body)
        if m:
            k = m.group(1)
            if k in fields:
                die('%s：frontmatter 欄位 %s 重複' % (where, k))
            fields[k] = [line]
            order.append(k)
            cur = k
            continue
        if body.startswith(' ') and body.strip() and cur == 'description' \
                and fields[cur][0].rstrip('\r\n').endswith(': >-'):
            fields[cur].append(line)
            continue
        if not body.strip() and cur == 'description' and fields[cur][0].rstrip('\r\n').endswith(': >-'):
            fields[cur].append(line)
            continue
        die('%s：frontmatter 第 %d 行看不懂（只准 `欄位: 值` 單行，或 description 用 `>-` 區塊）：「%s」'
            % (where, i + 1, body))
    for k in order:
        first = fields[k][0].rstrip('\r\n')
        val = first.split(':', 1)[1][1:] if ': ' in first else ''
        if k == 'description' and val == '>-':
            if len(fields[k]) < 2 or not any(x.strip() for x in fields[k][1:]):
                die('%s：description 的 `>-` 區塊是空的' % where)
            continue
        if not yaml_plain_ok(val):
            die('%s：frontmatter 的 %s 值無法當成 YAML 單行字串解析（不能含 `: `、` #`，不能以 `[ { > | * & ! % @` 開頭；需要時改用 `>-` 區塊）：「%s」'
                % (where, k, val))
    return fields, end


def fm_value(fields, k):
    if k not in fields:
        return None
    first = fields[k][0].rstrip('\r\n')
    val = first.split(':', 1)[1][1:] if ': ' in first else ''
    if val == '>-':
        return ' '.join(x.strip() for x in fields[k][1:] if x.strip())
    return val


def check_frontmatter(data, dest, kind_hint=None):
    """kind_hint: 'skill' 或 'agent'。回傳 name。"""
    text = data.decode('utf-8')
    fields, _ = parse_frontmatter(text, dest)
    allowed = SKILL_FIELDS if kind_hint == 'skill' else AGENT_FIELDS
    for k in fields:
        if k not in allowed:
            die('%s：frontmatter 有非標準欄位 `%s`（%s 只准 %s）'
                % (dest, k, 'skill' if kind_hint == 'skill' else 'subagent', '、'.join(allowed)))
    name = fm_value(fields, 'name')
    if not name or not NAME_RE.match(name):
        die('%s：frontmatter 的 name 要是小寫英數與 -（寫的是「%s」）' % (dest, name))
    if not fm_value(fields, 'description'):
        die('%s：frontmatter 缺 description' % dest)
    return name


def gen_adapter(skill_data, where='SKILL.md'):
    text = skill_data.decode('utf-8')
    fields, _ = parse_frontmatter(text, where)
    if 'name' not in fields or 'description' not in fields:
        die('%s：frontmatter 缺 name 或 description，產生不了 adapter' % where)
    name = fm_value(fields, 'name')

    def ensure_nl(lines):
        s = ''.join(lines)
        return s if s.endswith('\n') else s + '\n'
    out = '---\n' + ensure_nl(fields['name']) + ensure_nl(fields['description']) + '---\n' + ADAPTER_TAIL.format(name=name)
    return out.encode('utf-8')


# ───────────────────────────── AGENTS.md 錨點與段落（I5） ─────────────────────────────

def _lt(line):
    return line.rstrip(b'\r\n').rstrip()


def block_markers(p):
    return ('<!-- stack:%s:begin -->' % p).encode(), ('<!-- stack:%s:end -->' % p).encode()


BLOCK_LINE_RE = re.compile(rb'^<!-- stack:([a-z0-9-]+):(begin|end) -->$')


def scan_blocks(lines, where='AGENTS.md'):
    """回傳 [(包, begin 行, end 行)]；壞掉（只有一端、巢狀、重複）→ StackError。"""
    out, open_name, open_i, seen = [], None, None, set()
    for i, l in enumerate(lines):
        m = BLOCK_LINE_RE.match(_lt(l))
        if not m:
            if _lt(l).startswith(b'<!-- stack:') and not _lt(l).startswith(b'<!-- stack-packs:'):
                die('%s 第 %d 行：看起來像包段落標記但格式不對：%s' % (where, i + 1, _lt(l).decode('utf-8', 'replace')))
            continue
        name, kind = m.group(1).decode(), m.group(2)
        if kind == b'begin':
            if open_name is not None:
                die('%s 第 %d 行：包段落 %s 還沒結束就開始 %s（不准巢狀）' % (where, i + 1, open_name, name))
            if name in seen:
                die('%s 第 %d 行：包段落 %s 出現兩次' % (where, i + 1, name))
            open_name, open_i = name, i
        else:
            if open_name != name:
                die('%s 第 %d 行：包段落 %s 的結尾標記沒有對應的開頭' % (where, i + 1, name))
            out.append((name, open_i, i))
            seen.add(name)
            open_name = None
    if open_name is not None:
        die('%s：包段落 %s 只有開頭、沒有結尾標記' % (where, open_name))
    return out


def find_anchor(lines, where='AGENTS.md'):
    idx = [i for i, l in enumerate(lines) if _lt(l) == ANCHOR]
    if not idx:
        die('%s 沒有錨點 `<!-- stack-packs:anchor -->`（模板的 AGENTS.md 在〈這是什麼〉之前有這一行；'
            '從舊版模板升級的專案先合併模板更新）' % where)
    if len(idx) > 1:
        die('%s 的錨點 `<!-- stack-packs:anchor -->` 出現 %d 次（只能一次）' % (where, len(idx)))
    return idx[0]


def get_block(agents, p):
    """回傳段落內容（bytes）；沒有段落 → None。"""
    lines = agents.splitlines(True)
    for name, b, e in scan_blocks(lines):
        if name == p:
            return b''.join(lines[b + 1:e])
    return None


def set_block(agents, p, content):
    lines = agents.splitlines(True)
    for name, b, e in scan_blocks(lines):
        if name == p:
            if content and not content.endswith(b'\n'):
                content += b'\n'
            return b''.join(lines[:b + 1]) + content + b''.join(lines[e:])
    die('AGENTS.md 沒有 %s 的段落' % p)


def insert_block(agents, p, content):
    lines = agents.splitlines(True)
    a = find_anchor(lines)
    blocks = scan_blocks(lines)
    if any(n == p for n, _, _ in blocks):
        die('AGENTS.md 已經有 %s 的段落' % p)
    pos = a
    if a + 1 < len(lines) and lines[a + 1].startswith(b'>'):
        pos = a + 1
    for _, b, e in blocks:
        if b > a and e > pos:
            pos = e
    head = lines[:pos + 1]
    if head and not head[-1].endswith(b'\n'):
        head[-1] = head[-1] + b'\n'
    if content and not content.endswith(b'\n'):
        content += b'\n'
    begin, end = block_markers(p)
    return b''.join(head) + b'\n' + begin + b'\n' + content + end + b'\n' + b''.join(lines[pos + 1:])


def block_end_offset(agents, p):
    lines = agents.splitlines(True)
    for name, b, e in scan_blocks(lines):
        if name == p:
            return sum(len(l) for l in lines[:e + 1])
    return None


# ───────────────────────────── 安裝紀錄 ─────────────────────────────

class Entry(object):
    def __init__(self, seq, kind, src, dest, sha):
        self.seq, self.kind, self.src, self.dest, self.sha = seq, kind, src, dest, sha


class Lock(object):
    def __init__(self, pack, version, installed_at, entries, deleted=None, orphans=None):
        self.pack, self.version, self.installed_at = pack, version, installed_at
        self.entries = sorted(entries, key=lambda e: e.seq)
        self.deleted = list(deleted or [])
        self.orphans = list(orphans or [])

    def by_seq(self):
        return dict((e.seq, e) for e in self.entries)


def lock_rel(p):
    return '.stack-packs/%s.lock' % p


def base_rel(p, seq):
    return '.stack-packs/%s/base/%d.txt' % (p, seq)


def pending_rel(p):
    return '.stack-packs/%s.pending' % p


def pending_dir_rel(p):
    return '.stack-packs/%s/pending' % p


def history_rel(p):
    return '.stack-packs/%s.history.md' % p


def overrides_rel(p):
    return '.stack-packs/%s.overrides' % p


def block_merge_rel(p):
    return '.stack-packs/%s/AGENTS-block.merge' % p


def check_dest(dest, p, what):
    if dest == block_dest(p):
        return
    check_relpath(dest, what)


def parse_lock_text(text, p, where=None):
    where = where or lock_rel(p)
    vals, entries, deleted, orphans = {}, [], [], []
    for i, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip('\r')
        if not line.strip() or line.startswith('#'):
            continue
        if '=' not in line:
            die('%s 第 %d 行看不懂：「%s」' % (where, i, line))
        k, v = line.split('=', 1)
        if k in ('pack', 'version', 'installed_at'):
            if k in vals:
                die('%s 第 %d 行：%s 重複' % (where, i, k))
            vals[k] = v
        elif k == 'entry':
            parts = v.split('|')
            if len(parts) != 5:
                die('%s 第 %d 行：entry 要有 5 欄（序號|file 或 block|原稿|目的地|sha256）' % (where, i))
            seq, kind, src, dest, sha = parts
            if not re.match(r'^[1-9][0-9]*$', seq):
                die('%s 第 %d 行：序號「%s」不是正整數' % (where, i, seq))
            if kind not in ('file', 'block'):
                die('%s 第 %d 行：種類「%s」要是 file 或 block' % (where, i, kind))
            check_relpath(src, '%s 第 %d 行的原稿' % (where, i))
            check_dest(dest, p, '%s 第 %d 行的目的地' % (where, i))
            if (kind == 'block') != (dest == block_dest(p)):
                die('%s 第 %d 行：種類與目的地不一致' % (where, i))
            if not SHA_RE.match(sha):
                die('%s 第 %d 行：sha256「%s」格式不對' % (where, i, sha))
            entries.append(Entry(int(seq), kind, src, dest, sha))
        elif k == 'deleted':
            deleted.append(v)
        elif k == 'orphan':
            check_dest(v, p, '%s 第 %d 行的 orphan' % (where, i))
            orphans.append(v)
        else:
            die('%s 第 %d 行：不認得的欄位 %s' % (where, i, k))
    for k in ('pack', 'version', 'installed_at'):
        if k not in vals:
            die('%s 不完整：缺 %s=' % (where, k))
    if vals['pack'] != p:
        die('%s 的 pack=%s 與檔名不符' % (where, vals['pack']))
    if not SEMVER_RE.match(vals['version']):
        die('%s 的 version=%s 不是 semver' % (where, vals['version']))
    if not entries:
        die('%s 不完整：沒有任何 entry=' % where)
    seqs = [e.seq for e in entries]
    if len(set(seqs)) != len(seqs):
        die('%s：序號重複' % where)
    dests = [e.dest.lower() for e in entries]
    if len(set(dests)) != len(dests):
        die('%s：目的地重複' % where)
    known = set(e.dest for e in entries)
    for d in deleted:
        if d not in known:
            die('%s：deleted=%s 不是任何 entry 的目的地' % (where, d))
    return Lock(p, vals['version'], vals['installed_at'], entries, deleted, orphans)


def format_lock(lock):
    out = ['pack=%s' % lock.pack, 'version=%s' % lock.version, 'installed_at=%s' % lock.installed_at]
    for e in sorted(lock.entries, key=lambda x: x.seq):
        out.append('entry=%d|%s|%s|%s|%s' % (e.seq, e.kind, e.src, e.dest, e.sha))
    for d in lock.deleted:
        out.append('deleted=%s' % d)
    for d in lock.orphans:
        out.append('orphan=%s' % d)
    return ('\n'.join(out) + '\n').encode('utf-8')


def read_lock(root, p):
    path = ap(root, lock_rel(p))
    if not os.path.isfile(path):
        die('沒有安裝紀錄 %s（這個包沒裝過？先 make stack-install p=%s）' % (lock_rel(p), p))
    try:
        text = read_bytes(path).decode('utf-8')
    except UnicodeDecodeError:
        die('%s 不是 UTF-8 文字檔' % lock_rel(p))
    return parse_lock_text(text, p)


def installed_packs(root):
    d = ap(root, '.stack-packs')
    if not os.path.isdir(d):
        return []
    return sorted(n[:-5] for n in os.listdir(d) if n.endswith('.lock') and os.path.isfile(os.path.join(d, n)))


def verify_base(root, lock):
    bad = []
    for e in lock.entries:
        rel = base_rel(lock.pack, e.seq)
        h = sha_or_absent(root, rel)
        if h != e.sha:
            bad.append('%s（%s）：%s' % (rel, e.dest, '檔案不存在' if h == 'absent' else '雜湊與 lock 不符'))
    return bad


def find_consistent_commit(root, p):
    r = git(root, ['log', '--format=%H %s', '-n', '50', '--', lock_rel(p), '.stack-packs/%s/' % p])
    if r.returncode != 0:
        return None
    for line in r.stdout.decode('utf-8', 'replace').splitlines():
        c = line.split(' ', 1)[0]
        lr = git(root, ['show', '%s:%s' % (c, lock_rel(p))])
        if lr.returncode != 0:
            continue
        try:
            lk = parse_lock_text(lr.stdout.decode('utf-8'), p)
        except (StackError, UnicodeDecodeError):
            continue
        ok = True
        for e in lk.entries:
            br = git(root, ['show', '%s:%s' % (c, base_rel(p, e.seq))])
            if br.returncode != 0 or sha256(br.stdout) != e.sha:
                ok = False
                break
        if ok:
            return line
    return None


def recovery_steps(root, p):
    hint = find_consistent_commit(root, p)
    lines = [
        'base 副本的 sha256 與 lock 不符（常見原因：兩條分支各跑過 sync、合併時解了 lock 的衝突）。復原步驟：',
        '  1. git log --oneline -- .stack-packs/%s/ .stack-packs/%s.lock   找 lock 與 base 最後一次一致的 commit' % (p, p),
    ]
    if hint:
        lines.append('     （自動找到的候選：%s）' % hint[:120])
    lines += [
        '  2. git checkout <commit> -- .stack-packs/%s/ .stack-packs/%s.lock' % (p, p),
        '  3. 重跑 make stack-sync p=%s' % p,
        '  禁止直接改 lock 裡的雜湊——那等於讓下次三方合併用錯 base。',
    ]
    return '\n'.join(lines)


# ───────────────────────────── 包設定（靜態解析） ─────────────────────────────

CFG_LINE_RE = re.compile(r'^(PRODUCT_DIRS|SKILL_PATH_GATES|NO_PIPE_COMMANDS|WORKTREE_COPY_GLOBS)\+=\((.*)\)\s*$')


def config_values(text):
    """只做抽值（規則檢查以 config-loader.sh --lint-pack-config 為準）。"""
    out = dict((k, []) for k in CONFIG_ARRAYS)
    for line in text.splitlines():
        m = CFG_LINE_RE.match(line.strip())
        if m:
            out[m.group(1)].extend(re.findall(r'"([^"]*)"', m.group(2)))
    return out


def loader_path(root):
    return ap(root, 'scripts/config-loader.sh')


def lint_pack_config(root, path, label):
    lp = loader_path(root)
    if not os.path.isfile(lp):
        return ['%s：找不到 scripts/config-loader.sh（設定載入器），包設定無法檢查' % label]
    r = subprocess.run(['bash', lp, '--lint-pack-config', path], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       env=scrubbed_env())
    if r.returncode != 0:
        msg = (r.stderr + r.stdout).decode('utf-8', 'replace').strip()
        return ['%s 沒過包設定的靜態規則（config-loader.sh --lint-pack-config）：\n%s' % (label, bullet(msg.splitlines(), '      '))]
    return []


def read_overrides(root, p):
    """回傳 (set((陣列, 值)), 錯誤清單)。格式：<陣列名>|<值>|<理由>（值可含 |，理由取最後一個 | 之後）。"""
    path = ap(root, overrides_rel(p))
    out, errs = set(), []
    if not os.path.isfile(path):
        return out, errs
    for i, line in enumerate(read_bytes(path).decode('utf-8', 'replace').splitlines(), 1):
        s = line.strip()
        if not s or s.startswith('#'):
            continue
        parts = s.split('|')
        if len(parts) < 3:
            errs.append('%s 第 %d 行要寫成 <陣列名>|<值>|<理由>' % (overrides_rel(p), i))
            continue
        arr, reason, val = parts[0].strip(), parts[-1].strip(), '|'.join(parts[1:-1])
        if arr not in CONFIG_ARRAYS:
            errs.append('%s 第 %d 行：陣列名「%s」不認得' % (overrides_rel(p), i, arr))
            continue
        if not reason:
            errs.append('%s 第 %d 行：沒寫理由（拿掉守備範圍要附理由）' % (overrides_rel(p), i))
            continue
        out.add((arr, val))
    return out, errs


def config_entry(lock):
    for e in lock.entries:
        if e.kind == 'file' and e.dest == 'scripts/stack-config/%s.sh' % lock.pack:
            return e
    return None


def drift(root, lock):
    """回傳 (沒有 overrides 的拿掉列, 有 overrides 的拿掉列, overrides 錯誤)。"""
    e = config_entry(lock)
    if e is None:
        return [], [], []
    bpath = ap(root, base_rel(lock.pack, e.seq))
    if not os.path.isfile(bpath):
        return [], [], []
    base = config_values(read_bytes(bpath).decode('utf-8', 'replace'))
    ipath = ap(root, e.dest)
    inst = config_values(read_bytes(ipath).decode('utf-8', 'replace')) if os.path.isfile(ipath) \
        else dict((k, []) for k in CONFIG_ARRAYS)
    ov, errs = read_overrides(root, lock.pack)
    missing, covered = [], []
    for arr in DRIFT_ARRAYS:
        for v in base[arr]:
            if v not in inst[arr]:
                (covered if (arr, v) in ov else missing).append((arr, v))
    return missing, covered, errs


# ───────────────────────────── 三方合併 ─────────────────────────────

def merge3(ours, base, theirs, labels, ours_strategy=False, diff3=False, theirs_strategy=False):
    td = tempfile.mkdtemp(prefix='stack-merge.')
    try:
        paths = []
        for n, data in (('ours', ours), ('base', base), ('theirs', theirs)):
            path = os.path.join(td, n)
            with open(path, 'wb') as f:
                f.write(data)
            paths.append(path)
        cmd = ['git', 'merge-file', '-p']
        if ours_strategy:
            cmd.append('--ours')
        if theirs_strategy:
            cmd.append('--theirs')
        if diff3:
            cmd.append('--diff3')
        cmd += ['-L', labels[0], '-L', labels[1], '-L', labels[2]] + paths
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if r.returncode < 0 or r.returncode >= 128:
            die('git merge-file 失敗（結束碼 %d）：%s' % (r.returncode, r.stderr.decode('utf-8', 'replace').strip()))
        return r.returncode, r.stdout
    finally:
        shutil.rmtree(td, ignore_errors=True)


def conflict_upstream_lines(diff3_out):
    """從 --diff3 的合併結果抽出「衝突區內上游（theirs）有、base 沒有」的非空行。"""
    out, state, base_lines, theirs_lines = [], None, [], []
    for line in diff3_out.splitlines(True):
        if line.startswith(b'<<<<<<<') and MERGE_MARKER_RE.match(line):
            state, base_lines, theirs_lines = 'ours', [], []
        elif state == 'ours' and line.startswith(b'|||||||'):
            state = 'base'
        elif state in ('ours', 'base') and SEP_RE.match(line):
            state = 'theirs'
        elif state == 'theirs' and line.startswith(b'>>>>>>>'):
            bset = set(norm_ws(x) for x in base_lines)
            for x in theirs_lines:
                if norm_ws(x) and norm_ws(x) not in bset:
                    out.append(x if x.endswith(b'\n') else x + b'\n')
            state = None
        elif state == 'base':
            base_lines.append(line)
        elif state == 'theirs':
            theirs_lines.append(line)
    return out


def conflict_region_lines(diff3_out):
    """衝突區內（三邊）出現過的所有行（拿掉空白後；空行不算）。"""
    out, inside = set(), False
    for line in diff3_out.splitlines():
        if line.startswith(b'<<<<<<<') and MERGE_MARKER_RE.match(line):
            inside = True
            continue
        if inside and line.startswith(b'>>>>>>>'):
            inside = False
            continue
        if inside and not line.startswith(b'|||||||') and not SEP_RE.match(line):
            n = norm_ws(line)
            if n:
                out.add(n)
    return out


def remerge_check(mine, base, theirs, marked, labels):
    """再合一次檢查（E17）。回傳 (問題清單, 原衝突區內上游有、解法沒有的行)。

    1. `git merge-file --ours`：以 .merge 為 ours 再合一次，結果（忽略空白）要等於 .merge——
       原衝突區以外的上游變更（含刪除）沒進來就不等。
    2. 補強（同一個上游 hunk 只收了一半時 --ours 會被「重疊」蓋過）：再用 --theirs 合一次，
       兩者不同的地方，若是「上游刪掉的行又出現」或「上游加的行不見」，而且那一行不在原衝突區（三邊都不在），也算沒進來。
       git 把相鄰的修改當成衝突，所以專案的客製若緊鄰上游的改動，在同步當下就已經在衝突區裡，不會被誤報。
    """
    problems = []
    _, out = merge3(mine, base, theirs, labels, ours_strategy=True)
    if norm_ws(out) != norm_ws(mine):
        diff = list(difflib.unified_diff(mine.decode('utf-8', 'replace').splitlines(),
                                         out.decode('utf-8', 'replace').splitlines(),
                                         '.merge（你的解法）', '再合一次（上游變更補進來）', n=0, lineterm=''))
        problems += diff[:14]
    region = conflict_region_lines(marked)
    bl = set(norm_ws(l) for l in base.splitlines())
    tl = set(norm_ws(l) for l in theirs.splitlines())
    up_del, up_add = bl - tl, tl - bl
    _, x2 = merge3(mine, base, theirs, labels, theirs_strategy=True)
    a = [norm_ws(l) for l in mine.splitlines()]
    b = [norm_ws(l) for l in x2.splitlines()]
    ra, rb = mine.splitlines(), x2.splitlines()
    sm = difflib.SequenceMatcher(None, a, b, autojunk=False)
    extra = []
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag in ('replace', 'delete'):
            for k in range(i1, i2):
                if a[k] and a[k] in up_del and a[k] not in region:
                    extra.append('上游刪掉的行又出現：%s' % ra[k].decode('utf-8', 'replace').strip())
        if tag in ('replace', 'insert'):
            for k in range(j1, j2):
                if b[k] and b[k] in up_add and b[k] not in region:
                    extra.append('上游的這行沒進來：%s' % rb[k].decode('utf-8', 'replace').strip())
    problems += extra[:10]
    have = set(norm_ws(l) for l in mine.splitlines())
    inner = [l.decode('utf-8', 'replace').strip() for l in conflict_upstream_lines(marked)
             if norm_ws(l) and norm_ws(l) not in have]
    return problems, inner


# ───────────────────────────── 交易（先寫、失敗全還原） ─────────────────────────────

class Txn(object):
    """每個要動的檔先記下原狀（備份或「原本不存在」），任何一步失敗就照紀錄倒回去。紀錄寫在 journal.json。"""

    def __init__(self, root, workdir, load=False):
        self.root, self.workdir = root, workdir
        self.journal = os.path.join(workdir, 'journal.json')
        self.ops, self.dirs, self.touched = [], [], set()
        if load:
            with open(self.journal, 'r', encoding='utf-8') as f:
                j = json.load(f)
            self.root, self.ops, self.dirs = j['root'], j['ops'], j['dirs']
            self.touched = set(o[0] for o in self.ops)
        else:
            os.makedirs(os.path.join(workdir, 'backup'), exist_ok=True)
            self.save()

    def save(self):
        tmp = self.journal + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump({'root': self.root, 'ops': self.ops, 'dirs': self.dirs}, f, ensure_ascii=False)
        os.replace(tmp, self.journal)

    def _record(self, rel):
        if rel in self.touched:
            return
        path = ap(self.root, rel)
        if os.path.lexists(path):
            if os.path.isdir(path) and not os.path.islink(path):
                die('%s 是資料夾，不是檔案' % rel)
            b = os.path.join(self.workdir, 'backup', str(len(self.ops)))
            shutil.copy2(path, b, follow_symlinks=False)
            self.ops.append([rel, b])
        else:
            self.ops.append([rel, None])
        self.touched.add(rel)
        self.save()

    def _parents(self, rel):
        parts = rel.split('/')[:-1]
        cur = self.root
        for seg in parts:
            cur = os.path.join(cur, seg)
            if not os.path.lexists(cur):
                os.mkdir(cur)
                self.dirs.append(cur)
                self.save()
            elif not os.path.isdir(cur):
                die('%s 的上層 %s 不是資料夾' % (rel, os.path.relpath(cur, self.root)))

    def write(self, rel, data):
        self._record(rel)
        self._parents(rel)
        path = ap(self.root, rel)
        mode = None
        if os.path.isfile(path):
            mode = stat.S_IMODE(os.stat(path).st_mode)
        tmp = path + TMP_TAG
        with open(tmp, 'wb') as f:
            f.write(data)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, path)

    def remove(self, rel):
        self._record(rel)
        path = ap(self.root, rel)
        if os.path.lexists(path):
            os.remove(path)

    def rollback(self):
        errs = []
        for rel, b in reversed(self.ops):
            path = ap(self.root, rel)
            try:
                if b is None:
                    if os.path.lexists(path):
                        os.remove(path)
                else:
                    tmp = path + TMP_TAG
                    shutil.copy2(b, tmp, follow_symlinks=False)
                    os.replace(tmp, path)
            except OSError as e:
                errs.append('%s：%s' % (rel, e))
        for d in reversed(self.dirs):
            try:
                os.rmdir(d)
            except OSError:
                pass
        return errs


# ───────────────────────────── 複製工作樹 ─────────────────────────────

def copy_tree(src_root, dst_root):
    os.makedirs(dst_root, exist_ok=True)
    n = 0
    for rel in ls_files(src_root):
        s = ap(src_root, rel)
        if not os.path.lexists(s) or (os.path.isdir(s) and not os.path.islink(s)):
            continue
        d = ap(dst_root, rel)
        os.makedirs(os.path.dirname(d), exist_ok=True)
        if os.path.islink(s):
            os.symlink(os.readlink(s), d)
        else:
            shutil.copy2(s, d)
        n += 1
    return n


# ───────────────────────────── 名稱掃描 ─────────────────────────────

def scan_names(root):
    """name → [路徑]。掃 SKILL.md 與 agents/ 底下的 *.md（有 frontmatter name 的）；排除 .stack-packs/、adapter、.git 等。"""
    names = {}
    for dirpath, dirnames, filenames in os.walk(root):
        rel = os.path.relpath(dirpath, root).replace(os.sep, '/')
        rel = '' if rel == '.' else rel
        keep = []
        for d in dirnames:
            r = (rel + '/' + d) if rel else d
            if d in NAME_SCAN_PRUNE or r in NAME_SCAN_PRUNE_REL:
                continue
            keep.append(d)
        dirnames[:] = keep
        for fn in filenames:
            if not (fn == 'SKILL.md' or (os.path.basename(dirpath) == 'agents' and fn.endswith('.md'))):
                continue
            path = os.path.join(dirpath, fn)
            try:
                text = read_bytes(path).decode('utf-8')
                fields, _ = parse_frontmatter(text, path)
            except (StackError, UnicodeDecodeError, OSError):
                continue
            name = fm_value(fields, 'name')
            if name:
                names.setdefault(name, []).append((rel + '/' + fn) if rel else fn)
    return names


def project_names(root):
    """專案目前有的 skill／subagent 名稱（.agents/skills、.claude/skills、.claude/agents）。"""
    out = {}
    for pattern_dir, is_skill in (('.agents/skills', True), ('.claude/skills', True), ('.claude/agents', False)):
        d = ap(root, pattern_dir)
        if not os.path.isdir(d):
            continue
        for n in sorted(os.listdir(d)):
            path = os.path.join(d, n, 'SKILL.md') if is_skill else os.path.join(d, n)
            if is_skill and not os.path.isfile(path):
                continue
            if not is_skill and not n.endswith('.md'):
                continue
            try:
                fields, _ = parse_frontmatter(read_bytes(path).decode('utf-8'), path)
                name = fm_value(fields, 'name')
            except (StackError, UnicodeDecodeError, OSError):
                name = None
            label = os.path.relpath(path, root)
            if name:
                out.setdefault(name, []).append(label)
            stem = n[:-3] if (not is_skill and n.endswith('.md')) else n
            if stem != name:
                out.setdefault(stem, []).append(label)
    return out


# ───────────────────────────── 安裝 ─────────────────────────────

def cmd_install_stage(root, p, work):
    root = phys(root)
    check_pack_name(p)
    pack = load_pack(root, p)
    originals = load_originals(pack)
    for rel in (lock_rel(p), '.stack-packs/%s' % p, pending_rel(p)):
        if os.path.lexists(ap(root, rel)):
            die('%s 已經安裝過（%s 存在）。要更新請用 make stack-sync p=%s' % (p, rel, p))
    exist = []
    for r in pack.rows:
        if r.kind == 'file':
            if os.path.lexists(ap(root, r.dest)):
                exist.append(r.dest)
            if r.adapter and os.path.lexists(ap(root, r.adapter)):
                exist.append(r.adapter + '（adapter）')
    if exist:
        die('目的地已經有檔案（安裝不覆蓋）：\n%s' % bullet(exist))
    agents_path = ap(root, 'AGENTS.md')
    if not os.path.isfile(agents_path):
        die('找不到 AGENTS.md')
    agents = read_bytes(agents_path)
    lines = agents.splitlines(True)
    find_anchor(lines)
    blocks = scan_blocks(lines)
    if any(n == p for n, _, _ in blocks):
        die('AGENTS.md 已經有 %s 的段落（<!-- stack:%s:begin -->）' % (p, p))
    existing = project_names(root)
    clash = []
    stripped = {}
    for r in pack.rows:
        stripped[r.src] = strip_annotation(originals[r.src])
        kind = 'skill' if r.skill else ('agent' if r.agent else None)
        if kind:
            name = check_frontmatter(stripped[r.src], 'stacks/%s/%s' % (p, r.src), kind)
            want = r.skill or r.agent
            if name != want:
                die('stacks/%s/%s：frontmatter 的 name「%s」與目的地名稱「%s」不同' % (p, r.src, name, want))
            if name in existing:
                clash.append('%s（已有：%s）' % (name, '、'.join(existing[name])))
    if clash:
        die('名稱撞到專案裡既有的 skill／subagent：\n%s' % bullet(clash))
    errs = []
    for r in pack.rows:
        if r.dest == 'scripts/stack-config/%s.sh' % p:
            errs += lint_pack_config(root, ap(pack.dir, r.src), 'stacks/%s/%s' % (p, r.src))
    if errs:
        die('\n'.join(errs))
    # 寫到工作目錄（不碰工作樹）
    files_dir = os.path.join(work, 'files')
    os.makedirs(files_dir, exist_ok=True)
    writes = []

    def stage(rel, data):
        n = os.path.join(files_dir, str(len(writes)))
        with open(n, 'wb') as f:
            f.write(data)
        writes.append({'path': rel, 'file': n})

    entries = []
    new_agents = agents
    for seq, r in enumerate(pack.rows, 1):
        data = stripped[r.src]
        if r.kind == 'block':
            if len(data) > AGENTS_MD_MAX:
                die('stacks/%s/%s 去註記後 %d bytes，超過包段落上限 %d' % (p, r.src, len(data), AGENTS_MD_MAX))
            new_agents = insert_block(new_agents, p, data)
        else:
            stage(r.dest, data)
            if r.adapter:
                stage(r.adapter, gen_adapter(data, r.dest))
        entries.append(Entry(seq, r.kind, r.src, r.dest, sha256(data)))
    if new_agents != agents:
        pos = block_end_offset(new_agents, p)
        if pos is not None and pos > LIMIT:
            die('裝完後 %s 的段落結尾在第 %d byte，超過 %d（Codex 只讀前 32 KiB）——先把錨點之前的內容縮短'
                % (p, pos, LIMIT))
        stage('AGENTS.md', new_agents)
    for e in entries:
        stage(base_rel(p, e.seq), stripped[e.src])
    lock = Lock(p, pack.version, now_iso(), entries)
    stage(lock_rel(p), format_lock(lock))
    with open(os.path.join(work, 'manifest.json'), 'w', encoding='utf-8') as f:
        json.dump({'pack': p, 'version': pack.version, 'requires': pack.requires, 'writes': writes},
                  f, ensure_ascii=False)
    print('[stack-install] 檢查通過，%d 個檔已備妥（還沒寫進工作樹）' % len(writes))
    return 0


def cmd_install_apply(root, work):
    root = phys(root)
    with open(os.path.join(work, 'manifest.json'), 'r', encoding='utf-8') as f:
        man = json.load(f)
    txn = Txn(root, work)
    try:
        for w in man['writes']:
            txn.write(w['path'], read_bytes(w['file']))
    except BaseException as e:
        errs = txn.rollback()
        msg = '寫進工作樹時失敗（%s）；已全部還原，工作樹沒有變動。' % e
        if errs:
            msg += '\n還原時有問題：\n' + bullet(errs)
        die(msg)
    print('[stack-install] 已寫入 %d 個檔' % len(man['writes']))
    return 0


def cmd_rollback(root, journal):
    txn = Txn(phys(root), os.path.dirname(journal), load=True)
    errs = txn.rollback()
    if errs:
        die('還原時有問題（請手動處理）：\n' + bullet(errs), 2)
    print('[stack] 已還原：這次寫進去的檔都撤回了')
    return 0


def git_add_lines(paths):
    return ['  git add %s' % x for x in paths]


def cmd_install_report(root, work):
    root = phys(root)
    with open(os.path.join(work, 'manifest.json'), 'r', encoding='utf-8') as f:
        man = json.load(f)
    p = man['pack']
    paths = [w['path'] for w in man['writes']]
    order = ['AGENTS.md'] + [x for x in paths if x != 'AGENTS.md' and not x.startswith('.stack-packs/')] \
        + [x for x in paths if x.startswith('.stack-packs/')]
    order = [x for x in order if x in paths]
    size = os.path.getsize(ap(root, 'AGENTS.md'))
    print('[stack-install] ✅ 已安裝 %s %s（%d 個檔），安裝後自檢通過。' % (p, man['version'], len(paths)))
    if man.get('requires'):
        print('[stack-install] 需求：%s（安裝不檢查，請自己確認環境）' % man['requires'])
    print('')
    print('要提交的檔（git-scope 閘門要求逐檔指名，不能 git add 資料夾；在 %s 執行）：' % root)
    print('\n'.join(git_add_lines(order)))
    print('')
    print('待辦：')
    print('  1. 先把這次安裝 commit、合進 stage，再開骨架票（骨架票的必做清單見包內 skill，例：add-backend-api〈骨架〉）。')
    print('  2. 確認 AGENTS.md〈技術棧〉〈目錄分層〉與包一致（包的技術棧見 stacks/%s/README.md）。' % p)
    print('  3. Claude Code 要重開 session 才看得到新 skill（實機確認後定稿）。')
    print('  4. AGENTS.md 現在 %d bytes；Codex 只讀前 32,768 bytes，〈嚴禁〉在尾端會先被截——'
          '整份超過時 make check 會警告，到時請縮短或調整段落順序。' % size)
    print('  5. 之後 stacks/%s/ 有新版：make stack-sync p=%s（三方合併；你在副本上的客製會保留）。' % (p, p))
    return 0


# ───────────────────────────── 安裝後自檢（project 模式） ─────────────────────────────

LOADER_PROBE = r'''
cd "$1" || exit 97
__r="$2"
set --
. "$__r/scripts/config-loader.sh" || exit 98
printf 'OK\t%s\n' "${CONFIG_LOADER_OK:-}"
printf 'ROOT\t%s\n' "${CONFIG_ROOT:-}"
printf '%s\n' "${CONFIG_LOAD_ERRORS:-}" | while IFS= read -r __l; do [ -n "$__l" ] && printf 'ERR\t%s\n' "$__l"; done
for __a in PRODUCT_DIRS SKILL_PATH_GATES NO_PIPE_COMMANDS WORKTREE_COPY_GLOBS; do
  eval "__n=\${#${__a}[@]}"
  __i=0
  while [ "$__i" -lt "${__n:-0}" ]; do
    eval "__v=\${${__a}[${__i}]}"
    printf '%s\t%s\n' "$__a" "$__v"
    __i=$((__i + 1))
  done
done
'''


def probe_loader(root, cwd):
    r = subprocess.run(['bash', '-c', LOADER_PROBE, 'probe', cwd, root], stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, env=scrubbed_env())
    vals = dict((k, []) for k in CONFIG_ARRAYS)
    meta = {'OK': '', 'ROOT': '', 'ERR': []}
    for line in r.stdout.decode('utf-8', 'replace').splitlines():
        if '\t' not in line:
            continue
        k, v = line.split('\t', 1)
        if k in vals:
            vals[k].append(v)
        elif k == 'ERR':
            meta['ERR'].append(v)
        elif k in meta:
            meta[k] = v
    return r.returncode, vals, meta, r.stderr.decode('utf-8', 'replace').strip()


def make_targets(root, goal):
    r = subprocess.run([make_bin(), '-n', '--debug=b', goal], cwd=root, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, env=scrubbed_env())
    out = (r.stdout + r.stderr).decode('utf-8', 'replace')
    targets = set(re.findall(r"Must remake target [`'](.+?)'", out))
    return r.returncode, targets, out


def selfcheck(root, packs=None, quiet=False):
    root = phys(root)
    errs = []
    packs = installed_packs(root) if not packs else packs
    if not packs:
        if not quiet:
            print('[stack-pack-lint] 專案模式：沒有已安裝的包，略過')
        return errs
    agents = read_bytes(ap(root, 'AGENTS.md')) if os.path.isfile(ap(root, 'AGENTS.md')) else None
    cfg_expect = {}
    for p in packs:
        try:
            lock = read_lock(root, p)
        except StackError as e:
            errs.append('%s：%s' % (p, e))
            continue
        for e in lock.entries:
            if e.dest in lock.deleted:
                continue
            if e.kind == 'block':
                if agents is None:
                    errs.append('%s：找不到 AGENTS.md' % p)
                    continue
                try:
                    content = get_block(agents, p)
                    pos = block_end_offset(agents, p)
                except StackError as ex:
                    errs.append('%s：%s' % (p, ex))
                    continue
                if content is None:
                    errs.append('%s：AGENTS.md 沒有包段落 <!-- stack:%s:begin -->（lock 記著它；專案刻意不要請記 deleted=）' % (p, p))
                elif pos > LIMIT:
                    errs.append('%s：AGENTS.md 的包段落結尾在第 %d byte，超過 %d（Codex 讀不到）' % (p, pos, LIMIT))
                continue
            path = ap(root, e.dest)
            if not os.path.isfile(path):
                errs.append('%s：%s 不存在（lock 記著它；專案刻意刪除請走 make stack-sync 記成 deleted=）' % (p, e.dest))
                continue
            m = SKILL_DEST_RE.match(e.dest)
            if m or AGENT_DEST_RE.match(e.dest):
                data = read_bytes(path)
                try:
                    name = check_frontmatter(data, e.dest, 'skill' if m else 'agent')
                except StackError as ex:
                    errs.append('%s：%s' % (p, ex))
                    continue
                want = m.group(1) if m else AGENT_DEST_RE.match(e.dest).group(1)
                if name != want:
                    errs.append('%s：%s 的 frontmatter name「%s」與資料夾／檔名「%s」不同' % (p, e.dest, name, want))
                if m:
                    ad = adapter_path(e.dest)
                    apth = ap(root, ad)
                    want_ad = gen_adapter(data, e.dest)
                    if not os.path.isfile(apth):
                        errs.append('%s：adapter %s 不存在' % (p, ad))
                    elif read_bytes(apth) != want_ad:
                        errs.append('%s：adapter %s 與 %s 的 frontmatter 不一致（應由 SKILL.md 的 name、description 逐字產生）'
                                    % (p, ad, e.dest))
            if e.dest == 'scripts/stack-config/%s.sh' % p:
                errs += lint_pack_config(root, path, e.dest)
                cfg_expect[p] = config_values(read_bytes(path).decode('utf-8', 'replace'))
    # 三種 cwd 都讀得到包設定的每一列
    if cfg_expect:
        if not os.path.isfile(loader_path(root)):
            errs.append('找不到 scripts/config-loader.sh，無法確認包設定有被載入')
        else:
            sub = ap(root, 'scripts')
            for cwd, label in ((root, '根目錄'), (sub, 'scripts/'), ('/', '根目錄以外（/）')):
                rc, vals, meta, stderr = probe_loader(root, cwd)
                if rc != 0:
                    errs.append('從 %s 載入設定失敗（結束碼 %d）：%s' % (label, rc, stderr[:300]))
                    continue
                if meta['OK'] != '1':
                    errs.append('從 %s 載入設定：CONFIG_LOADER_OK 不是 1' % label)
                if meta['ERR']:
                    errs.append('從 %s 載入設定有錯誤：\n%s' % (label, bullet(meta['ERR'], '      ')))
                if meta['ROOT'] and phys(meta['ROOT']) != root:
                    errs.append('從 %s 載入設定：CONFIG_ROOT＝%s，不是 %s' % (label, meta['ROOT'], root))
                for p, exp in sorted(cfg_expect.items()):
                    for arr in CONFIG_ARRAYS:
                        miss = [v for v in exp[arr] if v not in vals[arr]]
                        if miss:
                            errs.append('從 %s 載入設定：%s 的 %s 少了 %s' % (label, p, arr, '、'.join(miss)))
    # SKILL_PATH_GATES 的設定 lint（閘門自己的 --lint：一個 |、樣式格式、skill 已安裝；骨架建好後每個 skill 至少命中一列）
    gate = ap(root, 'scripts/ui-design-gate-hook.sh')
    if os.path.isfile(gate) and b'--lint' in read_bytes(gate):
        args = ['bash', gate, '--lint', root]
        if skeleton_built(root, packs):
            args.append('--require-hits')
        r = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=scrubbed_env())
        if r.returncode != 0:
            msg = (r.stderr + r.stdout).decode('utf-8', 'replace').strip().splitlines()
            errs.append('SKILL_PATH_GATES 的設定 lint（%s）沒過：\n%s' % (' '.join(['ui-design-gate-hook.sh'] + args[2:3] + args[4:]),
                                                                   bullet(msg[-10:], '      ')))
    # make -n check／check-fast 會跑到哪些目標
    rc, tg, out = make_targets(root, 'check')
    if rc != 0:
        errs.append('make -n check 失敗（結束碼 %d）：\n%s' % (rc, bullet(out.strip().splitlines()[-8:], '      ')))
    else:
        for p in packs:
            for t in ('conflict-lint', 'stack-guard', 'check-%s' % p):
                if t not in tg:
                    errs.append('make -n check 沒跑到 %s（根 Makefile 的框架附加區塊或 make/stack-%s.mk 接錯了）' % (t, p))
    rc, tg, out = make_targets(root, 'check-fast')
    if rc != 0:
        errs.append('make -n check-fast 失敗（結束碼 %d）：\n%s' % (rc, bullet(out.strip().splitlines()[-8:], '      ')))
    else:
        for p in packs:
            if 'check-fast-%s' % p not in tg:
                errs.append('make -n check-fast 沒跑到 check-fast-%s' % p)
    return errs


def skeleton_built(root, packs):
    """每個包都有 `status-hint: missing-root-file <檔>`、而且那些檔都在 → 骨架已建立（閘門 lint 加 --require-hits）。"""
    if not packs:
        return False
    for p in packs:
        try:
            hints = [h for h in load_pack(root, p).hints if h[0] == 'missing-root-file']
        except StackError:
            return False
        if not hints or any(not os.path.exists(ap(root, h[1])) for h in hints):
            return False
    return True


def cmd_selfcheck(root, packs):
    errs = selfcheck(root, packs)
    if errs:
        print('[stack-pack-lint] ❌ 專案模式（安裝後自檢）沒過：', file=sys.stderr)
        for e in errs:
            print('  - ' + e, file=sys.stderr)
        return 1
    ps = packs or installed_packs(phys(root))
    if ps:
        print('[stack-pack-lint] 專案模式 OK：%s（三種 cwd 讀得到包設定、make -n check／check-fast 接線、adapter、段落位置）'
              % '、'.join(ps))
    return 0


# ───────────────────────────── stack-guard (a)–(d) ─────────────────────────────

def cmd_guard(root, at_check, at_fast):
    root = phys(root)
    errs, warns = [], []
    checks, fasts = at_check.split(), at_fast.split()
    packs = installed_packs(root)
    agents = read_bytes(ap(root, 'AGENTS.md')) if os.path.isfile(ap(root, 'AGENTS.md')) else b''
    mkdir = ap(root, 'make')
    if os.path.isdir(mkdir):
        for n in sorted(os.listdir(mkdir)):
            m = re.match(r'^stack-(.+)\.mk$', n)
            if m and m.group(1) not in packs:
                errs.append('make/%s 沒有對應的安裝紀錄 .stack-packs/%s.lock（未經安裝的 mk 不受 stack-guard 檢查）' % (n, m.group(1)))
    for p in packs:
        try:
            lock = read_lock(root, p)
        except StackError as e:
            errs.append('%s：%s' % (p, e))
            continue
        if 'check-%s' % p not in checks:
            errs.append('(a) check 沒接到 check-%s：STACK_CHECKS_AT_CHECK＝「%s」。`-include make/stack-*.mk` 要在框架附加區塊的 '
                        '`STACK_CHECKS_AT_CHECK :=` 之前，make/stack-%s.mk 要有 `STACK_CHECKS += check-%s`' % (p, at_check, p, p))
        if 'check-fast-%s' % p not in fasts:
            errs.append('(a) check-fast 沒接到 check-fast-%s：STACK_CHECKS_FAST_AT_CHECK＝「%s」。`-include` 要在 '
                        '`STACK_CHECKS_FAST_AT_CHECK :=` 之前，mk 要有 `STACK_CHECKS_FAST += check-fast-%s`' % (p, at_fast, p))
        be = [e for e in lock.entries if e.kind == 'block' and e.dest not in lock.deleted]
        if be:
            try:
                pos = block_end_offset(agents, p)
            except StackError as ex:
                errs.append('(b) %s：%s' % (p, ex))
                pos = -1
            if pos is None:
                errs.append('(b) %s：AGENTS.md 沒有包段落（lock 記著它）' % p)
            elif pos > LIMIT:
                errs.append('(b) %s：AGENTS.md 的包段落結尾在第 %d byte，超過 %d——Codex 讀不到這段' % (p, pos, LIMIT))
        bad = verify_base(root, lock)
        if bad:
            errs.append('(c) %s：base 副本與 lock 不符：\n%s\n%s' % (p, bullet(bad, '      '),
                                                                  bullet(recovery_steps(root, p).splitlines(), '    ')))
        missing, covered, oerrs = drift(root, lock)
        for x in oerrs:
            errs.append('(d) %s' % x)
        if missing:
            errs.append('(d) %s：副本漂移——scripts/stack-config/%s.sh 相對 base 拿掉了守備範圍：\n%s\n'
                        '    要恢復就把列加回去；確定要拿掉，在 %s 每列記 <陣列名>|<值>|<理由>' % (
                            p, p, bullet(['%s「%s」' % (a, v) for a, v in missing], '      '), overrides_rel(p)))
        if covered:
            warns.append('%s：overrides 放行了 %d 列被拿掉的守備範圍（%s）' % (
                p, len(covered), '、'.join('%s「%s」' % (a, v) for a, v in covered)))
        if os.path.exists(ap(root, pending_rel(p))):
            warns.append('%s：同步進行中（%s 存在）→ 解完 make stack-sync p=%s continue=1；放棄 abort=1' % (p, pending_rel(p), p))
    if len(agents) > LIMIT:
        warns.append('AGENTS.md 共 %d bytes，超過 %d：Codex 只讀前 32 KiB，尾端（〈嚴禁〉）會被截（只警告；包段落的位置另外檢查）' % (len(agents), LIMIT))
    for w in warns:
        print('[stack-guard] ⚠️ ' + w)
    if errs:
        print('[stack-guard] ❌ 沒過：', file=sys.stderr)
        for e in errs:
            print('  - ' + e, file=sys.stderr)
        return 1
    print('[stack-guard] OK（%s）' % ('已安裝：' + '、'.join(packs) if packs else '沒有已安裝的包'))
    return 0


# ───────────────────────────── conflict-lint ─────────────────────────────

def read_pending_lenient(path):
    merges = []
    try:
        for line in read_bytes(path).decode('utf-8', 'replace').splitlines():
            if line.startswith('merge='):
                merges.append(line[6:].split('|')[0])
    except OSError:
        pass
    return merges


def pending_merges(root):
    out = []
    d = ap(root, '.stack-packs')
    if os.path.isdir(d):
        for n in sorted(os.listdir(d)):
            if n.endswith('.pending'):
                out += read_pending_lenient(os.path.join(d, n))
    return out


def cmd_pending_merges(root):
    for m in pending_merges(phys(root)):
        print(m)
    return 0


def cmd_conflict_lint(root):
    top = git_toplevel(root)
    if not top:
        print('[conflict-lint] ⚠️ 這裡不是 git 版本庫的工作樹，這次沒有檢查。', file=sys.stderr)
        return 2
    root = phys(top)
    skip = set(pending_merges(root))
    hits = []
    for rel in ls_files(root):
        if rel in skip:
            continue
        path = ap(root, rel)
        if not os.path.isfile(path) or os.path.islink(path):
            continue
        try:
            data = read_bytes(path)
        except OSError:
            continue
        if b'\0' in data[:8000]:
            continue
        if b'<<<<<<<' not in data and b'>>>>>>>' not in data:
            continue
        for i, line in enumerate(data.splitlines(), 1):
            if MARKER_RE.match(line):
                hits.append('%s:%d: %s' % (rel, i, line.decode('utf-8', 'replace')[:120]))
    if hits:
        print('[conflict-lint] ⛔ 發現沒解掉的 git 衝突標記（<<<<<<<／>>>>>>>）：', file=sys.stderr)
        for h in hits[:20]:
            print('    ' + h, file=sys.stderr)
        if len(hits) > 20:
            print('    … 還有 %d 處' % (len(hits) - 20), file=sys.stderr)
        print('[conflict-lint]    打開上面的檔，把 <<<<<<<、=======、>>>>>>> 連同不要的那一邊刪掉。'
              '同步進行中的 *.merge 不算（pending 列出的）。', file=sys.stderr)
        return 1
    print('[conflict-lint] OK（整棵工作樹，含未追蹤的檔；pending 列出的 *.merge %d 個除外）' % len(skip))
    return 0


# ───────────────────────────── status（給 agent-status） ─────────────────────────────

def lag(root, p, lock, pack, originals):
    by_src = dict((e.src, e) for e in lock.entries)
    ren = dict((new, old) for old, new in pack.renames)
    used, changed, new = set(), [], []
    for r in pack.rows:
        e = by_src.get(r.src) or by_src.get(ren.get(r.src, ''))
        if e is None:
            new.append(r.dest)
            continue
        used.add(e.seq)
        if sha256(strip_annotation(originals[r.src])) != e.sha or e.dest != r.dest:
            changed.append(r.dest)
    removed = [e.dest for e in lock.entries if e.seq not in used]
    return changed, new, removed


def status_lines(root, p):
    out = []
    try:
        lock = read_lock(root, p)
    except StackError as e:
        return ['⚠️ 技術棧包 %s：安裝紀錄讀不了（%s）→ make stack-guard 看細節' % (p, e)]
    if os.path.exists(ap(root, pending_rel(p))):
        merges = read_pending_lenient(ap(root, pending_rel(p)))
        out.append('⏸ 技術棧包 %s 同步進行中，%d 個衝突待解（%s）→ 解完 make stack-sync p=%s continue=1；放棄 abort=1'
                   % (p, len(merges), '、'.join(merges) or '—', p))
    bad = verify_base(root, lock)
    if bad:
        out.append('⛔ 技術棧包 %s：base 副本與安裝紀錄的雜湊不符（%d 個）→ make stack-guard 印復原步驟；禁止直接改 lock 的雜湊'
                   % (p, len(bad)))
    try:
        pack = load_pack(root, p)
        originals = load_originals(pack)
    except StackError as e:
        out.append('⚠️ 技術棧包 %s：stacks/%s/ 讀不了（%s），無法判斷是否落後' % (p, p, e))
        pack = None
    if pack is not None:
        changed, new, removed = lag(root, p, lock, pack, originals)
        if pack.version != lock.version or changed or new or removed:
            parts = []
            if changed:
                parts.append('%d 個檔有新內容' % len(changed))
            if new:
                parts.append('新增 %d 個' % len(new))
            if removed:
                parts.append('移除 %d 個' % len(removed))
            nxt = ('先把進行中的同步收尾（continue=1 或 abort=1）' if os.path.exists(ap(root, pending_rel(p)))
                   else 'make stack-sync p=%s' % p)
            out.append('⬆️ 技術棧包 %s 落後：已安裝 %s，stacks/ 是 %s（%s）→ %s'
                       % (p, lock.version, pack.version, '、'.join(parts) or '只有版號不同', nxt))
        for kind, arg, msg in pack.hints:
            if kind == 'missing-root-file' and not os.path.exists(ap(root, arg)):
                out.append('ℹ️ 技術棧包 %s：%s' % (p, msg))
    if lock.orphans:
        out.append('ℹ️ 技術棧包 %s：新版已移除、專案仍保留的檔（orphaned）：%s——要刪或留由專案決定'
                   % (p, '、'.join(lock.orphans)))
    try:
        missing, covered, oerrs = drift(root, lock)
    except (StackError, OSError) as e:
        missing, covered, oerrs = [], [], [str(e)]
    if missing:
        out.append('⚠️ 技術棧包 %s 副本漂移：scripts/stack-config/%s.sh 拿掉了 %s（沒記在 %s，make check 會紅）'
                   % (p, p, '、'.join('%s「%s」' % (a, v) for a, v in missing), overrides_rel(p)))
    if covered:
        out.append('ℹ️ 技術棧包 %s：overrides 放行 %d 列被拿掉的守備範圍（%s）'
                   % (p, len(covered), '、'.join('%s「%s」' % (a, v) for a, v in covered)))
    for x in oerrs:
        out.append('⚠️ 技術棧包 %s：%s' % (p, x))
    return out


def cmd_status(root):
    try:
        root = phys(root)
        packs = installed_packs(root)
        d = ap(root, '.stack-packs')
        orphan_pending = []
        if os.path.isdir(d):
            orphan_pending = [n[:-8] for n in os.listdir(d) if n.endswith('.pending') and n[:-8] not in packs]
        for p in packs:
            try:
                for line in status_lines(root, p):
                    print(line)
            except Exception as e:  # 簡報不能因為一個包壞掉而中斷
                print('⚠️ 技術棧包 %s：狀態讀不了（%s）' % (p, e))
        for p in sorted(orphan_pending):
            print('⚠️ 技術棧包 %s：有 %s 但沒有安裝紀錄 → 確認後刪除或 make stack-sync p=%s abort=1' % (p, pending_rel(p), p))
    except Exception as e:
        print('⚠️ stack-lib status 內部錯誤：%s' % e)
    return 0


# ───────────────────────────── stack.mk lint ─────────────────────────────

DIRECTIVES = ('include', '-include', 'sinclude', 'define', 'endef', 'export', 'unexport', 'override', 'vpath', 'undefine')
CONDITIONALS = ('ifeq', 'ifneq', 'ifdef', 'ifndef', 'else', 'endif')


def mk_logical_lines(text):
    out, buf, start = [], None, 0
    for i, line in enumerate(text.splitlines(), 1):
        if buf is None:
            buf, start = line, i
        else:
            buf += '\n' + line
        bs = len(line) - len(line.rstrip('\\'))
        if bs % 2 == 1:
            continue
        out.append((start, buf))
        buf = None
    if buf is not None:
        out.append((start, buf))
    return out


def lint_mk(text, p, nopipe, where):
    errs = []
    targets, variables, phony = [], [], []
    stack_checks, stack_fast = [], []
    in_rule = False
    for ln, line in mk_logical_lines(text):
        first = line.split('\n', 1)[0]
        if not first.strip():
            continue
        if first.startswith('\t'):
            if not in_rule:
                errs.append('%s 第 %d 行：TAB 開頭的行不在任何目標底下' % (where, ln))
            continue
        if first.lstrip().startswith('#'):
            continue
        if first[0] in ' ':
            errs.append('%s 第 %d 行：以空白開頭——recipe 要用 TAB（.editorconfig 的 [*.mk]）' % (where, ln))
            continue
        joined = re.sub(r'\\\n[ \t]*', ' ', line)
        body = re.sub(r'(?<!\\)#.*$', '', joined).rstrip()
        word = body.split()[0] if body.split() else ''
        if word in DIRECTIVES:
            errs.append('%s 第 %d 行：不准用 %s' % (where, ln, word))
            in_rule = False
            continue
        if word in CONDITIONALS:
            continue
        m = re.match(r'^([A-Za-z0-9_.-]+)\s*(\?=|::=|:=|\+=|!=|=)(.*)$', body)
        if m:
            in_rule = False
            name, op, val = m.group(1), m.group(2), m.group(3).strip()
            if name in ('STACK_CHECKS', 'STACK_CHECKS_FAST'):
                if op != '+=':
                    errs.append('%s 第 %d 行：%s 只准用 +=' % (where, ln, name))
                (stack_checks if name == 'STACK_CHECKS' else stack_fast).append(val)
                continue
            if op != '?=':
                errs.append('%s 第 %d 行：變數 %s 只准用 ?=（寫的是 %s）' % (where, ln, name, op))
            variables.append((name, ln))
            continue
        m = re.match(r'^([^:=]+?)\s*(::?)(?!=)(.*)$', body)
        if m:
            in_rule = True
            if m.group(2) == '::':
                errs.append('%s 第 %d 行：不准用雙冒號規則' % (where, ln))
            names = m.group(1).split()
            rest = m.group(3)
            if re.search(r'(?<![:?+!])=', rest.split(';')[0]) and not names == ['.PHONY']:
                errs.append('%s 第 %d 行：不准用目標專屬變數' % (where, ln))
            if names == ['.PHONY']:
                phony += rest.split()
                continue
            for n in names:
                if n.startswith('.'):
                    errs.append('%s 第 %d 行：不准定義特殊目標 %s' % (where, ln, n))
                else:
                    targets.append((n, ln))
            continue
        errs.append('%s 第 %d 行看不懂：「%s」' % (where, ln, first[:80]))
    tnames = [t for t, _ in targets]
    own = ['check-%s' % p, 'check-fast-%s' % p]
    for t in own:
        if t not in tnames:
            errs.append('%s：沒有目標 %s' % (where, t))
    if stack_checks != ['check-%s' % p]:
        errs.append('%s：要剛好一行 `STACK_CHECKS += check-%s`（現在：%s）' % (where, p, stack_checks or '沒有'))
    if stack_fast != ['check-fast-%s' % p]:
        errs.append('%s：要剛好一行 `STACK_CHECKS_FAST += check-fast-%s`（現在：%s）' % (where, p, stack_fast or '沒有'))
    tprefix = set(t.split('-', 1)[0] for t in tnames if t not in own)
    vprefix = set(v.split('_', 1)[0] for v, _ in variables)
    for t, ln in targets:
        if t in own:
            continue
        if not re.match(r'^[a-z][a-z0-9]*-[a-z0-9-]+$', t):
            errs.append('%s 第 %d 行：目標 %s 要是「<前綴>-<名稱>」（小寫）' % (where, ln, t))
    for v, ln in variables:
        if not re.match(r'^[A-Z][A-Z0-9]*_[A-Z0-9_]+$', v):
            errs.append('%s 第 %d 行：變數 %s 要是「<前綴>_<名稱>」（大寫）' % (where, ln, v))
    if len(tprefix) > 1:
        errs.append('%s：目標前綴不一致（%s）——一個包只用一個前綴' % (where, '、'.join(sorted(tprefix))))
    if len(vprefix) > 1:
        errs.append('%s：變數前綴不一致（%s）——一個包只用一個前綴' % (where, '、'.join(sorted(vprefix))))
    if len(tprefix) == 1 and len(vprefix) == 1 and list(tprefix)[0].upper() != list(vprefix)[0]:
        errs.append('%s：目標前綴 %s- 與變數前綴 %s_ 不對應' % (where, list(tprefix)[0], list(vprefix)[0]))
    for n in phony:
        if n not in tnames:
            errs.append('%s：.PHONY 列了不是這個 mk 定義的目標 %s' % (where, n))
    for t in sorted(set(tnames)):
        if 'make %s' % t not in nopipe:
            errs.append('%s：目標 %s 沒列在包設定的 NO_PIPE_COMMANDS（要有 "make %s"）' % (where, t, t))
    return errs, sorted(set(tnames)), sorted(set(v for v, _ in variables))


def root_makefile_targets(root):
    path = ap(root, 'Makefile')
    out = set()
    if not os.path.isfile(path):
        return out
    for line in read_bytes(path).decode('utf-8', 'replace').splitlines():
        if line.startswith('\t') or line.startswith('#'):
            continue
        m = re.match(r'^([A-Za-z0-9_.-]+(?:\s+[A-Za-z0-9_.-]+)*)\s*:(?!=)', line)
        if m:
            out.update(n for n in m.group(1).split() if not n.startswith('.'))
    return out


# ───────────────────────────── 模板模式的靜態檢查 ─────────────────────────────

ANNOT_POS = {'frontmatter': '<!-- stacks-original:', 'first-md': '<!-- stacks-original:', 'first-sh': '# stacks-original:'}


def annotation_errors(p, r, data):
    lines = data.splitlines()
    idx = [i for i, l in enumerate(lines) if l.startswith(ANNOT_PREFIXES)]
    where = 'stacks/%s/%s' % (p, r.src)
    if len(idx) != 1:
        return ['%s：原稿註記要剛好一行（現在 %d 行）' % (where, len(idx))]
    i = idx[0]
    if r.skill or r.agent:
        try:
            _, end = parse_frontmatter(data.decode('utf-8'), where)
        except StackError as e:
            return [str(e)]
        if i != end + 1 or not lines[i].startswith(b'<!-- stacks-original:'):
            return ['%s：原稿註記要在 frontmatter 結束的 `---` 下一行，以 `<!-- stacks-original:` 開頭' % where]
    elif r.kind == 'block' or r.src.endswith('.md'):
        if i != 0 or not lines[0].startswith(b'<!-- stacks-original:'):
            return ['%s：原稿註記要在第一行，以 `<!-- stacks-original:` 開頭' % where]
    else:
        if i != 0 or not lines[0].startswith(b'# stacks-original:'):
            return ['%s：原稿註記要在檔頭第一行，以 `# stacks-original:` 開頭' % where]
    return []


def base_ref(root):
    for ref, label in (('origin/stage', 'origin/stage'), ('stage', '本機 stage')):
        if git_ok(root, ['rev-parse', '-q', '--verify', ref + '^{commit}']):
            r = git(root, ['merge-base', ref, 'HEAD'])
            if r.returncode == 0:
                return r.stdout.decode().strip(), label
    return None, None


def cmd_template_lint(root):
    root = phys(root)
    errs, notes = [], []
    packs = list_packs(root)
    sd = ap(root, 'stacks')
    if os.path.isdir(sd):
        for n in sorted(os.listdir(sd)):
            if os.path.isdir(os.path.join(sd, n)) and n not in packs:
                errs.append('stacks/%s/ 沒有 PACK.md' % n)
    # 模板不得有安裝產物
    art = []
    d = ap(root, '.stack-packs')
    if os.path.isdir(d) and os.listdir(d):
        art.append('.stack-packs/')
    d = ap(root, 'scripts/stack-config')
    if os.path.isdir(d):
        art += ['scripts/stack-config/' + n for n in sorted(os.listdir(d)) if n.endswith('.sh')]
    d = ap(root, 'make')
    if os.path.isdir(d):
        art += ['make/' + n for n in sorted(os.listdir(d)) if re.match(r'^stack-.*\.mk$', n)]
    agents = read_bytes(ap(root, 'AGENTS.md')) if os.path.isfile(ap(root, 'AGENTS.md')) else None
    if agents is None:
        errs.append('找不到 AGENTS.md')
    else:
        lines = agents.splitlines(True)
        try:
            a = find_anchor(lines)
            anchor_bytes = len(lines[a]) + (len(lines[a + 1]) if a + 1 < len(lines) and lines[a + 1].startswith(b'>') else 0)
            if anchor_bytes > ANCHOR_MAX:
                errs.append('AGENTS.md 的錨點兩行共 %d bytes，超過 %d' % (anchor_bytes, ANCHOR_MAX))
            for name, _, _ in scan_blocks(lines):
                art.append('AGENTS.md 的包段落 %s' % name)
        except StackError as e:
            errs.append(str(e))
    all_t, all_v = {}, {}
    root_t = root_makefile_targets(root)
    names = scan_names(root)
    ref, ref_label = base_ref(root)
    if packs and ref is None:
        notes.append('⚠️ 沒有 origin/stage 也沒有本機 stage：「改了包卻沒升版號」這項這次沒有檢查')
    for p in packs:
        try:
            pack = load_pack(root, p)
            originals = load_originals(pack)
        except StackError as e:
            errs.append(str(e))
            continue
        tracked = set(ls_files(root, others=False))
        for rel in ['stacks/%s/PACK.md' % p] + ['stacks/%s/%s' % (p, r.src) for r in pack.rows]:
            if rel not in tracked:
                errs.append('%s 沒進版控（git ls-files --error-unmatch 找不到；先 git add）' % rel)
        cfg = dict((k, []) for k in CONFIG_ARRAYS)
        for r in pack.rows:
            data = originals[r.src]
            errs += annotation_errors(p, r, data)
            s = strip_annotation(data)
            if r.skill or r.agent:
                try:
                    name = check_frontmatter(s, 'stacks/%s/%s' % (p, r.src), 'skill' if r.skill else 'agent')
                    if name != (r.skill or r.agent):
                        errs.append('stacks/%s/%s：frontmatter name「%s」與目的地「%s」不同' % (p, r.src, name, r.dest))
                    gen_adapter(s, r.src) if r.skill else None
                except StackError as e:
                    errs.append(str(e))
            if r.kind == 'file' and os.path.lexists(ap(root, r.dest)):
                art.append(r.dest)
            if r.adapter and os.path.lexists(ap(root, r.adapter)):
                art.append(r.adapter)
            if r.kind == 'block':
                if len(s) > AGENTS_MD_MAX:
                    errs.append('stacks/%s/%s 去註記後 %d bytes，超過 %d' % (p, r.src, len(s), AGENTS_MD_MAX))
                if b'<!-- stack' in s:
                    errs.append('stacks/%s/%s 不能含 `<!-- stack` 開頭的標記' % (p, r.src))
            if r.dest == 'scripts/stack-config/%s.sh' % p:
                errs += lint_pack_config(root, ap(pack.dir, r.src), 'stacks/%s/%s' % (p, r.src))
                cfg = config_values(s.decode('utf-8', 'replace'))
        mk = [r for r in pack.rows if r.dest == 'make/stack-%s.mk' % p]
        if not mk:
            errs.append('stacks/%s/PACK.md 沒有 stack.mk 那一列（=> make/stack-%s.mk）' % (p, p))
        for r in mk:
            e2, tg, vs = lint_mk(strip_annotation(originals[r.src]).decode('utf-8', 'replace'), p,
                                 cfg['NO_PIPE_COMMANDS'], 'stacks/%s/%s' % (p, r.src))
            errs += e2
            for t in tg:
                if t in root_t:
                    errs.append('stacks/%s/%s：目標 %s 與根 Makefile 的目標同名' % (p, r.src, t))
                all_t.setdefault(t, []).append(p)
            for v in vs:
                all_v.setdefault(v, []).append(p)
        if not any(r.dest == 'scripts/stack-config/%s.sh' % p for r in pack.rows):
            errs.append('stacks/%s/PACK.md 沒有 config.sh 那一列（=> scripts/stack-config/%s.sh）' % (p, p))
        # 版號
        if ref:
            exists_at_base = git_ok(root, ['cat-file', '-e', '%s:stacks/%s/PACK.md' % (ref, p)])
            if exists_at_base:
                changed = git(root, ['diff', '--quiet', ref, '--', 'stacks/%s/' % p]).returncode != 0
                untracked = git(root, ['ls-files', '--others', '--exclude-standard', '--', 'stacks/%s/' % p]).stdout.strip()
                if changed or untracked:
                    old = git(root, ['show', '%s:stacks/%s/PACK.md' % (ref, p)]).stdout.decode('utf-8', 'replace')
                    try:
                        oldv = parse_pack_text(old, p, '', 'PACK.md@%s' % ref_label).version
                    except StackError:
                        oldv = None
                    if oldv and not (semver_tuple(pack.version) > semver_tuple(oldv)):
                        errs.append('stacks/%s/ 有改動但版號沒升（基準 %s 的 merge-base 是 %s，現在還是 %s）——改 PACK.md 的 version'
                                    % (p, ref_label, oldv, pack.version))
    for n, paths in sorted(names.items()):
        if len(paths) > 1:
            errs.append('skill／subagent 名稱「%s」重複：%s' % (n, '、'.join(paths)))
    for t, ps in sorted(all_t.items()):
        if len(ps) > 1:
            errs.append('目標 %s 在多個包的 mk 裡定義：%s' % (t, '、'.join(ps)))
    for v, ps in sorted(all_v.items()):
        if len(ps) > 1:
            errs.append('變數 %s 在多個包的 mk 裡定義：%s' % (v, '、'.join(ps)))
    for x in art:
        errs.append('模板不得有安裝產物：%s' % x)
    for n in notes:
        print('[stack-pack-lint] ' + n)
    if errs:
        print('[stack-pack-lint] ❌ 模板模式（靜態檢查）沒過：', file=sys.stderr)
        for e in errs:
            print('  - ' + e, file=sys.stderr)
        return 1
    print('[stack-pack-lint] 模板模式靜態檢查 OK（%s）' % ('、'.join(packs) if packs else 'stacks/ 沒有選項包'))
    return 0


# ───────────────────────────── 同步 ─────────────────────────────

class PlanRow(object):
    def __init__(self, seq, row, entry):
        self.seq, self.row, self.entry = seq, row, entry
        self.state = None
        self.base = self.theirs = self.ours = self.result = None
        self.merge_text = None
        self.old_dest = entry.dest if (entry is not None and entry.dest != row.dest) else None


def labels_for(dest, src):
    return ['專案副本 %s' % dest, 'base（上次安裝或同步）', '新版原稿 %s' % src]


def read_ours(root, p, dest, agents):
    """回傳 bytes，或 None（目的地不存在＝專案刻意刪除）。其他讀不到的原因 → 中止（255 規則）。"""
    if dest == block_dest(p):
        return get_block(agents, p) if agents is not None else None
    path = ap(root, dest)
    if not os.path.lexists(path):
        return None
    if not os.path.isfile(path) or os.path.islink(path):
        die('255：%s 存在但不是一般檔案（資料夾或連結）——只有「目的地不存在」才算專案刻意刪除，這次中止' % dest)
    try:
        data = read_bytes(path)
    except OSError as e:
        die('255：讀不到 %s（%s）——只有「目的地不存在」才算專案刻意刪除，這次中止' % (dest, e))
    if not is_text(data):
        die('255：%s 不是文字檔，無法三方合併——這次中止' % dest)
    return data


def build_plan(root, p, lock, pack, originals):
    agents_path = ap(root, 'AGENTS.md')
    agents = read_bytes(agents_path) if os.path.isfile(agents_path) else None
    by_src = dict((e.src, e) for e in lock.entries)
    ren = dict((new, old) for old, new in pack.renames)
    used = set()
    next_seq = max(e.seq for e in lock.entries) + 1
    rows = []
    existing_names = None
    for r in pack.rows:
        e = by_src.get(r.src)
        if e is None and r.src in ren:
            e = by_src.get(ren[r.src])
        if e is not None and e.seq in used:
            e = None
        if e is not None and e.kind != r.kind:
            die('%s：種類從 %s 變成 %s，不支援（請改用新的原稿路徑並在 PACK.md 移除舊列）' % (r.src, e.kind, r.kind))
        if e is not None:
            used.add(e.seq)
            pr = PlanRow(e.seq, r, e)
        else:
            pr = PlanRow(next_seq, r, None)
            next_seq += 1
        pr.theirs = strip_annotation(originals[r.src])
        if e is None:
            # 新檔：撞名就中止
            if r.kind == 'block':
                if agents is not None and get_block(agents, p) is not None:
                    die('新版新增的段落列撞到 AGENTS.md 既有的 %s 段落——這次中止' % p)
            else:
                if os.path.lexists(ap(root, r.dest)):
                    die('新版新增的檔撞名：%s 已經存在——這次中止（先改名或移走專案的檔）' % r.dest)
                if r.adapter and os.path.lexists(ap(root, r.adapter)):
                    die('新版新增的 skill 撞名：adapter %s 已經存在——這次中止' % r.adapter)
            if r.skill or r.agent:
                if existing_names is None:
                    existing_names = project_names(root)
                nm = r.skill or r.agent
                if nm in existing_names:
                    die('新版新增的 %s 撞到專案既有的名稱（%s）——這次中止' % (nm, '、'.join(existing_names[nm])))
            pr.state = 'new'
            pr.result = pr.theirs
            rows.append(pr)
            continue
        pr.base = read_rel(root, base_rel(p, e.seq))
        if e.dest in lock.deleted:
            pr.state = 'deleted'
            rows.append(pr)
            continue
        ours = read_ours(root, p, e.dest, agents)
        if ours is None:
            pr.state = 'deleted'
            rows.append(pr)
            continue
        pr.ours = strip_annotation(ours)
        if pr.old_dest:
            if os.path.lexists(ap(root, r.dest)):
                die('改名列的新目的地 %s 已經存在——這次中止' % r.dest)
            if r.adapter and os.path.lexists(ap(root, r.adapter)):
                die('改名列的新 adapter %s 已經存在——這次中止' % r.adapter)
        if pr.theirs == pr.base:
            pr.state = 'kept' if pr.ours != pr.base else 'unchanged'
            pr.result = pr.ours
        elif pr.ours == pr.base:
            pr.state = 'updated'
            pr.result = pr.theirs
        elif pr.ours == pr.theirs:
            pr.state = 'unchanged'
            pr.result = pr.ours
        else:
            lb = labels_for(r.dest, r.src)
            rc, out = merge3(pr.ours, pr.base, pr.theirs, lb)
            if rc == 0:
                pr.state = 'merged'
                pr.result = out
            else:
                pr.state = 'conflict'
                _, pr.merge_text = merge3(pr.ours, pr.base, pr.theirs, lb, diff3=True)
        rows.append(pr)
    orphans = [e for e in lock.entries if e.seq not in used]
    return rows, orphans, agents


def plan_writes(root, p, rows, orphans, agents, final_contents=None):
    """依計畫算出要寫的檔。final_contents：continue 時用 .merge 的內容取代衝突列。回傳 (writes dict, removes list)。"""
    writes, removes = {}, []
    new_agents = agents
    final_contents = final_contents or {}
    for pr in rows:
        r = pr.row
        content = final_contents.get(pr.seq, pr.result)
        if pr.state in ('deleted',) or content is None:
            continue
        if r.kind == 'block':
            if pr.state in ('new', 'updated', 'merged', 'conflict') and new_agents is None:
                die('找不到 AGENTS.md，包段落無法寫入')
            if pr.state == 'new':
                new_agents = insert_block(new_agents, p, content)
            elif pr.state in ('updated', 'merged', 'conflict'):
                new_agents = set_block(new_agents, p, content)
            continue
        if pr.state in ('updated', 'merged', 'new', 'conflict') or pr.old_dest:
            if pr.old_dest or read_ours_raw(root, r.dest) != content:
                writes[r.dest] = content
        if pr.old_dest:
            removes.append(pr.old_dest)
            oa = adapter_path(pr.old_dest)
            if oa and os.path.lexists(ap(root, oa)):
                removes.append(oa)
        if r.adapter:
            want = gen_adapter(content, r.dest)
            cur = ap(root, r.adapter)
            if pr.old_dest or not os.path.isfile(cur) or read_bytes(cur) != want:
                writes[r.adapter] = want
    if new_agents is not None and new_agents != agents:
        writes['AGENTS.md'] = new_agents
    return writes, removes


def read_ours_raw(root, rel):
    path = ap(root, rel)
    return read_bytes(path) if os.path.isfile(path) else None


def new_lock_from(p, lock, version, rows, orphans, theirs_sha=None):
    entries, deleted = [], []
    for pr in rows:
        sha = (theirs_sha or {}).get(pr.seq) or sha256(pr.theirs)
        entries.append(Entry(pr.seq, pr.row.kind, pr.row.src, pr.row.dest, sha))
        if pr.state == 'deleted':
            deleted.append(pr.row.dest)
    current = set(e.dest for e in entries)
    orph = [x for x in list(lock.orphans) + [e.dest for e in orphans if e.dest not in lock.orphans]
            if x not in current]
    return Lock(p, version, lock.installed_at, entries, deleted, orph)


STATE_LABEL = {'updated': '直接更新（專案沒改過）', 'merged': '自動合併（保留專案客製）', 'kept': '保留專案客製（上游沒改）',
               'unchanged': '沒有變動', 'new': '新增', 'deleted': '專案刻意刪除（不重建）', 'conflict': '衝突'}


def summary_lines(rows, orphans, conflicts_resolved=None):
    out = []
    for pr in rows:
        r = pr.row
        if pr.state in ('updated', 'merged'):
            ua, ur = diffstat(pr.base, pr.theirs)
            line = '%s %s：上游 +%d −%d' % (STATE_LABEL[pr.state], r.dest, ua, ur)
            if pr.state == 'merged':
                oa, orr = diffstat(pr.base, pr.ours)
                line += '；專案客製 +%d −%d（保留）' % (oa, orr)
            out.append(line)
        elif pr.state == 'new':
            out.append('新增 %s' % r.dest)
        elif pr.state == 'deleted':
            out.append('專案刻意刪除（目的地不存在，記 deleted=，不重建）：%s' % r.dest)
        if pr.old_dest:
            out.append('改名：%s → %s' % (pr.old_dest, r.dest))
    for e in orphans:
        out.append('新版移除、專案保留（orphaned）：%s' % e.dest)
    return out


def history_append(root, p, title, items):
    path = ap(root, history_rel(p))
    old = read_bytes(path) if os.path.isfile(path) else (
        ('# %s 同步紀錄\n\n此檔由 make stack-sync 寫入（受版控）：每次同步自動合併了什麼、衝突怎麼解、哪些要人確認。\n' % p).encode('utf-8'))
    if not old.endswith(b'\n'):
        old += b'\n'
    body = '\n## %s\n\n' % title + ''.join('- %s\n' % x for x in items)
    return old + body.encode('utf-8')


def print_git_add(paths, root):
    print('要提交的檔（git-scope 閘門要求逐檔指名；在 %s 執行）：' % root)
    print('\n'.join(git_add_lines(paths)))


def ensure_sync_clean(root, p, lock):
    paths = ['AGENTS.md', 'stacks/%s' % p, lock_rel(p), '.stack-packs/%s' % p]
    for e in lock.entries:
        if e.kind == 'file':
            paths.append(e.dest)
            a = adapter_path(e.dest)
            if a:
                paths.append(a)
    dirty = dirty_paths(root, paths)
    if dirty:
        die('同步前置檢查：這些檔有未提交的改動（包管理的檔、AGENTS.md、stacks/%s/ 都要乾淨）——先 commit 或還原：\n%s'
            % (p, bullet(dirty)))


def cmd_sync(root, p, mode, force, keep_ours):
    root = phys(root)
    check_pack_name(p)
    if mode == 'continue':
        return sync_continue(root, p, force, keep_ours)
    if mode == 'abort':
        if keep_ours:
            die('keep-ours 只能跟 continue=1 一起用', 2)
        return sync_abort(root, p, force)
    if keep_ours:
        die('keep-ours 只能跟 continue=1 一起用', 2)
    if force:
        die('force=1 只能跟 continue=1 或 abort=1 一起用', 2)
    if os.path.lexists(ap(root, pending_rel(p))):
        die('%s 的同步進行中（%s 存在）：解完衝突 make stack-sync p=%s continue=1；放棄 abort=1' % (p, pending_rel(p), p))
    if os.path.lexists(ap(root, pending_dir_rel(p))):
        die('%s/ 還在但沒有 %s（上次同步沒收乾淨）——確認沒用後刪掉這個資料夾再重跑' % (pending_dir_rel(p), pending_rel(p)))
    git_precheck_common(root, '同步')
    lock = read_lock(root, p)
    bad = verify_base(root, lock)
    if bad:
        die('同步前置檢查：base 副本與 lock 不符，這次中止（沒有寫任何檔）：\n%s\n%s' % (bullet(bad), recovery_steps(root, p)))
    ensure_sync_clean(root, p, lock)
    pack = load_pack(root, p)
    originals = load_originals(pack)
    rows, orphans, agents = build_plan(root, p, lock, pack, originals)
    conflicts = [pr for pr in rows if pr.state == 'conflict']
    writes, removes = plan_writes(root, p, [pr for pr in rows if pr.state != 'conflict'], orphans, agents)
    nl = new_lock_from(p, lock, pack.version, rows, orphans)
    if not conflicts and not writes and not removes and format_lock(nl) == read_rel(root, lock_rel(p)):
        print('[stack-sync] %s 已是最新（%s），沒有要同步的。' % (p, lock.version))
        return 0
    if conflicts:
        return write_pending(root, p, lock, pack, rows, orphans, writes, removes, conflicts)
    work = make_workdir(root, 'sync.')
    txn = Txn(root, work)
    touched = []
    try:
        for rel in sorted(writes):
            txn.write(rel, writes[rel])
            touched.append(rel)
        for rel in removes:
            txn.remove(rel)
            touched.append(rel)
        for pr in rows:
            rel = base_rel(p, pr.seq)
            if sha_or_absent(root, rel) != sha256(pr.theirs):
                txn.write(rel, pr.theirs)
                touched.append(rel)
        for e in orphans:
            txn.remove(base_rel(p, e.seq))
            touched.append(base_rel(p, e.seq))
        txn.write(lock_rel(p), format_lock(nl))
        touched.append(lock_rel(p))
        items = summary_lines(rows, orphans) or ['（內容沒有變動，只更新安裝紀錄）']
        txn.write(history_rel(p), history_append(root, p, '%s 同步 %s → %s' % (now_iso(), lock.version, pack.version), items))
        touched.append(history_rel(p))
        errs = selfcheck(root, [p], quiet=True)
        if errs:
            die('同步後的自檢沒過，已全部還原（沒有寫入任何檔）：\n%s' % bullet(errs))
    except BaseException as e:
        rb = txn.rollback()
        shutil.rmtree(work, ignore_errors=True)
        if isinstance(e, StackError):
            if rb:
                e.args = (str(e) + '\n還原時有問題：\n' + bullet(rb),)
            raise
        die('同步寫入失敗（%s），已全部還原' % e)
    shutil.rmtree(work, ignore_errors=True)
    print('[stack-sync] ✅ %s 已同步 %s → %s（沒有衝突；紀錄寫在 %s）' % (p, lock.version, pack.version, history_rel(p)))
    for x in summary_lines(rows, orphans):
        print('  ' + x)
    print('')
    print_git_add(sorted(set(touched)), root)
    return 0


def format_pending(d):
    out = ['# stack-sync 進行中：解完衝突 make stack-sync p=%s continue=1；放棄 make stack-sync p=%s abort=1' % (d['pack'], d['pack']),
           'pack=%s' % d['pack'], 'started_at=%s' % d['started_at'],
           'from_version=%s' % d['from_version'], 'to_version=%s' % d['to_version']]
    for x in d['rows']:
        out.append('row=%d|%s|%s|%s|%s|%s' % (x['seq'], x['kind'], x['src'], x['dest'], x['old_dest'] or '-', x['state']))
    for x in d['orphans']:
        out.append('orphan=%s' % x)
    for x in d['theirs']:
        out.append('theirs=%d|%s|%s' % (x['seq'], x['path'], x['sha']))
    for x in d['merges']:
        out.append('merge=%s|%d' % (x['path'], x['seq']))
    for x in d['marked']:
        out.append('marked=%d|%s' % (x['seq'], x['path']))
    for x in d['conflicts']:
        out.append('conflict=%s|%s' % (x['path'], x['sha']))
    for x in d['written']:
        out.append('written=%s|%s|%s' % (x['path'], x['post'], x['backup']))
    return ('\n'.join(out) + '\n').encode('utf-8')


def read_pending(root, p):
    path = ap(root, pending_rel(p))
    if not os.path.isfile(path):
        die('%s 沒有進行中的同步（找不到 %s）' % (p, pending_rel(p)))
    d = {'pack': None, 'started_at': '', 'from_version': '', 'to_version': '', 'rows': [], 'orphans': [],
         'theirs': [], 'merges': [], 'marked': [], 'conflicts': [], 'written': []}
    for i, line in enumerate(read_bytes(path).decode('utf-8').splitlines(), 1):
        if not line.strip() or line.startswith('#'):
            continue
        if '=' not in line:
            die('%s 第 %d 行看不懂' % (pending_rel(p), i))
        k, v = line.split('=', 1)
        f = v.split('|')
        try:
            if k in ('pack', 'started_at', 'from_version', 'to_version'):
                d[k] = v
            elif k == 'row':
                d['rows'].append({'seq': int(f[0]), 'kind': f[1], 'src': f[2], 'dest': f[3],
                                  'old_dest': None if f[4] == '-' else f[4], 'state': f[5]})
            elif k == 'orphan':
                d['orphans'].append(v)
            elif k == 'theirs':
                d['theirs'].append({'seq': int(f[0]), 'path': f[1], 'sha': f[2]})
            elif k == 'merge':
                d['merges'].append({'path': f[0], 'seq': int(f[1])})
            elif k == 'marked':
                d['marked'].append({'seq': int(f[0]), 'path': f[1]})
            elif k == 'conflict':
                d['conflicts'].append({'path': f[0], 'sha': f[1]})
            elif k == 'written':
                d['written'].append({'path': f[0], 'post': f[1], 'backup': f[2]})
            else:
                die('%s 第 %d 行：不認得的欄位 %s' % (pending_rel(p), i, k))
        except (IndexError, ValueError):
            die('%s 第 %d 行格式不對' % (pending_rel(p), i))
    if d['pack'] != p or not d['rows']:
        die('%s 不完整（沒有 pack= 或 row=）' % pending_rel(p))
    for coll in ('theirs', 'merges', 'marked', 'conflicts', 'written'):
        for x in d[coll]:
            check_relpath(x['path'], '%s 裡的路徑' % pending_rel(p))
    for x in d['written']:
        if x['backup'] != 'absent':
            check_relpath(x['backup'], '%s 裡的備份路徑' % pending_rel(p))
            if not x['backup'].startswith(pending_dir_rel(p) + '/'):
                die('%s：備份路徑 %s 不在 %s/ 底下' % (pending_rel(p), x['backup'], pending_dir_rel(p)))
    return d


def write_pending(root, p, lock, pack, rows, orphans, writes, removes, conflicts):
    pd = pending_dir_rel(p)
    work = make_workdir(root, 'sync.')
    txn = Txn(root, work)
    d = {'pack': p, 'started_at': now_iso(), 'from_version': lock.version, 'to_version': pack.version,
         'rows': [], 'orphans': [e.dest for e in orphans], 'theirs': [], 'merges': [], 'marked': [],
         'conflicts': [], 'written': []}
    try:
        for pr in rows:
            d['rows'].append({'seq': pr.seq, 'kind': pr.row.kind, 'src': pr.row.src, 'dest': pr.row.dest,
                              'old_dest': pr.old_dest, 'state': pr.state})
            rel = '%s/theirs/%d.txt' % (pd, pr.seq)
            txn.write(rel, pr.theirs)
            d['theirs'].append({'seq': pr.seq, 'path': rel, 'sha': sha256(pr.theirs)})
        k = 0
        for rel in sorted(writes) + list(removes):
            pre = ap(root, rel)
            if os.path.isfile(pre):
                k += 1
                brel = '%s/orig/%d.bin' % (pd, k)
                txn.write(brel, read_bytes(pre))
            else:
                brel = 'absent'
            post = sha256(writes[rel]) if rel in writes else 'absent'
            d['written'].append({'path': rel, 'post': post, 'backup': brel})
        for pr in conflicts:
            r = pr.row
            mrel = block_merge_rel(p) if r.kind == 'block' else r.dest + '.merge'
            if os.path.lexists(ap(root, mrel)):
                die('%s 已經存在（上次的 .merge 沒清掉？）——確認後刪掉再重跑' % mrel)
            txn.write(mrel, pr.merge_text)
            d['merges'].append({'path': mrel, 'seq': pr.seq})
            krel = '%s/marked/%d.txt' % (pd, pr.seq)
            # 每行前面加「| 」：這份只給 continue 對照用，不能讓 conflict-lint、pre-commit 把它當成沒解的衝突
            txn.write(krel, b''.join(b'| ' + l for l in pr.merge_text.splitlines(True)))
            d['marked'].append({'seq': pr.seq, 'path': krel})
            orig = 'AGENTS.md' if r.kind == 'block' else (pr.old_dest or r.dest)
            d['conflicts'].append({'path': orig, 'sha': sha_or_absent(root, orig)})
        for rel in sorted(writes):
            txn.write(rel, writes[rel])
        for rel in removes:
            txn.remove(rel)
        txn.write(pending_rel(p), format_pending(d))
    except BaseException as e:
        rb = txn.rollback()
        shutil.rmtree(work, ignore_errors=True)
        if isinstance(e, StackError):
            raise
        die('寫 pending 失敗（%s），已全部還原%s' % (e, ('\n' + bullet(rb)) if rb else ''))
    shutil.rmtree(work, ignore_errors=True)
    print('[stack-sync] ⏸ %s %s → %s 有 %d 個衝突，原檔沒動；衝突寫在：' % (p, lock.version, pack.version, len(conflicts)), file=sys.stderr)
    for x in d['merges']:
        print('    %s' % x['path'], file=sys.stderr)
    others = summary_lines([pr for pr in rows if pr.state != 'conflict'], orphans)
    if others:
        print('[stack-sync] 沒衝突的列已經寫回原檔：', file=sys.stderr)
        for x in others:
            print('    ' + x, file=sys.stderr)
    if d['written']:
        # 這些檔現在就跟 HEAD 不同：先別單獨提交，continue 會把它們連同解完的衝突、lock、base、history 列進同一份 git add 清單
        print('[stack-sync] 已寫回、之後要一起提交的檔（continue 完會連同解完的衝突、lock、base、history 印出完整的逐檔 git add）：',
              file=sys.stderr)
        for x in d['written']:
            print('    %s%s' % (x['path'], '（已移除）' if x['post'] == 'absent' else ''), file=sys.stderr)
    print('[stack-sync] 接下來：', file=sys.stderr)
    print('  1. 打開每個 .merge，解掉 <<<<<<< ||||||| ======= >>>>>>> 標記（中間那段 ||||||| 是 base，給你對照用）；', file=sys.stderr)
    print('  2. make stack-sync p=%s continue=1（先驗證、全過才寫入；.merge 會取代原檔）；' % p, file=sys.stderr)
    print('     放棄這次同步：make stack-sync p=%s abort=1（只還原這次寫過的檔）。' % p, file=sys.stderr)
    print('  同步進行中別手改原檔：continue 會比對雜湊，被改過就拒絕（確定要以現況收尾才加 force=1）。', file=sys.stderr)
    return 3


def merge_target(m, d, p):
    row = [x for x in d['rows'] if x['seq'] == m['seq']]
    if not row:
        die('%s 的 merge=%s 對不到 row=' % (pending_rel(p), m['path']))
    return row[0]


def sync_continue(root, p, force, keep_ours):
    d = read_pending(root, p)
    lock = read_lock(root, p)
    git_precheck_common(root, '收尾')
    bad = verify_base(root, lock)
    if bad:
        die('收尾前置檢查：base 副本與 lock 不符：\n%s\n%s' % (bullet(bad), recovery_steps(root, p)))
    # 1. pending 記錄的每個檔（含衝突原檔）雜湊不變
    changed = []
    for w in d['written']:
        if sha_or_absent(root, w['path']) != w['post']:
            changed.append(w['path'])
    for c in d['conflicts']:
        if sha_or_absent(root, c['path']) != c['sha']:
            changed.append(c['path'] + '（衝突原檔）')
    if changed and not force:
        die('收尾第 1 步：這些檔在同步之後被改過（pending 記的雜湊對不上），拒絕收尾：\n%s\n'
            '  原檔請不要直接改，改 .merge；確定要以現況收尾，加 force=1。' % bullet(changed))
    theirs = {}
    for t in d['theirs']:
        path = ap(root, t['path'])
        if not os.path.isfile(path) or sha256(read_bytes(path)) != t['sha']:
            die('pending 的 theirs 快照 %s 不見了或被改過——無法收尾（abort=1 放棄後重跑同步）' % t['path'])
        theirs[t['seq']] = read_bytes(path)
    # 2. .merge 存在、沒有衝突標記
    merges = {}
    problems = []
    entries = lock.by_seq()
    for m in d['merges']:
        row = merge_target(m, d, p)
        path = ap(root, m['path'])
        if not os.path.isfile(path):
            problems.append('%s 不存在' % m['path'])
            continue
        data = read_bytes(path)
        hits = [i for i, l in enumerate(data.splitlines(), 1) if MERGE_MARKER_RE.match(l)]
        if hits:
            problems.append('%s 第 %s 行還有衝突標記' % (m['path'], '、'.join(str(x) for x in hits[:5])))
            continue
        e = entries.get(m['seq'])
        base = read_rel(root, base_rel(p, m['seq'])) if e else b''
        orig_rel = 'AGENTS.md' if row['kind'] == 'block' else (row['old_dest'] or row['dest'])
        orig = read_ours_raw(root, orig_rel) or b''
        if row['kind'] == 'block':
            orig = get_block(orig, p) or b''
        known = set(l.rstrip(b'\r\n') for l in (base + b'\n' + theirs[m['seq']] + b'\n' + orig).splitlines())
        seps = [i for i, l in enumerate(data.splitlines(), 1) if SEP_RE.match(l) and l.rstrip(b'\r\n') not in known]
        if seps:
            problems.append('%s 第 %s 行是殘留的 `=======`（base、新版、專案副本都沒有這行）' % (m['path'], '、'.join(str(x) for x in seps[:5])))
            continue
        merges[m['seq']] = data
    if problems:
        die('收尾第 2 步沒過（什麼都沒寫）：\n%s' % bullet(problems))
    # 3. 再合一次檢查（E17）
    keep = set()
    valid_keep = {}
    for m in d['merges']:
        row = merge_target(m, d, p)
        for alias in (m['path'], row['dest'], row['old_dest'] or row['dest'],
                      'AGENTS.md' if row['kind'] == 'block' else row['dest']):
            valid_keep[alias] = m['seq']
    for k in keep_ours:
        if k not in valid_keep:
            die('keep-ours=%s 不在這次的衝突清單裡（可用：%s）' % (k, '、'.join(sorted(set(x['path'] for x in d['merges'])))), 2)
        keep.add(valid_keep[k])
    refused, kept_list, inner_missing = [], [], []
    for m in d['merges']:
        row = merge_target(m, d, p)
        seq = m['seq']
        mine = merges[seq]
        base = read_rel(root, base_rel(p, seq))
        mk = [x for x in d['marked'] if x['seq'] == seq]
        if not mk or not os.path.isfile(ap(root, mk[0]['path'])):
            die('pending 缺同步當下的衝突原樣（marked=）——無法做再合一次檢查（abort=1 放棄後重跑同步）')
        marked = b''.join(l[2:] if l.startswith(b'| ') else l for l in read_rel(root, mk[0]['path']).splitlines(True))
        problems, inner = remerge_check(mine, base, theirs[seq], marked, labels_for(row['dest'], row['src']))
        if problems:
            if seq in keep:
                kept_list.append(row['dest'])
            else:
                refused.append('%s：上游在原衝突區以外還有變更（含刪除）沒進到 .merge：\n%s' % (
                    m['path'], bullet(problems, '        ')))
        inner_missing += ['%s：%s' % (row['dest'], x) for x in inner]
    if refused:
        die('收尾第 3 步（再合一次檢查）沒過，什麼都沒寫：\n%s\n'
            '  把上游的變更補進 .merge；確定要保留專案版本、放棄那些上游變更，就明確帶 keep-ours=<路徑>。' % '\n'.join(refused))
    # 4. 在暫存副本上套用、跑 lint 與安裝後自檢
    plan_rows = []
    for x in d['rows']:
        e = entries.get(x['seq'])
        r = Row(x['src'], x['dest'], x['kind'], 0)
        pr = PlanRow(x['seq'], r, e)
        pr.old_dest = x['old_dest']
        pr.state = x['state']
        pr.theirs = theirs[x['seq']]
        pr.base = read_rel(root, base_rel(p, x['seq'])) if e else None
        plan_rows.append(pr)
    orphans = [e for e in lock.entries if e.dest in d['orphans']]
    agents = read_ours_raw(root, 'AGENTS.md')
    conflict_rows = [pr for pr in plan_rows if pr.state == 'conflict']
    writes, removes = plan_writes(root, p, conflict_rows, [], agents, final_contents=merges)
    nl = new_lock_from(p, lock, d['to_version'], plan_rows, orphans,
                       dict((t['seq'], t['sha']) for t in d['theirs']))
    final = dict(writes)
    for pr in plan_rows:
        rel = base_rel(p, pr.seq)
        if sha_or_absent(root, rel) != sha256(pr.theirs):
            final[rel] = pr.theirs
    final[lock_rel(p)] = format_lock(nl)
    for pr in conflict_rows:
        pr.result = merges[pr.seq]
    items = ['衝突已人工解決：%s' % pr.row.dest for pr in conflict_rows]
    for row in d['rows']:
        if row['state'] in ('updated', 'merged', 'new'):
            items.append('%s：%s' % (STATE_LABEL[row['state']], row['dest']))
        elif row['state'] == 'deleted':
            items.append('專案刻意刪除（不重建）：%s' % row['dest'])
        if row['old_dest']:
            items.append('改名：%s → %s' % (row['old_dest'], row['dest']))
    for o in d['orphans']:
        items.append('新版移除、專案保留（orphaned）：%s' % o)
    for k in kept_list:
        items.append('keep-ours（明確保留專案版本、放棄上游在原衝突區以外的變更）：%s' % k)
    if inner_missing:
        items.append('原衝突區內「上游有、解法沒有」的行（請確認是刻意捨棄）：')
        items += ['  - %s' % x for x in inner_missing]
    final[history_rel(p)] = history_append(root, p, '%s 同步 %s → %s（衝突解完後 continue）' % (
        now_iso(), d['from_version'], d['to_version']), items)
    rm = list(removes) + [base_rel(p, e.seq) for e in orphans] + [m['path'] for m in d['merges']] + [pending_rel(p)]
    pdir = ap(root, pending_dir_rel(p))
    for dirpath, _, files in os.walk(pdir):
        for fn in files:
            rm.append(os.path.relpath(os.path.join(dirpath, fn), root).replace(os.sep, '/'))
    tmp = tempfile.mkdtemp(prefix='stack-continue.')
    try:
        troot = os.path.join(tmp, 'project')
        copy_tree(root, troot)
        subprocess.run(['git', 'init', '-q', troot], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        for rel, data in final.items():
            path = ap(troot, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, 'wb') as f:
                f.write(data)
        for rel in rm:
            path = ap(troot, rel)
            if os.path.lexists(path):
                os.remove(path)
        errs = selfcheck(phys(troot), [p], quiet=True)
        try:
            gtmp = cmd_guard_errors(phys(troot), p)
        except StackError as e:
            gtmp = [str(e)]
        errs += gtmp
        if errs:
            die('收尾第 4 步（暫存副本上的 lint 與安裝後自檢）沒過，什麼都沒寫：\n%s' % bullet(errs))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    # 5. 全過才寫
    work = make_workdir(root, 'continue.')
    txn = Txn(root, work)
    try:
        for rel in sorted(final):
            txn.write(rel, final[rel])
        for rel in rm:
            txn.remove(rel)
    except BaseException as e:
        rb = txn.rollback()
        shutil.rmtree(work, ignore_errors=True)
        die('收尾寫入失敗（%s），已全部還原%s' % (e, ('\n' + bullet(rb)) if rb else ''))
    shutil.rmtree(work, ignore_errors=True)
    for rel in [m['path'] for m in d['merges']] + rm:
        prune_empty_dirs(root, os.path.dirname(ap(root, rel)))
    print('[stack-sync] ✅ %s 同步完成 %s → %s（衝突已解；lock 與 base 以 pending 的 theirs 快照更新；紀錄在 %s）'
          % (p, d['from_version'], d['to_version'], history_rel(p)))
    for x in items:
        print('  ' + x)
    if inner_missing:
        print('[stack-sync] ⚠️ 上面「原衝突區內上游有、解法沒有」的行請人確認是刻意捨棄（再合一次檢查驗不到這一類）。')
    # 要提交的檔＝這一步寫的（final）與刪的（rm），加上同一次同步第一階段已經寫回的（pending 的 written：
    # 直接更新的副本、重產的 adapter、改名後移除的檔）——少了 written，照清單提交只會提交一半的同步。
    # 只列 git add 得了的：還在的檔，或追蹤中、被刪掉的檔（git add 會暫存刪除）；沒追蹤又刪掉的（pending、.merge）不列。
    tracked = set(ls_files(root, others=False))
    touched = sorted(set(x for x in list(final) + [w['path'] for w in d['written']] + rm
                         if os.path.lexists(ap(root, x)) or x in tracked))
    print('')
    print_git_add(touched, root)
    return 0


def cmd_guard_errors(root, p):
    """continue 第 4 步：暫存副本上的 (b)(c)(d)。"""
    lock = read_lock(root, p)
    errs = []
    bad = verify_base(root, lock)
    if bad:
        errs.append('base 副本與 lock 不符：%s' % '、'.join(bad))
    missing, _, oerrs = drift(root, lock)
    errs += oerrs
    if missing:
        errs.append('副本漂移：拿掉了 %s（沒記 overrides）' % '、'.join('%s「%s」' % (a, v) for a, v in missing))
    return errs


def prune_empty_dirs(root, d):
    root = os.path.abspath(root)
    d = os.path.abspath(d)
    while d.startswith(root + os.sep) and d != root:
        try:
            os.rmdir(d)
        except OSError:
            return
        d = os.path.dirname(d)


def sync_abort(root, p, force):
    d = read_pending(root, p)
    changed = [w['path'] for w in d['written'] if sha_or_absent(root, w['path']) != w['post']]
    if changed and not force:
        die('放棄前置檢查：這些檔在同步之後又被改過，還原會蓋掉那些改動——拒絕（確定要蓋掉，加 force=1）：\n%s' % bullet(changed))
    work = make_workdir(root, 'abort.')
    txn = Txn(root, work)
    restored = []
    try:
        for w in d['written']:
            if w['backup'] == 'absent':
                txn.remove(w['path'])
            else:
                bp = ap(root, w['backup'])
                if not os.path.isfile(bp):
                    die('備份 %s 不見了——無法還原 %s' % (w['backup'], w['path']))
                txn.write(w['path'], read_bytes(bp))
            restored.append(w['path'])
        for m in d['merges']:
            txn.remove(m['path'])
        pdir = ap(root, pending_dir_rel(p))
        for dirpath, _, files in os.walk(pdir):
            for fn in files:
                txn.remove(os.path.relpath(os.path.join(dirpath, fn), root).replace(os.sep, '/'))
        txn.remove(pending_rel(p))
    except BaseException as e:
        rb = txn.rollback()
        shutil.rmtree(work, ignore_errors=True)
        if isinstance(e, StackError):
            raise
        die('放棄時寫入失敗（%s），已全部還原%s' % (e, ('\n' + bullet(rb)) if rb else ''))
    shutil.rmtree(work, ignore_errors=True)
    for rel in [w['path'] for w in d['written']] + [m['path'] for m in d['merges']]:
        prune_empty_dirs(root, os.path.dirname(ap(root, rel)))
    shutil.rmtree(ap(root, pending_dir_rel(p)), ignore_errors=True)
    print('[stack-sync] 已放棄 %s 的同步：還原 %d 個檔、刪掉 .merge 與 pending；lock 沒動。' % (p, len(restored)))
    for x in restored:
        print('  還原：%s' % x)
    return 0


# ───────────────────────────── 命令列 ─────────────────────────────

USAGE = __doc__


def main(argv):
    if len(argv) < 2:
        print(USAGE, file=sys.stderr)
        return 2
    cmd, args = argv[1], argv[2:]
    try:
        if cmd == 'status' and len(args) == 1:
            return cmd_status(args[0])
        if cmd == 'pending-merges' and len(args) == 1:
            return cmd_pending_merges(args[0])
        if cmd == 'conflict-lint' and len(args) == 1:
            return cmd_conflict_lint(args[0])
        if cmd == 'guard' and len(args) == 3:
            return cmd_guard(args[0], args[1], args[2])
        if cmd == 'install-stage' and len(args) == 3:
            return cmd_install_stage(args[0], args[1], args[2])
        if cmd == 'install-apply' and len(args) == 2:
            return cmd_install_apply(args[0], args[1])
        if cmd == 'install-report' and len(args) == 2:
            return cmd_install_report(args[0], args[1])
        if cmd == 'rollback' and len(args) == 2:
            return cmd_rollback(args[0], args[1])
        if cmd == 'selfcheck' and len(args) >= 1:
            return cmd_selfcheck(args[0], args[1:])
        if cmd == 'template-lint' and len(args) == 1:
            return cmd_template_lint(args[0])
        if cmd == 'list-packs' and len(args) == 1:
            for p in list_packs(phys(args[0])):
                print(p)
            return 0
        if cmd == 'copy-tree' and len(args) == 2:
            copy_tree(phys(args[0]), args[1])
            return 0
        if cmd == 'parse' and len(args) == 2:
            pk = load_pack(phys(args[0]), args[1])
            print(json.dumps({'name': pk.name, 'version': pk.version, 'requires': pk.requires,
                              'hints': pk.hints, 'renames': pk.renames,
                              'rows': [[r.src, r.dest, r.kind] for r in pk.rows]}, ensure_ascii=False, indent=1))
            return 0
        if cmd == 'sync' and len(args) >= 2:
            mode, force, keep = 'sync', False, []
            rest = args[2:]
            i = 0
            while i < len(rest):
                a = rest[i]
                if a == '--continue':
                    mode = 'continue' if mode == 'sync' else die('continue 與 abort 不能同時用', 2)
                elif a == '--abort':
                    mode = 'abort' if mode == 'sync' else die('continue 與 abort 不能同時用', 2)
                elif a == '--force':
                    force = True
                elif a == '--keep-ours' and i + 1 < len(rest):
                    keep.append(rest[i + 1])
                    i += 1
                else:
                    die('sync 看不懂的參數：%s' % a, 2)
                i += 1
            return cmd_sync(args[0], args[1], mode, force, keep)
    except StackError as e:
        tag = {'install-stage': 'stack-install', 'install-apply': 'stack-install', 'sync': 'stack-sync',
               'guard': 'stack-guard', 'selfcheck': 'stack-pack-lint', 'template-lint': 'stack-pack-lint',
               'conflict-lint': 'conflict-lint'}.get(cmd, 'stack')
        msg = str(e)
        print('[%s] ❌ %s' % (tag, msg), file=sys.stderr)
        return e.code
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
