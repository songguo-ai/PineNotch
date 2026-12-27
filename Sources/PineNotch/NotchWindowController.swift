import AppKit
import SwiftUI

private final class NotchPanel: NSPanel {
    var onEscapePressed: (() -> Void)?
    var onPasteImageShortcut: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// 解决无边框悬浮面板的输入框焦点与中文输入法切换：
    /// 悬停与弹卡仅用 orderFrontRegardless() 绝不抢前台焦点；仅在用户主动左键点击面板时由系统正常激活应用，
    /// 让 macOS TSM 完整接管输入法（支持 CapsLock / Ctrl+Space / Fn 切换中英文及中文候选框上屏）
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 {
            // 中文输入法正在组词时，Esc 优先交还输入法取消候选词，绝不直接收起灵动岛
            if let tv = firstResponder as? NSTextView, tv.hasMarkedText() {
                super.sendEvent(event)
                return
            }
            onEscapePressed?()
            return
        }
        if event.type == .keyDown && event.keyCode == 9 {
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == .command, onPasteImageShortcut?() == true {
                return
            }
        }
        if event.type == .leftMouseDown {
            let clickPoint = event.locationInWindow
            let hit = contentView?.hitTest(clickPoint)
            let isTextInputHit: Bool = {
                var cur = hit
                while let v = cur {
                    if v is NSTextField || v is NSTextView || v.enclosingScrollView?.documentView is NSTextView {
                        return true
                    }
                    cur = v.superview
                }
                return false
            }()
            // .nonactivatingPanel 确保悬停展开态下点击「↗ 跳转 / 确认 / 钉住 / 筛选」等所有按钮 0ms 首击即触发且零抢焦；
            // 仅当用户主动点击输入框（回复框 / 搜索框 / 设置输入框）时显式激活进程并成为 keyWindow，完整接管中文输入法
            if isTextInputHit {
                let wasInactive = !NSApp.isActive || !isKeyWindow
                if !NSApp.isActive {
                    if #available(macOS 14.0, *) {
                        NSApp.activate()
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
                if !isKeyWindow {
                    makeKeyAndOrderFront(nil)
                }
                if wasInactive {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if !self.isKeyWindow {
                            self.makeKeyAndOrderFront(nil)
                        }
                        if let hit = self.contentView?.hitTest(clickPoint),
                           hit is NSTextField || hit is NSTextView,
                           self.firstResponder !== hit {
                            self.makeFirstResponder(hit)
                        }
                    }
                }
            }
        }
        super.sendEvent(event)
    }
}

/// 允许悬停展开态（应用非前台激活时）首击即透传至 SwiftUI Button，杜绝“第一次点跳转/确认被系统吞掉”
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 纯原生 AppKit 鼠标悬停 + 文件/截图零拷贝拖放感应容器（支持文件 URL 与浏览器/截图内存图像，0 IPC 实时回报二维精准落点）
private final class HoverAndDropContainerView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?
    var onDragEntered: ((CGPoint, CGFloat) -> Void)?
    var onDragUpdated: ((CGPoint, CGFloat) -> Void)?
    var onDragExited: (() -> Void)?
    var onPayloadDropped: (([URL], [String], CGPoint, CGFloat) -> Void)?
    private var trackingArea: NSTrackingArea?
    /// 在 draggingEntered 一次性校验并缓存，draggingUpdated 120Hz 热路径零 Pasteboard IPC / 零大图内存拷贝
    private var currentDragAccepted: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }

    override func mouseDown(with event: NSEvent) {
        // 确保点击灵动岛内输入框时立刻成为 key window，首击即可打字回复
        window?.makeKey()
        super.mouseDown(with: event)
    }

    /// 零拷贝 UTI 类型探测：严禁在拖拽热路径调用 `pb.data(forType:)` 拉取几十 MB 原始图片字节！
    private func canAccept(_ pb: NSPasteboard) -> Bool {
        pb.availableType(from: [.fileURL, .png, .tiff]) != nil
    }

    /// 转换为与 SwiftUI `.coordinateSpace(name: "notchRoot")` 像素级 1:1 对齐的左上角坐标系
    private func topDownPointAndRatio(_ sender: NSDraggingInfo) -> (CGPoint, CGFloat) {
        let loc = convert(sender.draggingLocation, from: nil)
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let x = max(0, min(w, loc.x))
        let y = max(0, min(h, h - loc.y))
        return (CGPoint(x: x, y: y), x / w)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = canAccept(sender.draggingPasteboard)
        currentDragAccepted = ok
        guard ok else { return [] }
        let (pt, ratio) = topDownPointAndRatio(sender)
        onDragEntered?(pt, ratio)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard currentDragAccepted else { return [] }
        let (pt, ratio) = topDownPointAndRatio(sender)
        onDragUpdated?(pt, ratio)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        currentDragAccepted = false
        onDragExited?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        currentDragAccepted = false
        let (pt, ratio) = topDownPointAndRatio(sender)
        let pb = sender.draggingPasteboard
        let urls = (pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        var memImages: [String] = []
        if urls.isEmpty {
            if let path = saveDraggedImage(from: pb) {
                memImages.append(path)
            }
        }
        guard !urls.isEmpty || !memImages.isEmpty else {
            onDragExited?()
            return false
        }
        // 先回调业务解析落点并投递（此时 dropTargetRects 仍有效），再在 controller 内退出 isDropTargeted
        onPayloadDropped?(urls, memImages, pt, ratio)
        return true
    }

    private func saveDraggedImage(from pb: NSPasteboard) -> String? {
        var pngData: Data?
        if let raw = pb.data(forType: .png), !raw.isEmpty {
            pngData = raw
        } else if let raw = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: raw),
                  let converted = rep.representation(using: .png, properties: [:]) {
            pngData = converted
        }
        guard let pngData, !pngData.isEmpty else { return nil }
        let dir = PineNotchPaths.supportDir
            .appendingPathComponent("drop-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("drop-\(UUID().uuidString.prefix(8)).png")
        do {
            try pngData.write(to: url, options: .atomic)
            return url.path
        } catch {
            return nil
        }
    }
}

@MainActor
final class NotchWindowController: NSObject {
    private let store: NotchStore
    private let hotKeyManager = GlobalHotKeyManager()
    private var panel: NotchPanel?
    private var hostingView: FirstMouseHostingView<NotchView>?
    /// 松鼠挂件（PinePet）：独立透明穿透浮层，实时跟随胶囊底边
    private var petController: PinePetController?
    private var visibilityCoordinator: NotchVisibilityCoordinator?
    private var containerView: HoverAndDropContainerView?

    private var expandTimer: Timer?
    private var collapseTimer: Timer?
    private var autoPopCollapseTimer: Timer?
    private var whisperCollapseTimer: Timer?
    private var whisperFadeBorderTimer: Timer?
    private var quietFoldHoverTimer: Timer?
    private var shrinkFrameWorkItem: DispatchWorkItem?
    private var lastAutoPopAt: Date = .distantPast
    private var globalClickMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var pointerInside = false
    /// 在 `panel.setFrame(...)` → 异步切换 `presentationMode` 窗口期内锁死 `mouseEntered`，彻底消灭幽灵悬停定时器把单卡叠影冲毁的竞态！
    private var isTransitioningPresentation = false
    /// 单调递增的状态切换令牌：防止连发 whisper / banner / expand / collapse 时过期的异步回调错位写回旧模式
    private var transitionToken: UInt64 = 0
    /// 主动收起（Esc / 按钮）且光标仍停留在刘海胶囊内时，锁死原地悬停展开，直到鼠标真正移出胶囊后再恢复（根治 Esc 反弹炸开）
    private var suppressHoverUntilPointerLeaves = false
    /// 用户主动点击打开的阅读单卡（duration == nil）：鼠标移开卡片阅读文字时绝不 0.32s 闪关，点击外部 / 按 Esc / 点按钮才收起
    private var isBannerPinnedForReading = false

    private var currentScreen: NSScreen
    private var geometry: NotchGeometry

    init(store: NotchStore) {
        self.store = store
        let screen = Self.preferredScreen()
        self.currentScreen = screen
        self.geometry = Self.computeGeometry(for: screen)
        super.init()

        self.store.onRequestBannerPop = { [weak self] height, duration in
            self?.popBanner(height: height, duration: duration)
        }
        self.store.onRequestWhisper = { [weak self] duration in
            self?.showWhisper(duration: duration)
        }
        self.store.onRequestExpandFull = { [weak self] in
            self?.expandNow(haptic: true)
        }
        self.store.onRequestCollapse = { [weak self] in
            self?.collapseNow(restoreFocus: true)
        }
        self.store.onRequestCollapseWithoutRestore = { [weak self] in
            self?.collapseNow(restoreFocus: false)
        }
        self.store.onPrepareDeliveryFocus = { [weak self] passThroughMouse in
            guard let self, let panel = self.panel else { return }
            panel.makeFirstResponder(nil)
            if passThroughMouse {
                panel.ignoresMouseEvents = true
            }
        }
        self.store.onFinishDeliveryFocus = { [weak self] in
            self?.panel?.ignoresMouseEvents = false
        }
        self.store.onActivateForKeyboardInput = { [weak self] in
            self?.activatePanelForKeyboardInput()
        }
    }

    func show() {
        if let existing = panel {
            existing.orderFrontRegardless()
            return
        }
        let initialFrame = collapsedFrame(for: currentScreen)
        // 使用 .nonactivatingPanel：让 SwiftUI 按钮在非激活悬停态下 100% 首击即响应（绝不吞第一下点击、绝不抢前台窗口焦点）；
        // 当用户真正点击输入框（NSTextView / NSTextField）时，由 NotchPanel.sendEvent 与 ReplyNSTextView 主动激活进程并成为 keyWindow，完整支持中文输入法
        let panel = NotchPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // 层级设为 mainMenuWindow + 5 (29)：严格高于 macOS 全屏/分屏顶部的黑色刘海挡条（实测为 26），
        // 同时远低于系统弹出菜单、Tooltip 与中文输入法候选窗（popUpMenu = 101），彻底杜绝全屏/分屏下顶栏被遮黑
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 5)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = false
        panel.onEscapePressed = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // 逐层退出：先退出全文阅读 / 设置页 / 空回复框，再次按 Esc 才收起整个灵动岛
                if !self.store.handleEscape() {
                    self.collapseNow()
                }
            }
        }
        panel.onPasteImageShortcut = { [weak self] in
            guard let self else { return false }
            return self.store.handlePasteImageShortcut()
        }

        let container = HoverAndDropContainerView(frame: NSRect(origin: .zero, size: initialFrame.size))
        container.autoresizingMask = [.width, .height]
        container.onMouseEntered = { [weak self] in self?.handleMouseEntered() }
        container.onMouseExited = { [weak self] in self?.handleMouseExited() }
        container.onDragEntered = { [weak self] pt, xRatio in self?.handleDragEntered(point: pt, xRatio: xRatio) }
        container.onDragUpdated = { [weak self] pt, xRatio in self?.handleDragUpdated(point: pt, xRatio: xRatio) }
        container.onDragExited = { [weak self] in self?.handleDragExited() }
        container.onPayloadDropped = { [weak self] urls, memImgs, pt, xRatio in
            guard let self else { return }
            let zone = self.resolveDropZone(at: pt, xRatio: xRatio)
            self.handleDragExited()
            self.store.handleDroppedFiles(urls, memoryImagePaths: memImgs, zone: zone)
        }

        let hosting = FirstMouseHostingView(rootView: makeRootView())
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        panel.contentView = container
        panel.orderFrontRegardless()

        self.panel = panel
        self.containerView = container
        self.hostingView = hosting

        // 松鼠挂件浮层：默认 100% 鼠标穿透，仅在松鼠 / 松果命中区短暂拦截
        self.petController = PinePetController(store: store, requestCollapse: { [weak self] in
            guard let self, self.store.presentationMode.isOpen else { return }
            self.collapseNow()
        }) { [weak self] in
            self?.pinePetCapsule()
        }

        hotKeyManager.onTrigger = { [weak self] in
            self?.triggerBlindQuickReply()
        }
        _ = hotKeyManager.apply(presetRaw: store.settings.globalHotKeyPreset)

        observeSystemEvents()
    }

    func cleanup() {
        visibilityCoordinator?.stop()
        visibilityCoordinator = nil
        petController?.cleanup()
        petController = nil
        hotKeyManager.unregisterAll()
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = globalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    @discardableResult
    func reloadGlobalHotKey() -> Bool {
        let ok = hotKeyManager.apply(presetRaw: store.settings.globalHotKeyPreset)
        let preset = GlobalHotKeyManager.Preset(rawValue: store.settings.globalHotKeyPreset) ?? .cmdShiftSpace
        if !ok && preset != .off {
            store.showToast("快捷键 \(preset.displayLabel) 已被其他应用占用，请在设置切换组合键", isWarning: true, duration: 4.0)
        } else if preset == .off {
            store.showToast("已关闭全局快捷键呼出", duration: 1.8)
        } else {
            store.showToast("已绑定全局快捷键 \(preset.displayLabel) ✓", duration: 2.0)
        }
        return ok
    }

    /// 全局快捷键盲操呼出：已展开则秒收并归还焦点；未展开则瞬间拉开并自动聚焦最新待回复输入框
    func triggerBlindQuickReply() {
        if store.presentationMode.isOpen {
            collapseNow(restoreFocus: true)
            return
        }
        let hasInputTarget = store.prepareBlindQuickReply()
        expandNow(haptic: true)
        if hasInputTarget {
            activatePanelForKeyboardInput()
        }
    }

    private func activatePanelForKeyboardInput() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, let panel = self.panel, self.store.presentationMode.isOpen else { return }
            if !NSApp.isActive {
                if #available(macOS 14.0, *) {
                    NSApp.activate()
                }
                NSApp.activate(ignoringOtherApps: true)
            }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// 菜单栏直达设置页某一组（如松鼠挂件）：展开面板 → 打开设置 → 滚动到该组
    func openSettings(anchor: String) {
        store.showSettingsOverlay = true
        if store.presentationMode != .expanded { expandNow(haptic: false) }
        store.pendingSettingsAnchor = anchor
    }

    func toggleExpanded() {
        if store.presentationMode == .expanded {
            collapseNow()
        } else {
            expandNow(haptic: true)
        }
    }

    private func makeRootView() -> NotchView {
        NotchView(
            store: store,
            geometry: geometry,
            onSelectSession: { [weak self] item in
                let weakStore = self?.store
                self?.collapseNow(restoreFocus: false)
                WindowActivator.activate(for: item) { hint in
                    Task { @MainActor in
                        weakStore?.showToast(hint, isWarning: true, duration: 3.6)
                        if self?.store.presentationMode == .collapsed {
                            self?.popBanner(height: 112, duration: 3.6)
                        }
                    }
                }
            },
            onOpenFile: { [weak self] path in
                WindowActivator.openFile(path)
                self?.collapseNow(restoreFocus: false)
            },
            onExpandFull: { [weak self] in
                self?.expandNow(haptic: true)
            },
            onCollapse: { [weak self] in
                self?.collapseNow()
            },
            onBannerHeightMeasured: { [weak self] measured in
                self?.syncBannerHeight(measured)
            },
            onExpandedHeightMeasured: { [weak self] measured in
                self?.syncExpandedHeight(measured)
            },
            onHotKeyPresetChanged: { [weak self] in
                _ = self?.reloadGlobalHotKey()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
    }

    /// 根据单卡轻弹态的实际渲染高度动态贴合 NSPanel 尺寸：
    /// 变高时先扩窗再弹簧展开，变矮时先弹簧收缩再延迟缩窗，彻底杜绝动画中途底部圆角被窗口底边削平呈方块
    private func syncBannerHeight(_ measured: CGFloat) {
        guard let panel, case .banner(let currentH) = store.presentationMode else { return }
        let clamped = max(112, min(468, ceil(measured) + 4))
        let panelMismatch = abs(panel.frame.height - clamped) >= 2
        guard abs(clamped - currentH) >= 2 || panelMismatch else { return }
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil

        if clamped > currentH {
            if panel.frame.height < clamped {
                panel.setFrame(bannerFrame(for: currentScreen, height: clamped), display: true)
            }
            withAnimation(NotchMotion.resizeShell) {
                store.presentationMode = .banner(clamped)
            }
            petController?.notifyCapsuleChanged()
        } else {
            if abs(clamped - currentH) >= 2 {
                withAnimation(NotchMotion.resizeShell) {
                    store.presentationMode = .banner(clamped)
                }
                petController?.notifyCapsuleChanged()
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, let panel = self.panel,
                      case .banner(let latestH) = self.store.presentationMode else { return }
                panel.setFrame(self.bannerFrame(for: self.currentScreen, height: latestH), display: true)
            }
            shrinkFrameWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
    }

    /// 根据全展开面板的实际渲染内容高度在 [expandedMinHeight, expandedMaxHeight] 范围内动态伸缩：
    /// 内容少时自动收紧无多余黑底，内容超限时平滑锁定上限并滚动；扩窗先放画布、缩窗延后 0.28s 防圆角削平
    private func syncExpandedHeight(_ measured: CGFloat) {
        guard let panel, store.presentationMode == .expanded else { return }
        let effectiveMinH: CGFloat = geometry.expandedMinHeight
        let clamped = max(effectiveMinH, min(geometry.expandedMaxHeight, ceil(measured) + 4))
        let currentH = store.expandedHeight
        let panelMismatch = abs(panel.frame.height - clamped) >= 2
        guard abs(clamped - currentH) >= 2 || panelMismatch else { return }
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil

        if clamped > currentH {
            if panel.frame.height < clamped {
                panel.setFrame(expandedFrame(for: currentScreen, height: clamped), display: true)
            }
            withAnimation(NotchMotion.resizeShell) {
                store.expandedHeight = clamped
            }
            petController?.notifyCapsuleChanged()
        } else {
            if abs(clamped - currentH) >= 2 {
                withAnimation(NotchMotion.resizeShell) {
                    store.expandedHeight = clamped
                }
                petController?.notifyCapsuleChanged()
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, let panel = self.panel, self.store.presentationMode == .expanded else { return }
                panel.setFrame(self.expandedFrame(for: self.currentScreen, height: self.store.expandedHeight), display: true)
            }
            shrinkFrameWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
        }
    }

    // MARK: - 拖拽文件/截图到刘海：零拷贝实时命中「暂存架 / 默认会话 / 下方任意指定会话卡片」

    private func resolveDropZone(at point: CGPoint, xRatio: CGFloat) -> NotchDropZone {
        let rects = store.dropTargetRects

        // 1. 顶部固定双落点条最高优先级（位于 ScrollView 之上，绝不被滚出视口的卡片截胡）
        if let shelfRect = rects[.shelf], shelfRect.insetBy(dx: -4, dy: -4).contains(point) {
            return .shelf
        }
        if store.preferredDropReplyTarget != nil,
           let defaultRect = rects[.replyDefault],
           defaultRect.insetBy(dx: -4, dy: -4).contains(point) {
            return .replyDefault
        }

        // 2. 下方会话卡片区精准二维命中（严格限制在 ScrollView 可见视口内，并轻微扩张垂直容差覆盖卡片间 8px 缝隙防闪烁）
        if store.selectedTab == .sessions && !store.showSettingsOverlay {
            let viewport = store.dropScrollViewportRect
            let hasViewport = viewport.width > 10 && viewport.height > 10
            if !hasViewport || viewport.contains(point) {
                var bestMatch: (id: String, distY: CGFloat)? = nil
                for (zone, rawRect) in rects {
                    guard case .session(let sid) = zone else { continue }
                    let clipped = hasViewport ? rawRect.intersection(viewport) : rawRect
                    guard !clipped.isNull, clipped.width > 10, clipped.height > 8 else { continue }
                    if clipped.insetBy(dx: -6, dy: -4).contains(point) {
                        let distY = abs(point.y - clipped.midY)
                        if bestMatch == nil || distY < bestMatch!.distY {
                            bestMatch = (sid, distY)
                        }
                    }
                }
                if let hit = bestMatch {
                    return .session(hit.id)
                }
            }
        }

        // 3. 暂存架页面空白区直接归属暂存架
        if store.selectedTab == .shelf && !store.showSettingsOverlay {
            return .shelf
        }

        // 4. 展开动画前 50ms 尚未测完矩形或停在顶部边沿时，按左右半区优雅回退
        guard store.preferredDropReplyTarget != nil else { return .shelf }
        if point.y < 120 {
            return xRatio >= 0.48 ? .replyDefault : .shelf
        }
        // 光标已进入下方会话卡片列表空隙：保留上一张命中的卡片，否则回落默认会话
        if case .session = store.activeDropZone {
            return store.activeDropZone
        }
        return .replyDefault
    }

    private func handleDragEntered(point: CGPoint, xRatio: CGFloat) {
        if store.showSettingsOverlay || store.selectedTab == .quotas {
            store.showSettingsOverlay = false
            store.selectedTab = .sessions
        }
        store.isDropTargeted = true
        store.activeDropZone = resolveDropZone(at: point, xRatio: xRatio)
        expandNow(haptic: true)
    }

    private func handleDragUpdated(point: CGPoint, xRatio: CGFloat) {
        // Spring-loaded 弹簧展开：拖着图片悬停在底部「其余静默会话」折叠条上 0.42s 自动展开供选卡
        if !store.isQuietSessionsExpanded,
           let foldRect = store.dropQuietFoldButtonRect,
           foldRect.insetBy(dx: -4, dy: -4).contains(point) {
            if quietFoldHoverTimer == nil {
                quietFoldHoverTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.store.isDropTargeted, !self.store.isQuietSessionsExpanded else { return }
                        self.quietFoldHoverTimer = nil
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                        withAnimation(.easeInOut(duration: 0.16)) {
                            self.store.isQuietSessionsExpanded = true
                        }
                    }
                }
            }
        } else if quietFoldHoverTimer != nil {
            quietFoldHoverTimer?.invalidate()
            quietFoldHoverTimer = nil
        }

        let nextZone = resolveDropZone(at: point, xRatio: xRatio)
        if store.activeDropZone != nextZone {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            store.activeDropZone = nextZone
        }
    }

    private func handleDragExited() {
        quietFoldHoverTimer?.invalidate()
        quietFoldHoverTimer = nil
        store.isDropTargeted = false
    }

    // MARK: - 刘海横向轻通知（仅在折叠胶囊左右平滑拉长 ~2.3s 轻提示后温柔缩回，零遮挡顶栏）

    private func showWhisper(duration: TimeInterval) {
        guard let panel else { return }
        guard store.presentationMode.isCompactCapsule, !store.isTypingReply, store.whisperNotice != nil else { return }

        transitionToken &+= 1
        let token = transitionToken
        whisperCollapseTimer?.invalidate()
        whisperCollapseTimer = nil
        whisperFadeBorderTimer?.invalidate()
        whisperFadeBorderTimer = nil
        expandTimer?.invalidate()
        expandTimer = nil
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }

        let safeDuration = max(1.4, min(4.5, duration))
        let targetFrame = whisperFrame(for: currentScreen)
        if store.presentationMode == .collapsed {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            store.isPrehover = false
            isTransitioningPresentation = true
            // 先静默扩宽透明画布（保持高度不变、视觉 0px 跳变），下一帧再触发 120Hz 左右液态拉长与金属发丝边浮现
            panel.setFrame(targetFrame, display: true)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isTransitioningPresentation = false
                guard self.transitionToken == token,
                      self.store.presentationMode == .collapsed,
                      self.store.whisperNotice != nil else { return }
                withAnimation(NotchMotion.expandShell) {
                    self.store.setPresentationMode(.whisper)
                }
                withAnimation(.easeOut(duration: 0.28)) {
                    self.store.whisperBorderOpacity = 1.0
                }
            }
        } else {
            panel.setFrame(targetFrame, display: true)
            withAnimation(.easeOut(duration: 0.22)) {
                store.whisperBorderOpacity = 1.0
            }
        }

        // 临近收回前 0.62s 提前将金属发丝边柔和淡出至 0，随后纯黑胶囊再吸回刘海（渐变消失）
        let fadeLead = max(0.75, safeDuration - 0.62)
        whisperFadeBorderTimer = Timer.scheduledTimer(withTimeInterval: fadeLead, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.transitionToken == token, self.store.presentationMode == .whisper, !self.pointerInside else { return }
                withAnimation(.easeOut(duration: 0.56)) {
                    self.store.whisperBorderOpacity = 0.0
                }
            }
        }

        whisperCollapseTimer = Timer.scheduledTimer(withTimeInterval: safeDuration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.transitionToken == token, self.store.presentationMode == .whisper else { return }
                if let panel = self.panel, panel.frame.contains(NSEvent.mouseLocation) {
                    self.pointerInside = true
                    withAnimation(.easeOut(duration: 0.18)) {
                        self.store.whisperBorderOpacity = 1.0
                    }
                    return
                }
                self.retractWhisperNow()
            }
        }
    }

    private func retractWhisperNow() {
        whisperCollapseTimer?.invalidate()
        whisperCollapseTimer = nil
        whisperFadeBorderTimer?.invalidate()
        whisperFadeBorderTimer = nil
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil
        guard store.presentationMode == .whisper else { return }
        transitionToken &+= 1
        let token = transitionToken
        store.whisperBorderOpacity = 0.0
        withAnimation(NotchMotion.collapseShell) {
            store.setPresentationMode(.collapsed)
        }
        petController?.notifyCapsuleChanged()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel,
                  self.transitionToken == token,
                  self.store.presentationMode == .collapsed else { return }
            panel.setFrame(self.collapsedFrame(for: self.currentScreen), display: true)
        }
        shrinkFrameWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    // MARK: - 单卡轻弹（只弹出单个完成任务 / 单个焦点会话 / 单个审批，绝不展开无关会话列表）

    private func popBanner(height: CGFloat, duration: TimeInterval?) {
        guard let panel else { return }
        // 用户正在打字回复时，禁止后台事件强行重置窗口尺寸或打断输入法焦点
        if store.isTypingReply { return }

        autoPopCollapseTimer?.invalidate()
        autoPopCollapseTimer = nil
        whisperCollapseTimer?.invalidate()
        whisperCollapseTimer = nil
        whisperFadeBorderTimer?.invalidate()
        whisperFadeBorderTimer = nil
        collapseTimer?.invalidate()
        collapseTimer = nil
        expandTimer?.invalidate()
        expandTimer = nil
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil
        store.isPrehover = false

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        lastAutoPopAt = Date()
        isBannerPinnedForReading = (duration == nil)

        // 若用户已主动全展开主面板，保留主面板并在顶部显示横幅，不强制缩小打断浏览
        if store.presentationMode != .expanded {
            transitionToken &+= 1
            let token = transitionToken
            let clampedH = max(112, min(448, height))
            let wasCompact = store.presentationMode.isCompactCapsule
            if wasCompact {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                // 关键防竞态：setFrame 会同步重建 NSTrackingArea 并派发 mouseEntered，必须先锁住 isTransitioningPresentation
                // 彻底防止 handleMouseEntered 误判仍在 collapsed 而种下幽灵 expandTimer 0.3s 后叠影冲毁单卡！
                isTransitioningPresentation = true
                panel.setFrame(bannerFrame(for: currentScreen, height: clampedH), display: true)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isTransitioningPresentation = false
                    guard self.transitionToken == token else { return }
                    withAnimation(NotchMotion.expandShell) {
                        self.store.setPresentationMode(.banner(clampedH))
                    }
                    self.petController?.notifyCapsuleChanged()
                }
            } else {
                if panel.frame.height < clampedH {
                    panel.setFrame(bannerFrame(for: currentScreen, height: clampedH), display: true)
                }
                withAnimation(NotchMotion.resizeShell) {
                    store.setPresentationMode(.banner(clampedH))
                }
                if panel.frame.height > clampedH {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, let panel = self.panel,
                              case .banner(let latestH) = self.store.presentationMode else { return }
                        panel.setFrame(self.bannerFrame(for: self.currentScreen, height: latestH), display: true)
                    }
                    shrinkFrameWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
                }
            }
        }

        if let duration {
            autoPopCollapseTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let panel = self.panel, panel.frame.contains(NSEvent.mouseLocation) {
                        self.pointerInside = true
                        return
                    }
                    guard !self.pointerInside,
                          !self.store.hasBlockingInteraction,
                          !self.store.isDeliveringReply,
                          self.store.justSentBannerId == nil,
                          !self.store.isDropTargeted,
                          !self.hasOpenPopupMenu,
                          self.store.presentationMode.isBanner else { return }
                    self.collapseNow()
                }
            }
        }
    }

    // MARK: - 三段式悬停（收起态悬停展开全量面板；单卡轻弹态悬停仅锁住阅读不误切换）

    private func handleMouseEntered() {
        pointerInside = true
        collapseTimer?.invalidate()
        collapseTimer = nil
        autoPopCollapseTimer?.invalidate()
        autoPopCollapseTimer = nil
        whisperCollapseTimer?.invalidate()
        whisperCollapseTimer = nil
        whisperFadeBorderTimer?.invalidate()
        whisperFadeBorderTimer = nil

        // 正在从胶囊态切换到 banner / whisper / expanded 的帧过渡期间，严禁重种幽灵 expandTimer！
        guard !isTransitioningPresentation else { return }
        // 若用户刚在胶囊上方按 Esc 或主动收起，必须等鼠标先离开刘海区才重新允许悬停展开，彻底根治原地反弹！
        if suppressHoverUntilPointerLeaves { return }
        guard store.presentationMode.isCompactCapsule else { return }
        // 仅在刚收起到折叠胶囊又立刻移回时取消“缩回胶囊 frame”任务；绝不取消展开态/横幅态的透明窗口缩矮贴合任务
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil

        // Whisper 横向轻通知态：鼠标移入时仅冻结收回倒计时并维持金属发丝边亮度，
        // 绝不暴力展开整个大面板，方便用户从容点击窄胶囊下拉聚焦单卡！
        if store.presentationMode == .whisper {
            expandTimer?.invalidate()
            expandTimer = nil
            withAnimation(.easeOut(duration: 0.16)) {
                store.whisperBorderOpacity = 1.0
            }
            return
        }

        // 折叠态右耳存在可点击的 ⚠️ / 🔔 / 💬 / ✓ 徽标且鼠标落在右耳区时：彻底禁止悬停抢先炸开大面板（防止吃掉点击并误触顶栏 👁 / 🗑），
        // 让用户从容瞄准点击直出聚焦单卡；鼠标移到左耳或中区仍保持极速悬停展开完整大面板！
        let hasRightEarBadge = store.hasBlockingAlert
            || store.orcaNeedsYouCount > 0
            || store.errorSessionCount > 0
            || store.totalUnreadCount > 0
            || store.fyiCompletedCount > 0
        let inRightEar: Bool = {
            guard hasRightEarBadge, let panel else { return false }
            let localX = NSEvent.mouseLocation.x - panel.frame.minX
            return localX >= panel.frame.width * 0.54
        }()
        if inRightEar {
            expandTimer?.invalidate()
            expandTimer = nil
            return
        }

        store.isPrehover = true
        let delay = max(0.06, min(0.45, store.settings.hoverDelaySeconds))
        expandTimer?.invalidate()
        expandTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.expandNow(haptic: true)
            }
        }
    }

    private var hasOpenPopupMenu: Bool {
        NSApp.windows.contains { w in
            w !== panel && w.isVisible && w.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
        }
    }

    private func handleMouseExited() {
        pointerInside = false
        suppressHoverUntilPointerLeaves = false
        expandTimer?.invalidate()
        expandTimer = nil
        store.isPrehover = false

        // Whisper 态鼠标移入暂停了倒计时但最终未点击：先淡出金属发丝边，0.45s 后柔和缩回普通折叠态
        if store.presentationMode == .whisper {
            withAnimation(.easeOut(duration: 0.30)) {
                store.whisperBorderOpacity = 0.0
            }
            whisperCollapseTimer?.invalidate()
            whisperCollapseTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.pointerInside, self.store.presentationMode == .whisper else { return }
                    self.retractWhisperNow()
                }
            }
            return
        }

        guard store.presentationMode.isOpen,
              !store.hasBlockingInteraction,
              !store.isDeliveringReply,
              store.justSentBannerId == nil,
              !store.isDropTargeted,
              !hasOpenPopupMenu else { return }

        // 用户主动点击打开的聚焦单卡（Whisper / 🔔 / 💬 / ⚠️ / ✓）：移开鼠标方便无遮挡阅读，绝不 0.32s 闪关（点外部/按 Esc/点按钮关闭）
        if store.presentationMode.isBanner && isBannerPinnedForReading {
            return
        }

        collapseTimer?.invalidate()
        let exitDelay: TimeInterval = store.presentationMode.isBanner ? 1.50 : 0.28
        collapseTimer = Timer.scheduledTimer(withTimeInterval: exitDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // 防止点击「压缩/存盘/接续」Menu 后 NSTrackingArea 假性触发 mouseExited 导致面板突然闪收断档
                if let panel = self.panel, panel.frame.contains(NSEvent.mouseLocation) {
                    self.pointerInside = true
                    return
                }
                guard !self.pointerInside,
                      !self.store.hasBlockingInteraction,
                      !self.store.isDeliveringReply,
                      self.store.justSentBannerId == nil,
                      !self.hasOpenPopupMenu else { return }
                self.collapseNow()
            }
        }
    }

    private func expandNow(haptic: Bool) {
        guard let panel else { return }
        expandTimer?.invalidate()
        expandTimer = nil
        autoPopCollapseTimer?.invalidate()
        autoPopCollapseTimer = nil
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        if store.presentationMode == .expanded { return }

        if haptic {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }

        let wasCompact = store.presentationMode.isCompactCapsule
        let initialH = store.estimatedExpandedHeight(
            minHeight: geometry.expandedMinHeight,
            maxHeight: geometry.expandedMaxHeight,
            headerHeight: geometry.expandedHeaderHeight
        )
        store.expandedHeight = initialH

        if wasCompact {
            transitionToken &+= 1
            let token = transitionToken
            isTransitioningPresentation = true
            // 先扩出透明 NSPanel 画布并保持胶囊居中不动，下一帧再启动单一液态容器 120Hz 弹簧展开，杜绝首帧跳变与竞态
            panel.setFrame(expandedFrame(for: currentScreen, height: initialH), display: true)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isTransitioningPresentation = false
                guard self.transitionToken == token else { return }
                withAnimation(NotchMotion.expandShell) {
                    self.store.setPresentationMode(.expanded)
                }
                self.petController?.notifyCapsuleChanged()
            }
        } else {
            if panel.frame.height < initialH {
                panel.setFrame(expandedFrame(for: currentScreen, height: initialH), display: true)
            }
            withAnimation(NotchMotion.resizeShell) {
                store.setPresentationMode(.expanded)
            }
            if panel.frame.height > initialH {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let panel = self.panel, self.store.presentationMode == .expanded else { return }
                    panel.setFrame(self.expandedFrame(for: self.currentScreen, height: self.store.expandedHeight), display: true)
                }
                shrinkFrameWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
            }
        }
    }

    private func collapseNow(restoreFocus: Bool = true) {
        guard store.presentationMode != .collapsed else { return }
        transitionToken &+= 1
        let token = transitionToken
        expandTimer?.invalidate()
        expandTimer = nil
        collapseTimer?.invalidate()
        collapseTimer = nil
        autoPopCollapseTimer?.invalidate()
        autoPopCollapseTimer = nil
        whisperCollapseTimer?.invalidate()
        whisperCollapseTimer = nil
        whisperFadeBorderTimer?.invalidate()
        whisperFadeBorderTimer = nil
        quietFoldHoverTimer?.invalidate()
        quietFoldHoverTimer = nil
        isTransitioningPresentation = false
        isBannerPinnedForReading = false
        store.isPrehover = false
        store.isDropTargeted = false
        store.isTypingReply = false

        // 先释放输入框第一响应者，若此前因岛内输入激活了 PineNotch，则温和归还前台焦点给原应用
        panel?.makeFirstResponder(nil)
        if restoreFocus && NSApp.isActive,
           let prevApp = store.lastExternalApp,
           !prevApp.isTerminated {
            prevApp.activate(options: [])
        }

        let collapsedTarget = collapsedFrame(for: currentScreen)
        let cursorStillInCollapsed = collapsedTarget.contains(NSEvent.mouseLocation)
        suppressHoverUntilPointerLeaves = cursorStillInCollapsed
        isTransitioningPresentation = true

        withAnimation(NotchMotion.collapseShell) {
            store.setPresentationMode(.collapsed)
        }
        petController?.notifyCapsuleChanged()

        let work = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel else { return }
            defer { self.isTransitioningPresentation = false }
            guard self.transitionToken == token, self.store.presentationMode == .collapsed else { return }
            panel.ignoresMouseEvents = false
            let target = self.collapsedFrame(for: self.currentScreen)
            self.suppressHoverUntilPointerLeaves = target.contains(NSEvent.mouseLocation)
            panel.setFrame(target, display: true)
            if self.suppressHoverUntilPointerLeaves {
                // 兜底监听：若鼠标最终未移出又从外部事件触发，通过短暂复查确认离岛后解封
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, self.suppressHoverUntilPointerLeaves else { return }
                    if !self.collapsedFrame(for: self.currentScreen).contains(NSEvent.mouseLocation) {
                        self.suppressHoverUntilPointerLeaves = false
                    }
                }
            }
        }
        shrinkFrameWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    // MARK: - 屏幕几何与物理刘海中心精确对齐

    private static func preferredScreen() -> NSScreen {
        if AppSettings.shared.displayScreenMode == "main" {
            return NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
        }
        if let notched = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil || $0.auxiliaryTopRightArea != nil }) {
            return notched
        }
        return NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    }

    private static func computeGeometry(for screen: NSScreen) -> NotchGeometry {
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let hasNotch = (left != nil && right != nil)
        let notchW: CGFloat = hasNotch ? max(160, screen.frame.width - left!.width - right!.width) : 0
        let notchH: CGFloat = hasNotch ? max(32, screen.safeAreaInsets.top) : 28

        let collapsedBodyW: CGFloat = hasNotch ? (notchW + 152) : 212
        let collapsedH: CGFloat = hasNotch ? max(33, notchH) : 26

        return NotchGeometry(
            hasNotch: hasNotch,
            physicalNotchWidth: notchW,
            physicalNotchHeight: notchH,
            collapsedBodyWidth: collapsedBodyW,
            collapsedHeight: collapsedH,
            expandedBodyWidth: min(588, screen.frame.width - 44),
            expandedMinHeight: 128,
            expandedMaxHeight: min(560, max(460, floor(screen.frame.height * 0.58))),
            notchClearance: hasNotch ? (notchW + 22) : 0
        )
    }

    /// 供松鼠挂件读取的黑色胶囊真实几何（与 NotchView 外壳尺寸同源）
    func pinePetCapsule() -> PinePetCapsule? {
        guard let panel else { return nil }
        let screen = currentScreen
        let cx = notchCenterX(on: screen)
        let resolved = NotchShellPolicy.resolve(
            mode: store.presentationMode,
            whisperNotice: store.whisperNotice,
            isDropTargeted: store.isDropTargeted,
            activeDropZoneIsAI: store.activeDropZone.isAI,
            whisperBorderOpacity: store.whisperBorderOpacity
        )
        let expandedDisplayH = max(geometry.expandedMinHeight, min(geometry.expandedMaxHeight, store.expandedHeight))
        let windowWidth = resolved.slot.windowWidth(in: geometry)
        let height = resolved.slot.height(in: geometry, expandedDisplayHeight: expandedDisplayH)
        let radius = resolved.slot.bottomRadius
        let shoulder = resolved.slot.shoulder(in: geometry)
        let isOpen = !resolved.slot.isCompactCapsule
        let isWhisper = resolved.slot.isWhisper
        let top = screen.frame.maxY
        let rightEarDX: CGFloat = geometry.hasNotch
            ? geometry.physicalNotchWidth / 2 + geometry.collapsedEarWidth / 2
            : geometry.collapsedBodyWidth / 2 - 24
        let maxWidth = max(geometry.expandedWindowWidth, geometry.whisperWindowWidth, geometry.collapsedWindowWidth)
        // 单一几何真源：直接使用 NotchView 真实黑色 LiquidNotchShape 本体上报的渲染底边与宽度，
        // 绝不再拿预留 560pt 的透明 NSPanel 外框 minY 当底边，彻底根治展开态悬空 150pt 脱节！
        let edge = PinePetAnchorMath.resolvedCapsuleEdge(
            panelFrame: panel.frame,
            shell: PinePetAnchors.shell,
            expectedIsOpen: isOpen,
            expectedIsWhisper: isWhisper,
            fallbackCenterX: cx,
            fallbackTopY: top,
            fallbackBodyWidth: max(40, windowWidth - shoulder * 2),
            fallbackHeight: height,
            fallbackBottomRadius: radius
        )
        return PinePetCapsule(
            screenFrame: screen.frame,
            centerX: edge.centerX,
            topY: top,
            bottomY: edge.bottomY,
            bodyWidth: edge.bodyWidth,
            bottomRadius: edge.bottomRadius,
            maxWindowWidth: maxWidth,
            collapsedWindowWidth: geometry.collapsedWindowWidth,
            collapsedHeight: geometry.collapsedHeight,
            rightEarDX: rightEarDX,
            isOpen: isOpen,
            isWhisper: isWhisper,
            panelVisible: panel.isVisible && panel.alphaValue > 0.01,
            backingScale: screen.backingScaleFactor,
            level: panel.level.rawValue,
            panelFrame: panel.frame
        )
    }

    private func notchCenterX(on screen: NSScreen) -> CGFloat {
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let notchMinX = screen.frame.minX + left.width
            let notchMaxX = screen.frame.maxX - right.width
            return (notchMinX + notchMaxX) / 2.0
        }
        return screen.frame.midX
    }

    private func collapsedFrame(for screen: NSScreen) -> NSRect {
        let cx = notchCenterX(on: screen)
        let w = geometry.collapsedWindowWidth
        let h = geometry.collapsedHeight
        return NSRect(x: round(cx - w / 2), y: screen.frame.maxY - h, width: w, height: h)
    }

    private func whisperFrame(for screen: NSScreen) -> NSRect {
        let cx = notchCenterX(on: screen)
        let w = geometry.whisperWindowWidth
        let h = geometry.collapsedHeight
        return NSRect(x: round(cx - w / 2), y: screen.frame.maxY - h, width: w, height: h)
    }

    private func bannerFrame(for screen: NSScreen, height: CGFloat) -> NSRect {
        let cx = notchCenterX(on: screen)
        let w = geometry.expandedWindowWidth
        return NSRect(x: round(cx - w / 2), y: screen.frame.maxY - height, width: w, height: height)
    }

    private func expandedFrame(for screen: NSScreen, height: CGFloat? = nil) -> NSRect {
        let cx = notchCenterX(on: screen)
        let w = geometry.expandedWindowWidth
        let h = max(geometry.expandedMinHeight, min(geometry.expandedMaxHeight, height ?? store.expandedHeight))
        return NSRect(x: round(cx - w / 2), y: screen.frame.maxY - h, width: w, height: h)
    }

    private func rebuildForScreenChange() {
        let screen = Self.preferredScreen()
        currentScreen = screen
        geometry = Self.computeGeometry(for: screen)
        hostingView?.rootView = makeRootView()
        guard let panel else { return }
        let target: NSRect = {
            switch store.presentationMode {
            case .collapsed: return collapsedFrame(for: screen)
            case .whisper: return whisperFrame(for: screen)
            case .banner(let h): return bannerFrame(for: screen, height: h)
            case .expanded: return expandedFrame(for: screen, height: store.expandedHeight)
            }
        }()
        panel.setFrame(target, display: true)
    }

    /// 由显隐协调器调用：隐藏前先收起；显示时刷新置顶顺序，防止系统全屏挡条覆盖灵动岛顶栏
    private func applyPanelVisibility(_ shown: Bool) {
        guard let panel else { return }
        if shown {
            panel.orderFrontRegardless()
        } else {
            if store.presentationMode.isOpen { collapseNow() }
            if panel.isVisible { panel.orderOut(nil) }
        }
    }

    private func observeSystemEvents() {
        // 换屏 / 分辨率 / 切 Space / 设置 / 休眠唤醒：统一交给显隐协调器，面板与挂件同一处决策、固定顺序下发
        if let panel {
            let coordinator = NotchVisibilityCoordinator(
                inputs: { [weak self] in
                    guard let self else {
                        return NotchVisibilityInputs(hideInFullscreen: false, menuBarVisible: true, hasBlockingInteraction: false, petEnabled: false)
                    }
                    let screen = self.currentScreen
                    return NotchVisibilityInputs(
                        hideInFullscreen: self.store.settings.hideInFullscreen,
                        menuBarVisible: (screen.frame.maxY - screen.visibleFrame.maxY) > 4,
                        hasBlockingInteraction: self.store.hasBlockingInteraction,
                        petEnabled: self.store.settings.petEnabled
                    )
                },
                rebuildGeometry: { [weak self] in self?.rebuildForScreenChange() },
                applyPanel: { [weak self] shown in self?.applyPanelVisibility(shown) },
                applyPet: { [weak self] event, decision in self?.petController?.syncVisibility(event, decision) },
                onWake: { [weak self] in self?.store.handleSystemWakeForUpdates() }
            )
            visibilityCoordinator = coordinator
            coordinator.start(panel: panel)
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                let insidePanel = panel.frame.contains(NSEvent.mouseLocation)
                if !insidePanel {
                    // 仅对被动自动弹出的单卡保留 1.5s 防误拍保护；用户主动点开的阅读单卡点击外部 0ms 立即干净收起
                    let inAutoPopGrace = self.store.presentationMode.isBanner
                        && !self.isBannerPinnedForReading
                        && Date().timeIntervalSince(self.lastAutoPopAt) < 1.5
                    if self.store.presentationMode.isOpen,
                       !self.hasOpenPopupMenu,
                       !self.store.isDeliveringReply,
                       !inAutoPopGrace {
                        self.collapseNow(restoreFocus: false)
                    }
                    // 在 Antigravity / Claude / Codex 窗口内点击（如切侧边栏会话）后 0.28s 立即探测焦点会话，秒弹上下文单卡
                    self.store.notifyExternalClick()
                }
            }
        }

        // 全局 + 本地 Esc 监听：.nonactivatingPanel 未激活聚焦时（单卡/主面板悬浮浏览）按 Esc 同样 100% 一键干净收起
        let handleEscKey: @MainActor () -> Bool = { [weak self] in
            guard let self, self.store.presentationMode.isOpen else { return false }
            if let tv = self.panel?.firstResponder as? NSTextView, tv.hasMarkedText() {
                return false
            }
            if !self.store.handleEscape() {
                self.collapseNow(restoreFocus: true)
            }
            return true
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor in _ = handleEscKey() }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            if MainActor.assumeIsolated({ handleEscKey() }) {
                return nil
            }
            return event
        }
    }
}
