import AppKit
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = NotchStore()
    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例保护：若已有另一实例在运行，正常退出(exit 0)避免双开且不触发 launchd 崩溃重启
        let myPid = ProcessInfo.processInfo.processIdentifier
        let myBid = Bundle.main.bundleIdentifier ?? "ai.songguo.pinenotch"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: myBid)
            .filter { $0.processIdentifier != myPid && !$0.isTerminated }
        if !others.isEmpty {
            exit(0)
        }

        NSApp.setActivationPolicy(.accessory)

        let controller = NotchWindowController(store: store)
        self.notchController = controller
        controller.show()
        store.start()

        setupMainMenu()
        setupStatusItem()

        // 同位冲突：启动后一次性轻提示（菜单栏每次打开时也会实时置顶提示）
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !NotchConflictDetector.currentConflicts().isEmpty else { return }
            self.store.showToast(NotchConflictDetector.notice, isWarning: true, duration: 6)
        }
        // 开发验收用：仅在隔离试玩目录（PINENOTCH_HOME）下才认 PINENOTCH_DEV_*，日常安装永不触发
        let env = ProcessInfo.processInfo.environment
        if env["PINENOTCH_HOME"] != nil {
            if let raw = env["PINENOTCH_DEV_PET_DEMO"], let demo = PinePetDemo(rawValue: raw) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    PinePetBridge.shared.requestDemo(demo)
                }
            }
            if env["PINENOTCH_DEV_WHISPER_DEMO"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                    self?.store.triggerWhisperDemo()
                }
            }
            if env["PINENOTCH_DEV_CELEBRATE_FLOW"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.store.triggerDevCelebrateFlowDemo()
                }
            }
            if env["PINENOTCH_DEV_EXPAND_DEMO"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                    guard let self else { return }
                    self.store.selectedTab = .shelf
                    self.notchController?.toggleExpanded()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { [weak self] in
                    self?.store.selectedTab = .sessions
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.2) { [weak self] in
                    self?.notchController?.toggleExpanded()
                }
            }
        }
    }

    /// 注册标准 Edit 菜单：.accessory 无 Dock 应用必须显式挂接 Edit 菜单，否则 ⌘C/⌘V/⌘A/⌘X/⌘Z 快捷键在卡片和输入框中会全部失效
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "退出松果灵动岛", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        notchController?.cleanup()
        store.stop()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: "松果灵动岛 (PineNotch)")
            btn.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "展开 / 收起面板", action: #selector(togglePanel), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "快捷回复（呼出并聚焦输入框）", action: #selector(triggerBlindQuickReply), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "打开设置 → 松鼠挂件", action: #selector(openPetSettings), keyEquivalent: ""))
        let demoItem = NSMenuItem(title: "试演松鼠动作", action: nil, keyEquivalent: "")
        let demoMenu = NSMenu()
        for (title, demo) in Self.petDemoMenu {
            let it = NSMenuItem(title: title, action: #selector(runPetDemo(_:)), keyEquivalent: "")
            it.representedObject = demo.rawValue
            it.target = self
            demoMenu.addItem(it)
        }
        demoItem.submenu = demoMenu
        menu.addItem(demoItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "切换演示 / 隐私脱敏模式", action: #selector(toggleDemoPrivacy), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "预览刘海横向轻通知 (2.5秒)", action: #selector(previewWhisper), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "预览三端多阶段动效 (12秒)", action: #selector(previewAnimations), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "立即刷新数据与额度", action: #selector(refreshNow), keyEquivalent: "r"))
        let updateItem = NSMenuItem(
            title: "检查更新…（当前 \(store.updateChecker.currentVersionDisplay)）",
            action: #selector(checkForUpdatesFromMenu),
            keyEquivalent: ""
        )
        updateItem.tag = Self.updateMenuTag
        menu.addItem(updateItem)
        menu.addItem(NSMenuItem(title: "切换提示音开关", action: #selector(toggleSound), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出松果灵动岛", action: #selector(quitApp), keyEquivalent: "q"))
        for menuItem in menu.items {
            menuItem.target = self
        }
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    static let petDemoMenu: [(String, PinePetDemo)] = [
        ("拔河", .tug), ("脚滑", .slip), ("缩树洞", .hide), ("拍橙铃", .decide), ("摘果庆功", .done),
    ]
    private static let conflictTag = 9071
    private static let updateMenuTag = 9072

    /// 每次打开菜单栏都实时检测同位冲突，有则在最上方置顶提示，同时刷新更新菜单文案
    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            if let updateItem = menu.item(withTag: Self.updateMenuTag) {
                if let release = store.updateChecker.availableRelease {
                    updateItem.title = "发现新版本 \(release.displayTag) — 查看更新…"
                } else {
                    updateItem.title = "检查更新…（当前 \(store.updateChecker.currentVersionDisplay)）"
                }
            }
            while let old = menu.item(withTag: Self.conflictTag) { menu.removeItem(old) }
            let found = NotchConflictDetector.currentConflicts()
            guard !found.isEmpty else { return }
            let warn = NSMenuItem(title: "⚠︎ " + NotchConflictDetector.notice, action: nil, keyEquivalent: "")
            warn.tag = Self.conflictTag
            warn.isEnabled = false
            let sep = NSMenuItem.separator()
            sep.tag = Self.conflictTag
            menu.insertItem(sep, at: 0)
            menu.insertItem(warn, at: 0)
        }
    }

    @objc private func openPetSettings() {
        notchController?.openSettings(anchor: "settings-pinepet")
    }

    @objc private func runPetDemo(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let demo = PinePetDemo(rawValue: raw) else { return }
        PinePetBridge.shared.requestDemo(demo)
    }

    @objc private func togglePanel() {
        notchController?.toggleExpanded()
    }

    @objc private func triggerBlindQuickReply() {
        notchController?.triggerBlindQuickReply()
    }

    @objc private func toggleDemoPrivacy() {
        store.toggleDemoPrivacyMode()
    }

    @objc private func previewWhisper() {
        if store.presentationMode.isOpen {
            store.onRequestCollapseWithoutRestore?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                self?.store.triggerWhisperDemo()
            }
        } else {
            store.triggerWhisperDemo()
        }
    }

    @objc private func previewAnimations() {
        store.triggerAnimationDemo(seconds: 12.0)
    }

    @objc private func refreshNow() {
        store.refreshNow(forceQuota: true)
    }

    @objc private func checkForUpdatesFromMenu() {
        let alreadyShowingAvailable = store.updateChecker.hasUnacknowledgedUpdate
        notchController?.openSettings(anchor: "settings-updates")
        if !alreadyShowingAvailable {
            store.checkForUpdates(manual: true)
        }
    }

    @objc private func toggleSound() {
        store.settings.soundEnabled.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

@main
struct PineNotchMain {
    static func main() {
        // 全局忽略 SIGPIPE：防止 Unix socket (hook.sock) 或子进程 Pipe 对端超时断连时内核直接以信号 13 杀死整个进程
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
