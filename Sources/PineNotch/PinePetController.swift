import AppKit
import QuartzCore

extension Notification.Name {
    static let pinePetSettingsChanged = Notification.Name("ai.songguo.pinenotch.pet.settingsChanged")
}

/// 当前黑色胶囊的真实几何（屏幕坐标，y 向上）
struct PinePetCapsule: Equatable {
    var screenFrame: CGRect
    var centerX: CGFloat
    var topY: CGFloat
    var bottomY: CGFloat
    var bodyWidth: CGFloat
    var bottomRadius: CGFloat
    var maxWindowWidth: CGFloat
    var collapsedWindowWidth: CGFloat
    var collapsedHeight: CGFloat
    /// 铃铛 / 气泡位置未上报时的兜底：右耳中心相对胶囊中心的偏移
    var rightEarDX: CGFloat
    var isOpen: Bool
    var isWhisper: Bool
    var panelVisible: Bool
    var backingScale: CGFloat
    var level: Int
    /// 灵动岛面板窗口此刻的真实屏幕位置（图标锚点据此换算到屏幕坐标）
    var panelFrame: CGRect = .zero
}

private final class PinePetOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// 浮层需要伸进菜单栏高度（与胶囊底边对齐），禁止系统把它往下钳
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// 挂件画布视图：最近邻放大像素位图，只在拦截态接收鼠标
private final class PinePetOverlayView: NSView {
    var onDown: ((NSEvent) -> Void)?
    var onUp: ((NSEvent) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .nearest
        layer?.minificationFilter = .nearest
        layer?.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onDown?(event) }
    override func mouseUp(with event: NSEvent) { onUp?(event) }
    override func rightMouseDown(with event: NSEvent) {}

    func show(_ image: CGImage?) {
        layer?.contents = image
    }
}

/// 松鼠挂件控制器：透明穿透浮层 + 自适应帧率 + 真实业务联动 + 真机防呆
@MainActor
final class PinePetController {
    static let edgeArt = 34
    /// 黑边以下的画布高度：容纳拔河最大拉伸、拖拽松果、缩洞与追逐特效
    static let belowArt = 84
    static let sideMarginPt: CGFloat = 44

    private let store: NotchStore
    private let capsuleProvider: () -> PinePetCapsule?
    /// 收起主面板（设置页一键试演先收起再演出）
    private let requestCollapse: () -> Void
    let engine = PinePetEngine()
    private let renderer = PinePetRenderer(width: 10, height: 10)
    private var window: PinePetOverlayPanel?
    private var view: PinePetOverlayView?
    private var link: CADisplayLink?
    private var hiddenPaused = false
    private var lastUrgentCount = 0
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    private var running = false
    private var sleeping = false
    private var lastTickTime: CFTimeInterval = 0
    private var rateTier: Int?
    private var lastSignature: Int?
    private var lastPointerAt: Double = 0
    private var dragStartedAt: Double = 0

    // 胶囊底边平滑跟随（与外壳弹簧同节奏）与大幅切换零悬空淡隐状态机
    private var springBottom: PinePetCritSpring?
    private var springWidth: PinePetCritSpring?
    private var settleDeadline: Double = 0
    private var transitionFade = PinePetTransitionFade()
    private var lastCapsule: PinePetCapsule?
    private var frameArt = (ox: CGFloat(0), oy: CGFloat(0), w: CGFloat(0), h: CGFloat(0), px: CGFloat(1.15))

    // 业务联动
    private var gate = PinePetBusinessGate()
    private var lastBusinessPoll: Double = -1
    /// 仅当 NotchStore 完成版本号递增时才重算完成事件键：零稳态空转且新完成 0 延迟感知
    private var completionKeysCache: Set<String> = []
    private var lastCompletionRevision: Int = -1
    /// 布局脏检查缓存：胶囊与顶栏锚点未变时跳过逐帧 layoutWindow
    private var lastLayoutCapsule: PinePetCapsule?
    private var lastAnchorRevision: Int = -1
    private var demoHoldUntil: Double = 0
    private var demoHoldForCelebrate = false
    /// 等待面板收起、锚点稳定后再开演的试演
    private var pendingDemo: (demo: PinePetDemo, at: Double, collapsedAt: Double?, iconShownAt: Double?)?

    private var ignoring = true
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init(store: NotchStore, requestCollapse: @escaping () -> Void = {}, capsuleProvider: @escaping () -> PinePetCapsule?) {
        self.store = store
        self.requestCollapse = requestCollapse
        self.capsuleProvider = capsuleProvider
        engine.onRingBell = { PinePetBridge.shared.bellRingTick &+= 1 }
        engine.onHopBubble = { PinePetBridge.shared.bubbleHopTick &+= 1 }
        PinePetBridge.shared.onDemo = { [weak self] demo in self?.runDemo(demo) }
        observeSystem()
        applySettings()
    }

    private var settings: AppSettings { store.settings }
    private var enabled: Bool { settings.petEnabled }
    private var interactive: Bool { settings.petInteraction != "passthrough" }
    private var pixelScale: CGFloat { settings.petScale == "large" ? 1.725 : 1.15 }

    // MARK: 生命周期

    func applySettings() {
        if enabled && !sleeping {
            start()
        } else {
            stop()
        }
        if running {
            engine.px = Double(pixelScale)
            lastSignature = nil
            layoutWindow(force: true)
            updateInterception(at: NSEvent.mouseLocation)
        }
    }

    private func start() {
        guard !running else { return }
        running = true
        ensureWindow()
        engine.hardSettle()
        resetSprings()
        lastSignature = nil
        lastTickTime = CACurrentMediaTime()
        installMouseMonitors()
        if let view {
            let l = view.displayLink(target: self, selector: #selector(onLink(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
        rateTier = nil
        setRate(tier: 2)
        tick()
    }

    /// 关闭挂件 / 休眠：定时器彻底停掉（0% CPU），松果挂稳、松鼠归位
    private func stop() {
        cancelDemoFlow()
        engine.hardSettle()
        running = false
        link?.invalidate()
        link = nil
        hiddenPaused = false
        removeMouseMonitors()
        setIgnoring(true)
        window?.orderOut(nil)
        view?.show(nil)
        lastSignature = nil
    }

    func cleanup() {
        stop()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        for o in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        workspaceObservers.removeAll()
        window?.close()
        window = nil
        view = nil
        PinePetBridge.shared.onDemo = nil
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let w = PinePetOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 60),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.acceptsMouseMovedEvents = true
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.becomesKeyOnlyIfNeeded = true
        w.isMovable = false
        w.animationBehavior = .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = PinePetOverlayView(frame: NSRect(x: 0, y: 0, width: 100, height: 60))
        v.autoresizingMask = [.width, .height]
        v.onDown = { [weak self] e in self?.handleDown(e) }
        v.onUp = { [weak self] _ in self?.handleUp() }
        w.contentView = v
        window = w
        view = v
        ignoring = true
    }

    // MARK: 系统事件（真机防呆）

    private func observeSystem() {
        let nc = NotificationCenter.default
        // 切应用 / 失焦：立即结束拖拽，松果飞回
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.interruptAll() }
        })
        // 换屏 / 分辨率 / 切 Space / 休眠唤醒 / 面板显隐：统一由 NotchVisibilityCoordinator 下发 syncVisibility，不再各自监听
    }

    /// 统一显隐协调器回调：固定顺序 = 状态（休眠）→ 硬复位 → 启停 → 换屏重算 → 显隐
    func syncVisibility(_ event: NotchVisibilityEvent, _ d: NotchVisibilityDecision) {
        switch event {
        case .sleep: sleeping = true
        case .wake, .launch: sleeping = false
        default: break
        }
        if d.petHardReset {
            interruptAll()
            resetSprings()
            lastSignature = nil
        }
        switch event {
        case .launch, .settingsChange, .sleep, .wake: applySettings()
        default: break
        }
        guard running else { return }
        if event == .screenChange || event == .wake || event == .launch {
            handleScreenChange()
        }
        if d.petShown {
            resumeIfHidden()
        } else {
            enterHiddenState()
        }
    }

    private func resumeIfHidden() {
        guard running, hiddenPaused else { return }
        hiddenPaused = false
        link?.isPaused = false
        lastTickTime = CACurrentMediaTime()
        resetSprings()
        tick()
    }

    /// 统一打断：结束拖拽、取消试演与演示图标
    private func interruptAll() {
        cancelDemoFlow()
        engine.interrupt()
    }

    private func cancelDemoFlow() {
        pendingDemo = nil
        demoHoldUntil = 0
        demoHoldForCelebrate = false
        if engine.demoOn { engine.cancelDemo() }
        PinePetBridge.shared.demoIcon = nil
    }

    private func resetSprings() {
        springBottom = nil
        springWidth = nil
    }

    private func handleScreenChange() {
        engine.interrupt()
        resetSprings()
        lastSignature = nil
        guard running else { return }
        layoutWindow(force: true)
        engine.clampIntoRange()
    }

    private func installMouseMonitors() {
        removeMouseMonitors()
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            let type = e.type
            MainActor.assumeIsolated { self?.handleMouse(type) }
        }) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            let type = e.type
            MainActor.assumeIsolated { self?.handleMouse(type) }
            return e
        }) {
            monitors.append(l)
        }
    }

    private func removeMouseMonitors() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
    }

    // MARK: 坐标

    private func toArt(_ p: NSPoint) -> (Double, Double) {
        let f = frameArt
        return (Double((p.x - f.ox) / f.px), Double((f.oy + f.h - p.y) / f.px))
    }

    private var bandRect: CGRect {
        let f = frameArt
        return CGRect(x: f.ox, y: f.oy, width: f.w, height: f.h).insetBy(dx: -24, dy: -24)
    }

    // MARK: 鼠标

    private func handleMouse(_ type: NSEvent.EventType) {
        guard running, window?.isVisible == true else { return }
        let p = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        if type == .leftMouseUp {
            if engine.ptr.down && !engine.demoOn {
                engine.onUp()
                lastPointerAt = now
                wake()
            }
            updateInterception(at: p)
            return
        }
        // 拖着松果远离挂件画布：自动松手让它飞回，绝不跟着光标消失在画布外
        if engine.ptr.down && !engine.demoOn && !bandRect.insetBy(dx: -40, dy: -40).contains(p) {
            engine.onUp()
            updateInterception(at: p)
            return
        }
        if bandRect.contains(p) || engine.ptr.down {
            if !engine.demoOn {
                let (x, y) = toArt(p)
                engine.onMove(x, y, now * 1000)
                lastPointerAt = now
                wake()
            }
        } else if engine.ptr.inside && !engine.demoOn {
            engine.onLeave()
        }
        updateInterception(at: p)
    }

    private func handleDown(_ e: NSEvent) {
        guard running else { return }
        let p = NSEvent.mouseLocation
        let (x, y) = toArt(p)
        let now = ProcessInfo.processInfo.systemUptime
        if engine.demoOn { engine.stopDemo() }
        engine.onMove(x, y, now * 1000)
        lastPointerAt = now
        if engine.hitConeMask(x, y), engine.onDown(x, y) {
            dragStartedAt = now
            NSCursor.closedHand.set()
        } else if engine.hitSquirrelMask(x, y) {
            if engine.M.name != .hide { engine.triggerSlip() }
        }
        wake()
    }

    private func handleUp() {
        engine.onUp()
        lastPointerAt = ProcessInfo.processInfo.systemUptime
        updateInterception(at: NSEvent.mouseLocation)
        wake()
    }

    /// 真·点击穿透：默认 100% 穿透；仅「完整互动」且光标正压在松鼠 / 松果上（或拖拽中）才短暂拦截；切换淡隐期恒穿透
    private func updateInterception(at p: NSPoint) {
        guard running, interactive, !transitionFade.isTransitioning, let window, window.isVisible else {
            setIgnoring(true)
            return
        }
        if engine.ptr.down && !engine.demoOn {
            setIgnoring(false)
            return
        }
        let (x, y) = toArt(p)
        let edge = engine.G.edge
        let onCone = y >= edge - 0.5 && engine.hitConeMask(x, y)
        let over = onCone || (y >= edge - 0.5 && engine.hitSquirrelMask(x, y))
        setIgnoring(!over)
        if over {
            (onCone ? NSCursor.openHand : NSCursor.pointingHand).set()
        }
    }

    private func setIgnoring(_ v: Bool) {
        guard ignoring != v || window?.ignoresMouseEvents != v else { return }
        ignoring = v
        window?.ignoresMouseEvents = v
    }

    // MARK: 演示

    /// 设置页一键试演：先平滑收起面板 → 等布局与锚点稳定 → 必要时点亮演示图标 → 开演
    private func runDemo(_ demo: PinePetDemo) {
        guard running else { return }
        cancelDemoFlow()
        let now = ProcessInfo.processInfo.systemUptime
        if capsuleProvider()?.isOpen == true { requestCollapse() }
        pendingDemo = (demo, now, nil, nil)
        wake()
    }

    private func advancePendingDemo(_ c: PinePetCapsule, now: Double) {
        guard var p = pendingDemo else { return }
        let timedOut = now - p.at > 2.5
        if c.isOpen && !timedOut { return }
        if p.collapsedAt == nil { p.collapsedAt = now }
        let springsIdle = (springBottom?.isSettled ?? true) && (springWidth?.isSettled ?? true)
        if (now - (p.collapsedAt ?? now) < 0.3 || !springsIdle) && !timedOut {
            pendingDemo = p
            return
        }
        // 当前没有真实橙铃 / 绿气泡时，临时点亮演示图标，让波纹与动作有真实落点
        if p.iconShownAt == nil {
            switch p.demo {
            case .decide where PinePetAnchors.points[.bell] == nil:
                PinePetBridge.shared.demoIcon = .bell
                p.iconShownAt = now
                pendingDemo = p
                return
            case .done where PinePetAnchors.points[.bubble] == nil && PinePetAnchors.points[.check] == nil:
                PinePetBridge.shared.demoIcon = .bubble
                p.iconShownAt = now
                pendingDemo = p
                return
            default:
                p.iconShownAt = now
            }
        }
        if now - (p.iconShownAt ?? now) < 0.12 && !timedOut {
            pendingDemo = p
            return
        }
        pendingDemo = nil
        startDemo(p.demo, now: now)
        layoutWindow(force: false)
    }

    private func startDemo(_ demo: PinePetDemo, now: Double) {
        switch demo {
        case .decide:
            demoHoldUntil = now + 9
            demoHoldForCelebrate = false
        case .done:
            demoHoldUntil = now + 1.0
            demoHoldForCelebrate = true
        default:
            break
        }
        engine.runDemo(demo)
        wake()
    }

    /// 试演结束：撤下临时演示图标
    private func finishDemoIconIfNeeded(now: Double) {
        guard let icon = PinePetBridge.shared.demoIcon, pendingDemo == nil else { return }
        let done: Bool
        switch icon {
        case .bell: done = now >= demoHoldUntil || engine.M.name != .pat
        case .bubble: done = engine.M.name != .celebrate && !demoHoldForCelebrate
        }
        if done { PinePetBridge.shared.demoIcon = nil }
    }

    // MARK: 帧循环

    @objc private func onLink(_ l: CADisplayLink) {
        tick()
    }

    /// 三档帧率：60（快速交互）/ 20（走路啃果逗果）/ 12（微风待机）；像素帧不变时 renderIfNeeded 直接跳过重绘
    private func setRate(tier: Int) {
        guard rateTier != tier else { return }
        rateTier = tier
        switch tier {
        case 2: link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        case 1: link?.preferredFrameRateRange = CAFrameRateRange(minimum: 18, maximum: 24, preferred: 20)
        default: link?.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
        }
    }

    private func wake() {
        if running && link != nil { setRate(tier: 2) }
    }

    /// 面板展开 / 收起 / 高度变化时由 NotchWindowController 0ms 主动通知，消除低帧率待机档（12fps）最多 83ms 的淡出响应滞后
    func notifyCapsuleChanged() {
        guard running, !sleeping else { return }
        wake()
        tick()
    }

    private func tick() {
        guard running else { return }
        let t = CACurrentMediaTime()
        let rawDt = lastTickTime == 0 ? 1.0 / 60 : t - lastTickTime
        lastTickTime = t
        let now = ProcessInfo.processInfo.systemUptime

        guard let capsule = capsuleProvider(), capsule.panelVisible else {
            enterHiddenState()
            return
        }
        if hiddenPaused {
            hiddenPaused = false
            link?.isPaused = false
        }
        handleCapsuleTransitions(capsule, now: now)
        let justRevealing = transitionFade.step(now: now)
        let springMoving = advanceSmoothing(capsule, dt: rawDt, now: now, snapNow: justRevealing)
        if justRevealing || springMoving || capsule != lastLayoutCapsule || PinePetAnchors.revision != lastAnchorRevision {
            layoutWindow(force: justRevealing)
        }
        applyTransitionAlpha()
        engine.panelOpen = capsule.isOpen
        advancePendingDemo(capsule, now: now)
        finishDemoIconIfNeeded(now: now)

        if now - lastBusinessPoll >= 0.5 {
            lastBusinessPoll = now
            pollBusiness(now: now)
        }

        // 拖拽防粘死：没按住鼠标 / 超时 20 秒 → 强制松手，松果自然飞回
        if engine.ptr.down && !engine.demoOn {
            let pressed = (NSEvent.pressedMouseButtons & 1) != 0
            if !pressed || now - dragStartedAt > 20 {
                engine.onUp()
            }
        }

        engine.step(rawDt, maxDt: (rateTier ?? 2) >= 1 ? 0.05 : 0.1)
        updateInterception(at: NSEvent.mouseLocation)
        renderIfNeeded(capsule)

        var tier = engine.frameTier
        if pendingDemo != nil || transitionFade.isTransitioning || now - lastPointerAt < 0.8 { tier = 2 }
        if springMoving { tier = max(tier, 1) }
        setRate(tier: tier)
    }

    private func applyTransitionAlpha() {
        guard let window else { return }
        let target = CGFloat(transitionFade.alpha)
        if abs(window.alphaValue - target) > 0.005 {
            window.alphaValue = target
        }
    }

    /// 面板不可见：暂停帧回调、全穿透并隐藏；恢复只由协调器事件触发（零轮询）
    private func enterHiddenState() {
        engine.interrupt()
        transitionFade.reset()
        setIgnoring(true)
        if window?.isVisible == true { window?.orderOut(nil) }
        lastSignature = nil
        if !hiddenPaused {
            hiddenPaused = true
            link?.isPaused = true
        }
    }

    /// 展开 / 收起 / 轻通知 / 换屏：统一走防呆清理与零悬空淡隐切换
    private func handleCapsuleTransitions(_ c: PinePetCapsule, now: Double) {
        defer { lastCapsule = c }
        guard let last = lastCapsule else { return }
        if last.screenFrame != c.screenFrame || abs(last.centerX - c.centerX) > 1 {
            engine.interrupt()
            transitionFade.reset()
            resetSprings()
            engine.clampIntoRange()
            return
        }
        let bottomJump = abs(last.bottomY - c.bottomY)
        if last.isOpen != c.isOpen {
            // 展开 / 收起：试演只在「收起演示」流程中保留，其余一律收尾
            if pendingDemo == nil { cancelDemoFlow() }
            engine.interrupt()
            if [.hide, .slip].contains(engine.M.name) { engine.hardSettle() }
            // 剧烈高度切换瞬间先 60ms 淡出，等黑色卡片真实布局落定再零滞后贴边淡入，杜绝半空漂移穿帮
            transitionFade.begin(now: now, settleDelay: c.isOpen ? 0.34 : 0.24)
            setIgnoring(true)
            springBottom?.velocity = 0
            springWidth?.velocity = 0
            settleDeadline = now + 0.6
            wake()
        } else if bottomJump > 40 {
            // 展开态内切标签（如 会话 ↔ 暂存 ↔ 设置）导致大幅高度变化：同样无缝淡隐贴位零悬空
            engine.interrupt()
            transitionFade.begin(now: now, settleDelay: 0.24)
            setIgnoring(true)
            springBottom?.velocity = 0
            settleDeadline = now + 0.5
            wake()
        } else if transitionFade.phase == .hidden && bottomJump > 2 {
            // 展开初期测高修正（如预估 520 → 实测 310）：在隐藏期内吸收新底边，首次显出即 0pt 精准贴边
            transitionFade.begin(now: now, settleDelay: 0.14)
        } else if last.isWhisper != c.isWhisper {
            engine.interrupt()
            settleDeadline = now + 0.6
        }
    }

    /// 胶囊底边 / 宽度跟随：精确闭式临界阻尼弹簧，任何帧率都不发散；
    /// 过渡淡隐期不把可见松鼠拖进半空，进入 hidden / 显出当帧直接精准贴齐真实黑壳底边
    @discardableResult
    private func advanceSmoothing(_ c: PinePetCapsule, dt: Double, now: Double, snapNow: Bool = false) -> Bool {
        let belowPt = CGFloat(Self.belowArt) * pixelScale
        let targetBottom = Double(PinePetOverlayLayout.clampBottom(c.bottomY, screen: c.screenFrame, belowPt: belowPt))
        let targetWidth = Double(c.bodyWidth)
        guard var b = springBottom, var w = springWidth else {
            springBottom = PinePetCritSpring(value: targetBottom)
            springWidth = PinePetCritSpring(value: targetWidth)
            return false
        }
        // 正在 60ms 淡出中：原地保持旧底边淡出，避免松鼠在淡出前 1 帧就瞬移进半空
        if transitionFade.phase == .fadingOut {
            return false
        }
        // 已完全隐藏或刚要淡入，或长时间未刷新：直接精准贴齐目标底边与宽度
        if snapNow || transitionFade.phase == .hidden || dt > 0.5 || !dt.isFinite {
            b.snap(to: targetBottom)
            w.snap(to: targetWidth)
            settleDeadline = 0
            springBottom = b
            springWidth = w
            return false
        }
        b.step(to: targetBottom, dt: dt)
        w.step(to: targetWidth, dt: dt)
        let screen = c.screenFrame
        let outOfScreen = !b.value.isFinite || b.value > Double(screen.maxY) + 1 || b.value < Double(screen.minY) - 1
        if outOfScreen || (settleDeadline > 0 && now > settleDeadline) {
            b.snap(to: targetBottom)
            w.snap(to: targetWidth)
            settleDeadline = 0
        }
        if b.isSettled && w.isSettled { settleDeadline = 0 }
        springBottom = b
        springWidth = w
        return !(b.isSettled && w.isSettled)
    }

    private func layoutWindow(force: Bool) {
        guard let window, let c = lastCapsule ?? capsuleProvider() else { return }
        let px = pixelScale
        let bottom = CGFloat(springBottom?.value ?? Double(c.bottomY))
        let width = CGFloat(springWidth?.value ?? Double(c.bodyWidth))
        let L = PinePetOverlayLayout.compute(centerX: c.centerX, bottom: bottom, maxWindowWidth: c.maxWindowWidth,
                                             screen: c.screenFrame, px: px, backingScale: c.backingScale,
                                             edgeArt: Self.edgeArt, belowArt: Self.belowArt, sideMarginPt: Self.sideMarginPt)
        let frame = L.frame
        let bw = L.bw, bh = L.bh
        let ox = frame.minX, oy = frame.minY, winW = frame.width, winH = frame.height
        frameArt = (ox, oy, winW, winH, px)

        if renderer.canvas.width != bw || renderer.canvas.height != bh {
            renderer.resize(width: bw, height: bh)
            lastSignature = nil
        }
        let cur = window.frame
        let moved = abs(cur.minX - frame.minX) > 0.01 || abs(cur.minY - frame.minY) > 0.01
            || abs(cur.width - frame.width) > 0.01 || abs(cur.height - frame.height) > 0.01
        if force || moved {
            window.setFrame(frame, display: false)
        }
        let lvl = NSWindow.Level(rawValue: c.level + 1)
        if window.level != lvl { window.level = lvl }
        if !window.isVisible { window.orderFrontRegardless() }

        // 引擎几何：统一走纯函数（单测同源校验 353 / 465 / 608pt 各宽度下图标对位）
        // 只认当前真实可见图标的锚点（面板内容坐标 → 屏幕），与胶囊宽度 / 过渡无关；
        // 横幅 / 卡片展开时顶栏没有橙铃，绝不沿用过期坐标或兜底位置对着空气拍
        func anchor(_ kinds: [PinePetAnchorKind]) -> CGPoint? {
            guard !c.isOpen, c.panelFrame.width > 1 else { return nil }
            for k in kinds {
                if let a = PinePetAnchors.points[k] {
                    return PinePetAnchorMath.screenPoint(panelLocal: a, panelFrame: c.panelFrame)
                }
            }
            return nil
        }
        let fallback = CGPoint(x: c.centerX + min(c.rightEarDX, width / 2 - 30), y: c.topY - c.collapsedHeight / 2)
        let kinds = PinePetAnchorMath.anchorKinds(isWhisper: c.isWhisper)
        let G = PinePetAnchorMath.engineGeometry(
            base: engine.G, centerX: c.centerX, bodyWidth: width, bottomRadius: c.bottomRadius,
            frame: frame, px: px, bw: bw, bh: bh, edgeArt: Self.edgeArt,
            bell: anchor(kinds.bell),
            bubble: anchor(kinds.bubble),
            fallback: fallback)
        let rangeChanged = G.left != engine.G.left || G.right != engine.G.right
        engine.G = G
        if rangeChanged { engine.clampIntoRange() }
        lastLayoutCapsule = c
        lastAnchorRevision = PinePetAnchors.revision
    }

    // MARK: 业务联动

    private func pollBusiness(now: Double) {
        let urgent = store.hasBlockingAlert || store.orcaNeedsYouCount > 0
            || !store.pendingApprovals.isEmpty || !store.pendingQuestions.isEmpty
        let holding = pendingDemo != nil || now < demoHoldUntil || (demoHoldForCelebrate && engine.M.name == .celebrate)
        if !holding { demoHoldForCelebrate = false }
        // Whisper 轻通知展示与缩回动画期间暂缓庆功：等轻通知退场露出真实绿气泡 💬 瞬间立刻弹跳 + 翠绿波纹 + 滑出奖励松果；
        // 常驻待办（🔔）期间仅在松鼠正在连拍橙铃的那 ~3s 暂缓，退回巡逻后立即允许新完成庆功！
        let whisperSettling = (store.presentationMode == .whisper)
            || (lastCapsule?.isWhisper == true)
            || !(springWidth?.isSettled ?? true)
        let blocked = holding
            || engine.M.name == .celebrate
            || engine.demoOn
            || engine.isActivelyPattingBell
            || engine.M.name == .tug
            || engine.panelOpen
            || whisperSettling
        // 待拍板期间又来了新的：让松鼠立刻重新跑回橙铃下完整催一次
        let urgentCount = store.orcaNeedsYouCount + store.pendingApprovals.count + store.pendingQuestions.count
        if urgentCount > lastUrgentCount && lastUrgentCount > 0 && engine.app == .decide && !holding {
            engine.nudgeDecide()
            wake()
        }
        lastUrgentCount = urgentCount
        // 等首轮会话基线建立完成后再锁定完成键，杜绝冷启动空集误触发
        guard store.hasBootstrappedReplies else { return }
        if store.completionEventRevision != lastCompletionRevision {
            lastCompletionRevision = store.completionEventRevision
            completionKeysCache = store.completionEventKeys
        }
        let outputs = gate.update(now: now, urgent: urgent, running: store.runningCount > 0,
                                  completionKeys: completionKeysCache, blocked: blocked)
        for o in outputs {
            switch o {
            case .setApp(let a):
                if holding { continue }
                if engine.app == .done && engine.M.name == .celebrate && a != .decide { continue }
                engine.settleAppSilently(a)
            case .celebrate:
                if engine.requestCelebrate() { wake() } else { gate.deferCelebration() }
            }
        }
        if !holding && engine.M.name != .celebrate && engine.app != gate.stableApp {
            engine.settleAppSilently(gate.stableApp)
        }
    }

    // MARK: 渲染

    private func renderIfNeeded(_ c: PinePetCapsule) {
        var h = Hasher()
        let e = engine, P = e.pose
        h.combine(P.frame); h.combine(P.puff); h.combine(P.tooth); h.combine(P.flip); h.combine(P.tailPuff)
        h.combine(P.hold); h.combine(P.giftHeld); h.combine(P.tear)
        h.combine(pnRound(e.T.px + P.jx)); h.combine(pnRound(e.T.py + P.jy))
        h.combine(abs(e.sq.th) < 0.035 ? 0 : Int(e.sq.th * 400))
        h.combine(e.T.f); h.combine(e.stretch())
        for a in P.arms { h.combine(pnRound(a.0)); h.combine(pnRound(a.1)) }
        if let so = P.snapOff { h.combine(pnRound(so.0)); h.combine(pnRound(so.1)) }
        h.combine(e.cone.mode.rawValue); h.combine(pnRound(e.cone.x)); h.combine(pnRound(e.cone.y)); h.combine(pnRound(e.cone.ang / PinePetEngine.angQuant))
        h.combine(e.gift.on); h.combine(e.gift.held); h.combine(e.gift.bites); h.combine(Int(e.gift.slide * 40))
        h.combine(e.G.cx); h.combine(e.G.edge); h.combine(renderer.canvas.width); h.combine(renderer.canvas.height)
        if P.dangle || e.gift.on { h.combine(Int(e.now * 30)) }
        if let cur = e.demoCursor { h.combine(pnRound(cur.x)); h.combine(pnRound(cur.y)); h.combine(Int(cur.alpha * 20)) }
        h.combine(e.fx.isEmpty ? 0 : Int(e.now * 1000))
        let sig = h.finalize()
        if sig == lastSignature { return }
        lastSignature = sig
        renderer.render(engine)
        view?.show(makeImage())
    }

    private func makeImage() -> CGImage? {
        let cv = renderer.canvas
        let w = cv.width, h = cv.height
        let data = cv.pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: colorSpace, bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}
