import AppKit

extension Notification.Name {
    /// 影响灵动岛显隐的设置（如「全屏时自动隐藏」）变化
    static let notchVisibilitySettingsChanged = Notification.Name("ai.songguo.pinenotch.visibility.settingsChanged")
    /// 设置里切换「显示在哪块屏幕」：按换屏同一路径处理
    static let notchDisplayTargetChanged = Notification.Name("ai.songguo.pinenotch.visibility.displayTargetChanged")
}

/// 统一显隐事件：启动 / 换屏或分辨率 / 切 Space / 设置变化 / 休眠 / 唤醒 / 面板被系统重新排序
enum NotchVisibilityEvent: Equatable {
    case launch
    case screenChange
    case spaceChange
    case settingsChange
    case sleep
    case wake
    case panelOrdered
}

struct NotchVisibilityInputs: Equatable {
    var hideInFullscreen: Bool
    var menuBarVisible: Bool
    var hasBlockingInteraction: Bool
    var petEnabled: Bool
}

struct NotchVisibilityDecision: Equatable {
    var panelShown: Bool
    var petShown: Bool
    /// 是否需要先按新屏幕重算几何（换屏 / 唤醒 / 启动）
    var rebuildGeometry: Bool
    /// 挂件是否需要硬复位（结束拖拽、取消试演、弹簧归零）
    var petHardReset: Bool
}

/// 纯函数显隐策略：面板与挂件永远由同一份输入、同一处决策得出，杜绝两套监听各算各的
enum NotchVisibilityPolicy {
    static func decide(_ e: NotchVisibilityEvent, inputs: NotchVisibilityInputs, sleeping: Bool) -> NotchVisibilityDecision {
        let fullscreenHidden = inputs.hideInFullscreen && !inputs.menuBarVisible && !inputs.hasBlockingInteraction
        let panel = !fullscreenHidden
        let pet = panel && inputs.petEnabled && !sleeping
        let rebuild: Bool
        switch e {
        case .launch, .screenChange, .wake: rebuild = true
        default: rebuild = false
        }
        let reset: Bool
        switch e {
        case .launch, .screenChange, .spaceChange, .sleep, .wake: reset = true
        case .settingsChange, .panelOrdered: reset = false
        }
        return NotchVisibilityDecision(panelShown: panel, petShown: pet, rebuildGeometry: rebuild, petHardReset: reset)
    }
}

/// 唯一的系统显隐事件入口：统一监听并按「先重算几何 → 再定面板 → 最后同步挂件」的固定顺序下发
@MainActor
final class NotchVisibilityCoordinator {
    private(set) var sleeping = false
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    private let inputs: () -> NotchVisibilityInputs
    private let rebuildGeometry: () -> Void
    private let applyPanel: (_ shown: Bool) -> Void
    private let applyPet: (_ event: NotchVisibilityEvent, _ decision: NotchVisibilityDecision) -> Void
    private let onWake: (() -> Void)?

    init(
        inputs: @escaping () -> NotchVisibilityInputs,
        rebuildGeometry: @escaping () -> Void,
        applyPanel: @escaping (_ shown: Bool) -> Void,
        applyPet: @escaping (_ event: NotchVisibilityEvent, _ decision: NotchVisibilityDecision) -> Void,
        onWake: (() -> Void)? = nil
    ) {
        self.inputs = inputs
        self.rebuildGeometry = rebuildGeometry
        self.applyPanel = applyPanel
        self.applyPet = applyPet
        self.onWake = onWake
    }

    func start(panel: NSWindow) {
        stop()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.screenChange) }
        })
        observers.append(nc.addObserver(forName: .notchDisplayTargetChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.screenChange) }
        })
        observers.append(nc.addObserver(forName: .notchVisibilitySettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.settingsChange) }
        })
        observers.append(nc.addObserver(forName: .pinePetSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.settingsChange) }
        })
        // 面板被 orderOut / orderFront（全屏隐藏、弹卡置顶等）后由系统回调，取代挂件侧 0.5s 轮询
        observers.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.panelOrdered) }
        })
        let wc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(wc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.spaceChange) }
        })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handle(.sleep) }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceObservers.append(wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handle(.wake) }
            })
        }
        handle(.launch)
    }

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        for o in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        workspaceObservers.removeAll()
    }

    func handle(_ event: NotchVisibilityEvent) {
        switch event {
        case .sleep: sleeping = true
        case .wake, .launch: sleeping = false
        default: break
        }
        let pre = NotchVisibilityPolicy.decide(event, inputs: inputs(), sleeping: sleeping)
        if pre.rebuildGeometry { rebuildGeometry() }
        // 几何重算后再取一次输入（菜单栏是否可见依赖新屏幕）
        let d = NotchVisibilityPolicy.decide(event, inputs: inputs(), sleeping: sleeping)
        // 面板被系统重排时不再反向排序面板，避免回调循环
        if event != .panelOrdered { applyPanel(d.panelShown) }
        applyPet(event, d)
        if event == .wake { onWake?() }
    }
}
