#!/usr/bin/env bash
set -euo pipefail

# 松果灵动岛 (PineNotch) Release 构建与打包脚本
# 产出：
#   dist/PineNotch.app
#   dist/PineNotch-v<VERSION>-macOS.zip
#   dist/PineNotch-v<VERSION>-macOS.dmg
#   dist/SHA256SUMS.txt

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_ONLY=0
VERSION=""

while [ $# -gt 0 ]; do
    case "$1" in
        --app-only)
            APP_ONLY=1
            shift
            ;;
        --version)
            VERSION="${2:-}"
            shift 2
            ;;
        -h|--help)
            echo "用法: $0 [--version <x.y.z>] [--app-only]"
            exit 0
            ;;
        *)
            if [ -z "$VERSION" ]; then
                VERSION="$1"
            fi
            shift
            ;;
    esac
done

if [ -z "$VERSION" ]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist 2>/dev/null || echo '1.1.1')"
fi
VERSION="${VERSION#v}"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/PineNotch.app"
ZIP_NAME="PineNotch-v${VERSION}-macOS.zip"
DMG_NAME="PineNotch-v${VERSION}-macOS.dmg"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"
CHECKSUM_PATH="$DIST_DIR/SHA256SUMS.txt"

mkdir -p "$DIST_DIR" ".build"

echo "[1/5] Generating PineNotch AppIcon.icns..."
ICONSET=".build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

swift - "$ICONSET" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]

func renderIcon(px: Int) -> Data? {
    let size = CGSize(width: px, height: px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let rect = CGRect(origin: .zero, size: size)
    let pad = CGFloat(px) * 0.08
    let card = rect.insetBy(dx: pad, dy: pad)
    let radius = card.width * 0.225

    // 背景深空曜石圆角方块
    let bgPath = CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        NSColor(red: 0.08, green: 0.12, blue: 0.16, alpha: 1).cgColor,
        NSColor(red: 0.03, green: 0.04, blue: 0.06, alpha: 1).cgColor,
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: card.midX, y: card.maxY), end: CGPoint(x: card.midX, y: card.minY), options: [])

    // 柔和松青微光（PineNotch 品牌识别）
    let glowColors = [
        NSColor(red: 0.24, green: 0.78, blue: 0.62, alpha: 0.34).cgColor,
        NSColor(red: 0.24, green: 0.78, blue: 0.62, alpha: 0.0).cgColor,
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: card.midX, y: card.maxY * 0.85), startRadius: 0, endCenter: CGPoint(x: card.midX, y: card.maxY * 0.85), endRadius: card.width * 0.65, options: [])

    // 顶部灵动岛胶囊（纯黑 + 细腻发丝高光边）
    let pillW = card.width * 0.68
    let pillH = card.height * 0.23
    let pillRect = CGRect(x: card.midX - pillW / 2, y: card.maxY - pillH - card.height * 0.14, width: pillW, height: pillH)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.addPath(pillPath)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(max(1.0, CGFloat(px) * 0.012))
    ctx.addPath(pillPath)
    ctx.strokePath()

    // 胶囊左：珊瑚橙活跃圆点；胶囊右：三色律动波形
    let dotR = pillH * 0.24
    ctx.setFillColor(NSColor(red: 0.92, green: 0.55, blue: 0.42, alpha: 1).cgColor)
    ctx.fillEllipse(in: CGRect(x: pillRect.minX + pillH * 0.28, y: pillRect.midY - dotR, width: dotR * 2, height: dotR * 2))

    let barColors = [
        NSColor(red: 0.34, green: 0.88, blue: 0.60, alpha: 1),
        NSColor(red: 0.42, green: 0.68, blue: 1.0, alpha: 1),
        NSColor(red: 0.56, green: 0.54, blue: 1.0, alpha: 1),
    ]
    let barHeights: [CGFloat] = [0.36, 0.62, 0.44]
    let barW = pillH * 0.10
    for i in 0..<3 {
        let bh = pillH * barHeights[i]
        let bx = pillRect.maxX - pillH * 0.28 - CGFloat(3 - i) * (barW * 1.7)
        let br = CGRect(x: bx, y: pillRect.midY - bh / 2, width: barW, height: bh)
        ctx.setFillColor(barColors[i].cgColor)
        ctx.addPath(CGPath(roundedRect: br, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
        ctx.fillPath()
    }

    // 下方极简上下文进度条视觉元素
    let trackW = card.width * 0.60
    let trackH = card.height * 0.075
    let trackRect = CGRect(x: card.midX - trackW / 2, y: card.minY + card.height * 0.26, width: trackW, height: trackH)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    ctx.addPath(CGPath(roundedRect: trackRect, cornerWidth: trackH / 2, cornerHeight: trackH / 2, transform: nil))
    ctx.fillPath()

    let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: trackW * 0.68, height: trackH)
    ctx.setFillColor(NSColor(red: 0.36, green: 0.92, blue: 0.60, alpha: 1).cgColor)
    ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: trackH / 2, cornerHeight: trackH / 2, transform: nil))
    ctx.fillPath()

    ctx.restoreGState()

    // 外框高光细描边
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
    ctx.setLineWidth(max(1.0, CGFloat(px) * 0.012))
    ctx.addPath(bgPath)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let sizes = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in sizes {
    if let data = renderIcon(px: px) {
        try data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT

iconutil -c icns "$ICONSET" -o ".build/AppIcon.icns"

echo "[2/5] Building Release binary (with path prefix remapping)..."
swift build -c release \
    -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=PineNotch" \
    -Xswiftc -file-prefix-map -Xswiftc "$HOME=~"

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="$BIN_DIR/PineNotch"
if [ ! -x "$BIN_PATH" ]; then
    echo "错误: 未找到 Release 可执行文件: $BIN_PATH" >&2
    exit 1
fi

echo "[3/5] Assembling dist/PineNotch.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/PineNotch"
# 剥离本地符号表与调试路径，避免构建机用户名/绝对路径打进公开二进制
strip -x "$APP_BUNDLE/Contents/MacOS/PineNotch"
cp Info.plist "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist"
cp ".build/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

plutil -lint "$APP_BUNDLE/Contents/Info.plist"

SIGN_ID="${CODESIGN_IDENTITY:--}"
echo "Signing PineNotch.app with identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "Binary architecture:"
lipo -info "$APP_BUNDLE/Contents/MacOS/PineNotch"

if [ "$APP_ONLY" -eq 1 ]; then
    echo "APP_BUNDLE_READY: $APP_BUNDLE"
    exit 0
fi

echo "[4/5] Creating ZIP and DMG archives..."
rm -f "$ZIP_PATH" "$DMG_PATH" "$CHECKSUM_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/pinenotch-dmg.XXXXXX")"
trap 'rm -rf "$DMG_STAGE"' EXIT
ditto "$APP_BUNDLE" "$DMG_STAGE/PineNotch.app"
ln -s /Applications "$DMG_STAGE/Applications"

hdiutil create \
    -volname "PineNotch" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "[5/5] Generating SHA256SUMS.txt..."
(
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo "=== Release Artifacts Ready ==="
ls -lh "$APP_BUNDLE" "$DMG_PATH" "$ZIP_PATH" "$CHECKSUM_PATH"
cat "$CHECKSUM_PATH"
