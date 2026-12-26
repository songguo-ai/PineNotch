#!/usr/bin/env bash
set -euo pipefail

# 松果灵动岛 (PineNotch) 开源隐私审计脚本（只含通用规则，脚本自身也在扫描范围内）
#
# 用法：
#   ./scripts/audit-privacy.sh [--binary dist/PineNotch.app/Contents/MacOS/PineNotch]
#
# 通用规则：
#   - 非通用的 /Users/<用户名> 绝对路径（示例名 alice / bob / example / you / Shared 等放行）
#   - 非示例域名的邮箱（example.com / example.org / example.net 与项目公开邮箱放行）
#   - 常见密钥格式：GitHub / OpenAI / Slack / Google / AWS 令牌与 PEM 私钥
#   - 明显的本机测试残留文件（.DS_Store、*.log、.env、*.orig、*.rej、证书与本地数据库）
#
# 私有词表：
#   设置 PINENOTCH_EXTRA_BLOCKLIST_FILE=/本机/路径/blocklist.txt 追加私有屏蔽词。
#   该文件只放在本机、绝不提交；每行一个词（不区分大小写），以 re: 开头表示正则，# 开头为注释。
#   命中时只报告文件与行号，不回显私有词本身。

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BINARY_PATH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --binary)
            BINARY_PATH="${2:-}"
            shift 2
            ;;
        *)
            shift
            ;;
    esac
done

if [ -z "$BINARY_PATH" ] && [ -f "$ROOT_DIR/dist/PineNotch.app/Contents/MacOS/PineNotch" ]; then
    BINARY_PATH="$ROOT_DIR/dist/PineNotch.app/Contents/MacOS/PineNotch"
fi

python3 -I - "$ROOT_DIR" "$BINARY_PATH" "${PINENOTCH_EXTRA_BLOCKLIST_FILE:-}" <<'PY'
import pathlib, re, subprocess, sys

root = pathlib.Path(sys.argv[1])
binary_path = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2] else None
extra_file = sys.argv[3] if len(sys.argv) > 3 else ""

GENERIC_USERS = {
    "shared", "alice", "bob", "carol", "example", "you", "yourname", "your-name",
    "username", "user", "me", "name", "demo", "test", "runner", "xxx",
}
USER_PATH_RE = re.compile(r"/Users/([A-Za-z0-9._-]+)")

EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})")
RETINA_ASSET_RE = re.compile(r"@[23]x\.(png|jpg|jpeg|webp)", re.I)
ALLOWED_EMAILS = {"opensource@songguo.ai", "demo@studio.dev"}
ALLOWED_EMAIL_DOMAINS = re.compile(r"(^|\.)example\.(com|org|net)$|\.example$|\.invalid$|\.test$", re.I)

KEY_PATTERNS = [
    ("github_token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}")),
    ("openai_key", re.compile(r"\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,}")),
    ("slack_token", re.compile(r"\bxox[abprs]-[A-Za-z0-9-]{10,}")),
    ("google_key", re.compile(r"\bAIza[0-9A-Za-z_-]{30,}")),
    ("aws_key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("pem_private_key", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----")),
]

LEFTOVER_FILE_RE = re.compile(
    r"(^|/)(\.DS_Store|\.env(\..+)?|.+\.log|.+\.orig|.+\.rej|.+\.p12|.+\.mobileprovision|.+\.sqlite3?|.+\.db)$",
    re.I,
)

def load_extra():
    rules = []
    if not extra_file:
        return rules
    p = pathlib.Path(extra_file).expanduser()
    if not p.is_file():
        print(f"EXTRA BLOCKLIST NOT FOUND: {p}", file=sys.stderr)
        sys.exit(2)
    try:
        rel = p.resolve().relative_to(root.resolve())
        print(f"EXTRA BLOCKLIST MUST LIVE OUTSIDE THE REPO (found inside: {rel})", file=sys.stderr)
        sys.exit(2)
    except ValueError:
        pass
    for n, raw in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("re:"):
            rules.append((f"extra#{n}", re.compile(line[3:], re.I)))
        else:
            rules.append((f"extra#{n}", re.compile(re.escape(line), re.I)))
    return rules

EXTRA = load_extra()

def scan_line(line):
    found = []
    for m in USER_PATH_RE.finditer(line):
        if m.group(1).lower() not in GENERIC_USERS:
            found.append(("user_home_path", True))
    for m in EMAIL_RE.finditer(line):
        em = m.group(0)
        if RETINA_ASSET_RE.search(line[m.start():m.end() + 6]):
            continue
        if em.lower() in ALLOWED_EMAILS or ALLOWED_EMAIL_DOMAINS.search(m.group(1)):
            continue
        found.append(("private_email", True))
    for name, pat in KEY_PATTERNS:
        if pat.search(line):
            found.append((name, True))
    for name, pat in EXTRA:
        if pat.search(line):
            found.append((name, False))  # 私有词：不回显原文
    return found

def tracked_files():
    out = subprocess.check_output(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard"],
        cwd=root, text=True,
    )
    return [l.strip() for l in out.splitlines() if l.strip()]

hits = []
scanned = 0
for rel in tracked_files():
    p = root / rel
    if not p.is_file():
        continue
    if LEFTOVER_FILE_RE.search(rel):
        hits.append(f"[FILE:local_leftover] {rel}")
    data = p.read_bytes()
    text = data.decode("utf-8", errors="ignore")
    scanned += 1
    for lineno, line in enumerate(text.splitlines(), 1):
        for name, echo in scan_line(line):
            excerpt = f": {line.strip()[:120]}" if echo else ""
            hits.append(f"[SOURCE:{name}] {rel}:{lineno}{excerpt}")

print(f"Source audit scanned {scanned} files (this script included).")
if EXTRA:
    print(f"Extra local blocklist loaded: {len(EXTRA)} rule(s).")

if binary_path and binary_path.is_file():
    targets = [binary_path]
    plist = binary_path.parent.parent / "Info.plist"
    if plist.is_file():
        targets.append(plist)
    bin_hits = 0
    for t in targets:
        raw = subprocess.check_output(["strings", "-a", str(t)], text=True, errors="ignore")
        for lineno, line in enumerate(raw.splitlines(), 1):
            for name, echo in scan_line(line):
                excerpt = f": {line.strip()[:120]}" if echo else ""
                hits.append(f"[BINARY:{name}] {t.name}:string#{lineno}{excerpt}")
                bin_hits += 1
    print(f"Binary strings audit checked {binary_path} ({bin_hits} hits).")
else:
    print("Binary strings audit skipped (no binary found yet).")

if hits:
    print(f"\nAUDIT FAILED: {len(hits)} match(es):", file=sys.stderr)
    for h in hits[:120]:
        print("  -", h, file=sys.stderr)
    sys.exit(1)

print("AUDIT PASSED: 0 hits in sources and binary.")
PY
