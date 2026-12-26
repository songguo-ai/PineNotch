import CoreGraphics
import Foundation

/// 解析式临界阻尼弹簧（精确闭式解）：任意步长、任意帧率都绝对稳定，不会数值发散
struct PinePetCritSpring: Equatable {
    var value: Double
    var velocity: Double = 0
    /// 自然角频率（20 ≈ 0.25 秒贴合，与外壳弹簧同节奏）
    var omega: Double = 20

    init(value: Double, omega: Double = 20) {
        self.value = value.isFinite ? value : 0
        self.omega = omega
    }

    var isSettled: Bool { velocity == 0 }

    mutating func snap(to target: Double) {
        value = target.isFinite ? target : 0
        velocity = 0
    }

    /// x(t) = T + (x0 + (v0 + ω·x0)·t)·e^(−ωt)，x0 为相对目标的偏移
    mutating func step(to target: Double, dt: Double) {
        guard target.isFinite else { velocity = 0; return }
        guard value.isFinite, velocity.isFinite, dt.isFinite else { snap(to: target); return }
        guard dt > 0 else { return }
        let x0 = value - target
        let c = velocity + omega * x0
        let e = exp(-omega * dt)
        value = target + (x0 + c * dt) * e
        velocity = (velocity - omega * c * dt) * e
        if abs(value - target) < 0.25 && abs(velocity) < 2 {
            value = target
            velocity = 0
        }
    }
}

/// 顶栏图标锚点换算（纯函数）：图标在面板内容里的实时位置 → 屏幕坐标 → 挂件画布像素格。
/// 只认面板窗口当下的真实屏幕位置，与胶囊此刻多宽（收起 / 耳语拉长 / 横幅）、是否在弹簧过渡中无关。
enum PinePetAnchorMath {
    /// 面板内容坐标（左上原点，pt）→ 屏幕坐标（左下原点，pt）
    static func screenPoint(panelLocal p: CGPoint, panelFrame: CGRect) -> CGPoint {
        CGPoint(x: panelFrame.minX + p.x, y: panelFrame.maxY - p.y)
    }

    /// 屏幕 X → 画布像素格（格 i 覆盖 [ox + i·px, ox + (i+1)·px)），钳在画布内
    static func canvasX(screenX: CGFloat, ox: CGFloat, px: CGFloat, bw: Int) -> Double {
        guard screenX.isFinite, px > 0 else { return Double(max(1, bw / 2)) }
        let i = Double(floor((screenX - ox) / px))
        return min(max(i, 1), Double(max(1, bw - 2)))
    }

    /// 屏幕 Y → 画布像素行（画布顶 = artTop，向下为正）
    static func canvasY(screenY: CGFloat, artTop: CGFloat, px: CGFloat) -> Double {
        guard screenY.isFinite, px > 0 else { return 0 }
        return Double(floor((artTop - screenY) / px))
    }

    /// 挂件引擎几何（像素格）：巡逻边界 / 落脚极限 / 铃铛与气泡落点全部由胶囊此刻的真实屏幕几何换算，
    /// bell / bubble 为图标真实屏幕中心（nil = 此刻顶栏没有该图标，用兜底点但标记未锚定，不画波纹也不去拍）
    static func engineGeometry(base: PinePetGeometry, centerX: CGFloat, bodyWidth: CGFloat, bottomRadius: CGFloat,
                               frame: CGRect, px: CGFloat, bw: Int, bh: Int, edgeArt: Int,
                               bell: CGPoint?, bubble: CGPoint?, fallback: CGPoint) -> PinePetGeometry {
        let ox = frame.minX, artTop = frame.maxY
        let bodyLeft = centerX - bodyWidth / 2, bodyRight = centerX + bodyWidth / 2
        var G = base
        G.edge = Double(edgeArt)
        G.cx = Double(pnRound(Double((centerX - ox) / px)))
        G.left = Double(((bodyLeft + 26 - ox) / px).rounded(.up))
        G.right = Double(((bodyRight - 26 - ox) / px).rounded(.down))
        G.halfW = Double(bodyWidth / 2 / px)
        G.bw = Double(bw)
        G.bh = Double(bh)
        // 落脚极限：胶囊实体底边内收少许（避开底部圆角），冲去拍铃 / 摘果时可越过日常巡逻边界
        let inset = max(8, bottomRadius * 0.6)
        G.reachL = Double(((bodyLeft + inset - ox) / px).rounded(.up))
        G.reachR = Double(((bodyRight - inset - ox) / px).rounded(.down))
        let b = bell ?? fallback, u = bubble ?? fallback
        G.bellAnchored = bell != nil
        G.bubAnchored = bubble != nil
        G.bellX = canvasX(screenX: b.x, ox: ox, px: px, bw: bw)
        G.bellY = canvasY(screenY: b.y, artTop: artTop, px: px)
        G.bubX = canvasX(screenX: u.x, ox: ox, px: px, bw: bw)
        G.bubY = canvasY(screenY: u.y, artTop: artTop, px: px)
        return G
    }

    /// 画布像素格中心 → 屏幕 X（验收：与真实图标中心差 ≤ 2pt）
    static func screenX(canvasX: Double, ox: CGFloat, px: CGFloat) -> CGFloat {
        ox + (CGFloat(canvasX) + 0.5) * px
    }

    /// 严格按当前胶囊模式隔离锚点种类：耳语态绝不读取收起态残留锚点，收起态绝不读取耳语态残留锚点
    static func anchorKinds(isWhisper: Bool) -> (bell: [PinePetAnchorKind], bubble: [PinePetAnchorKind]) {
        if isWhisper {
            return ([.demoBell, .whisperBell], [.demoBubble, .whisperBubble])
        }
        return ([.demoBell, .bell], [.demoBubble, .bubble, .check])
    }
}

/// 挂件浮层几何：纯函数，单测直接校验「绝不离屏」
enum PinePetOverlayLayout {
    struct Result: Equatable {
        var frame: CGRect
        var bw: Int
        var bh: Int
        /// 实际采用的胶囊底边（已钳制到屏幕内）
        var bottom: CGFloat
    }

    /// 把胶囊底边钳到屏幕可见范围：挂件始终贴在屏幕里，绝不飞出
    static func clampBottom(_ bottom: CGFloat, screen: CGRect, belowPt: CGFloat) -> CGFloat {
        guard bottom.isFinite else { return screen.maxY }
        let minB = screen.minY + min(belowPt, screen.height * 0.5)
        return min(screen.maxY, max(minB, bottom))
    }

    static func compute(centerX: CGFloat, bottom: CGFloat, maxWindowWidth: CGFloat, screen: CGRect,
                        px: CGFloat, backingScale: CGFloat, edgeArt: Int, belowArt: Int, sideMarginPt: CGFloat) -> Result {
        let bs = max(1, backingScale)
        let bw = max(10, Int((maxWindowWidth + sideMarginPt * 2) / px) + 1)
        let bh = edgeArt + belowArt
        let winW = CGFloat(bw) * px, winH = CGFloat(bh) * px
        let b = clampBottom(bottom, screen: screen, belowPt: CGFloat(belowArt) * px)
        let cx = centerX.isFinite ? centerX : screen.midX
        var ox = ((cx - winW / 2) * bs).rounded() / bs
        if winW <= screen.width {
            ox = min(max(ox, screen.minX), screen.maxX - winW)
        }
        let top = b + CGFloat(edgeArt) * px
        let oy = ((top - winH) * bs).rounded() / bs
        return Result(frame: CGRect(x: ox, y: oy, width: winW, height: winH), bw: bw, bh: bh, bottom: b)
    }
}

/// 业务状态闸门：去抖 + 冷却 + 完成事件去重补发（纯逻辑，可单测）
struct PinePetBusinessGate {
    enum Output: Equatable {
        case setApp(PinePetApp)
        case celebrate
    }

    var decideOnDelay: Double = 0.5
    var decideOffDelay: Double = 0.8
    var idleDelay: Double = 45
    var celebrateCooldown: Double = PinePetEngine.celebrateCooldown

    private(set) var stableApp: PinePetApp = .working
    /// 有新完成事件但当时不便庆功（拍板中 / 试演中 / 冷却中）→ 暂存，条件允许后合并补发 1 次
    private(set) var pendingCelebration = false
    private var urgentSince: Double?
    private var calmSince: Double?
    private var idleSince: Double?
    private var seenCompletions: Set<String>?
    private var lastCelebrate: Double = -1000

    /// completionKeys：当前所有完成事件的唯一标识（会话 + 回复指纹），同数换单也能识别
    /// blocked：试演进行中 / 正在庆功等不宜立即庆功的窗口
    mutating func update(now: Double, urgent: Bool, running: Bool, completionKeys: Set<String>, blocked: Bool = false) -> [Output] {
        var out: [Output] = []
        if urgent {
            calmSince = nil
            if urgentSince == nil { urgentSince = now }
        } else {
            urgentSince = nil
            if calmSince == nil { calmSince = now }
        }
        let urgentStable = urgentSince.map { now - $0 >= decideOnDelay } ?? false
        let calmStable = calmSince.map { now - $0 >= decideOffDelay } ?? false
        let deciding = stableApp == .decide ? !calmStable : urgentStable

        if running || urgent {
            idleSince = nil
        } else if idleSince == nil {
            idleSince = now
        }

        if let seen = seenCompletions {
            if !completionKeys.subtracting(seen).isEmpty {
                pendingCelebration = true
                idleSince = nil
            }
            var merged = seen.union(completionKeys)
            if merged.count > 4000 { merged = completionKeys }
            seenCompletions = merged
        } else {
            // 首帧：启动时已有的完成不算新事件
            seenCompletions = completionKeys
        }

        let idle = idleSince.map { now - $0 >= idleDelay } ?? false
        let target: PinePetApp = deciding ? .decide : (idle ? .idle : .working)
        let justEnteredDecide = (target == .decide && stableApp != .decide)
        if target != stableApp {
            stableApp = target
            out.append(.setApp(target))
        }

        // 不再以 target != .decide 永久锁死庆功：常驻待拍板（🔔 3）期间松鼠已退回巡逻时，
        // 新完成/待回复仍可立即摘果庆功；仅在刚切入拍板这一帧或调用方传入 blocked（正在连拍橙铃/拔河/耳语收起中/试演）时顺延
        if pendingCelebration && !justEnteredDecide && !blocked && now - lastCelebrate >= celebrateCooldown {
            pendingCelebration = false
            lastCelebrate = now
            out.append(.celebrate)
        }
        return out
    }

    /// 发出的庆功没能落地（引擎正忙）→ 重新挂起，稍后补发
    mutating func deferCelebration() {
        pendingCelebration = true
        lastCelebrate = -1000
    }
}
