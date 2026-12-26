import Foundation

// 松鼠挂件（PinePet）纯逻辑引擎：1:1 移植 v8 定稿原型的状态机、弹簧、松果与特效。
// 不依赖 AppKit，坐标单位为「像素格」（art px），原点为挂件画布左上角，y 向下。

enum PinePetApp: String, CaseIterable {
    case working, decide, done, idle
}

enum PinePetModeName: String, CaseIterable {
    case patrol, eat, hide, slip, tug, chase, pat, celebrate, doze
}

enum PinePetPhase: String {
    case none, pause, walk, go, grab, munch
    case alarm, zip, hidden, peek, emerge
    case fall, heave, relief
    case lunge, pull, stolen, fly, caught = "catch", won
    case run, pout, reach
    case dash, hits, back, stare
    case pop, hug, stash
}

enum PinePetConeMode: String {
    case hung, held, drag, fly, `return`
}

enum PinePetDemo: String, CaseIterable {
    case tug, slip, hide, chase, decide, done
}

/// 可复现随机源（单测注入固定种子）
struct PinePetRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}

struct PinePetGeometry: Equatable {
    var edge: Double = 30
    var cx: Double = 100
    var left: Double = 40
    var right: Double = 160
    var bellX: Double = 150
    var bellY: Double = 8
    var bubX: Double = 140
    var bubY: Double = 8
    var halfW: Double = 100
    var bw: Double = 200
    var bh: Double = 100
    /// 铃铛 / 气泡此刻真的在顶栏可见且上报了位置；不可见时绝不在过期坐标上画波纹
    var bellAnchored: Bool = true
    var bubAnchored: Bool = true
    /// 胶囊实体左右可落脚的极限（像素格，世界坐标）：冲去拍铃 / 摘果时可越过日常巡逻边界，确保站到真实图标正下方
    var reachL: Double = -1
    var reachR: Double = -1
}

struct PinePetPose {
    var frame = "SQ_LOOK_CENTER"
    var puff = 0
    var tooth = false
    var flip = false
    var tailPuff = false
    var arms: [(Double, Double)] = []
    var hold = false
    var giftHeld = false
    var dangle = false
    var jx: Double = 0
    var jy: Double = 0
    var tear = false
    var snapOff: (Double, Double)?
}

enum PinePetFxType {
    case drop, crumb, qmark, excl, star, mstar, glint, heart, zed, puff, speck, spark, ring
}

struct PinePetFx {
    var type: PinePetFxType
    var x: Double
    var y: Double
    var vx: Double = 0
    var vy: Double = 0
    var t: Double = 0
    var life: Double = 1
    var g: Double = 0
    var delay: Double = 0
    var col: UInt32?
}

struct PinePetModeData {
    var dur: Double?
    var look = false
    var tx: Double = 0
    var from: Double = 0
    var slipAt: Double = -1
    var short = false
    var crumb: Double = 0
    var lf: Int?
    var extra: Double = 0
    var gx: Double = 0
    var yank: Double = 0
    var yankT: Double = 0
    var sw: Double = 0
    var snap: (Double, Double)?
    var p0: (Double, Double) = (0, 0)
    var flyT: Double = 0.62
    var q = false
    var hrt = false
    var hrtT: Double?
    var s2 = false
    var puffed = false
    var out: Double = 0
    var reachT: Double = 0
    var maxHits: Int?
    var lastIdx = -1
    var hit = false
    var popped = false
    var ex = false
    var bite = 0
    var z: Double = 0
    var nags = 0
}

struct PinePetMode {
    var name: PinePetModeName
    var t: Double = 0
    var ph: PinePetPhase
    var pt: Double = 0
    var d: PinePetModeData
}

struct PinePetSquirrel {
    var x: Double = 20
    var dir: Double = 1
    var step: Double = 0
    var moving: Double = 0
    var running = false
    var th: Double = 0
    var om: Double = 0
    var pivotLeft = false
    var st: Double = 0
    var stV: Double = 0
    var hide: Double = 0
    var cheek: Double = 0
    var blinkAt: Double = 2
    var blinkUntil: Double = 0
    var sinceSlip: Double = 0
    var sinceEat: Double = 3
    var sinceBat: Double = 2
    /// 好奇回头盯松果截止时间
    var lookConeUntil: Double = -1
}

struct PinePetCone {
    var mode: PinePetConeMode = .hung
    var x: Double = 0
    var y: Double = 0
    var vx: Double = 0
    var vy: Double = 0
    var ang: Double = 0
    var angV: Double = 0
    var retT: Double = 0
    /// 偶发阵风：当前值 / 目标 / 下次起风时间
    var gust: Double = 0
    var gustTarget: Double = 0
    var nextGustAt: Double = 3
    /// 鼠标轻扫冲量冷却
    var brushReadyAt: Double = 0
}

struct PinePetGift {
    var on = false
    var x: Double = 0
    var held = false
    var slide: Double = 0
    var bites = 0
    var landed = false
}

struct PinePetPointer {
    var x: Double = -99
    var y: Double = -99
    var inside = false
    var hist: [(Double, Double, Double)] = []
    var speed: Double = 0
    var vx: Double = 0
    var vy: Double = 0
    var down = false
    var grabDX: Double = 0
    var grabDY: Double = 0
    var zoneT: Double = 0
}

struct PinePetCursor {
    var x: Double
    var y: Double
    var down = false
    var alpha: Double = 1
    var hidden = false
}

struct PinePetDemoState {
    var p: [[Double]]?
    var go: Double?
    var from: (Double, Double)?
}

enum PinePetDemoStep {
    case end
    case cursor(PinePetCursor)
}

@MainActor
final class PinePetEngine {
    // MARK: 常量（与 v8 原型一致）
    nonisolated static let O = (x: 12.0, y: 6.0)
    nonisolated static let LP = (x: 12.0 + 11, y: 6.0)
    nonisolated static let CW = 11.0
    nonisolated static let CH = 13.0
    nonisolated static let HELD = (x: 12.0 + 15 + 11.0 / 2, y: 6.0 + 13.0 / 2)
    nonisolated static let SHOULDER = (x: 12.0 + 14, y: 6.0 + 5)
    /// 庆功冷却：同一批任务接连完成不连环鬼畜
    nonisolated static let celebrateCooldown: Double = 4.0
    /// 微风钟摆安全上限（弧度，约 8°）
    nonisolated static let swayMax: Double = 0.14
    /// 松果渲染角度量化步长（弧度）
    nonisolated static let angQuant: Double = 0.04

    /// 挂着摆动的逐行水平错位（像素格），正角度向左摆：
    /// 挂枝两行钉在黑边上不动，只有挂枝下方 1~2 行逐格「弯」过去，松果主体整块平移、轮廓完整不出锯齿
    nonisolated static func coneRowShift(row: Int, angle: Double) -> Int {
        let full = max(-3, min(3, Int((10 * tan(angle)).rounded())))
        if full == 0 || row <= 1 { return 0 }
        let mag = min(abs(full), row - 1)
        return full > 0 ? -mag : mag
    }
    /// 鼠标轻扫 / 松鼠拍打冲量上限（弧度/秒）
    nonisolated static let impulseMax: Double = 3.2
    /// 新待拍板：拍铃后眼巴巴盯多久（秒）
    nonisolated static let decideStareFirst: Double = 7
    /// 周期温和催拍：盯多久（秒）
    nonisolated static let decideStareRepeat: Double = 5

    // MARK: 世界状态
    var G = PinePetGeometry()
    /// 1:1 下每格 = 1.15pt；1.5× = 1.725pt（只影响鼠标速度换算）
    var px: Double = 1.15
    private(set) var app: PinePetApp = .working
    private var celebratePending = false
    private(set) var now: Double = 0
    var sq = PinePetSquirrel()
    var cone = PinePetCone()
    var gift = PinePetGift()
    var fx: [PinePetFx] = []
    private(set) var M = PinePetMode(name: .patrol, ph: .pause, d: PinePetModeData(dur: 3.5))
    private(set) var pose = PinePetPose()
    var T = (px: 0.0, py: 0.0, lx: 12.0 + 11, ly: 6.0, th: 0.0, f: 1.0)
    var ptr = PinePetPointer()
    /// 展开面板（拍板完成前不再催促）
    var panelOpen = false
    /// 显式试演「拍橙铃」：不被展开态的自动停催抑制
    private(set) var patIgnoresPanel = false
    private(set) var placed = false
    private(set) var lastDt: Double = 0
    private(set) var lastCelebrateAt: Double = -1000
    /// 待拍板期间：此时间之前松鼠照常撒欢，到点再回铃铛下温和催一次
    private(set) var decideRestUntil: Double = 0

    // 演示
    private(set) var demoOn = false
    private(set) var demoName: PinePetDemo?
    private var demoT: Double = 0
    private var demoState = PinePetDemoState()
    private var demoScript: ((Double, inout PinePetDemoState) -> PinePetDemoStep?)?
    private(set) var demoCursor: PinePetCursor?

    // 事件出口：驱动真实铃铛晃动 / 气泡弹跳 / 刘海轻震
    var onRingBell: (() -> Void)?
    var onHopBubble: (() -> Void)?
    var onNotchBump: (() -> Void)?

    private var rng: PinePetRandom
    /// 外部注入的单调时钟（毫秒），用于演示光标的速度换算
    var clockMs: () -> Double = { ProcessInfo.processInfo.systemUptime * 1000 }

    init(seed: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) {
        rng = PinePetRandom(seed: seed)
        updateT(pose)
    }

    // MARK: 工具
    private func rnd(_ a: Double, _ b: Double) -> Double { a + rng.next() * (b - a) }
    private func chance(_ p: Double) -> Bool { rng.next() < p }
    private func sign(_ v: Double) -> Double { v < 0 ? -1 : 1 }
    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    func coneHomeX() -> Double { G.cx + Double(pnRound(G.halfW * 0.18)) }
    func sqWX() -> Double { G.cx + sq.x }
    func range() -> (Double, Double) { (G.left - G.cx + 2, G.right - G.cx - 2) }
    /// 冲向真实图标时的可达范围：日常巡逻范围 ∪ 胶囊实体落脚极限
    func reachRange() -> (Double, Double) {
        let (a, b) = range()
        let l = G.reachL >= 0 ? min(a, G.reachL - G.cx) : a
        let r = G.reachR >= 0 ? max(b, G.reachR - G.cx) : b
        return (l, r)
    }
    func stretch() -> Int { pnRound(pnClamp(sq.st, -1, 3)) }

    func L2W(_ x: Double, _ y: Double) -> (Double, Double) {
        let dx = (x - T.lx) * T.f, dy = y - T.ly, c = cos(T.th), s = sin(T.th)
        return (T.px + dx * c - dy * s, T.py + dx * s + dy * c)
    }

    func W2L(_ x: Double, _ y: Double) -> (Double, Double) {
        let dx = x - T.px, dy = y - T.py, c = cos(T.th), s = sin(T.th)
        let ux = dx * c + dy * s, uy = -dx * s + dy * c
        return (T.lx + ux * T.f, T.ly + uy)
    }

    private func updateT(_ P: PinePetPose?) {
        let lp = sq.pivotLeft ? Self.O.x + 8 : Self.LP.x
        T.f = (P?.flip ?? false) ? -1 : 1
        T.lx = lp
        T.ly = Self.LP.y
        T.th = sq.th
        T.px = sqWX() + (lp - Self.LP.x) * T.f
        T.py = G.edge - sq.hide
    }

    private func spawn(_ type: PinePetFxType, _ x: Double, _ y: Double, vx: Double = 0, vy: Double = 0, life: Double = 1, g: Double = 0, delay: Double = 0, col: UInt32? = nil) {
        fx.append(PinePetFx(type: type, x: x, y: y, vx: vx, vy: vy, t: 0, life: life, g: g, delay: delay, col: col))
        if fx.count > 160 { fx.removeFirst(fx.count - 160) }
    }

    private func sweat(_ n: Int = 1) {
        for _ in 0..<n {
            let side: Double = chance(0.5) ? -1 : 1
            let (x, y) = L2W(Self.O.x + 11 + side * 6, Self.O.y + 8)
            spawn(.drop, x, y, vx: side * rnd(12, 26), vy: rnd(-24, -8), life: 0.7, g: 150)
        }
    }

    func setMode(_ name: PinePetModeName, ph: PinePetPhase = .none, d: PinePetModeData = PinePetModeData()) {
        if name != .hide { sq.hide = 0 }
        if name != .slip { sq.pivotLeft = false }
        // 只有拔河能「握住」鼠标：任何其他状态接管时立即松手，杜绝松果粘鼠标
        if name != .tug && ptr.down {
            ptr.down = false
            if cone.mode == .drag || cone.mode == .fly || cone.mode == .held { releaseConeIfHeld(true) }
        }
        M = PinePetMode(name: name, t: 0, ph: ph, pt: 0, d: d)
    }

    private func phase(_ p: PinePetPhase) {
        M.ph = p
        M.pt = 0
    }

    private func baseMode() {
        if app == .idle { return setMode(.doze) }
        if app == .decide && now >= decideRestUntil { return startNag(first: false) }
        if app == .done && celebratePending {
            celebratePending = false
            return startCelebrate()
        }
        var d = PinePetModeData()
        d.dur = rnd(0.8, 1.6)
        setMode(.patrol, ph: .pause, d: d)
    }

    /// 跑到橙铃下催拍：新待拍板连拍 3 下 + 盯约 7 秒；周期温和催拍 2 下 + 盯 5 秒
    private func startNag(first: Bool) {
        var d = PinePetModeData()
        d.maxHits = first ? 3 : 2
        d.dur = first ? Self.decideStareFirst : Self.decideStareRepeat
        setMode(.pat, ph: .dash, d: d)
    }

    /// 又来了新的待拍板：立刻重新完整催一次
    func nudgeDecide() {
        guard app == .decide, !demoOn else { return }
        if [.tug, .slip, .hide, .celebrate].contains(M.name) { decideRestUntil = 0; return }
        decideRestUntil = 0
        releaseConeIfHeld(false)
        startNag(first: true)
    }

    private func startCelebrate() {
        lastCelebrateAt = now
        setMode(.celebrate, ph: .pop)
    }

    private func thSpring(_ dt: Double, _ target: Double, _ k: Double, _ c: Double) {
        sq.om += (-k * (sq.th - target) - c * sq.om) * dt
        sq.th += sq.om * dt
    }

    private func pendulum(_ dt: Double, _ g: Double, _ c: Double, _ eq: Double = 0, _ drive: Double = 0) {
        sq.om += (-g * sin(sq.th - eq) - c * sq.om + drive) * dt
        sq.th += sq.om * dt
    }

    private func stSpring(_ dt: Double, _ target: Double, _ k: Double, _ c: Double) {
        sq.stV += (-k * (sq.st - target) - c * sq.stV) * dt
        sq.st += sq.stV * dt
    }

    @discardableResult
    private func walkTo(_ txIn: Double, _ speed: Double, _ dt: Double, toAnchor: Bool = false) -> Bool {
        let (a, b) = toAnchor ? reachRange() : range()
        let tx = pnClamp(txIn, a, b)
        let d = tx - sq.x
        if abs(d) < 0.6 { sq.moving = 0; return true }
        let v = sign(d) * min(abs(d), speed * dt)
        sq.x += v
        sq.dir = sign(d)
        sq.step += abs(v) / (speed > 50 ? 2.4 : 3.2)
        sq.moving = speed
        return false
    }

    private func reachFrom(_ sx: Double, _ sy: Double, _ tx: Double, _ ty: Double, _ maxL: Double) -> (Double, Double, Bool) {
        let vx = tx - sx, vy = ty - sy
        var l = hypot(vx, vy)
        if l == 0 { l = 1 }
        let m = min(l, maxL)
        return (sx + vx / l * m, sy + vy / l * m, l <= maxL + 1)
    }

    // MARK: 指针（真实鼠标与演示光标共用）
    func coneCenter() -> (Double, Double) {
        switch cone.mode {
        case .hung: return (coneHomeX(), G.edge + Self.CH / 2)
        case .held: return L2W(Self.HELD.x, Self.HELD.y + Double(stretch()))
        default: return (cone.x, cone.y)
        }
    }

    /// 命中容差（像素格）：约 2pt
    private var hitTolerance: Int { max(1, Int((2.0 / max(0.5, px)).rounded(.up))) }

    /// 精确命中松果：只认松果真实不透明像素 + 约 2pt 容差（透明空白处绝不吞点击）
    func hitConeMask(_ x: Double, _ y: Double) -> Bool {
        guard hitCone(x, y) else { return false }
        if cone.mode == .hung {
            // 挂着时松果常年微摆：按与渲染完全相同的「逐行错位」反推回松果自身像素坐标再查 Alpha Mask
            let q = Double(pnRound(cone.ang / Self.angQuant)) * Self.angQuant
            let left = Int(coneHomeX()) - Int(Self.CW / 2), edge = pnRound(G.edge)
            let row = Int((y - Double(edge)).rounded(.down))
            let shift = Self.coneRowShift(row: max(0, min(Int(Self.CH) - 1, row)), angle: q)
            let u = Int((x - Double(left + shift)).rounded(.down))
            return Self.maskHit(PinePetArt.pinecone, u, row, hitTolerance)
        }
        let (cx, cy) = coneCenter()
        let lx = Int((x - (cx - Self.CW / 2)).rounded(.down)), ly = Int((y - (cy - Self.CH / 2)).rounded(.down))
        return Self.maskHit(PinePetArt.pinecone, lx, ly, hitTolerance)
    }

    /// 精确命中松鼠：按当前帧真实不透明像素（含身体拉长）+ 约 2pt 容差
    func hitSquirrelMask(_ x: Double, _ y: Double) -> Bool {
        guard hitSquirrel(x, y) else { return false }
        guard y >= G.edge - 0.5 else { return false }
        let (lx, ly) = W2L(x, y)
        let s = max(0, stretch())
        var row = Int((ly - Self.O.y).rounded(.down))
        let col = Int((lx - Self.O.x).rounded(.down))
        if row >= 2 + s { row -= s } else if row >= 2 { row = 1 }
        let rows = PinePetSpriteBank.buildFrameTableCached[pose.frame] ?? PinePetArt.baseFrames["SQ_LOOK_CENTER"]!
        return Self.maskHit(rows, col, row, hitTolerance)
    }

    nonisolated static func maskHit(_ rows: [String], _ c: Int, _ r: Int, _ tol: Int) -> Bool {
        let h = rows.count, w = rows.first?.count ?? 0
        guard h > 0, w > 0 else { return false }
        for rr in (r - tol)...(r + tol) where rr >= 0 && rr < h {
            let line = Array(rows[rr])
            for cc in (c - tol)...(c + tol) where cc >= 0 && cc < w {
                if line[cc] != "." { return true }
            }
        }
        return false
    }

    func hitCone(_ x: Double, _ y: Double) -> Bool {
        let (cx, cy) = coneCenter()
        return abs(x - cx) <= 6.5 && abs(y - cy) <= 7.5 && sq.hide < 4
    }

    func hitSquirrel(_ x: Double, _ y: Double) -> Bool {
        if sq.hide > 8 { return false }
        let (hx, hy) = L2W(Self.O.x + 10, Self.O.y + 7)
        return abs(x - hx) <= 10 && abs(y - hy) <= 9
    }

    func inChaseZone() -> Bool {
        ptr.inside && ptr.y > G.edge + 2 && ptr.y < G.edge + 52 && ptr.x > G.left - 16 && ptr.x < G.right + 16
    }

    func onMove(_ x: Double, _ y: Double, _ t: Double) {
        ptr.x = x
        ptr.y = y
        ptr.inside = true
        ptr.hist.append((x * px, y * px, t))
        while ptr.hist.count > 2, t - ptr.hist[0].2 > 70 { ptr.hist.removeFirst() }
        let h0 = ptr.hist[0], dtm = max(8, t - h0.2)
        ptr.vx = (x * px - h0.0) / dtm
        ptr.vy = (y * px - h0.1) / dtm
        ptr.speed = hypot(ptr.vx, ptr.vy)
        brushCone()
        checkScare()
    }

    /// 鼠标不按键从松果附近划过：按横向速度给松果一记切向冲量，弹性荡起再阻尼回稳
    /// （只用全局移动监听感知速度，不改变空白区点击穿透）
    private func brushCone() {
        guard !ptr.down, cone.mode == .hung, now >= cone.brushReadyAt else { return }
        let (cx, cy) = coneCenter()
        guard abs(ptr.x - cx) < 10, abs(ptr.y - cy) < Self.CH / 2 + 6 else { return }
        guard abs(ptr.vx) > 0.18 else { return }
        let kick = pnClamp(ptr.vx * 9, -Self.impulseMax, Self.impulseMax)
        cone.angV = pnClamp(cone.angV + kick, -Self.impulseMax * 1.4, Self.impulseMax * 1.4)
        cone.brushReadyAt = now + 0.35
        let n = abs(kick) > 1.6 ? 2 : 1
        for _ in 0..<n {
            spawn(.crumb, cx + rnd(-3, 3), cy + rnd(2, 6), vx: rnd(-14, 14) + kick * 3, vy: rnd(-8, 4), life: 0.7, g: 150,
                  col: chance(0.5) ? 0xDF9E5B : 0x8F5023)
        }
        sq.lookConeUntil = now + 1.4
    }

    func onLeave() {
        if !ptr.down { ptr.inside = false }
    }

    @discardableResult
    func onDown(_ x: Double, _ y: Double) -> Bool {
        if !hitCone(x, y) { return false }
        let (cx, cy) = coneCenter()
        ptr.down = true
        ptr.grabDX = x - cx
        ptr.grabDY = y - cy
        ptr.x = x
        ptr.y = y
        startTug()
        return true
    }

    func onUp() {
        if !ptr.down { return }
        ptr.down = false
        if M.name == .tug { releaseTug() }
    }

    private func checkScare() {
        if ptr.down || ptr.speed < 1.25 { return }
        if [.tug, .slip, .celebrate].contains(M.name) { return }
        if M.name == .hide && (M.ph == .zip || M.ph == .hidden) { M.d.extra = 0.6; return }
        let (hx, hy) = sq.hide > 6 ? (sqWX(), G.edge + 4) : L2W(Self.O.x + 12, Self.O.y + 10)
        let dx = hx - ptr.x, dy = hy - ptr.y, dist = hypot(dx, dy)
        if dist > 92 / px || dist < 1 { return }
        let cosA = (dx * ptr.vx + dy * ptr.vy) / (dist * ptr.speed + 1e-6)
        if cosA > 0.55 { triggerHide() }
    }

    // MARK: 触发器
    private func releaseConeIfHeld(_ bounce: Bool) {
        if cone.mode == .held {
            let (x, y) = coneCenter()
            cone.x = x
            cone.y = y
        }
        if cone.mode == .held || cone.mode == .drag || cone.mode == .fly {
            cone.vx = rnd(-20, 20)
            cone.vy = bounce ? -30 : 0
            cone.mode = .return
            cone.retT = 0
        }
    }

    func triggerHide() {
        if M.name == .hide && M.ph == .peek { phase(.zip); return }
        releaseConeIfHeld(true)
        setMode(.hide, ph: .alarm)
        let (x, y) = L2W(Self.O.x - 1, Self.O.y + 9)
        spawn(.excl, x, y, life: 0.55)
    }

    func triggerSlip() {
        if [.slip, .tug, .hide].contains(M.name) { return }
        releaseConeIfHeld(true)
        setMode(.slip, ph: .fall)
        sq.pivotLeft = true
        sq.om = 7.5
        sweat(2)
    }

    private func startTug() {
        let (cx, cy) = coneCenter()
        var d = PinePetModeData()
        d.gx = cx
        d.yank = 0
        setMode(.tug, ph: cone.mode == .held ? .pull : .lunge, d: d)
        cone.x = cx
        cone.y = cy
        cone.vx = 0
        cone.vy = 0
        cone.mode = .drag
    }

    private func heldRest() -> (Double, Double) { L2W(Self.HELD.x, Self.HELD.y + Double(stretch())) }

    private func releaseTug() {
        if M.ph == .stolen {
            phase(.fly)
            M.d.p0 = (cone.x, cone.y)
            M.d.flyT = 0.62
        } else {
            let r = heldRest()
            M.d.snap = (cone.x - r.0, cone.y - r.1)
            cone.mode = .held
            phase(.won)
        }
    }

    private func ringBell() {
        onRingBell?()
        guard G.bellAnchored else { return }
        spawn(.ring, G.bellX, G.bellY, life: 0.55)
        spawn(.ring, G.bellX, G.bellY, life: 0.55, delay: 0.12)
    }

    func hopBubble() {
        onHopBubble?()
        guard G.bubAnchored else { return }
        spawn(.ring, G.bubX, G.bubY, life: 0.55, col: 0x8CF5A8)
        spawn(.ring, G.bubX, G.bubY, life: 0.55, delay: 0.12, col: 0x8CF5A8)
    }

    private func burst(_ n: Int, onlyGlint: Bool = false) {
        let cx = G.bubX, cy = G.edge + 7
        if !onlyGlint {
            for i in 0..<n {
                let side: Double = (i % 2 == 1 ? -1 : 1) * (chance(0.5) ? 1 : -1)
                spawn(.mstar, cx + side * rnd(7, 10), cy + rnd(-3, 3), vx: side * rnd(10, 18), vy: rnd(-14, -6), life: 0.9, g: 20)
            }
        }
        for _ in 0..<3 {
            spawn(.glint, cx + rnd(-9, 9), cy + rnd(-4, 7), vx: rnd(-6, 6), vy: rnd(-6, 2), life: rnd(0.45, 0.7))
        }
    }

    // MARK: 状态与防呆硬防线

    /// 业务状态切换（与原型 setApp 一致）；拔河中被打断会立即松手让松果飞回
    func setApp(_ a: PinePetApp) {
        // 真实业务接管：任何进行中的试演立即干净收尾，绝不卡住虚拟光标
        if demoOn { cancelDemo() }
        patIgnoresPanel = false
        let prev = app
        app = a
        celebratePending = a == .done
        if M.name == .tug {
            ptr.down = false
            releaseConeIfHeld(true)
        } else if [.hide, .slip].contains(M.name) {
            return
        }
        releaseConeIfHeld(false)
        switch a {
        case .decide:
            decideRestUntil = 0
            startNag(first: true)
        case .done:
            celebratePending = false
            startCelebrate()
        case .idle:
            setMode(.doze)
        case .working:
            if prev != a || M.name == .doze {
                var d = PinePetModeData()
                d.dur = 0.8
                setMode(.patrol, ph: .pause, d: d)
            }
        }
    }

    /// 庆功去抖：冷却期内的再次完成只记账不重演，避免同批完成连环鬼畜
    @discardableResult
    func requestCelebrate() -> Bool {
        if M.name == .celebrate { return false }
        if now - lastCelebrateAt < Self.celebrateCooldown { return false }
        setApp(.done)
        return true
    }

    /// 仅在松鼠冲向橙铃并连续拍铃的那 ~3 秒高潮动作期间为真；
    /// 眼巴巴盯或已退回巡逻撒欢时为假，避免常驻待办永久卡死「待你回复 / 已完成」摘果庆功
    var isActivelyPattingBell: Bool {
        M.name == .pat && (M.ph == .dash || M.ph == .hits || M.ph == .back)
    }

    /// 业务完成态结束后静默回到常态（不打断当前小动作；常驻待办仍在时保持休息节律，不立刻重拍 3 下）
    func settleAppSilently(_ a: PinePetApp) {
        guard app != a else { return }
        if app == .done && (a == .working || a == .decide) {
            app = a
            celebratePending = false
            if a == .decide {
                decideRestUntil = max(decideRestUntil, now + rnd(35, 45))
            }
            return
        }
        setApp(a)
    }

    /// 统一中断：拖拽中失焦 / 切应用 / 切屏 / 鼠标移出 / 面板展开收起 / 轻通知
    /// 立即结束拖拽，松果自然飞回黑边，绝不粘鼠标或悬空
    func interrupt() {
        if demoOn { stopDemo() }
        let wasDown = ptr.down
        ptr.down = false
        if M.name == .tug {
            if wasDown { releaseTug() }
            releaseConeIfHeld(true)
            baseMode()
        }
        if cone.mode == .drag || cone.mode == .fly {
            cone.mode = .return
            cone.retT = 0
        }
        ptr.inside = false
        ptr.zoneT = 0
    }

    /// 硬复位（关闭挂件 / 休眠 / 换屏）：松果立即挂稳、奖励松果清零、松鼠从树洞出来、双脚抓稳
    func hardSettle() {
        if demoOn { stopDemo() }
        ptr = PinePetPointer()
        cone = PinePetCone()
        cone.x = coneHomeX()
        cone.y = G.edge + Self.CH / 2
        gift = PinePetGift()
        sq.hide = 0
        sq.pivotLeft = false
        sq.th = 0
        sq.om = 0
        sq.st = 0
        sq.stV = 0
        sq.moving = 0
        sq.running = false
        fx.removeAll()
        clampIntoRange()
        celebratePending = false
        if app == .done { app = .working }
        baseMode()
        updateT(nil)
    }

    /// 胶囊尺寸变化（换屏 / 分辨率 / 展开收起）后把松鼠钳回当前有效范围
    func clampIntoRange() {
        let (a, b) = range()
        if a <= b {
            sq.x = pnClamp(sq.x, a, b)
        } else {
            sq.x = (a + b) / 2
        }
        if !sq.x.isFinite { sq.x = 0 }
    }

    // MARK: 姿势
    private func newPose() -> PinePetPose {
        var p = PinePetPose()
        p.puff = min(2, pnRound(sq.cheek))
        return p
    }

    private func walkPose(_ P: inout PinePetPose) {
        if sq.moving == 0 { return }
        let s = Int(sq.step.rounded(.down))
        P.frame = (s % 2 != 0) ? "SQ_CRAWL_B" : "SQ_CRAWL_A"
        P.flip = sq.dir < 0
        P.jy = sq.running ? Double(s % 2) : 0
    }

    private func idleLife(_ P: inout PinePetPose) {
        if now > sq.blinkAt {
            sq.blinkUntil = now + 0.12
            sq.blinkAt = now + rnd(2.2, 4.4)
        }
        if now < sq.blinkUntil, ["SQ_LOOK_CENTER", "SQ_LOOK_LEFT", "SQ_LOOK_RIGHT", "SQ_CRAWL_A", "SQ_CRAWL_B"].contains(P.frame) {
            P.frame = "SQ_BLINK"
        }
    }

    private func lookAt(_ wx: Double) -> String {
        let d = wx - sqWX()
        return d < -8 ? "SQ_LOOK_LEFT" : d > 8 ? "SQ_LOOK_RIGHT" : "SQ_LOOK_CENTER"
    }

    @inline(__always) private func flo(_ v: Double) -> Int { Int(v.rounded(.down)) }

    // MARK: 各模式
    private func modePatrol(_ dt: Double, _ P: inout PinePetPose) {
        // 待拍板仍未处理且休息期已过：回橙铃下温和催一次
        if app == .decide && now >= decideRestUntil && M.ph != .reach && !demoOn {
            return startNag(first: false)
        }
        if M.ph == .reach { return patrolBat(dt, &P) }
        thSpring(dt, sq.running ? -sq.dir * 0.1 : 0, 70, 11)
        stSpring(dt, 0, 160, 16)
        if cone.mode == .held { releaseConeIfHeld(false) }
        sq.running = false
        if sq.cheek > 0.05 {
            sq.cheek = max(0, sq.cheek - dt * 0.45)
            P.tooth = flo(now * 6) % 2 == 1
        }
        if M.ph == .pause {
            let g = flo(M.pt / 0.9) % 5
            if M.d.look && M.pt > 0.5 {
                P.frame = g == 1 ? "SQ_LOOK_LEFT" : g == 3 ? "SQ_LOOK_RIGHT" : "SQ_LOOK_CENTER"
            } else if ptr.inside && ptr.y < G.edge + 80 {
                P.frame = lookAt(ptr.x)
            }
            if now < sq.lookConeUntil { P.frame = lookAt(coneHomeX()) }
            if M.pt > (M.d.dur ?? 1.2) {
                let (a, b) = range()
                let playful = app == .working || app == .decide
                if playful && cone.mode == .hung && sq.sinceEat > 12 && chance(0.3) {
                    return setMode(.eat, ph: .go)
                }
                // 路过松果附近：凑过去伸小爪拍一下，把松果拍得荡秋千
                let nearCone = abs((coneHomeX() - G.cx) - sq.x) < 34
                if playful && cone.mode == .hung && sq.sinceBat > 6 && chance(nearCone ? 0.55 : 0.25) {
                    var d = PinePetModeData()
                    d.tx = pnClamp(batSpot(), a, b)
                    return setMode(.patrol, ph: .reach, d: d)
                }
                var tx = rnd(a, b)
                if abs(tx - sq.x) < 14 { tx = sq.x + (tx > sq.x ? 18 : -18) }
                phase(.walk)
                M.d.tx = pnClamp(tx, a, b)
                M.d.from = sq.x
                M.d.slipAt = (sq.sinceSlip > 12 && chance(0.3)) ? rnd(0.35, 0.7) : -1
            }
        } else if M.ph == .walk {
            let arrived = walkTo(M.d.tx, 18, dt)
            let prog = abs(sq.x - M.d.from) / max(1, abs(M.d.tx - M.d.from))
            if M.d.slipAt > 0 && prog > M.d.slipAt { return triggerSlip() }
            walkPose(&P)
            if arrived {
                phase(.pause)
                M.d.dur = rnd(1.4, 3.2)
                M.d.look = chance(0.6)
            }
        }
        idleLife(&P)
    }

    /// 拍松果站位：松鼠右手刚好够到松果左侧
    private func batSpot() -> Double {
        coneHomeX() - G.cx - (15 + Self.CW / 2 - 11) - 3
    }

    private func patrolBat(_ dt: Double, _ P: inout PinePetPose) {
        stSpring(dt, 0, 160, 16)
        if !M.d.ex {
            thSpring(dt, 0, 70, 11)
            sq.running = false
            if walkTo(M.d.tx, 24, dt) { M.d.ex = true; M.d.reachT = 0; M.d.hit = false }
            walkPose(&P)
            idleLife(&P)
            return
        }
        M.d.reachT += dt
        let t = M.d.reachT
        thSpring(dt, t < 0.28 ? -0.35 : 0, 180, 12)
        let (cx, cy) = coneCenter()
        if t < 0.5 {
            let SH = Self.SHOULDER
            let (lx, ly) = W2L(cx - 3, cy)
            let ext = min(1, t / 0.22)
            let a = reachFrom(SH.x, SH.y, SH.x + (lx - SH.x) * ext, SH.y + (ly - SH.y) * ext, 12)
            P.arms = [(a.0, a.1)]
            P.frame = "EFFORT"
        } else {
            P.frame = lookAt(cx)
        }
        if !M.d.hit && t > 0.22 {
            M.d.hit = true
            let dirSign: Double = chance(0.5) ? 1 : -1
            cone.angV = pnClamp(cone.angV + dirSign * rnd(2.0, 3.0), -Self.impulseMax * 1.4, Self.impulseMax * 1.4)
            spawn(.speck, cx - 4, cy, vx: rnd(-10, 4), vy: rnd(-12, -4), life: 0.4, g: 60)
            sq.lookConeUntil = now + 1.6
        }
        if t > 1.1 {
            sq.sinceBat = 0
            if sq.sinceSlip > 10 && chance(0.15) { return triggerSlip() }
            var d = PinePetModeData()
            d.dur = rnd(0.8, 1.8)
            setMode(.patrol, ph: .pause, d: d)
        }
        idleLife(&P)
    }

    private func modeEat(_ dt: Double, _ P: inout PinePetPose) {
        thSpring(dt, 0, 70, 11)
        stSpring(dt, 0, 160, 16)
        let spot = coneHomeX() - G.cx - (15 + Self.CW / 2 - 11)
        if M.ph == .go {
            sq.running = false
            if walkTo(spot, 26, dt) { phase(.grab) }
            walkPose(&P)
            idleLife(&P)
            return
        }
        let (a, b) = range()
        sq.x = lerp(sq.x, pnClamp(spot, a, b), 0.2)
        P.frame = "SQ_GUARD"
        if M.ph == .grab {
            P.frame = "SQ_LOOK_LEFT"
            if M.pt > 0.35 { phase(.munch); M.d.crumb = 0 }
            return
        }
        let t = M.pt, dur = M.d.short ? 1.8 : 4.8
        let sneaky = !M.d.short && ((t > 1.6 && t < 2.3) || (t > 3.4 && t < 3.9))
        if sneaky {
            let s = t > 3.4 ? t - 3.4 : t - 1.6
            P.frame = s < 0.25 ? "SQ_LOOK_LEFT" : s < 0.5 ? "SQ_LOOK_CENTER" : "SQ_LOOK_LEFT"
        } else {
            let rate = t > 2.3 ? 0.085 : 0.12, f = flo(t / rate) % 2
            P.tooth = f == 1
            P.jy = Double(f)
            sq.cheek = min(2, sq.cheek + dt * 0.5)
            if f != M.d.lf {
                M.d.lf = f
                if f == 1 { cone.angV += 0.5 }
            }
            M.d.crumb -= dt
            if M.d.crumb <= 0 {
                M.d.crumb = rnd(0.09, 0.2)
                spawn(.crumb, coneHomeX() + rnd(-3, 2), G.edge + rnd(3, 7), vx: rnd(-18, 18), vy: rnd(-10, 6), life: 0.9, g: 160,
                      col: chance(0.5) ? 0xDF9E5B : 0x8F5023)
            }
        }
        P.puff = min(2, pnRound(sq.cheek))
        if t > dur {
            sq.sinceEat = 0
            baseMode()
        }
        idleLife(&P)
    }

    private func modeHide(_ dt: Double, _ P: inout PinePetPose) {
        let H = 16.0
        stSpring(dt, 0, 160, 16)
        thSpring(dt, 0, 90, 12)
        P.frame = "SQ_ALERT"
        P.tailPuff = true
        switch M.ph {
        case .alarm:
            P.jx = flo(M.pt * 40) % 2 != 0 ? 1 : -1
            if M.pt > 0.16 { phase(.zip) }
        case .zip:
            sq.hide = min(H, sq.hide + dt * 220)
            if sq.hide >= H {
                phase(.hidden)
                onNotchBump?()
                for _ in 0..<3 {
                    spawn(.speck, sqWX() + rnd(-6, 6), G.edge + rnd(0, 2), vx: rnd(-10, 10), vy: rnd(10, 30), life: 0.4)
                }
            }
        case .hidden:
            sq.hide = H
            if M.pt > 0.5 + M.d.extra { M.d.extra = 0; phase(.peek) }
        case .peek:
            let t = M.pt, target = t < 0.7 ? H - 3 : H - 7
            sq.hide = max(target, sq.hide - dt * 12)
            let g = t - 0.9
            P.frame = g < 0 ? "SQ_LOOK_CENTER" : g < 0.45 ? "SQ_LOOK_LEFT" : g < 0.9 ? "SQ_LOOK_RIGHT" : g < 1.0 ? "SQ_BLINK" : g < 1.4 ? "SQ_LOOK_LEFT" : "SQ_LOOK_CENTER"
            P.tailPuff = false
            if t > 2.9 { phase(.emerge) }
        case .emerge:
            sq.hide = max(0, sq.hide - dt * 9)
            P.frame = flo(M.pt / 0.45) % 2 != 0 ? "SQ_LOOK_RIGHT" : "SQ_LOOK_LEFT"
            P.tailPuff = false
            if sq.hide <= 0 { sq.hide = 0; baseMode() }
        default:
            phase(.alarm)
        }
    }

    private func modeSlip(_ dt: Double, _ P: inout PinePetPose) {
        let O = Self.O
        switch M.ph {
        case .fall:
            pendulum(dt, 46, 1.1, 0.3)
            P.frame = "SLIP"
            P.dangle = true
            P.tailPuff = true
            let f = flo(M.pt / 0.07) % 3
            let a1 = [(O.x + 20, O.y + 2), (O.x + 19, O.y + 8), (O.x + 21, O.y + 5)][f]
            let a2 = [(O.x + 18, O.y + 10), (O.x + 21, O.y + 4), (O.x + 17, O.y + 9)][f]
            P.arms = [a1, a2]
            P.jx = f == 1 ? 1 : 0
            if M.pt > 0.32 && !M.d.s2 { M.d.s2 = true; sweat(2) }
            if M.pt > 0.92 { phase(.heave) }
        case .heave:
            thSpring(dt, 0, 180, 20)
            stSpring(dt, -1, 220, 18)
            P.frame = "EFFORT"
            P.dangle = sq.pivotLeft
            if abs(sq.th) < 0.07 && M.pt > 0.18 && sq.pivotLeft {
                sq.pivotLeft = false
                sq.th = 0
                sq.om = 0
            }
            if M.pt > 0.38 && !sq.pivotLeft { phase(.relief) }
            // 兜底：无论如何 1.6 秒内双脚抓稳，杜绝单脚悬挂卡死
            if M.pt > 1.6 { sq.pivotLeft = false; sq.th = 0; sq.om = 0; phase(.relief) }
        case .relief:
            thSpring(dt, 0, 90, 12)
            stSpring(dt, 0, 120, 10)
            P.frame = "SQ_BLINK"
            let pat = Double(flo(M.pt / 0.14) % 2)
            if M.pt < 0.75 { P.arms = [(O.x + 14 + pat, O.y + 4)] }
            if M.pt > 0.12 && !M.d.puffed {
                M.d.puffed = true
                let (x, y) = L2W(O.x + 17, O.y + 11)
                spawn(.puff, x, y, vx: 16, vy: 8, life: 0.5)
            }
            if M.pt > 1.1 { sq.sinceSlip = 0; baseMode() }
        default:
            phase(.fall)
        }
    }

    private func modeTug(_ dt: Double, _ P: inout PinePetPose) {
        let O = Self.O, SH = Self.SHOULDER
        let rest = heldRest()
        // 拖拽目标硬钳制在可见画布内（松果中心距边留足半个松果），拖到画布外也看得见
        let tx = pnClamp(ptr.x - ptr.grabDX, Self.CW / 2 + 1, max(Self.CW, G.bw - Self.CW / 2 - 1))
        let ty = pnClamp(ptr.y - ptr.grabDY, G.edge + 2, max(G.edge + 3, G.bh - Self.CH / 2 - 2))
        P.tailPuff = true
        func follow(_ gx: Double, _ gy: Double, _ k: Double) {
            cone.vx += ((gx - cone.x) * k - cone.vx * 2 * k.squareRoot()) * dt
            cone.vy += ((gy - cone.y) * k - cone.vy * 2 * k.squareRoot()) * dt
            cone.x += cone.vx * dt
            cone.y += cone.vy * dt
        }
        func reachCone(_ len: Double) -> [(Double, Double)] {
            let (lx, ly) = W2L(cone.x - 3, cone.y)
            let s = Double(stretch())
            let a = reachFrom(SH.x, SH.y + s, lx, ly - 2, len)
            let b = reachFrom(SH.x, SH.y + 3 + s, lx, ly + 2, len)
            return [(a.0, a.1), (b.0, b.1)]
        }
        switch M.ph {
        case .lunge:
            follow(tx, ty, 400)
            sq.running = true
            walkPose(&P)
            P.frame = "SQ_ALERT"
            P.flip = false
            let arrived = walkTo(M.d.gx - G.cx - (Self.HELD.x - Self.LP.x), 150, dt)
            thSpring(dt, 0, 120, 14)
            if arrived || M.pt > 0.45 {
                sq.running = false
                sq.moving = 0
                phase(.pull)
            }
        case .pull:
            let dx = tx - rest.0, dy = ty - rest.1, dist = hypot(dx, dy)
            M.d.yank -= dt
            var give = 0.6
            if M.d.yank < 0 && dist > 6 { M.d.yank = rnd(0.6, 1.0); M.d.yankT = 0.12 }
            if M.d.yankT > 0 { M.d.yankT -= dt; give = 0.38 }
            follow(rest.0 + dx * give, rest.1 + dy * give, 500)
            let want = atan2(-(cone.x - T.px - 4), max(4, cone.y - T.py)) * 0.7
            thSpring(dt, pnClamp(want, -1, 1), 140, 13)
            stSpring(dt, pnClamp(dist * 0.12, 0, 3), 260, 18)
            P.frame = "EFFORT"
            P.puff = max(P.puff, 1)
            if dist > 7 { P.jx = flo(now * 30) % 2 != 0 ? 1 : 0 }
            M.d.sw -= dt
            if M.d.sw <= 0 && dist > 4 { M.d.sw = pnClamp(0.5 - dist * 0.01, 0.16, 0.5); sweat(1) }
            P.arms = reachCone(14)
            if dist > 27 {
                phase(.stolen)
                sq.stV = -50
                sq.om += sign(dx) * 6
                spawn(.spark, cone.x - 4, cone.y, life: 0.2)
            }
        case .stolen:
            follow(tx, ty, 600)
            stSpring(dt, 0, 260, 5)
            let t = M.pt
            if t < 0.5 {
                thSpring(dt, 0, 110, 3.5)
                P.frame = "SQ_ALERT"
                P.arms = [(O.x + 19, O.y + 1), (O.x + 20, O.y + 9)]
            } else {
                thSpring(dt, sq.moving != 0 ? -sq.dir * 0.12 : 0, 90, 12)
                if !M.d.q {
                    M.d.q = true
                    let (x, y) = L2W(O.x - 2, O.y + 6)
                    spawn(.qmark, x, y, life: 1.1)
                }
                P.frame = "SAD"
                P.tailPuff = false
                P.flip = cone.x < sqWX() - 3
                if t < 1.0 {
                    P.arms = [(O.x + 19, O.y + 1), (O.x + 20, O.y + 9)]
                } else {
                    let lookX = cone.x - sqWX() - (P.flip ? -6 : 6)
                    sq.running = abs(lookX) > 10
                    walkTo(sq.x + lookX, sq.running ? 70 : 34, dt)
                    walkPose(&P)
                    if sq.moving == 0 {
                        P.frame = "SQ_GUARD"
                        let (lx, ly) = W2L(cone.x, cone.y)
                        let hop = Double(flo(t / 0.32) % 2)
                        let a = reachFrom(SH.x, SH.y + hop, lx, ly, 10)
                        P.arms = [(a.0, a.1)]
                        stSpring(dt, hop != 0 ? 2 : 0, 300, 20)
                    }
                }
            }
        case .fly:
            let u = pnClamp(M.pt / M.d.flyT, 0, 1)
            let (x0, y0) = M.d.p0
            cone.x = lerp(x0, rest.0, u)
            cone.y = lerp(y0, rest.1, u) - 22 * 4 * u * (1 - u)
            P.frame = "SQ_ALERT"
            let want = atan2(-(cone.x - T.px), max(6, cone.y - T.py)) * 0.45
            thSpring(dt, want, 120, 12)
            stSpring(dt, u > 0.65 ? 3 : 0, 260, 16)
            P.arms = reachCone(13)
            if u >= 1 {
                cone.mode = .held
                phase(.caught)
                sq.stV = 30
            }
        case .caught, .won:
            cone.mode = .held
            P.hold = true
            thSpring(dt, 0, 90, 9)
            stSpring(dt, 0, 200, 9)
            P.frame = "HUG"
            if M.pt < 1.0 { P.jx = flo(M.pt * 9) % 2 != 0 ? 1 : -1 }
            if let snap = M.d.snap {
                let k = exp(-M.pt * 7) * cos(M.pt * 26)
                P.snapOff = (snap.0 * k, snap.1 * k)
            }
            if M.pt > 0.2 && !M.d.hrt {
                M.d.hrt = true
                let (x, y) = L2W(O.x + 3, O.y + 12)
                spawn(.heart, x, y, vy: -8, life: 1.0)
            }
            if M.pt > 1.0 && M.pt < 2.2 {
                let f = flo(M.pt / 0.11) % 2
                P.tooth = f == 1
                sq.cheek = min(2, sq.cheek + dt * 0.8)
                P.puff = pnRound(sq.cheek)
            }
            if M.pt > 2.2 {
                releaseConeIfHeld(false)
                baseMode()
            }
        default:
            phase(.lunge)
        }
    }

    private func modeChase(_ dt: Double, _ P: inout PinePetPose) {
        let O = Self.O, SH = Self.SHOULDER
        stSpring(dt, 0, 200, 16)
        if !inChaseZone() || app == .idle { M.d.out += dt } else { M.d.out = 0 }
        if M.d.out > 1.0 {
            sq.running = false
            return baseMode()
        }
        P.frame = "SQ_ALERT"
        let left = ptr.x < sqWX() - 2
        let tx = ptr.x - G.cx + (left ? 6 : -6)
        let dx = tx - sq.x
        if abs(dx) > 2.5 && M.ph != .pout {
            sq.running = abs(dx) > 8
            walkTo(tx, sq.running ? 75 : 30, dt)
            walkPose(&P)
            thSpring(dt, sq.running ? -sq.dir * 0.14 : 0, 90, 11)
            M.d.reachT = 0
            return
        }
        sq.moving = 0
        sq.running = false
        P.flip = left
        let lean = atan2(-(ptr.x - T.px), max(6, ptr.y - T.py)) * 0.3
        thSpring(dt, pnClamp(lean, -0.35, 0.35), 100, 12)
        if M.ph == .pout {
            P.frame = "SAD"
            P.tailPuff = flo(M.pt * 10) % 2 == 0 && M.pt < 0.8
            P.jx = P.tailPuff ? -1 : 0
            if M.pt > 0.9 { phase(.reach) }
            return
        }
        if M.ph != .reach { phase(.reach) }
        M.d.reachT += dt
        let (lx, ly) = W2L(ptr.x, ptr.y)
        let bat = Double(flo(M.pt / 0.12) % 2) * 2
        let a = reachFrom(SH.x, SH.y, lx, ly, 11)
        P.frame = "SQ_GUARD"
        if a.2 {
            let b = reachFrom(SH.x, SH.y, lx, ly, 11 - bat)
            P.arms = [(b.0, b.1)]
            P.frame = "HUG"
            if M.d.hrtT == nil || now - (M.d.hrtT ?? 0) > 1.6 {
                M.d.hrtT = now
                let (x, y) = L2W(O.x + 2, O.y + 11)
                spawn(.heart, x, y, vy: -8, life: 0.9)
            }
        } else {
            P.arms = [(a.0, a.1)]
            stSpring(dt, 2, 220, 14)
            if M.d.reachT > 1.0 { phase(.pout); M.d.reachT = 0 }
        }
    }

    private func modePat(_ dt: Double, _ P: inout PinePetPose) {
        let SH = Self.SHOULDER
        stSpring(dt, 0, 200, 16)
        let target = G.bellX - G.cx - 9
        // 展开面板即视为「已经在看了」：立刻停止催促
        let open = panelOpen && !patIgnoresPanel
        // 顶栏此刻没有真实橙铃（横幅 / 卡片展开、图标未上报）：绝不对着空气拍，原地抬头等
        if (open || !G.bellAnchored) && (M.ph == .hits || M.ph == .dash) { phase(.stare) }
        switch M.ph {
        case .dash:
            sq.running = true
            let arrived = walkTo(target, 95, dt, toAnchor: true)
            walkPose(&P)
            thSpring(dt, -sq.dir * 0.16, 90, 11)
            if M.pt < 0.2 { P.frame = "SQ_ALERT" }
            if arrived {
                sq.running = false
                phase(.hits)
                M.d.maxHits = M.d.maxHits ?? 3
                M.d.lastIdx = -1
            }
        case .hits:
            let cyc = 0.36, ct = M.pt.truncatingRemainder(dividingBy: cyc), idx = flo(M.pt / cyc)
            if idx >= (M.d.maxHits ?? 3) { phase(.back); return }
            thSpring(dt, ct < cyc * 0.5 ? -0.95 : -0.3, 260, 13)
            if idx != M.d.lastIdx { M.d.lastIdx = idx; M.d.hit = false }
            if !M.d.hit && ct > cyc * 0.42 {
                M.d.hit = true
                ringBell()
                spawn(.spark, G.bellX, G.edge + 1, life: 0.16)
            }
            P.frame = "EFFORT"
            let (lx, ly) = W2L(G.bellX, G.edge)
            let a = reachFrom(SH.x, SH.y, lx, ly, 11), b = reachFrom(SH.x - 1, SH.y + 2, lx + 1, ly, 11)
            P.arms = [(a.0, a.1), (b.0, b.1)]
        case .back:
            thSpring(dt, 0, 70, 5)
            if M.pt > 0.7 { phase(.stare) }
        case .stare:
            thSpring(dt, 0, 70, 9)
            P.frame = open ? "HAPPY" : "SQ_ALERT"
            P.tear = !open
            P.jy = Double(flo(M.pt / 0.3) % 2)
            // 盯约 6~8 秒（周期催拍 5 秒）没人处理：轻叹一口气，回去正常撒欢，35~45 秒后再温和催一次
            // 显式试演「拍橙铃」不受影响，由试演脚本收尾
            if !patIgnoresPanel && M.pt > (M.d.dur ?? Self.decideStareFirst) {
                spawn(.puff, sqWX() + sq.dir * 3, G.edge + 8, vx: sq.dir * 6, vy: 4, life: 0.6)
                decideRestUntil = now + rnd(35, 45)
                var d = PinePetModeData()
                d.dur = rnd(0.6, 1.2)
                d.look = true
                setMode(.patrol, ph: .pause, d: d)
                return
            }
            if open { idleLife(&P) }
        default:
            phase(.dash)
        }
    }

    private func modeCelebrate(_ dt: Double, _ P: inout PinePetPose) {
        let O = Self.O
        thSpring(dt, 0, 120, 14)
        stSpring(dt, 0, 200, 16)
        if cone.mode == .held { releaseConeIfHeld(false) }
        let spot = G.bubX - G.cx - (15 + Self.CW / 2 - 11)
        if M.ph == .pop {
            if !M.d.popped {
                M.d.popped = true
                hopBubble()
                gift = PinePetGift(on: true, x: G.bubX, held: false, slide: 0, bites: 0, landed: false)
            }
            P.frame = "SQ_ALERT"
            P.jy = (M.pt > 0.08 && M.pt < 0.26) ? -1 : 0
            if M.pt > 0.25 && !M.d.ex {
                M.d.ex = true
                let (x, y) = L2W(O.x - 1, O.y + 9)
                spawn(.excl, x, y, life: 0.5)
            }
            if M.pt > 0.55 { phase(.dash) }
            return
        }
        if M.ph == .dash {
            gift.x = G.bubX
            sq.running = true
            let arrived = walkTo(spot, 85, dt, toAnchor: true)
            walkPose(&P)
            if sq.moving == 0 { P.frame = "SQ_ALERT" }
            if arrived && gift.slide >= 1 {
                sq.running = false
                phase(.grab)
            }
            // 兜底：气泡位置异常也不会无限奔跑
            if M.pt > 3.0 { sq.running = false; gift.slide = 1; phase(.grab) }
            return
        }
        let (a, b) = reachRange()
        sq.x = lerp(sq.x, pnClamp(spot, a, b), 0.25)
        gift.x = G.bubX
        if M.ph == .grab {
            P.frame = "SQ_GUARD"
            if M.pt > 0.28 && !gift.held {
                gift.held = true
                hopBubble()
                burst(2)
            }
            if gift.held { P.giftHeld = true }
            if M.pt > 0.45 { phase(.hug) }
            return
        }
        P.giftHeld = gift.on && gift.held
        switch M.ph {
        case .hug:
            P.frame = "HUG"
            P.jx = flo(M.pt / 0.12) % 2 != 0 ? 1 : -1
            P.tailPuff = flo(M.pt / 0.24) % 2 == 0
            if M.pt > 1.0 { phase(.munch); M.d.bite = 0 }
        case .munch:
            let per = 0.46, idx = flo(M.pt / per), ct = M.pt.truncatingRemainder(dividingBy: per)
            P.frame = "HUG"
            P.tooth = flo(M.pt / 0.08) % 2 == 1 && ct < 0.3
            P.jy = (ct < 0.3 && flo(M.pt / 0.08) % 2 != 0) ? 1 : 0
            if idx != M.d.bite && idx <= 3 {
                M.d.bite = idx
                if idx >= 1 {
                    gift.bites = idx
                    burst(idx == 3 ? 2 : 1)
                    sq.cheek = min(2, Double(idx) * 0.7)
                }
            }
            P.puff = min(2, pnRound(sq.cheek))
            if idx >= 3 {
                gift.on = false
                gift.held = false
                sq.cheek = 2
                phase(.stash)
            }
        case .stash:
            P.frame = "HAPPY"
            P.puff = 2
            if !M.d.hrt {
                M.d.hrt = true
                let (x, y) = L2W(O.x + 3, O.y + 12)
                spawn(.heart, x, y, vy: -7, life: 1.1)
            }
            if M.pt > 1.1 {
                sq.cheek = 2
                var d = PinePetModeData()
                d.dur = 1.2
                setMode(.patrol, ph: .pause, d: d)
            }
        default:
            phase(.pop)
        }
    }

    private func modeDoze(_ dt: Double, _ P: inout PinePetPose) {
        thSpring(dt, sin(now * 1.1) * 0.05, 40, 8)
        stSpring(dt, 0, 100, 12)
        if cone.mode == .held { releaseConeIfHeld(false) }
        sq.cheek = max(0, sq.cheek - dt * 0.5)
        P.frame = "SQ_SLEEP"
        P.puff = 0
        P.jy = sin(now * 2.2) > 0 ? 1 : 0
        M.d.z -= dt
        if M.d.z <= 0 {
            M.d.z = 1.7
            let (x, y) = L2W(Self.O.x + 18, Self.O.y + 9)
            spawn(.zed, x, y, vx: 7, vy: -5, life: 1.6)
        }
    }

    private func runMode(_ dt: Double, _ P: inout PinePetPose) {
        switch M.name {
        case .patrol: modePatrol(dt, &P)
        case .eat: modeEat(dt, &P)
        case .hide: modeHide(dt, &P)
        case .slip: modeSlip(dt, &P)
        case .tug: modeTug(dt, &P)
        case .chase: modeChase(dt, &P)
        case .pat: modePat(dt, &P)
        case .celebrate: modeCelebrate(dt, &P)
        case .doze: modeDoze(dt, &P)
        }
    }

    // MARK: 松果（含硬不变量）
    private func updateCone(_ dt: Double) {
        // 硬不变量①：离开拔河模式后，松果绝不允许停在「被拖着 / 飞行」状态 → 立刻飞回黑边
        if M.name != .tug && (cone.mode == .drag || cone.mode == .fly) {
            cone.mode = .return
            cone.retT = 0
        }
        // 硬不变量②：离开庆功模式后，奖励松果立即清场
        if M.name != .celebrate && (gift.on || gift.held) {
            gift.on = false
            gift.held = false
        }
        // 硬不变量③：没有按住鼠标却停在拔河拖拽态 → 视为松手
        if M.name == .tug && !ptr.down && cone.mode == .drag && (M.ph == .lunge || M.ph == .pull || M.ph == .stolen) {
            releaseTug()
        }
        if cone.mode == .return {
            let hx = coneHomeX(), hy = G.edge + Self.CH / 2, k = 120.0
            cone.retT += dt
            if !cone.x.isFinite || !cone.y.isFinite {
                cone.x = hx
                cone.y = hy + 20
                cone.vx = 0
                cone.vy = 0
            }
            cone.x = pnClamp(cone.x, -20, G.bw + 20)
            cone.y = pnClamp(cone.y, G.edge - 10, G.bh + 20)
            cone.vx += ((hx - cone.x) * k - cone.vx * 12) * dt
            cone.vy += ((hy - cone.y) * k - cone.vy * 12) * dt
            cone.x += cone.vx * dt
            cone.y += cone.vy * dt
            // 归位兜底：靠近即挂稳；超过 0.9 秒无论如何强制挂回原位（消除断枝茬）
            if hypot(hx - cone.x, hy - cone.y) < 0.8 || cone.retT > 0.9 {
                cone.mode = .hung
                cone.x = hx
                cone.y = hy
                cone.angV = pnClamp(cone.vx * 0.05, -1.5, 1.5) + 0.8
                cone.vx = 0
                cone.vy = 0
            }
        }
        if cone.mode == .hung {
            // 持续柔和微风钟摆：双频正弦 + 偶发阵风作为平衡点，弹簧跟随；外力冲量照常叠加后阻尼回稳
            let eq = ambientSway(dt)
            cone.angV += (-40 * (cone.ang - eq) - 2.2 * cone.angV) * dt
            cone.ang += cone.angV * dt
            if !cone.ang.isFinite || !cone.angV.isFinite { cone.ang = 0; cone.angV = 0 }
            cone.ang = pnClamp(cone.ang, -0.75, 0.75)
        }
        if gift.on && !gift.held && gift.slide < 1 {
            gift.slide = min(1, gift.slide + dt * 2.6)
            if gift.slide >= 1 && !gift.landed {
                gift.landed = true
                burst(1, onlyGlint: true)
            }
        }
        if !gift.on { gift.landed = false }
    }

    /// 微风平衡角：两路不可公约频率的正弦叠加 + 随机阵风，总幅度不超过 swayMax
    private func ambientSway(_ dt: Double) -> Double {
        if now >= cone.nextGustAt {
            cone.gustTarget = cone.gustTarget == 0 ? rnd(-0.045, 0.045) : 0
            cone.nextGustAt = now + (cone.gustTarget == 0 ? rnd(4, 9) : rnd(1.2, 2.4))
        }
        cone.gust += (cone.gustTarget - cone.gust) * min(1, dt * 1.6)
        let base = 0.06 * sin(now * 1.63 + 0.4) + 0.028 * sin(now * 2.71 + 1.9)
        return pnClamp(base + cone.gust, -Self.swayMax, Self.swayMax)
    }

    /// 松果是否处于「被拍 / 被扫」后的明显摆荡（需要高帧率）；纯微风待机不算
    var coneExcited: Bool {
        if cone.mode != .hung { return true }
        return abs(cone.angV) > 0.55 || abs(cone.ang) > Self.swayMax + 0.04
    }

    // MARK: 主循环
    /// 推进一帧；maxDt 在低帧率省电档放宽，保证动画速度不变
    func step(_ rawDt: Double, maxDt: Double = 0.05) {
        let dt = min(maxDt, max(0.001, rawDt))
        lastDt = dt
        if G.halfW < 10 { return }
        if !placed {
            sq.x = coneHomeX() - G.cx - 17
            placed = true
        }
        now += dt
        M.t += dt
        M.pt += dt
        sq.sinceSlip += dt
        sq.sinceEat += dt
        sq.sinceBat += dt
        stepDemo(dt)
        if inChaseZone() && ptr.speed < 0.9 && app != .idle && [.patrol, .eat].contains(M.name) && !ptr.down && !(demoOn && demoName != .chase) {
            ptr.zoneT += dt
            if ptr.zoneT > 0.3 {
                releaseConeIfHeld(false)
                setMode(.chase, ph: .run)
            }
        } else if !inChaseZone() {
            ptr.zoneT = 0
        }
        ptr.speed *= pow(0.02, dt)
        let steps = max(1, Int((dt / (1.0 / 120)).rounded(.up))), sdt = dt / Double(steps)
        updateT(pose)
        for _ in 0..<steps {
            var P = newPose()
            runMode(sdt, &P)
            pose = P
            updateT(P)
        }
        // 松果弹簧同样固定 1/120s 子步积分，低帧率下也绝不发散
        let coneSteps = max(1, Int((dt / (1.0 / 120)).rounded(.up)))
        for _ in 0..<coneSteps { updateCone(dt / Double(coneSteps)) }
    }

    /// 帧率分档：2 = 60fps（拖拽 / 拔河 / 追逐 / 缩洞 / 试演等快速交互）；1 = 30fps（走路 / 啃果 / 碎屑 / 松果荡起）；0 = 16fps（纯微风待机）
    var frameTier: Int {
        if demoOn || ptr.down { return 2 }
        if [.tug, .chase, .hide, .slip].contains(M.name) { return 2 }
        if M.name == .pat && M.ph == .dash { return 2 }
        return wantsHighFrameRate ? 1 : 0
    }

    /// 是否需要高于微风待机档的帧率
    var wantsHighFrameRate: Bool {
        if demoOn || ptr.down { return true }
        if fx.contains(where: { $0.type != .zed }) { return true }
        if coneExcited { return true }
        if gift.on { return true }
        switch M.name {
        case .doze: return false
        case .pat:
            // 眼巴巴等拍板：只有轻微上下颠，12fps 足够
            return !(M.ph == .stare || M.ph == .back) || abs(sq.om) > 0.05
        case .patrol:
            if M.ph == .walk || M.ph == .reach || sq.moving != 0 { return true }
            return abs(sq.om) > 0.02 || abs(sq.stV) > 0.05 || sq.cheek > 0.05
        default:
            return true
        }
    }

    // MARK: 一键演示（虚拟光标与真实鼠标走同一套逻辑）
    private func startDemo(_ name: PinePetDemo, _ script: @escaping (Double, inout PinePetDemoState) -> PinePetDemoStep?) {
        demoOn = true
        demoT = 0
        demoScript = script
        demoName = name
        demoCursor = nil
        demoState = PinePetDemoState()
    }

    /// 统一取消试演：清虚拟光标、计时与阶段
    func cancelDemo() {
        stopDemo()
        patIgnoresPanel = false
    }

    /// 试演硬性总时长上限
    nonisolated static let demoMaxSeconds: Double = 12

    func stopDemo() {
        if demoOn && ptr.down { onUp() }
        demoOn = false
        demoCursor = nil
        demoName = nil
        demoScript = nil
        ptr.inside = false
    }

    private func stepDemo(_ dt: Double) {
        guard demoOn, let script = demoScript else { return }
        demoT += dt
        if demoT > Self.demoMaxSeconds { stopDemo(); return }
        let r = script(demoT, &demoState)
        switch r {
        case .end?:
            stopDemo()
        case .cursor(let c)?:
            demoCursor = c
            if !c.hidden { onMove(c.x, c.y, clockMs()) }
            if c.down && !ptr.down { onDown(c.x, c.y) }
            if !c.down && ptr.down { onUp() }
        case nil:
            break
        }
    }

    private static func ease(_ u: Double) -> Double { u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2 }

    private static func path(_ pts: [[Double]], _ t: Double) -> [Double] {
        if t <= pts[0][0] { return pts[0] }
        for i in 1..<pts.count where t <= pts[i][0] {
            let a = pts[i - 1], b = pts[i], u = ease((t - a[0]) / (b[0] - a[0]))
            return [t, a[1] + (b[1] - a[1]) * u, a[2] + (b[2] - a[2]) * u, a[3]]
        }
        return pts[pts.count - 1]
    }

    func runDemo(_ which: PinePetDemo) {
        switch which {
        case .tug:
            stopDemo()
            if ![.patrol, .eat, .chase, .doze].contains(M.name) { baseMode() }
            startDemo(.tug) { [unowned self] t, s in
                if s.p == nil {
                    let (cx, cy) = self.coneCenter()
                    s.p = [[0, cx + 30, cy + 34, 0], [0.55, cx + 1, cy + 1, 0], [0.75, cx + 1, cy + 1, 1], [1.5, cx + 10, cy + 16, 1], [1.9, cx + 4, cy + 9, 1], [2.3, cx + 13, cy + 19, 1], [2.7, cx + 6, cy + 11, 1], [3.1, cx + 16, cy + 22, 1], [3.45, cx + 30, cy + 40, 1], [4.3, cx + 30, cy + 40, 1], [5.5, cx + 58, cy + 36, 1], [6.0, cx + 58, cy + 36, 0], [7.4, cx + 76, cy + 58, 0]]
                }
                if t > 7.6 { return .end }
                let q = Self.path(s.p!, t)
                return .cursor(PinePetCursor(x: q[1], y: q[2], down: q[3] != 0, alpha: t > 7 ? (7.6 - t) / 0.6 : 1))
            }
        case .slip:
            stopDemo()
            if [.hide, .slip].contains(M.name) { return }
            ptr.down = false
            releaseConeIfHeld(false)
            let (a, b) = range()
            var d = PinePetModeData()
            d.tx = sq.x + (sq.x < (a + b) / 2 ? 30 : -30)
            d.from = sq.x
            d.slipAt = 0.3
            setMode(.patrol, ph: .walk, d: d)
            sq.sinceSlip = 99
        case .hide:
            stopDemo()
            setMode(.eat, ph: .go)
            startDemo(.hide) { [unowned self] t, s in
                if self.M.name == .eat && self.M.ph == .munch && s.go == nil { s.go = t + 2.2 }
                guard let go = s.go, t >= go else { return .cursor(PinePetCursor(x: -99, y: -99, hidden: true)) }
                let u = t - go
                let (hx, hy) = self.L2W(Self.O.x + 12, Self.O.y + 10)
                if s.from == nil { s.from = (hx - 70, hy + 60) }
                if u > 1.4 { return .end }
                let k = pnClamp(u / 0.07, 0, 1)
                let f = s.from!
                return .cursor(PinePetCursor(x: f.0 + (hx + 30 - f.0) * k, y: f.1 + (hy - 6 - f.1) * k, down: false, alpha: u > 0.8 ? (1.4 - u) / 0.6 : 1))
            }
        case .chase:
            stopDemo()
            if [.tug, .hide, .slip].contains(M.name) { return }
            if app == .idle { setApp(.working) }
            releaseConeIfHeld(false)
            startDemo(.chase) { [unowned self] t, s in
                if s.p == nil {
                    let L = self.G.left, R = self.G.right, e = self.G.edge
                    s.p = [[0, R - 10, e + 46, 0], [1.6, L + 20, e + 30, 0], [2.4, L + 20, e + 30, 0], [3.8, R - 30, e + 36, 0], [5.6, R - 30, e + 36, 0], [6.2, R - 30, e + 16, 0], [8.0, R - 30, e + 16, 0], [8.8, R + 40, e + 90, 0]]
                }
                if t > 9 { return .end }
                let q = Self.path(s.p!, t)
                return .cursor(PinePetCursor(x: q[1], y: q[2], down: false, alpha: t > 8.4 ? (9 - t) / 0.6 : 1))
            }
        case .decide:
            stopDemo()
            setApp(.decide)
            patIgnoresPanel = true
        case .done:
            stopDemo()
            lastCelebrateAt = -1000
            setApp(.done)
        }
    }
}
