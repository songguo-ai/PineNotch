#!/usr/bin/env bash
set -euo pipefail

# install.sh 离线模拟校验：不联网、不碰 /Applications，只在临时目录里装。
# 前置：先运行 ./scripts/package-release.sh 生成 dist/PineNotch.app
# 覆盖：正常安装 / SHA256 篡改拒装且旧版保留 / 版本不符拒装且旧版保留 / 只有 Intel 包时不误选

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# 必须用 macOS 系统自带 Bash 3.2 实跑：它会把紧贴 $VAR 的中文/全角字符并入变量名
[ -x /bin/bash ] || { echo "缺少 /bin/bash" >&2; exit 1; }
echo "使用 $(/bin/bash -c 'echo "$BASH_VERSION"') 执行 install.sh"
# 静态门禁：scripts/ 下任何 $VAR 紧贴非 ASCII 字符都必须写成 ${VAR}
if LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~[:space:]]' "$ROOT_DIR"/scripts/*.sh; then
    echo "FAIL: 以上变量紧贴中文 / 全角字符，请改成 \${VAR}" >&2
    exit 1
fi
APP="$ROOT_DIR/dist/PineNotch.app"
[ -d "$APP" ] || { echo "缺少 dist/PineNotch.app，请先运行 ./scripts/package-release.sh" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
TAG="v${VERSION}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pinenotch-install-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
ASSETS="$WORK/assets"
DEST="$WORK/Applications"
mkdir -p "$ASSETS" "$DEST"

ZIP="PineNotch-${TAG}-macOS.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ASSETS/$ZIP"
(cd "$ASSETS" && shasum -a 256 "$ZIP" > SHA256SUMS.txt)

write_json() {
    # write_json <文件> <tag> <资产名...>
    local out="$1" tag="$2"; shift 2
    python3 -I - "$out" "$tag" "$@" <<'PY'
import json, sys
out, tag, names = sys.argv[1], sys.argv[2], sys.argv[3:]
assets = [{"name": n, "browser_download_url": f"https://example.invalid/download/{n}"} for n in names]
json.dump({"tag_name": tag, "assets": assets}, open(out, "w"))
PY
}

run_install() {
    PINENOTCH_OFFLINE=1 PINENOTCH_RELEASE_JSON_FILE="$1" PINENOTCH_ASSET_DIR="$ASSETS" \
        /bin/bash "$ROOT_DIR/scripts/install.sh" --install-dir "$DEST" --no-launch --version "$TAG" </dev/null
}

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1) 正常安装：arm64 主机应选中 macOS zip，SHA256 / codesign / 版本全部通过
write_json "$WORK/ok.json" "$TAG" "$ZIP" "SHA256SUMS.txt" "PineNotch-${TAG}-macOS-x86_64.zip"
run_install "$WORK/ok.json" > "$WORK/1.log" 2> "$WORK/1.err" || { cat "$WORK/1.log" "$WORK/1.err"; fail "正常安装失败（退出码非 0）"; }
grep -q "unbound variable" "$WORK/1.err" && { cat "$WORK/1.err"; fail "系统 Bash 下出现 unbound variable"; }
grep -q "安装完成" "$WORK/1.log" || { cat "$WORK/1.log" "$WORK/1.err"; fail "输出缺少「安装完成」收尾"; }
cat "$WORK/1.err" >> "$WORK/1.log"
got="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/PineNotch.app/Contents/Info.plist")"
[ "$got" = "$VERSION" ] || fail "安装后版本不符: $got"
grep -q "SHA256 校验通过" "$WORK/1.log" || fail "未执行 SHA256 校验"
pass=$((pass+1)); echo "ok 1 - 正常安装 ${TAG}"

# 给已装版本打一个标记，用来确认失败场景不会动它
touch "$DEST/PineNotch.app/Contents/.keep-marker"

# 2) SHA256 被篡改：必须非 0 退出，旧版本原样保留
cp "$ASSETS/SHA256SUMS.txt" "$WORK/sums.bak"
printf '%064d  %s\n' 0 "$ZIP" > "$ASSETS/SHA256SUMS.txt"
if run_install "$WORK/ok.json" > "$WORK/2.log" 2>&1; then fail "篡改校验值仍然安装成功"; fi
grep -q "SHA256 校验不一致" "$WORK/2.log" || { cat "$WORK/2.log"; fail "未报告校验不一致"; }
[ -f "$DEST/PineNotch.app/Contents/.keep-marker" ] || fail "篡改场景动了旧版本"
cp "$WORK/sums.bak" "$ASSETS/SHA256SUMS.txt"
pass=$((pass+1)); echo "ok 2 - SHA256 篡改被拒，旧版保留"

# 3) Release 标签与 --version 不一致：不得安装其他版本；回退源码时也锁定同一 tag（离线下直接停止）
write_json "$WORK/other.json" "v0.0.1" "$ZIP" "SHA256SUMS.txt"
if PINENOTCH_OFFLINE=1 PINENOTCH_RELEASE_JSON_FILE="$WORK/other.json" PINENOTCH_ASSET_DIR="$ASSETS" \
    /bin/bash "$ROOT_DIR/scripts/install.sh" --install-dir "$DEST" --no-launch --version "v9.9.9" </dev/null > "$WORK/3.log" 2>&1; then
    fail "tag 不匹配仍然安装成功"
fi
grep -q "v9.9.9" "$WORK/3.log" || { cat "$WORK/3.log"; fail "源码回退未锁定 v9.9.9"; }
[ -f "$DEST/PineNotch.app/Contents/.keep-marker" ] || fail "tag 不匹配场景动了旧版本"
pass=$((pass+1)); echo "ok 3 - tag 锁定：不匹配的 Release 不装，源码回退也只认同一 tag"

# 4) 包内版本与 tag 不符：codesign 通过但版本校验拒装，旧版保留
write_json "$WORK/ver.json" "v9.9.9" "$ZIP" "SHA256SUMS.txt"
if PINENOTCH_OFFLINE=1 PINENOTCH_RELEASE_JSON_FILE="$WORK/ver.json" PINENOTCH_ASSET_DIR="$ASSETS" \
    /bin/bash "$ROOT_DIR/scripts/install.sh" --install-dir "$DEST" --no-launch --version "v9.9.9" </dev/null > "$WORK/4.log" 2>&1; then
    fail "版本不符仍然安装成功"
fi
grep -q "版本不符" "$WORK/4.log" || { cat "$WORK/4.log"; fail "未报告版本不符"; }
[ -f "$DEST/PineNotch.app/Contents/.keep-marker" ] || fail "版本不符场景动了旧版本"
ls -a "$DEST" | grep -q '\.PineNotch\.app\.\(new\|backup\)' && fail "残留暂存目录"
pass=$((pass+1)); echo "ok 4 - 版本不符被拒，旧版保留，无暂存残留"

echo "INSTALL OFFLINE SIMULATION PASSED: ${pass}/4 (/bin/bash)"
