#!/usr/bin/env bash
set -euo pipefail

# 一键切换仓库中的 GitHub 组织/仓库名（默认占位：songguo-ai/PineNotch）
# 用法：./scripts/set-github-repo.sh <owner/repo>

if [ $# -ne 1 ]; then
    echo "用法: $0 <owner/repo>"
    echo "示例: $0 pinecone-ai-studio/PineNotch"
    exit 1
fi

NEW_REPO="$1"
if ! [[ "$NEW_REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    echo "错误: 仓库格式必须为 <owner>/<repo>，当前输入: $NEW_REPO" >&2
    exit 1
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

CURRENT_REPO="$(grep -Eo 'github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+' README.md | head -n 1 | sed -E 's#^github\.com/##; s#\.git$##')"
if [ -z "$CURRENT_REPO" ]; then
    echo "错误: 未能从 README.md 检测到当前 GitHub 仓库地址" >&2
    exit 1
fi

if [ "$CURRENT_REPO" = "$NEW_REPO" ]; then
    echo "仓库地址已是 ${NEW_REPO}，无需替换。"
    exit 0
fi

FILES=(
    "README.md"
    "README_EN.md"
    "scripts/install.sh"
    "Sources/PineNotch/UpdateChecker.swift"
)

python3 - "$CURRENT_REPO" "$NEW_REPO" "${FILES[@]}" <<'PY'
import pathlib, sys

old_repo = sys.argv[1]
new_repo = sys.argv[2]
files = sys.argv[3:]

total = 0
for rel in files:
    p = pathlib.Path(rel)
    if not p.exists():
        continue
    text = p.read_text(encoding="utf-8")
    count = text.count(old_repo)
    if count > 0:
        p.write_text(text.replace(old_repo, new_repo), encoding="utf-8")
        print(f"已更新 {rel}: 替换 {count} 处 ({old_repo} -> {new_repo})")
        total += count

if total == 0:
    print("警告: 未发现需要替换的引用。", file=sys.stderr)
    sys.exit(1)
print(f"完成: 共替换 {total} 处仓库引用。")
PY
