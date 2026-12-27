import Observation
import SwiftUI

/// 松鼠挂件与顶栏真实组件之间的桥：拍铃 → 真铃铛晃动；庆功 → 真绿气泡弹跳
@MainActor
@Observable
final class PinePetBridge {
    static let shared = PinePetBridge()

    var bellRingTick: Int = 0
    var bubbleHopTick: Int = 0
    /// 试演时临时点亮的顶栏图标（当前没有真实橙铃 / 绿气泡时）
    var demoIcon: PinePetDemoIcon?

    /// 设置页演示按钮 → 挂件控制器（不参与视图观察）
    @ObservationIgnored var onDemo: ((PinePetDemo) -> Void)?

    private init() {}

    func requestDemo(_ demo: PinePetDemo) {
        onDemo?(demo)
    }
}

enum PinePetDemoIcon: Equatable {
    case bell, bubble
}

enum PinePetAnchorKind: Hashable {
    case bell, bubble, check, demoBell, demoBubble, whisperBell, whisperBubble
}

/// 真实黑色外壳 LiquidNotchShape 的实时渲染矩形（面板内容坐标：左上原点，pt）
struct PinePetShellRect: Equatable {
    var localRect: CGRect
    var shoulder: CGFloat
    var bottomRadius: CGFloat
    var isOpen: Bool
    var isWhisper: Bool
}

/// 顶栏铃铛 / 气泡的实时中心与黑色外壳实际渲染矩形（面板内容坐标：以面板窗口左上角为原点，单位 pt）。
/// 不再依赖透明 NSPanel 外框高度或估算值，杜绝展开面板高度动态收缩后挂件悬空脱节。
@MainActor
enum PinePetAnchors {
    private(set) static var points: [PinePetAnchorKind: CGPoint] = [:]
    private(set) static var shell: PinePetShellRect?
    private(set) static var revision: Int = 0

    static func report(_ kind: PinePetAnchorKind, panelLocal p: CGPoint) {
        guard p.x.isFinite, p.y.isFinite else { return }
        if let old = points[kind], abs(old.x - p.x) < 0.25, abs(old.y - p.y) < 0.25 {
            return
        }
        points[kind] = p
        revision &+= 1
    }

    static func clear(_ kind: PinePetAnchorKind) {
        guard points.removeValue(forKey: kind) != nil else { return }
        revision &+= 1
    }

    static func reportShell(_ next: PinePetShellRect) {
        guard next.localRect.minX.isFinite, next.localRect.minY.isFinite,
              next.localRect.width.isFinite, next.localRect.height.isFinite,
              next.localRect.width > 10, next.localRect.height > 10 else { return }
        if let old = shell,
           old.isOpen == next.isOpen,
           old.isWhisper == next.isWhisper,
           abs(old.shoulder - next.shoulder) < 0.25,
           abs(old.bottomRadius - next.bottomRadius) < 0.25,
           abs(old.localRect.minX - next.localRect.minX) < 0.25,
           abs(old.localRect.minY - next.localRect.minY) < 0.25,
           abs(old.localRect.width - next.localRect.width) < 0.25,
           abs(old.localRect.height - next.localRect.height) < 0.25 {
            return
        }
        shell = next
        revision &+= 1
    }

    static func clearShell() {
        guard shell != nil else { return }
        shell = nil
        revision &+= 1
    }
}

/// 真实铃铛晃动：以顶部为轴左右摆，克制不夸张
struct PinePetBellShake: ViewModifier {
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: PinePetBridge.shared.bellRingTick) { view, angle in
            view.rotationEffect(.degrees(angle), anchor: .top)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-16, duration: 0.06)
                CubicKeyframe(13, duration: 0.08)
                CubicKeyframe(-9, duration: 0.08)
                CubicKeyframe(5, duration: 0.07)
                CubicKeyframe(0, duration: 0.09)
            }
        }
    }
}

/// 真实绿气泡弹跳
struct PinePetBubbleHop: ViewModifier {
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: PinePetBridge.shared.bubbleHopTick) { view, lift in
            view
                .offset(y: -lift)
                .scaleEffect(1 + lift * 0.035, anchor: .bottom)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(3.2, duration: 0.11)
                CubicKeyframe(0, duration: 0.12)
                CubicKeyframe(1.2, duration: 0.08)
                CubicKeyframe(0, duration: 0.09)
            }
        }
    }
}

/// 上报顶栏图标位置（坐标系 = 面板窗口内容，`.global` 即以面板左上为原点）
struct PinePetAnchorReporter: ViewModifier {
    let kind: PinePetAnchorKind

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { g in
                let f = g.frame(in: .global)
                Color.clear
                    .onAppear { report(f) }
                    .onChange(of: f) { _, nf in report(nf) }
                    .onDisappear { PinePetAnchors.clear(kind) }
            }
        )
    }

    private func report(_ f: CGRect) {
        PinePetAnchors.report(kind, panelLocal: CGPoint(x: f.midX, y: f.midY))
    }
}

/// 上报真实黑色外壳 LiquidNotchShape 的实时渲染矩形（`.global` 即以面板左上为原点）
struct PinePetShellReporter: ViewModifier {
    let shoulder: CGFloat
    let bottomRadius: CGFloat
    let isOpen: Bool
    let isWhisper: Bool

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { g in
                let f = g.frame(in: .global)
                let rect = PinePetShellRect(
                    localRect: f,
                    shoulder: shoulder,
                    bottomRadius: bottomRadius,
                    isOpen: isOpen,
                    isWhisper: isWhisper
                )
                Color.clear
                    .onAppear { PinePetAnchors.reportShell(rect) }
                    .onChange(of: rect) { _, next in PinePetAnchors.reportShell(next) }
            }
        )
    }
}

extension View {
    /// 顶栏橙铃：接入松鼠拍铃（真实晃动 + 位置上报）
    func pinePetBell(_ kind: PinePetAnchorKind = .bell) -> some View {
        modifier(PinePetBellShake())
            .modifier(PinePetAnchorReporter(kind: kind))
    }

    /// 顶栏绿气泡 / 完成勾：接入松鼠庆功（真实弹跳 + 位置上报）
    func pinePetBubble(_ kind: PinePetAnchorKind = .bubble) -> some View {
        modifier(PinePetBubbleHop())
            .modifier(PinePetAnchorReporter(kind: kind))
    }

    /// 真实黑色胶囊外壳本体：上报实际渲染底边、宽度与圆角半径作为松鼠贴边的唯一真源
    func pinePetShell(shoulder: CGFloat, bottomRadius: CGFloat, isOpen: Bool, isWhisper: Bool) -> some View {
        modifier(PinePetShellReporter(shoulder: shoulder, bottomRadius: bottomRadius, isOpen: isOpen, isWhisper: isWhisper))
    }
}
