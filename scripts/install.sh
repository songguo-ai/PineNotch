#!/usr/bin/env bash
set -euo pipefail

# 松果灵动岛 (PineNotch) 一键安装脚本
# 在线一键安装：
#   curl -fsSL https://raw.githubusercontent.com/songguo-ai/PineNotch/main/scripts/install.sh | bash
# 本地或指定选项：
#   ./scripts/install.sh [--from-source] [--install-dir /Applications] [--version v1.1.4] [--no-launch] [--dry-run]

REPO="${PINENOTCH_REPO:-songguo-ai/PineNotch}"
INSTALL_DIR="/Applications"
APP_NAME="PineNotch.app"
FROM_SOURCE=0
NO_LAUNCH=0
DRY_RUN=0
TARGET_VERSION=""

while [ $# -gt 0 ]; do
    case "$1" in
        --from-source)
            FROM_SOURCE=1
            shift
            ;;
        --install-dir)
            INSTALL_DIR="${2:-}"
            shift 2
            ;;
        --version)
            TARGET_VERSION="${2:-}"
            shift 2
            ;;
        --repo)
            REPO="${2:-}"
            shift 2
            ;;
        --no-launch)
            NO_LAUNCH=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            cat <<'USAGE'
松果灵动岛 (PineNotch) 安装脚本

用法:
  install.sh [选项]

选项:
  --from-source         跳过 Release 下载，直接从源码本地编译安装
  --install-dir <目录>  自定义安装目录（默认：/Applications）
  --version <标签>      安装指定 Release 版本（例如 v1.1.4）
  --repo <owner/repo>   覆盖 GitHub 仓库地址（默认：songguo-ai/PineNotch）
  --no-launch           安装后不自动启动应用
  --dry-run             仅打印安装计划，不修改系统文件
  -h, --help            显示帮助信息
USAGE
            exit 0
            ;;
        *)
            echo "未知参数: $1（运行 --help 查看用法）" >&2
            exit 1
            ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "错误: PineNotch 仅支持 macOS 14.0 及以上系统。" >&2
    exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | awk -F. '{print $1}')"
if [ "${MACOS_MAJOR:-0}" -lt 14 ]; then
    echo "错误: 需要 macOS 14.0 (Sonoma) 或更高版本，当前版本: $(sw_vers -productVersion)" >&2
    exit 1
fi

DEST_APP="${INSTALL_DIR%/}/${APP_NAME}"
HOST_ARCH="$(uname -m)"

# 离线模拟 / 镜像安装（测试与内网用）：
#   PINENOTCH_RELEASE_JSON_FILE  用本地 Release JSON 代替 GitHub API 响应
#   PINENOTCH_ASSET_DIR          按文件名从本地目录取安装包与 SHA256SUMS.txt，代替网络下载
#   PINENOTCH_OFFLINE=1          禁止任何联网拉取（源码回退直接停止）
RELEASE_JSON_FILE="${PINENOTCH_RELEASE_JSON_FILE:-}"
ASSET_DIR="${PINENOTCH_ASSET_DIR:-}"

if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] 仓库: https://github.com/${REPO}"
    echo "[dry-run] 目标路径: ${DEST_APP}"
    echo "[dry-run] 版本: ${TARGET_VERSION:-latest（解析后锁定到具体 tag）}"
    echo "[dry-run] 模式: $([ "$FROM_SOURCE" -eq 1 ] && echo 'from-source' || echo 'release-first (fallback to source at the same tag)')"
    echo "[dry-run] 启动应用: $([ "$NO_LAUNCH" -eq 1 ] && echo 'no' || echo 'yes')"
    exit 0
fi

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/pinenotch-install.XXXXXX")"
MOUNT_POINT=""
cleanup() {
    if [ -n "${MOUNT_POINT:-}" ] && [ -d "${MOUNT_POINT:-}" ]; then
        hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
    fi
    rm -rf "$TMP_WORK"
}
trap cleanup EXIT

die() {
    echo "错误: $*" >&2
    exit 1
}

# 解析出的锁定版本（形如 v1.1.4）；预编译包与源码回退都只认这个 tag
LOCKED_TAG="$TARGET_VERSION"

fetch_to() {
    # fetch_to <url> <输出文件>：离线模式下按文件名从 ASSET_DIR 复制
    local url="$1" out="$2"
    if [ -n "$ASSET_DIR" ]; then
        local name
        name="$(basename "${url%%\?*}")"
        [ -f "$ASSET_DIR/$name" ] || return 1
        cp "$ASSET_DIR/$name" "$out"
        return 0
    fi
    curl -fL --progress-bar "$url" -o "$out"
}

app_version() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null || true
}

verify_app_bundle() {
    # verify_app_bundle <app> <期望版本（不带 v，可空）>；失败返回非 0 并打印原因
    local app="$1" want="$2"
    if [ ! -d "$app" ] || [ ! -x "$app/Contents/MacOS/PineNotch" ]; then
        echo "错误: PineNotch.app 不完整（缺少可执行文件）" >&2
        return 1
    fi
    if ! codesign --verify --deep --strict -vv "$app" >/dev/null 2>&1; then
        echo "错误: PineNotch.app 签名校验失败（codesign --verify）" >&2
        return 1
    fi
    if [ -n "$want" ]; then
        local got
        got="$(app_version "$app")"
        if [ "$got" != "$want" ]; then
            echo "错误: 版本不符：期望 ${want}，安装包内为 ${got:-未知}" >&2
            return 1
        fi
    fi
    return 0
}

install_app_bundle() {
    # 先在目标卷上暂存并校验，再原子替换；替换或替换后校验失败自动回滚到旧版本
    local src_app="$1" want="${2:-}"
    [ -d "$src_app" ] || die "无效的 PineNotch.app 路径: $src_app"
    mkdir -p "$INSTALL_DIR"
    local stage="${INSTALL_DIR%/}/.PineNotch.app.new.$$"
    local backup="${INSTALL_DIR%/}/.PineNotch.app.backup.$$"
    rm -rf "$stage" "$backup"
    ditto "$src_app" "$stage"
    if ! verify_app_bundle "$stage" "$want"; then
        rm -rf "$stage"
        die "已停止安装，原有版本未改动"
    fi

    # 仅关闭已有 PineNotch 进程，绝不影响系统中的其他应用
    if [ "$INSTALL_DIR" = "/Applications" ]; then
        pkill -x PineNotch 2>/dev/null || true
        sleep 0.3
    fi

    if [ -e "$DEST_APP" ]; then
        if ! mv "$DEST_APP" "$backup"; then
            rm -rf "$stage"
            die "无法备份旧版本，已停止安装"
        fi
    fi
    if ! mv "$stage" "$DEST_APP"; then
        rm -rf "$stage"
        if [ -e "$backup" ]; then mv "$backup" "$DEST_APP"; fi
        die "替换失败，已回滚到原有版本"
    fi
    if ! verify_app_bundle "$DEST_APP" "$want"; then
        rm -rf "$DEST_APP"
        if [ -e "$backup" ]; then mv "$backup" "$DEST_APP"; fi
        die "安装后校验失败，已回滚到原有版本"
    fi
    rm -rf "$backup"
    xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true
    echo "已安装到: ${DEST_APP}（版本 $(app_version "$DEST_APP")）"
}

try_install_from_release() {
    local json_file="$TMP_WORK/release.json"
    if [ -n "$RELEASE_JSON_FILE" ]; then
        cp "$RELEASE_JSON_FILE" "$json_file" || return 1
    else
        local api_url
        if [ -n "$LOCKED_TAG" ]; then
            api_url="https://api.github.com/repos/${REPO}/releases/tags/${LOCKED_TAG}"
        else
            api_url="https://api.github.com/repos/${REPO}/releases/latest"
        fi
        echo "[1/3] 正在检查 GitHub Releases (${REPO})..."
        curl -fsSL -H 'Accept: application/vnd.github+json' "$api_url" -o "$json_file" 2>/dev/null || return 1
    fi

    # JSON 走临时文件传参，内联 Python 只从 heredoc 读脚本，不和数据抢 stdin
    local info_file="$TMP_WORK/asset-info.txt"
    python3 -I - "$json_file" "$HOST_ARCH" "$LOCKED_TAG" > "$info_file" <<'PY' || return 1
import json, sys
path, host_arch, want_tag = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(1)
tag = (data.get("tag_name") or "").strip()
if not tag or (want_tag and tag != want_tag):
    sys.exit(1)
assets = data.get("assets") or []

def arch_ok(name):
    if "universal" in name:
        return True
    if host_arch == "arm64":
        return not any(o in name for o in ("x86_64", "intel", "amd64"))
    # 预编译包默认只提供 Apple Silicon；Intel 只接受显式 x86_64 / universal 包
    return "x86_64" in name

def score(name):
    s = 0
    if host_arch in name or "universal" in name:
        s += 2
    if name.endswith(".zip"):
        s += 1
    return s

best = None
sums = ""
for a in assets:
    name = (a.get("name") or "").lower()
    url = a.get("browser_download_url") or ""
    if not url:
        continue
    if name == "sha256sums.txt":
        sums = url
        continue
    if "macos" not in name or not (name.endswith(".zip") or name.endswith(".dmg")):
        continue
    if not arch_ok(name):
        continue
    cand = (score(name), a.get("name"), url)
    if best is None or cand[0] > best[0]:
        best = cand
print(tag)
print(best[1] if best else "")
print(best[2] if best else "")
print(sums)
PY

    local tag asset_name asset_url sums_url
    tag="$(sed -n 1p "$info_file")"
    asset_name="$(sed -n 2p "$info_file")"
    asset_url="$(sed -n 3p "$info_file")"
    sums_url="$(sed -n 4p "$info_file")"
    [ -n "$tag" ] || return 1
    LOCKED_TAG="$tag"
    if [ -z "$asset_url" ]; then
        echo "提示: ${tag} 没有适用于 ${HOST_ARCH} 的预编译包"
        return 1
    fi
    if [ -z "$sums_url" ]; then
        echo "提示: ${tag} 缺少 SHA256SUMS.txt，不安装未经校验的预编译包"
        return 1
    fi

    echo "[2/3] 正在下载 ${tag} 安装包: ${asset_name}"
    local pkg="$TMP_WORK/$asset_name"
    fetch_to "$asset_url" "$pkg" || return 1
    fetch_to "$sums_url" "$TMP_WORK/SHA256SUMS.txt" || return 1

    local want_sum got_sum
    want_sum="$(awk -v n="$asset_name" '$2 == n || $2 == "*"n {print $1; exit}' "$TMP_WORK/SHA256SUMS.txt")"
    [ -n "$want_sum" ] || die "SHA256SUMS.txt 中没有 ${asset_name} 的校验值，已停止安装，原有版本未改动"
    got_sum="$(shasum -a 256 "$pkg" | awk '{print $1}')"
    [ "$want_sum" = "$got_sum" ] || die "安装包 SHA256 校验不一致（可能被篡改或下载损坏），已停止安装，原有版本未改动"
    echo "SHA256 校验通过"

    local found_app=""
    case "$asset_name" in
        *.zip|*.ZIP)
            mkdir -p "$TMP_WORK/unzipped"
            ditto -x -k "$pkg" "$TMP_WORK/unzipped"
            found_app="$(find "$TMP_WORK/unzipped" -maxdepth 3 -name 'PineNotch.app' -type d | head -n 1)"
            ;;
        *)
            MOUNT_POINT="$TMP_WORK/dmg-mount"
            mkdir -p "$MOUNT_POINT"
            hdiutil attach "$pkg" -nobrowse -readonly -mountpoint "$MOUNT_POINT" -quiet
            found_app="$MOUNT_POINT/PineNotch.app"
            ;;
    esac
    if [ -z "$found_app" ] || [ ! -d "$found_app" ]; then
        die "安装包内未找到 PineNotch.app"
    fi
    echo "[3/3] 正在校验并安装 PineNotch.app..."
    install_app_bundle "$found_app" "${tag#v}"
    return 0
}

resolve_latest_tag() {
    git ls-remote --tags --refs "https://github.com/${REPO}.git" 2>/dev/null \
        | awk -F/ '{print $NF}' \
        | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
        | sed 's/^v//' \
        | sort -t. -k1,1n -k2,2n -k3,3n \
        | tail -n 1 \
        | sed 's/^/v/'
}

install_from_source() {
    command -v swift >/dev/null 2>&1 || die "从源码编译需要 Xcode Command Line Tools，请先运行: xcode-select --install"

    local src_dir="" script_root="" want=""
    if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
        script_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    fi

    local local_ver=""
    if [ -n "$script_root" ] && [ -f "$script_root/Package.swift" ] && grep -q 'name: "PineNotch"' "$script_root/Package.swift"; then
        local_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$script_root/Info.plist" 2>/dev/null || true)"
    fi

    # 本地源码目录只有在版本与锁定 tag 一致（或未锁定）时才直接使用，否则按 tag 拉取
    if [ -n "$local_ver" ] && { [ -z "$LOCKED_TAG" ] || [ "${LOCKED_TAG#v}" = "$local_ver" ]; }; then
        src_dir="$script_root"
        want="$local_ver"
        echo "[1/3] 使用本地 PineNotch 源码目录（版本 ${local_ver}）: $src_dir"
    else
        [ "${PINENOTCH_OFFLINE:-0}" = "1" ] && die "离线模式下无法拉取 ${LOCKED_TAG:-最新} 源码，已停止安装，原有版本未改动"
        if [ -z "$LOCKED_TAG" ]; then
            LOCKED_TAG="$(resolve_latest_tag || true)"
        fi
        [ -n "$LOCKED_TAG" ] || die "无法确定要安装的版本 tag，请用 --version vX.Y.Z 指定"
        echo "[1/3] 正在拉取 ${LOCKED_TAG} 源码 https://github.com/${REPO}.git ..."
        src_dir="$TMP_WORK/src"
        git -c advice.detachedHead=false clone --depth 1 --branch "$LOCKED_TAG" "https://github.com/${REPO}.git" "$src_dir"
        want="${LOCKED_TAG#v}"
    fi

    echo "[2/3] 正在执行本地 Release 编译..."
    if [ -n "$want" ]; then
        (cd "$src_dir" && bash scripts/package-release.sh --app-only --version "$want")
    else
        (cd "$src_dir" && bash scripts/package-release.sh --app-only)
    fi

    echo "[3/3] 正在校验并安装 PineNotch.app..."
    install_app_bundle "$src_dir/dist/PineNotch.app" "$want"
}

if [ "$FROM_SOURCE" -eq 1 ]; then
    install_from_source
else
    if ! try_install_from_release; then
        echo "提示: 未取到可用的预编译 Release，回退为同一版本（${LOCKED_TAG:-最新 tag}）的源码编译安装..."
        install_from_source
    fi
fi

if [ "$NO_LAUNCH" -eq 0 ]; then
    open "$DEST_APP"
fi

cat <<EOF

松果灵动岛 (PineNotch) 安装完成！
- 安装位置: ${DEST_APP}
- 隐私说明: 默认纯本地运行，不收集遥测。全部外发网络请求仅包含以下三类：
  1) 轻量版本检查（默认开启，可在设置里随时关闭）：启动或唤醒后每 24 小时最多一次向 api.github.com 查询最新版本号，仅带应用版本号与 ETag，不携带任何用户/对话/路径数据，绝不自动覆盖。
  2) 官方额度查询（仅检测到本机 Claude Code / Codex 登录凭据时直连）：直接使用本人只读凭据向 Anthropic / OpenAI 官方接口查询账号剩余额度，不经过第三方中转。
  3) 可选「离桌手机推送」（默认关闭，需手动开启）：默认只发送事件类型；开启「推送附带任务详情」后，任务标题、命令与题目才会发到你配置的推送服务。推送地址与密钥：正式签名版存 macOS 钥匙串；开源自签版存仅当前用户可读写的 ~/.pinenotch/credentials.json（0600），不写入明文偏好配置。
- 权限提示:
  1) 首次打开如遇 macOS 提示“无法验证开发者”，可在「系统设置 → 隐私与安全性」点击「仍要打开」。
  2) 如需在独立 Claude / Codex / Antigravity 客户端窗口中直接发送回复，按提示授予「辅助功能」权限即可；Orca 会话默认不切窗口。
EOF
