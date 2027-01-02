import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// 从灵动岛直接向目标 Agent 发送回复或执行指令：
/// - 严格校验 macOS 辅助功能权限（AXIsProcessTrusted），绝不静默吞键或虚假提示“已发送”
/// - 精准匹配 `.regular` 桌面主应用（过滤 Helper/门禁进程），轮询等待窗口真正切到前台
/// - 严格的「目标会话一致性校验 + 左侧边栏自动切换 + 切换后二次核验」：
///   若未能确认当前前台会话就是你正在回复的那一条，**硬性拦截自动提交（绝不错发到别的会话）**，保留草稿并写入剪贴板
/// - 支持纯文字、纯图片、或「1~4 张图片 + 文字」一次性合并投递
enum DirectReplyExecutor {
    /// 当前进程是否已获得 macOS 辅助功能（Accessibility）授权
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// 触发系统辅助功能授权提示，并一键打开「系统设置 → 辅助功能」+ 访达高亮 `/Applications/PineNotch.app`
    @MainActor
    static func requestAccessibilityPermission(openSettings: Bool = true) {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if openSettings {
            let appURL = URL(
                fileURLWithPath: FileManager.default.fileExists(atPath: "/Applications/PineNotch.app")
                    ? "/Applications/PineNotch.app"
                    : Bundle.main.bundlePath
            )
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// 授权变更后一键重启当前应用
    @MainActor
    static func relaunchApp() {
        let appPath = FileManager.default.fileExists(atPath: "/Applications/PineNotch.app")
            ? "/Applications/PineNotch.app"
            : Bundle.main.bundlePath
        let escaped = appPath.replacingOccurrences(of: "'", with: "'\\''")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.35 && open '\(escaped)'"]
        try? proc.run()
        NSApp.terminate(nil)
    }

    static func copyOnly(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// 将本机图片同时以图像对象（TIFF/PNG）和文件 URL 写入剪贴板
    static func copyImage(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let image = NSImage(contentsOf: url) else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        var wrote = false
        if let tiff = image.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                pb.setData(png, forType: .png)
            }
            wrote = true
        }
        pb.writeObjects([url as NSURL])
        return wrote
    }

    /// 检查系统剪贴板当前是否包含图片
    static func clipboardHasImage() -> Bool {
        let pb = NSPasteboard.general
        if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
            return true
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let exts = Set(["png", "jpg", "jpeg", "webp", "gif", "heic"])
            return urls.contains { exts.contains($0.pathExtension.lowercased()) }
        }
        return false
    }

    /// 剪贴板当前是否为「纯图片」（不含普通待粘贴文本）——用于 ⌘V 智能附带截图而不干扰文字粘贴
    static func clipboardHasImageWithoutPlainText() -> Bool {
        guard clipboardHasImage() else { return false }
        let pb = NSPasteboard.general
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            let exts = [".png", ".jpg", ".jpeg", ".webp", ".gif", ".heic"]
            let lower = s.lowercased()
            if !exts.contains(where: { lower.hasSuffix($0) }) {
                return false
            }
        }
        return true
    }

    /// 把系统剪贴板当前图片落盘为临时 PNG 文件，供回复草稿与文字共存预览、并在发送时无损贴回目标窗口
    static func saveClipboardImageToTempFile() -> String? {
        let pb = NSPasteboard.general
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("pinenotch-drafts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var pngData: Data?
        if let rawPng = pb.data(forType: .png), !rawPng.isEmpty {
            pngData = rawPng
        } else if let rawTiff = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: rawTiff),
                  let converted = rep.representation(using: .png, properties: [:]) {
            pngData = converted
        } else if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let exts = Set(["png", "jpg", "jpeg", "webp", "gif", "heic"])
            if let imgURL = urls.first(where: { exts.contains($0.pathExtension.lowercased()) }),
               let img = NSImage(contentsOf: imgURL),
               let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let converted = rep.representation(using: .png, properties: [:]) {
                pngData = converted
            }
        }

        guard let pngData, !pngData.isEmpty else { return nil }
        let outURL = dir.appendingPathComponent("draft-\(UUID().uuidString.prefix(8)).png")
        do {
            try pngData.write(to: outURL, options: .atomic)
            return outURL.path
        } catch {
            return nil
        }
    }

    /// 统一安全投递入口：支持纯文字、纯图片、或「1~4 张图片 + 文字」合并发送，并强制校验目标会话防错发
    @MainActor
    static func sendCompositeToAgentWindow(
        vendor: AgentVendor,
        cwd: String?,
        text: String,
        imagePaths: [String],
        targetTitle: String? = nil,
        targetRawSessionId: String? = nil,
        returnToApp: NSRunningApplication? = nil,
        preferSilentBackground: Bool = true,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let validImages = imagePaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !trimmed.isEmpty || !validImages.isEmpty else {
            completion(false, "发送内容为空")
            return
        }

        // 构造全部可用于识别目标会话的候选标题（含 Antigravity 原始首问与 Codex Desktop state_5.sqlite 真实线程标题）
        var candidateTitles: [String] = []
        if let t = targetTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.hasPrefix("AGY-") {
            candidateTitles.append(t)
        }
        if vendor == .antigravity, let rawId = targetRawSessionId,
           let alt = AgentCollectors.antigravityFirstPromptTitle(convId: rawId),
           !alt.isEmpty, !candidateTitles.contains(alt) {
            candidateTitles.append(alt)
        }
        if vendor == .codex, let rawId = targetRawSessionId,
           let dbTitle = AgentCollectors.codexThreadTitle(sessionId: rawId),
           !dbTitle.isEmpty, !candidateTitles.contains(dbTitle) {
            candidateTitles.insert(dbTitle, at: 0)
        }
        let cwdName = cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        let displayTarget = candidateTitles.first ?? targetTitle ?? vendor.rawValue

        // Tier 1（仅限纯无头 CLI 会话）：
        // 若 Codex 桌面端（ChatGPT.app / com.openai.codex）正在运行，必须直发到桌面端真实会话窗口，
        // 严禁在后台另起 `codex exec resume` 脱离 app-server 产生隐形分叉或撞上地区门禁！
        if preferSilentBackground,
           vendor == .codex,
           !isCodexDesktopRunning(),
           let rawId = targetRawSessionId,
           isValidUUID(rawId) {
            DispatchQueue.global(qos: .userInitiated).async {
                if trySilentCodexResume(sessionId: rawId, cwd: cwd, prompt: trimmed, imagePaths: validImages) {
                    let imgNote = validImages.isEmpty ? "" : "（含 \(validImages.count) 张图）"
                    DispatchQueue.main.async {
                        completion(true, "已后台静默投递到 Codex「\(displayTarget)」\(imgNote) ✓")
                    }
                    return
                }
                // 若 CLI 不可用或启动异常，自动无缝降级到 GUI / 终端投递
                DispatchQueue.main.async {
                    deliverViaDesktopOrTerminal(
                        vendor: vendor,
                        cwd: cwd,
                        cwdName: cwdName,
                        trimmed: trimmed,
                        validImages: validImages,
                        candidateTitles: candidateTitles,
                        displayTarget: displayTarget,
                        targetRawSessionId: targetRawSessionId,
                        returnToApp: returnToApp,
                        preferSilentBackground: preferSilentBackground,
                        completion: completion
                    )
                }
            }
            return
        }

        deliverViaDesktopOrTerminal(
            vendor: vendor,
            cwd: cwd,
            cwdName: cwdName,
            trimmed: trimmed,
            validImages: validImages,
            candidateTitles: candidateTitles,
            displayTarget: displayTarget,
            targetRawSessionId: targetRawSessionId,
            returnToApp: returnToApp,
            preferSilentBackground: preferSilentBackground,
            completion: completion
        )
    }

    @MainActor
    private static func deliverViaDesktopOrTerminal(
        vendor: AgentVendor,
        cwd: String?,
        cwdName: String?,
        trimmed: String,
        validImages: [String],
        candidateTitles: [String],
        displayTarget: String,
        targetRawSessionId: String?,
        returnToApp: NSRunningApplication?,
        preferSilentBackground: Bool,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        guard let targetApp = resolveTargetApp(vendor: vendor) else {
            if !trimmed.isEmpty { copyOnly(trimmed) }
            completion(false, "未找到运行中的 \(vendor.rawValue) 窗口，内容已保留在剪贴板")
            return
        }

        let appName = targetApp.localizedName ?? vendor.rawValue
        let isTerm = isTerminalApp(targetApp)

        // Tier 2（真·0 切窗 0 剪贴板）：当目标是 iTerm2 / Terminal.app 且纯文字时，若能唯一匹配对应 Tab 则直接静默写入
        if preferSilentBackground, isTerm, validImages.isEmpty, !trimmed.isEmpty {
            let bundleId = targetApp.bundleIdentifier ?? ""
            DispatchQueue.global(qos: .userInitiated).async {
                if trySilentTerminalInject(
                    bundleId: bundleId,
                    text: trimmed,
                    candidateTitles: candidateTitles,
                    cwdName: cwdName
                ) {
                    DispatchQueue.main.async {
                        completion(true, "已后台静默写入终端「\(displayTarget)」✓")
                    }
                    return
                }
                DispatchQueue.main.async {
                    deliverViaFastForegroundGUI(
                        targetApp: targetApp,
                        vendor: vendor,
                        cwdName: cwdName,
                        trimmed: trimmed,
                        validImages: validImages,
                        candidateTitles: candidateTitles,
                        displayTarget: displayTarget,
                        targetRawSessionId: targetRawSessionId,
                        returnToApp: returnToApp,
                        appName: appName,
                        isTerm: isTerm,
                        completion: completion
                    )
                }
            }
            return
        }

        deliverViaFastForegroundGUI(
            targetApp: targetApp,
            vendor: vendor,
            cwdName: cwdName,
            trimmed: trimmed,
            validImages: validImages,
            candidateTitles: candidateTitles,
            displayTarget: displayTarget,
            targetRawSessionId: targetRawSessionId,
            returnToApp: returnToApp,
            appName: appName,
            isTerm: isTerm,
            completion: completion
        )
    }

    /// Tier 3（极速状态感知闪切）：后台预检预切 + 轮询确认粘贴入框即回车 + 轮询确认清空即自动归位
    @MainActor
    private static func deliverViaFastForegroundGUI(
        targetApp: NSRunningApplication,
        vendor: AgentVendor,
        cwdName: String?,
        trimmed: String,
        validImages: [String],
        candidateTitles: [String],
        displayTarget: String,
        targetRawSessionId: String?,
        returnToApp: NSRunningApplication?,
        appName: String,
        isTerm: Bool,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        // 仅在原剪贴板是纯文本时做快照，投递成功后自动还原，不破坏用户原本复制的内容
        let pb = NSPasteboard.general
        let hadNonTextPayload = pb.data(forType: .png) != nil
            || pb.data(forType: .tiff) != nil
            || pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let savedClipboardText: String? = hadNonTextPayload ? nil : pb.string(forType: .string)

        if !trimmed.isEmpty {
            copyOnly(trimmed)
        } else if let firstImg = validImages.first {
            _ = copyImage(atPath: firstImg)
        }

        guard isAccessibilityTrusted else {
            targetApp.activate(options: [.activateAllWindows])
            completion(false, "缺少辅助功能权限：已切回窗口并复制内容，请点顶部「去授权」后即可自动发送")
            return
        }

        let pid = targetApp.processIdentifier
        let shouldReturn = (returnToApp != nil && returnToApp?.isTerminated == false && returnToApp?.processIdentifier != pid)
        let wasAlreadyFrontmost = (NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)

        DispatchQueue.global(qos: .userInitiated).async {
            let appElem = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            // Chromium / Electron 内核（Codex Desktop、Antigravity、Claude）需同时开启 AXEnhancedUserInterface 才能完整暴露输入框与侧边栏树
            AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

            // 0. 同桌面 Space 后台预检、侧边栏预切与输入框预定位（把 250~300ms AX 树扫描全压在切窗之前，显著缩短前台闪烁时长）
            let needsTargetVerification = (targetRawSessionId != nil) || !candidateTitles.isEmpty
            var preVerifiedOnTarget = false
            var preLocatedComposer: AXUIElement? = nil
            if !wasAlreadyFrontmost && !isTerm && focusedWindow(of: appElem) != nil {
                if !needsTargetVerification || isCurrentlyOnTargetSession(
                    vendor: vendor,
                    appElem: appElem,
                    isTerminal: false,
                    rawSessionId: targetRawSessionId,
                    candidateTitles: candidateTitles,
                    cwdName: cwdName
                ) {
                    preVerifiedOnTarget = true
                } else if !candidateTitles.isEmpty,
                          clickSidebarConversation(appElem: appElem, candidateTitles: candidateTitles) {
                    for _ in 0..<8 {
                        Thread.sleep(forTimeInterval: 0.06)
                        if isCurrentlyOnTargetSession(
                            vendor: vendor,
                            appElem: appElem,
                            isTerminal: false,
                            rawSessionId: targetRawSessionId,
                            candidateTitles: candidateTitles,
                            cwdName: cwdName
                        ) {
                            preVerifiedOnTarget = true
                            break
                        }
                    }
                }
                if preVerifiedOnTarget {
                    preLocatedComposer = findBestChatComposer(appElem: appElem, vendor: vendor)
                }
            }

            // 1. 拉起目标应用成为 Key Window：跨全屏 Space 切窗时用 activate + NSWorkspace.openApplication 绕开 macOS 14+ 协同激活静默忽略，
            //    并同时等到 frontmost 且主窗口真正落位（防 Space 过渡动画未完就读空窗口）
            DispatchQueue.main.sync {
                activateAppReliably(targetApp)
            }
            AXUIElementSetAttributeValue(appElem, kAXFrontmostAttribute as CFString, kCFBooleanTrue)

            var becameFrontmost = false
            var windowReady = false
            for _ in 0..<56 {
                let isFront = (NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
                if isFront {
                    becameFrontmost = true
                    if isTerm || focusedWindow(of: appElem) != nil {
                        windowReady = true
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
            if !becameFrontmost {
                DispatchQueue.main.sync {
                    activateAppReliably(targetApp)
                }
                for _ in 0..<24 {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        becameFrontmost = true
                        if isTerm || focusedWindow(of: appElem) != nil {
                            windowReady = true
                            break
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.025)
                }
            }
            guard becameFrontmost else {
                DispatchQueue.main.async {
                    completion(false, "未能切换到 \(appName) 窗口，内容已复制到剪贴板，请手动切过去按 ⌘V")
                }
                return
            }
            if !wasAlreadyFrontmost {
                // 全屏 Space 刚切到位时给 Chromium 渲染进程 80ms 稳定焦点与 AX 树
                Thread.sleep(forTimeInterval: windowReady ? 0.08 : 0.16)
            }

            // 2. 严格会话路由与防错发校验（若后台预检已确认同桌面命中，直接免重复遍历；跨 Space 时前台补检）
            if needsTargetVerification && !preVerifiedOnTarget {
                var onTarget = verifyOrRaiseTargetWindow(
                    vendor: vendor,
                    appElem: appElem,
                    isTerminal: isTerm,
                    rawSessionId: targetRawSessionId,
                    candidateTitles: candidateTitles,
                    cwdName: cwdName
                )

                if !onTarget && !isTerm && !candidateTitles.isEmpty {
                    if clickSidebarConversation(appElem: appElem, candidateTitles: candidateTitles) {
                        for _ in 0..<14 {
                            Thread.sleep(forTimeInterval: 0.06)
                            if isCurrentlyOnTargetSession(
                                vendor: vendor,
                                appElem: appElem,
                                isTerminal: false,
                                rawSessionId: targetRawSessionId,
                                candidateTitles: candidateTitles,
                                cwdName: cwdName
                            ) {
                                onTarget = true
                                break
                            }
                        }
                        if onTarget {
                            Thread.sleep(forTimeInterval: 0.12)
                        }
                    }
                }

                // 硬性防错发闸门：若依然无法确认当前窗口就是目标会话，严禁盲目粘贴回车到错误会话！
                if !onTarget {
                    DispatchQueue.main.async {
                        completion(
                            false,
                            "已阻止错发：\(appName) 当前不是「\(displayTarget)」，未能自动切换过去。内容已复制到剪贴板，请先点开该会话再按 ⌘V"
                        )
                    }
                    return
                }
            }

            // 3. 聚焦目标会话主聊天输入框（优先直接点击后台已定位的输入框坐标，0ms 跳过重复全树扫描）
            var composerElem: AXUIElement? = nil
            if !isTerm {
                if let cachedInput = preLocatedComposer,
                   let frame = axFrame(cachedInput), frame.width > 20, frame.height > 12 {
                    composerElem = cachedInput
                    let clickX = min(frame.maxX - 18, max(frame.minX + 36, frame.midX))
                    clickPoint(CGPoint(x: clickX, y: frame.midY))
                    Thread.sleep(forTimeInterval: 0.09)
                } else {
                    let focusResult = ensureChatInputFocused(appElem: appElem, vendor: vendor, forceClickIfReactivated: !wasAlreadyFrontmost)
                    composerElem = focusResult.inputElement
                    Thread.sleep(forTimeInterval: focusResult.focused ? 0.09 : 0.13)
                }
            } else {
                Thread.sleep(forTimeInterval: 0.06)
            }

            // 4. 依次贴入所有附带图片
            for imgPath in validImages {
                let sem = DispatchSemaphore(value: 0)
                var copied = false
                DispatchQueue.main.async {
                    copied = copyImage(atPath: imgPath)
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 1.0)
                if copied {
                    Thread.sleep(forTimeInterval: 0.04)
                    postKeyCombo(virtualKey: 9, flags: .maskCommand)
                    Thread.sleep(forTimeInterval: 0.34)
                }
            }

            // 5. 贴入文字 + 状态感知轮询（确认编辑器吃进粘贴内容即刻回车，取代固定死等 240ms）
            let prePasteVal = composerElem.flatMap { axStringAttribute($0, kAXValueAttribute as CFString) } ?? ""
            if !trimmed.isEmpty {
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    copyOnly(trimmed)
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 1.0)
                Thread.sleep(forTimeInterval: 0.03)
                postKeyCombo(virtualKey: 9, flags: .maskCommand)

                if let inputEl = composerElem {
                    var detectedPaste = false
                    let maxPolls = trimmed.contains("\n") ? 14 : 11
                    for _ in 0..<maxPolls {
                        Thread.sleep(forTimeInterval: 0.025)
                        let cur = axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? ""
                        if cur != prePasteVal && !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            detectedPaste = true
                            break
                        }
                    }
                    Thread.sleep(forTimeInterval: detectedPaste ? 0.035 : 0.06)
                } else {
                    Thread.sleep(forTimeInterval: trimmed.contains("\n") ? 0.20 : 0.16)
                }
            }

            // 6. 统一提交整条图文消息：
            //    - Codex Desktop (ChatGPT.app) 粘贴后 React 需 ~200-350ms 才启用「发送」按钮，先等按钮 enabled 再回车；
            //    - 斜杠命令（如 Antigravity / Claude 的 /compact）若首次回车被补全菜单吃掉，自动补发第二次回车；
            //    - 若回车后输入框仍未清空，自动实点底部「发送 / Send」按钮兜底，彻底杜绝假发送！
            let beforeReturnLen = composerElem.flatMap { axStringAttribute($0, kAXValueAttribute as CFString)?.count } ?? trimmed.count
            let preTrimmed = prePasteVal.trimmingCharacters(in: .whitespacesAndNewlines)

            if !isTerm && vendor == .codex, let win = focusedWindow(of: appElem) {
                waitUntilSendButtonEnabled(in: win, maxWait: 0.70)
            }

            postKeyCombo(virtualKey: 36, flags: [])

            var confirmedCleared = false
            if !isTerm, let inputEl = composerElem, !trimmed.isEmpty {
                for _ in 0..<8 {
                    Thread.sleep(forTimeInterval: 0.025)
                    let cur = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if cur.isEmpty || cur == preTrimmed {
                        confirmedCleared = true
                        break
                    }
                }
                if !confirmedCleared && trimmed.hasPrefix("/") {
                    // 斜杠补全弹窗吃掉了第一次回车，补发第二次回车真正执行
                    postKeyCombo(virtualKey: 36, flags: [])
                    for _ in 0..<10 {
                        Thread.sleep(forTimeInterval: 0.025)
                        let cur = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if cur.isEmpty || cur == preTrimmed {
                            confirmedCleared = true
                            break
                        }
                    }
                }
                if !confirmedCleared, let win = focusedWindow(of: appElem) {
                    // 回车未触发提交（如 Codex Desktop / 部分中文输入法状态）→ 直接实点底部已启用的「发送 / Send」按钮
                    if clickEnabledSendButton(in: win) {
                        for _ in 0..<12 {
                            Thread.sleep(forTimeInterval: 0.025)
                            let cur = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if cur.isEmpty || cur == preTrimmed || cur.count < max(1, beforeReturnLen / 2) {
                                confirmedCleared = true
                                break
                            }
                        }
                    }
                }
            } else if !isTerm && trimmed.hasPrefix("/") {
                Thread.sleep(forTimeInterval: 0.15)
                postKeyCombo(virtualKey: 36, flags: [])
            }

            // 7. 状态感知极速归位：确认输入框已清空（或恢复为发送前占位文本）即刻切回发送前正在看的应用（支持跨 Space 归位）
            var didReturnToPrev = false
            if shouldReturn, let prevApp = returnToApp {
                if !confirmedCleared, let inputEl = composerElem, !trimmed.isEmpty {
                    for _ in 0..<10 {
                        Thread.sleep(forTimeInterval: 0.025)
                        let cur = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if cur.isEmpty || cur == preTrimmed || cur.count < max(1, beforeReturnLen / 2) {
                            confirmedCleared = true
                            break
                        }
                    }
                    Thread.sleep(forTimeInterval: confirmedCleared ? 0.035 : 0.06)
                } else {
                    Thread.sleep(forTimeInterval: confirmedCleared ? 0.04 : 0.18)
                }
                DispatchQueue.main.async {
                    activateAppReliably(prevApp)
                }
                didReturnToPrev = true
            }

            if let savedText = savedClipboardText {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if NSPasteboard.general.string(forType: .string) == trimmed {
                        copyOnly(savedText)
                    }
                }
            }

            let returnSuffix = didReturnToPrev ? "（已自动切回原窗口）" : ""
            let summaryLabel: String = {
                if !validImages.isEmpty && !trimmed.isEmpty {
                    return "已发送 \(validImages.count) 张图 + 文字到「\(displayTarget)」\(returnSuffix) ✓"
                } else if !validImages.isEmpty {
                    return "已发送 \(validImages.count) 张图片到「\(displayTarget)」\(returnSuffix) ✓"
                } else {
                    return "已发送到「\(displayTarget)」\(returnSuffix) ✓"
                }
            }()

            DispatchQueue.main.async {
                completion(true, summaryLabel)
            }
        }
    }

    /// 兼容入口：仅发送纯文字（复用同一套分级无感投递与防错发管线）
    @MainActor
    static func sendToAgentWindow(
        vendor: AgentVendor,
        cwd: String?,
        text: String,
        targetTitle: String? = nil,
        targetRawSessionId: String? = nil,
        returnToApp: NSRunningApplication? = nil,
        preferSilentBackground: Bool = true,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        sendCompositeToAgentWindow(
            vendor: vendor,
            cwd: cwd,
            text: text,
            imagePaths: [],
            targetTitle: targetTitle,
            targetRawSessionId: targetRawSessionId,
            returnToApp: returnToApp,
            preferSilentBackground: preferSilentBackground,
            completion: completion
        )
    }

    /// 一键「自动开新会话并发送接续词」：
    /// 切到目标桌面端 → 精准点击三端各自的新建会话按钮（Claude 优先匹配原项目 `New session in <cwd>`）→
    /// 确认新空输入框就绪后粘贴并提交接续词 → 自动归位原窗口。若无法确认新开会话，绝不发进旧会话，自动降级为剪贴板兜底。
    @MainActor
    static func startNewSessionAndSend(
        vendor: AgentVendor,
        cwd: String?,
        text: String,
        returnToApp: NSRunningApplication? = nil,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(false, "接续内容为空")
            return
        }

        let pb = NSPasteboard.general
        let hadNonTextPayload = pb.data(forType: .png) != nil
            || pb.data(forType: .tiff) != nil
            || pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let savedClipboardText: String? = hadNonTextPayload ? nil : pb.string(forType: .string)
        copyOnly(trimmed)

        guard let targetApp = resolveTargetApp(vendor: vendor) else {
            completion(false, "未找到运行中的 \(vendor.rawValue) 窗口，接续词已复制到剪贴板")
            return
        }
        guard isAccessibilityTrusted else {
            activateAppReliably(targetApp)
            completion(false, "缺少辅助功能权限：已切到 \(vendor.rawValue) 并复制接续词，请新建会话后按 ⌘V")
            return
        }

        let appName = targetApp.localizedName ?? vendor.rawValue
        let isTerm = isTerminalApp(targetApp)
        if isTerm {
            activateAppReliably(targetApp)
            completion(false, "终端会话请先新开终端标签页，接续词已复制到剪贴板，按 ⌘V 即可接续")
            return
        }

        let pid = targetApp.processIdentifier
        let cwdName = cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        let shouldReturn = (returnToApp != nil && returnToApp?.isTerminated == false && returnToApp?.processIdentifier != pid)

        DispatchQueue.global(qos: .userInitiated).async {
            let appElem = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

            DispatchQueue.main.sync {
                activateAppReliably(targetApp)
            }
            AXUIElementSetAttributeValue(appElem, kAXFrontmostAttribute as CFString, kCFBooleanTrue)

            var becameFrontmost = false
            var mainWin: AXUIElement? = nil
            for _ in 0..<56 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                    becameFrontmost = true
                    if let w = focusedWindow(of: appElem) {
                        mainWin = w
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
            guard becameFrontmost, let win = mainWin else {
                DispatchQueue.main.async {
                    completion(false, "未能切换到 \(appName) 窗口，接续词已复制到剪贴板")
                }
                return
            }
            Thread.sleep(forTimeInterval: 0.10)

            let beforeTitle = axStringAttribute(win, kAXTitleAttribute as CFString) ?? ""

            // 1. 优先通过实测精确定位的新建会话控件创建全新干净会话（Claude 优先匹配原项目按钮，绝不串项目）
            var triggeredNew = clickNewConversationControl(in: win, vendor: vendor, cwdName: cwdName)
            if !triggeredNew {
                // 侧边栏收起时尝试标准快捷键 ⌘N（仅 Antigravity / Claude / Codex 桌面端有效）
                postKeyCombo(virtualKey: 45, flags: .maskCommand) // ⌘N
                Thread.sleep(forTimeInterval: 0.25)
                let afterTitle = focusedWindow(of: appElem).flatMap { axStringAttribute($0, kAXTitleAttribute as CFString) } ?? ""
                if afterTitle != beforeTitle {
                    triggeredNew = true
                }
            }

            guard triggeredNew else {
                DispatchQueue.main.async {
                    completion(false, "未找到 \(appName) 新建会话按钮（已防误发到旧会话），接续词已复制到剪贴板")
                }
                return
            }

            // 2. 等待新会话画布与输入框渲染到位
            Thread.sleep(forTimeInterval: 0.36)
            var composerElem: AXUIElement? = nil
            for _ in 0..<12 {
                if let c = findBestChatComposer(appElem: appElem, vendor: vendor) {
                    composerElem = c
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard let inputEl = composerElem, let frame = axFrame(inputEl), frame.width > 20, frame.height > 12 else {
                DispatchQueue.main.async {
                    completion(false, "已为你新建 \(appName) 会话，但未定位到输入框，接续词已在剪贴板请按 ⌘V")
                }
                return
            }

            // 3. 聚焦新输入框 → 粘贴接续词 → 轮询确认粘贴到位 → 回车提交
            let prePasteVal = axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? ""
            let preTrimmed = prePasteVal.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = AXUIElementSetAttributeValue(inputEl, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let clickX = min(frame.maxX - 18, max(frame.minX + 36, frame.midX))
            clickPoint(CGPoint(x: clickX, y: frame.midY))
            Thread.sleep(forTimeInterval: 0.10)

            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                copyOnly(trimmed)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1.0)
            Thread.sleep(forTimeInterval: 0.03)
            postKeyCombo(virtualKey: 9, flags: .maskCommand)

            var detectedPaste = false
            for _ in 0..<14 {
                Thread.sleep(forTimeInterval: 0.025)
                let cur = axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? ""
                if cur != prePasteVal && !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detectedPaste = true
                    break
                }
            }
            Thread.sleep(forTimeInterval: detectedPaste ? 0.04 : 0.08)

            if vendor == .codex, let latestWin = focusedWindow(of: appElem) {
                waitUntilSendButtonEnabled(in: latestWin, maxWait: 0.70)
            }
            let beforeReturnLen = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? trimmed).count
            postKeyCombo(virtualKey: 36, flags: [])

            var clearedNew = false
            for _ in 0..<10 {
                Thread.sleep(forTimeInterval: 0.025)
                let cur = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if cur.isEmpty || cur == preTrimmed || cur.count < max(1, beforeReturnLen / 2) {
                    clearedNew = true
                    break
                }
            }
            if !clearedNew, let latestWin = focusedWindow(of: appElem) {
                if clickEnabledSendButton(in: latestWin) {
                    for _ in 0..<12 {
                        Thread.sleep(forTimeInterval: 0.025)
                        let cur = (axStringAttribute(inputEl, kAXValueAttribute as CFString) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if cur.isEmpty || cur == preTrimmed || cur.count < max(1, beforeReturnLen / 2) {
                            clearedNew = true
                            break
                        }
                    }
                }
            }

            // 4. 确认提交清空后自动归位原窗口，并恢复剪贴板
            var didReturn = false
            if shouldReturn, let prevApp = returnToApp {
                Thread.sleep(forTimeInterval: clearedNew ? 0.05 : 0.25)
                DispatchQueue.main.async {
                    activateAppReliably(prevApp)
                }
                didReturn = true
            }

            if let savedText = savedClipboardText {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if NSPasteboard.general.string(forType: .string) == trimmed {
                        copyOnly(savedText)
                    }
                }
            }

            let suffix = didReturn ? "（已自动切回原窗口）" : ""
            DispatchQueue.main.async {
                completion(true, "已在 \(vendor.rawValue) 新开会话并发送接续词\(suffix) ✓")
            }
        }
    }

    /// 按各平台实测 AX 控件特征点击「新建会话」按钮（左侧边栏几何剪枝，耗时 < 20ms）
    private static func clickNewConversationControl(
        in win: AXUIElement,
        vendor: AgentVendor,
        cwdName: String?
    ) -> Bool {
        let wf = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let maxX = wf.minX + 380
        let maxY = wf.minY + 340

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        var bestElem: AXUIElement?
        var bestFrame: CGRect?
        var bestScore = 0

        let lowerCwd = cwdName?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        while cursor < queue.count && visited < 5500 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1

            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXGroup" || role == "AXScrollArea" || role == "AXWebArea" {
                if let f = axFrame(elem), f.width > 12, f.height > 12 {
                    if f.minX > maxX + 40 || f.minY > maxY + 120 { continue }
                }
            }

            if role == "AXButton" || role == "AXLink" {
                if let f = axFrame(elem), f.minX < maxX, f.minY < maxY + 100, f.width > 12, f.height > 12 {
                    let t = (axStringAttribute(elem, kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let d = (axStringAttribute(elem, kAXDescriptionAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let combined = "\(t) \(d)".lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    var score = 0

                    switch vendor {
                    case .antigravity:
                        if t.lowercased() == "new conversation" || d.lowercased() == "new conversation" {
                            score = 120
                        } else if combined.contains("new conversation") || combined.contains("新对话") {
                            score = 95
                        }
                    case .claude:
                        // 优先命中原项目对应的「New session in <cwdName>」按钮，保持工作目录一致
                        if !lowerCwd.isEmpty && combined.contains("new session in \(lowerCwd)") {
                            score = 140
                        } else if t.lowercased() == "new" && f.minY < wf.minY + 160 && f.width > 80 {
                            score = 100
                        } else if combined.contains("new session") || combined.contains("new chat") || combined.contains("新对话") {
                            score = 80
                        }
                    case .codex:
                        if t == "新聊天" || d == "新聊天" || t.lowercased() == "new chat" || t.lowercased() == "new thread" {
                            score = 120
                        } else if combined.contains("新聊天") || combined.contains("新对话") || combined.contains("new chat") || combined.contains("new thread") {
                            score = 95
                        }
                    }

                    if score > bestScore {
                        bestScore = score
                        bestElem = elem
                        bestFrame = f
                        if score >= 120 { break }
                    }
                }
            }

            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 11000 {
                queue.append(contentsOf: children)
            }
        }

        guard let target = bestElem else { return false }
        if AXUIElementPerformAction(target, kAXPressAction as CFString) == .success {
            return true
        }
        if let f = bestFrame {
            clickPoint(CGPoint(x: f.midX, y: f.midY))
            return true
        }
        return false
    }

    // MARK: - Tier 1 & Tier 2 后台零切窗通道（Codex CLI 官方续跑 + 终端精确 Tab 静默写入）

    /// 跨全屏 Space 可靠激活目标应用：
    /// 实测 macOS 26 下非前台 `.accessory` 进程调用 `NSRunningApplication.activate` 或 `NSWorkspace.openApplication`
    /// 均可能被 WindowServer 协同激活机制静默忽略，而 `/usr/bin/open -b <bundleId>` 可 100% 稳定跨全屏 Space 切窗
    @MainActor
    private static func activateAppReliably(_ app: NSRunningApplication) {
        guard !app.isTerminated else { return }
        _ = app.activate(options: [.activateAllWindows])
        let bid = app.bundleIdentifier
        let bundlePath = app.bundleURL?.path
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            if let bid, !bid.isEmpty {
                proc.arguments = ["-b", bid]
            } else if let bundlePath, !bundlePath.isEmpty {
                proc.arguments = ["-a", bundlePath]
            } else {
                return
            }
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
        }
    }

    /// 等待底部「发送 / Send」按钮变为 enabled（解决 Codex Desktop 粘贴后 React 状态延迟 200~350ms 导致回车被吞）
    private static func waitUntilSendButtonEnabled(in win: AXUIElement, maxWait: TimeInterval) {
        let deadline = Date().addingTimeInterval(maxWait)
        while Date() < deadline {
            if let (_, _, enabled) = findBottomSendButton(in: win), enabled {
                return
            }
            Thread.sleep(forTimeInterval: 0.035)
        }
    }

    private static func clickEnabledSendButton(in win: AXUIElement) -> Bool {
        waitUntilSendButtonEnabled(in: win, maxWait: 0.45)
        guard let (btn, frame, enabled) = findBottomSendButton(in: win), enabled else {
            return false
        }
        clickPoint(CGPoint(x: frame.midX, y: frame.midY))
        _ = btn
        return true
    }

    private static func findBottomSendButton(in win: AXUIElement) -> (AXUIElement, CGRect, Bool)? {
        let wf = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1512, height: 949)
        let minY = wf.minY + wf.height * 0.55

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        while cursor < queue.count && visited < 6000 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1
            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXGroup" || role == "AXScrollArea" || role == "AXToolbar" {
                if let f = axFrame(elem), f.height > 12, f.maxY < minY { continue }
            }
            if role == "AXButton", let f = axFrame(elem), f.midY >= minY, f.width >= 20, f.height >= 20, f.width <= 120 {
                let lbl = [
                    axStringAttribute(elem, kAXTitleAttribute as CFString),
                    axStringAttribute(elem, kAXDescriptionAttribute as CFString),
                    axStringAttribute(elem, kAXHelpAttribute as CFString),
                ].compactMap { $0 }.joined(separator: " ").lowercased()
                if lbl.contains("发送") || lbl == "send" || lbl.contains("send message") || lbl.contains("send prompt") {
                    var enRef: CFTypeRef?
                    let enabled = (AXUIElementCopyAttributeValue(elem, kAXEnabledAttribute as CFString, &enRef) == .success)
                        ? ((enRef as? Bool) ?? true)
                        : true
                    return (elem, f, enabled)
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 12000 {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }

    /// 判断 Codex 桌面端（ChatGPT.app / com.openai.codex）当前是否在运行
    static func isCodexDesktopRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            guard app.activationPolicy == .regular && !app.isTerminated else { return false }
            let bid = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            return bid == "com.openai.codex" || bid == "com.openai.chat" || name == "codex" || name == "chatgpt"
        }
    }

    private static func isValidUUID(_ s: String) -> Bool {
        s.range(
            of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#,
            options: .regularExpression
        ) != nil
    }

    /// 查找本机官方 `codex` CLI 路径并通过 `codex exec resume` 在后台静默续跑（仅用于纯无头 CLI 会话，严禁传入非 UUID）
    private static func trySilentCodexResume(
        sessionId: String,
        cwd: String?,
        prompt: String,
        imagePaths: [String]
    ) -> Bool {
        guard isValidUUID(sessionId) else { return false }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.gemini/antigravity/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
            "\(home)/.npm-global/bin/codex",
        ]
        guard let codexPath = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            return false
        }

        var args = ["exec", "resume", "--all", "--skip-git-repo-check"]
        for img in imagePaths {
            args.append(contentsOf: ["-i", img])
        }
        args.append(sessionId)
        let effectivePrompt = prompt.isEmpty ? "请查看附带的图片并继续。" : prompt
        // 使用 `-` 从 stdin 传入文本，彻底避免以 `-` 开头的回复被解析成 CLI 选项报错
        args.append("-")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: codexPath)
        proc.arguments = args
        if let cwd, fm.fileExists(atPath: cwd) {
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        var env = ProcessInfo.processInfo.environment
        let extraPath = "\(home)/.gemini/antigravity/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { "\(extraPath):\($0)" } ?? extraPath
        proc.environment = env

        let stdinPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return false
        }
        if let data = effectivePrompt.data(using: .utf8) {
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: data)
            } catch {
                try? stdinPipe.fileHandleForWriting.close()
                if proc.isRunning { proc.terminate() }
                return false
            }
        }
        try? stdinPipe.fileHandleForWriting.close()

        // 等待最多 2.8s 确认未在门禁检测/参数校验/会话加载阶段退出报错（防止 0.55s 后门禁熔断却假报成功）
        for _ in 0..<28 {
            Thread.sleep(forTimeInterval: 0.10)
            if !proc.isRunning {
                return proc.terminationStatus == 0
            }
        }
        return true
    }

    /// 针对 iTerm2 / Terminal.app 的精确 Tab 静默写入（0 切窗、0 剪贴板；仅当能唯一匹配目标会话标题/目录时执行，否则降级）
    private static func trySilentTerminalInject(
        bundleId: String,
        text: String,
        candidateTitles: [String],
        cwdName: String?
    ) -> Bool {
        var needles: [String] = []
        if let cwdName, cwdName.count >= 2 { needles.append(cwdName.lowercased()) }
        for t in candidateTitles where t.count >= 2 { needles.append(t.lowercased()) }
        guard !needles.isEmpty else { return false }

        let escapedText = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
        let needleList = needles.prefix(4).map {
            "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }.joined(separator: ", ")

        let script: String
        if bundleId == "com.googlecode.iterm2" {
            script = """
            set targetText to "\(escapedText)"
            set needles to {\(needleList)}
            set matchedSessions to {}
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            set sName to ""
                            try
                                set sName to (name of s) as text
                            end try
                            set lowerName to do shell script "printf %s " & quoted form of sName & " | tr '[:upper:]' '[:lower:]'"
                            repeat with nd in needles
                                if lowerName contains nd then
                                    set end of matchedSessions to s
                                    exit repeat
                                end if
                            end repeat
                        end repeat
                    end repeat
                end repeat
                if (count of matchedSessions) is 1 then
                    tell item 1 of matchedSessions
                        write text targetText
                    end tell
                    return "OK"
                end if
            end tell
            return "NO_UNIQUE_MATCH"
            """
        } else {
            return false
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return false
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return false }
        let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return out == "OK"
    }

    // MARK: - 目标会话精确校验与多窗口/侧边栏自动切换

    /// 优先检查所有打开窗口：若有窗口标题直接匹配目标会话，直接抬起该窗口；否则校验当前激活会话 ID / 标题
    private static func verifyOrRaiseTargetWindow(
        vendor: AgentVendor,
        appElem: AXUIElement,
        isTerminal: Bool,
        rawSessionId: String?,
        candidateTitles: [String],
        cwdName: String?
    ) -> Bool {
        // 1. 先检查当前焦点窗口是否已经直接匹配
        if isCurrentlyOnTargetSession(
            vendor: vendor,
            appElem: appElem,
            isTerminal: isTerminal,
            rawSessionId: rawSessionId,
            candidateTitles: candidateTitles,
            cwdName: cwdName
        ) {
            return true
        }

        // 2. 若目标应用开了多个窗口（如多个 Antigravity/Claude/Terminal 窗口），查找并抬起匹配窗口
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AXUIElement], wins.count > 1 {
            for win in wins {
                let winTitle = axStringAttribute(win, kAXTitleAttribute as CFString) ?? ""
                if titleMatchesAny(winTitle, candidates: candidateTitles, cwdFallback: isTerminal ? cwdName : nil) {
                    _ = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                    _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                    Thread.sleep(forTimeInterval: 0.16)
                    return true
                }
            }
        }
        return false
    }

    private static func isCurrentlyOnTargetSession(
        vendor: AgentVendor,
        appElem: AXUIElement,
        isTerminal: Bool,
        rawSessionId: String?,
        candidateTitles: [String],
        cwdName: String?
    ) -> Bool {
        // 优先 1：检查当前激活窗口的真实 AXTitle（最直接反映屏幕此刻打开的是哪条会话）
        if let win = focusedWindow(of: appElem) {
            let winTitle = axStringAttribute(win, kAXTitleAttribute as CFString) ?? ""
            if !winTitle.isEmpty,
               titleMatchesAny(winTitle, candidates: candidateTitles, cwdFallback: isTerminal ? cwdName : nil) {
                return true
            }
        }

        // 优先 2：对于 Antigravity & Claude Desktop，直读磁盘实时焦点 ID（.pbtxt last_user_view_time / claude-code-sessions lastFocusedAt）
        if !isTerminal, let rawId = rawSessionId, !rawId.isEmpty {
            if let liveId = FrontmostSessionTracker.currentActiveSessionId(for: vendor),
               liveId == rawId {
                return true
            }
        }

        // 优先 3：对于窗口标题恒为 "Claude" / "ChatGPT" 的桌面客户端，检查主内容区顶部标题栏文字（y < 110 且在侧边栏右侧）
        if !isTerminal, !candidateTitles.isEmpty, let win = focusedWindow(of: appElem) {
            if headerMatchesAny(in: win, candidates: candidateTitles) {
                return true
            }
        }

        return false
    }

    private static func headerMatchesAny(in win: AXUIElement, candidates: [String]) -> Bool {
        let winFrame = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let headerMinX = winFrame.minX + min(240, winFrame.width * 0.22)
        let headerMaxY = winFrame.minY + 115
        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        while cursor < queue.count && visited < 6000 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1
            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            // 剪枝：若整个容器完全在顶部标题栏下方，跳过其所有子孙（避免被右侧预览 WebView 几千个 DOM 节点淹没）
            if role == "AXGroup" || role == "AXScrollArea" || role == "AXWebArea" {
                if let f = axFrame(elem), f.height > 20, f.minY > headerMaxY + 40 {
                    continue
                }
            }
            if role == "AXStaticText" || role == "AXHeading" || role == "AXButton" {
                if let f = axFrame(elem), f.minX >= headerMinX, f.midY <= headerMaxY {
                    let text = [
                        axStringAttribute(elem, kAXTitleAttribute as CFString),
                        axStringAttribute(elem, kAXValueAttribute as CFString),
                        axStringAttribute(elem, kAXDescriptionAttribute as CFString),
                    ].compactMap { $0 }.joined(separator: " ")
                    if matchScore(elementLabel: text, candidates: candidates) >= 65 {
                        return true
                    }
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 12000 {
                queue.append(contentsOf: children)
            }
        }
        return false
    }

    /// 扫描目标应用左侧边栏（x < winFrame.minX + 360，按几何剪枝跳过右侧预览 WebView），精准点击匹配目标会话的链接
    private static func clickSidebarConversation(appElem: AXUIElement, candidateTitles: [String]) -> Bool {
        guard let win = focusedWindow(of: appElem) else { return false }
        let winFrame = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let sidebarMaxX = winFrame.minX + min(380, winFrame.width * 0.34)

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        let maxNodes = 8000

        var bestElem: AXUIElement?
        var bestScore = 0

        while cursor < queue.count && visited < maxNodes {
            let elem = queue[cursor]
            cursor += 1
            visited += 1

            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            // 几何剪枝：整个容器位于左侧边栏右侧（例如主聊天区或右侧 Web 预览窗格），直接跳过不遍历其子树
            if role == "AXGroup" || role == "AXScrollArea" || role == "AXWebArea" {
                if let f = axFrame(elem), f.width > 40, f.minX > sidebarMaxX + 24 {
                    continue
                }
            }
            if role == "AXLink" || role == "AXButton" || role == "AXRow" || role == "AXStaticText" {
                if let frame = axFrame(elem),
                   frame.width >= 24, frame.height >= 10,
                   frame.minX < sidebarMaxX,
                   frame.midY > winFrame.minY + 46,
                   frame.midY < winFrame.maxY - 24 {
                    let text = [
                        axStringAttribute(elem, kAXTitleAttribute as CFString),
                        axStringAttribute(elem, kAXDescriptionAttribute as CFString),
                        axStringAttribute(elem, kAXValueAttribute as CFString),
                    ].compactMap { $0 }.joined(separator: " ")

                    let lowerText = text.lowercased()
                    if lowerText.contains("more options") || lowerText.contains("更多选项") {
                        continue
                    }

                    let score = matchScore(elementLabel: text, candidates: candidateTitles)
                    let roleBonus = (role == "AXLink" || role == "AXButton") ? 20 : 0
                    let total = score > 0 ? score + roleBonus : 0
                    if total > bestScore {
                        bestScore = total
                        bestElem = elem
                        if total >= 120 { break } // 高置信精确命中即可提前退出
                    }
                }
            }

            let children = axChildren(elem)
            if !children.isEmpty && queue.count < maxNodes * 2 {
                queue.append(contentsOf: children)
            }
        }

        guard let target = bestElem, bestScore >= 60 else { return false }

        if AXUIElementPerformAction(target, kAXPressAction as CFString) == .success {
            return true
        }
        if let frame = axFrame(target), frame.width > 10, frame.height > 8 {
            clickPoint(CGPoint(x: frame.midX, y: frame.midY))
            return true
        }
        return false
    }

    private static func titleMatchesAny(_ windowTitle: String, candidates: [String], cwdFallback: String?) -> Bool {
        // Antigravity 窗口标题形如 "Project-Refactor-Plan - Outside of Project - Antigravity"
        let primarySegment = windowTitle.components(separatedBy: " - ").first ?? windowTitle
        if matchScore(elementLabel: primarySegment, candidates: candidates) >= 60 { return true }
        if matchScore(elementLabel: windowTitle, candidates: candidates) >= 60 { return true }
        if let cwd = cwdFallback, !cwd.isEmpty {
            let normWin = normalizeMatchText(windowTitle)
            let normCwd = normalizeMatchText(cwd)
            if normCwd.count >= 2 && normWin.contains(normCwd) { return true }
        }
        return false
    }

    /// 计算元素标题与候选会话名的匹配分（支持精确匹配、前缀匹配与中英文关键词重叠匹配，如 "GitHub- Coding·灵动岛" ↔ "我看GitHub上有人Coding设计出来了Mac灵动岛"）
    private static func matchScore(elementLabel: String, candidates: [String]) -> Int {
        let cleanLabel = stripTrailingEllipsis(elementLabel)
        let normLabel = normalizeMatchText(cleanLabel)
        guard normLabel.count >= 2 else { return 0 }

        var best = 0
        for rawCand in candidates {
            let cleanCand = stripTrailingEllipsis(rawCand)
            let normCand = normalizeMatchText(cleanCand)
            guard normCand.count >= 2 else { continue }

            if normLabel == normCand {
                best = max(best, 100)
                continue
            }
            let prefixLen = min(10, min(normLabel.count, normCand.count))
            if prefixLen >= 4 {
                let pL = String(normLabel.prefix(prefixLen))
                let pC = String(normCand.prefix(prefixLen))
                if pL == pC || normLabel.contains(normCand) || normCand.contains(normLabel) {
                    best = max(best, 85)
                    continue
                }
            }
            // 中英文词元重叠匹配（解决 Antigravity 侧边栏原始标题与摘要短标题用词略异的问题）
            let candTokens = extractMatchTokens(cleanCand)
            if candTokens.count >= 2 {
                let hits = candTokens.filter { normLabel.contains($0) }.count
                let ratio = Double(hits) / Double(candTokens.count)
                if hits >= 2 && ratio >= 0.6 {
                    best = max(best, 72)
                }
            }
        }
        return best
    }

    private static func stripTrailingEllipsis(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasSuffix("…") || out.hasSuffix(".") {
            out.removeLast()
        }
        return out
    }

    private static func extractMatchTokens(_ s: String) -> [String] {
        // 提取英文词（>=3字符）及中文词段（>=2字符）
        let pattern = #"[A-Za-z0-9]{3,}|[\u{4E00}-\u{9FFF}]{2,}"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        var tokens: [String] = []
        for m in matches {
            let t = ns.substring(with: m.range).lowercased()
            if !tokens.contains(t) { tokens.append(t) }
        }
        return tokens
    }

    // MARK: - 精准解析桌面主应用（严格过滤 .regular，绝不误命中 Helper/门禁）

    private static func resolveTargetApp(vendor: AgentVendor) -> NSRunningApplication? {
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
        }
        switch vendor {
        case .antigravity:
            if let exact = regularApps.first(where: { ($0.bundleIdentifier ?? "").lowercased() == "com.google.antigravity" }) {
                return exact
            }
            return regularApps.first {
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                let name = ($0.localizedName ?? "").lowercased()
                return bid.contains("antigravity") || name == "antigravity"
            }
        case .claude:
            if let claudeDesktop = regularApps.first(where: {
                ($0.bundleIdentifier ?? "").lowercased() == "com.anthropic.claudefordesktop"
                    || ($0.localizedName ?? "") == "Claude"
            }) {
                return claudeDesktop
            }
            return findPreferredTerminal(in: regularApps)
        case .codex:
            if let codexApp = regularApps.first(where: {
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                let name = ($0.localizedName ?? "").lowercased()
                return bid == "com.openai.codex" || bid == "com.openai.chat" || name == "codex" || name == "chatgpt"
            }) {
                return codexApp
            }
            return findPreferredTerminal(in: regularApps)
        }
    }

    private static func findPreferredTerminal(in running: [NSRunningApplication]) -> NSRunningApplication? {
        let bundles = [
            "com.mitchellh.ghostty",
            "com.googlecode.iterm2",
            "dev.warp.Warp-Stable",
            "com.apple.Terminal",
            "com.todesktop.230313mzl4w4u92",
            "com.microsoft.VSCode",
        ]
        for bid in bundles {
            if let app = running.first(where: { $0.bundleIdentifier == bid }) {
                return app
            }
        }
        return nil
    }

    private static func isTerminalApp(_ app: NSRunningApplication) -> Bool {
        let bid = app.bundleIdentifier ?? ""
        return [
            "com.mitchellh.ghostty",
            "com.googlecode.iterm2",
            "dev.warp.Warp-Stable",
            "com.apple.Terminal",
        ].contains(bid)
    }

    // MARK: - Accessibility 自动聚焦聊天输入框

    /// 获取目标应用真正的主内容窗口（严格过滤 Electron 的 65px 隐形悬浮条与小气泡 AXDialog）
    private static func focusedWindow(of appElem: AXUIElement) -> AXUIElement? {
        func isSubstantialWindow(_ win: AXUIElement) -> Bool {
            guard let f = axFrame(win) else { return false }
            return f.width >= 300 && f.height >= 240
        }

        if let win = axElementAttribute(appElem, kAXFocusedWindowAttribute as CFString),
           isSubstantialWindow(win) {
            return win
        }
        if let win = axElementAttribute(appElem, kAXMainWindowAttribute as CFString),
           isSubstantialWindow(win) {
            return win
        }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &value) == .success,
           let wins = value as? [AXUIElement], !wins.isEmpty {
            // 优先选面积最大的标准主窗口（跳过 Claude Desktop win[0] 65px 悬浮条与 win[1] 84×77 气泡）
            let standard = wins.filter {
                (axStringAttribute($0, kAXSubroleAttribute as CFString) ?? "") == (kAXStandardWindowSubrole as String)
                    && isSubstantialWindow($0)
            }
            let candidates = standard.isEmpty ? wins.filter(isSubstantialWindow) : standard
            if let biggest = candidates.max(by: {
                let f1 = axFrame($0) ?? .zero
                let f2 = axFrame($1) ?? .zero
                return (f1.width * f1.height) < (f2.width * f2.height)
            }) {
                return biggest
            }
            return wins.first
        }
        return nil
    }

    /// 纯只读定位目标窗口内最可信的主聊天输入框（可在后台提前执行，0 切窗耗时）
    private static func findBestChatComposer(appElem: AXUIElement, vendor: AgentVendor) -> AXUIElement? {
        guard let win = focusedWindow(of: appElem) else { return nil }
        let winFrame = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let topHalfCutoffY = winFrame.minY + winFrame.height * 0.42

        var bestElem: AXUIElement?
        var bestScore = Int.min

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        let maxNodes = 12000

        while cursor < queue.count && visited < maxNodes {
            let elem = queue[cursor]
            cursor += 1
            visited += 1

            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXGroup" || role == "AXScrollArea" || role == "AXToolbar" {
                if let f = axFrame(elem), f.height > 12, f.maxY < topHalfCutoffY {
                    continue
                }
            }
            if role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox" {
                let score = scoreChatComposer(elem, role: role, winFrame: winFrame, vendor: vendor)
                if score > bestScore {
                    bestScore = score
                    bestElem = elem
                    if score >= 215 { break }
                }
            }

            let children = axChildren(elem)
            if !children.isEmpty && queue.count < maxNodes * 2 {
                queue.append(contentsOf: children)
            }
        }

        guard bestScore > 0 else { return nil }
        return bestElem
    }

    private static func ensureChatInputFocused(
        appElem: AXUIElement,
        vendor: AgentVendor,
        forceClickIfReactivated: Bool = false
    ) -> (focused: Bool, inputElement: AXUIElement?) {
        if !forceClickIfReactivated,
           let focused = axElementAttribute(appElem, kAXFocusedUIElementAttribute as CFString) {
            let role = axStringAttribute(focused, kAXRoleAttribute as CFString) ?? ""
            if isLikelyChatComposer(focused, role: role, vendor: vendor) {
                return (true, focused)
            }
        }

        guard let targetInput = findBestChatComposer(appElem: appElem, vendor: vendor) else {
            return (false, nil)
        }

        _ = AXUIElementSetAttributeValue(targetInput, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.03)

        var isFocusedNow = false
        if let nowFocused = axElementAttribute(appElem, kAXFocusedUIElementAttribute as CFString),
           CFEqual(nowFocused, targetInput) {
            isFocusedNow = true
        }
        // 当窗口刚从后台切回前台，或 AXFocused 未真正落到输入框时，实点输入框内部确保 Chromium DOM 真正获得光标
        if (!isFocusedNow || forceClickIfReactivated),
           let frame = axFrame(targetInput), frame.width > 20, frame.height > 12 {
            let clickX = min(frame.maxX - 18, max(frame.minX + 36, frame.midX))
            clickPoint(CGPoint(x: clickX, y: frame.midY))
            return (true, targetInput)
        }
        return (true, targetInput)
    }

    private static func isLikelyChatComposer(_ elem: AXUIElement, role: String, vendor: AgentVendor) -> Bool {
        guard role == "AXTextArea" || role == "AXTextField" else { return false }
        let label = composerLabel(elem)
        if isExcludedSearchInput(label) { return false }
        if label.contains("message input") || label.contains("ask anything") || label.contains("chatgpt work")
            || label.contains("使用 chatgpt") || label.contains("follow-up")
            || label.contains("follow up") || label.contains("reply") || label.contains("prompt")
            || label.contains("message") || label.contains("询问") || label.contains("提问")
            || label.contains("后续") || label.contains("消息") || label.contains("回复")
            || label.contains("发送") || label.contains("输入") {
            return true
        }
        return role == "AXTextArea" && (vendor == .claude || vendor == .codex || vendor == .antigravity)
    }

    private static func scoreChatComposer(_ elem: AXUIElement, role: String, winFrame: CGRect, vendor: AgentVendor) -> Int {
        var enabledRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXEnabledAttribute as CFString, &enabledRef) == .success,
           let enabled = enabledRef as? Bool, !enabled {
            return -1000
        }

        let label = composerLabel(elem)
        if isExcludedSearchInput(label) {
            return -500
        }

        var score = 0
        if role == "AXTextArea" { score += 45 }
        else if role == "AXTextField" { score += 15 }

        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLabel == "prompt" || label.contains("message input") || label.contains("ask anything")
            || label.contains("chatgpt work") || label.contains("使用 chatgpt")
            || label.contains("ask for follow-up") || label.contains("询问任何问题") {
            score += 150
        } else if label.contains("reply to claude") || label.contains("write your prompt")
            || label.contains("message chatgpt") || label.contains("ask codex")
            || label.contains("follow-up") || label.contains("follow up")
            || label.contains("向 codex") || label.contains("后续") {
            score += 140
        } else if label.contains("prompt") || label.contains("message") || label.contains("reply")
            || label.contains("chat") || label.contains("询问") || label.contains("提问")
            || label.contains("消息") || label.contains("回复") {
            score += 75
        }

        if label.contains("page url") || label.contains("type a url") || label.contains("搜索") || label.contains("修图") || label.contains("photocraft") {
            score -= 260
        }

        if let f = axFrame(elem) {
            guard f.width >= 80, f.height >= 16 else { return -200 }
            let relY = (f.midY - winFrame.minY) / max(1, winFrame.height)
            if relY >= 0.55 {
                score += Int(relY * 40)
            } else if relY < 0.25 {
                score -= 40
            }
            if f.width >= 260 { score += 20 }
        }

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXFocusedAttribute as CFString, &focusedRef) == .success,
           let isF = focusedRef as? Bool, isF {
            score += 25
        }

        _ = vendor
        return score
    }

    private static func composerLabel(_ elem: AXUIElement) -> String {
        let parts = [
            axStringAttribute(elem, kAXDescriptionAttribute as CFString),
            axStringAttribute(elem, kAXTitleAttribute as CFString),
            axStringAttribute(elem, "AXPlaceholderValue" as CFString),
            axStringAttribute(elem, kAXHelpAttribute as CFString),
        ].compactMap { $0 }
        return parts.joined(separator: " ").lowercased()
    }

    private static func isExcludedSearchInput(_ lowerLabel: String) -> Bool {
        let blocked = ["search", "搜索", "filter", "筛选", "find", "查找", "url", "address"]
        return blocked.contains { lowerLabel.contains($0) }
    }

    private static func normalizeMatchText(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: #"[\s\-_·•—|/:：，,。.!！?？\(\)（）\[\]【】]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Antigravity ask_question 岛内直答（安全核验会话后逐题点选并提交）

    /// 将用户在灵动岛内勾选/输入的 Antigravity `ask_question` 答案提交给原窗口：
    /// - 严格校验目标会话（防错点到其他会话）
    /// - 逐题匹配选项（或填入 Other 自定义项）并点击 Continue / Submit
    /// - 提交成功且开启归位时立刻切回原应用；若界面控件变化未能匹配，则切到目标会话并把答案写入剪贴板兜底，绝不静默丢答案
    @MainActor
    static func submitAntigravityQuestionAnswers(
        rawSessionId: String,
        targetTitle: String?,
        questions: [QuestionPromptItem],
        answers: [String: String],
        returnToApp: NSRunningApplication? = nil,
        completion: @escaping @MainActor (Bool, String) -> Void
    ) {
        let displayTarget = targetTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? targetTitle!
            : "Antigravity"

        let formattedFallback: String = questions.enumerated().compactMap { idx, q in
            guard let ans = answers[q.questionText]?.trimmingCharacters(in: .whitespacesAndNewlines), !ans.isEmpty else { return nil }
            return "\(idx + 1). \(q.questionText)\n答：\(ans)"
        }.joined(separator: "\n")

        guard isAccessibilityTrusted else {
            if !formattedFallback.isEmpty { copyOnly(formattedFallback) }
            completion(false, "未授辅助功能权限，答案已复制到剪贴板")
            return
        }
        guard let targetApp = resolveTargetApp(vendor: .antigravity) else {
            if !formattedFallback.isEmpty { copyOnly(formattedFallback) }
            completion(false, "未找到运行中的 Antigravity 窗口，答案已复制到剪贴板")
            return
        }

        var candidateTitles: [String] = []
        if let t = targetTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.hasPrefix("AGY-") {
            candidateTitles.append(t)
        }
        if let alt = AgentCollectors.antigravityFirstPromptTitle(convId: rawSessionId),
           !alt.isEmpty, !candidateTitles.contains(alt) {
            candidateTitles.append(alt)
        }

        let targetPid = targetApp.processIdentifier
        let wasAlreadyFrontmost = targetApp.isActive
        let shouldReturn = (returnToApp != nil && returnToApp?.processIdentifier != targetPid)

        DispatchQueue.global(qos: .userInitiated).async {
            let appElem = AXUIElementCreateApplication(targetPid)
            _ = AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

            if !wasAlreadyFrontmost {
                DispatchQueue.main.sync {
                    activateAppReliably(targetApp)
                }
                let deadline = Date().addingTimeInterval(1.2)
                while Date() < deadline {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPid
                        && focusedWindow(of: appElem) != nil { break }
                    Thread.sleep(forTimeInterval: 0.025)
                }
                Thread.sleep(forTimeInterval: 0.08)
            }

            // 严格核验当前窗口确实是目标会话，否则尝试侧边栏切换并二次核验
            var matched = verifyOrRaiseTargetWindow(
                vendor: .antigravity,
                appElem: appElem,
                isTerminal: false,
                rawSessionId: rawSessionId,
                candidateTitles: candidateTitles,
                cwdName: nil
            )
            if !matched && !candidateTitles.isEmpty {
                if clickSidebarConversation(appElem: appElem, candidateTitles: candidateTitles) {
                    Thread.sleep(forTimeInterval: 0.30)
                    matched = verifyOrRaiseTargetWindow(
                        vendor: .antigravity,
                        appElem: appElem,
                        isTerminal: false,
                        rawSessionId: rawSessionId,
                        candidateTitles: candidateTitles,
                        cwdName: nil
                    )
                }
            }
            guard matched, let win = focusedWindow(of: appElem) else {
                DispatchQueue.main.async {
                    if !formattedFallback.isEmpty { copyOnly(formattedFallback) }
                    completion(false, "未能确认切到「\(displayTarget)」，答案已复制到剪贴板，请在窗口内确认")
                }
                return
            }

            var allSubmitted = true
            for q in questions {
                guard let rawAns = answers[q.questionText]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawAns.isEmpty else { continue }

                // 拆分本次要勾选的选项（多选按 ", " 分隔，同时保留整串兜底匹配）
                let presetLabels = q.options.map { $0.label }
                let chosenPresets: [String] = q.multiSelect
                    ? presetLabels.filter { rawAns.contains($0) }
                    : (presetLabels.first(where: { $0 == rawAns }) .map { [$0] } ?? [])

                var selectedAny = false
                if !chosenPresets.isEmpty {
                    for label in chosenPresets {
                        if clickAntigravityQuestionOption(in: win, optionLabel: label) {
                            selectedAny = true
                            Thread.sleep(forTimeInterval: 0.09)
                        }
                    }
                }

                // 提取自定义输入部分（若有）
                let customText: String = {
                    if chosenPresets.isEmpty { return rawAns }
                    var rest = rawAns
                    for p in chosenPresets {
                        rest = rest.replacingOccurrences(of: p, with: "")
                    }
                    return rest.trimmingCharacters(in: CharacterSet(charactersIn: ", ， \n\t"))
                }()

                if !customText.isEmpty {
                    if fillAntigravityOtherAnswer(in: win, text: customText) {
                        selectedAny = true
                        Thread.sleep(forTimeInterval: 0.09)
                    }
                }

                guard selectedAny else {
                    allSubmitted = false
                    break
                }

                // 点击 Continue / Submit 推进到下一题或最终提交
                if !clickAntigravityQuestionActionButton(in: win, targets: ["continue", "submit", "confirm", "继续", "提交"]) {
                    // 某些单选场景点击选项后可能自动推进，但若仍在按钮状态且找不到按钮则视为未能确认提交
                    Thread.sleep(forTimeInterval: 0.14)
                    if findAntigravityQuestionActionButton(in: win, targets: ["continue", "submit", "confirm", "继续", "提交"]) != nil {
                        allSubmitted = false
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.18)
            }

            if allSubmitted {
                // 等待最多 0.45s 确认问答卡片的 Continue/Submit 按钮已收起
                let settleDeadline = Date().addingTimeInterval(0.45)
                while Date() < settleDeadline {
                    if findAntigravityQuestionActionButton(in: win, targets: ["continue", "submit", "confirm", "继续", "提交"]) == nil {
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.06)
                }
                DispatchQueue.main.async {
                    if shouldReturn, let prev = returnToApp, !prev.isTerminated {
                        activateAppReliably(prev)
                    }
                    completion(true, "已向 Antigravity「\(displayTarget)」提交回答 ✓")
                }
            } else {
                DispatchQueue.main.async {
                    if !formattedFallback.isEmpty { copyOnly(formattedFallback) }
                    completion(false, "已切到 Antigravity「\(displayTarget)」，答案已复制到剪贴板，请直接点选提交")
                }
            }
        }
    }

    private static func clickAntigravityQuestionOption(in win: AXUIElement, optionLabel: String) -> Bool {
        let winFrame = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let contentMinX = winFrame.minX + min(220, winFrame.width * 0.14)
        let cardMinY = winFrame.minY + winFrame.height * 0.30

        let rawNorm = normalizeMatchText(optionLabel)
        let strippedRec = optionLabel
            .replacingOccurrences(of: "(Recommended)", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedNorm = normalizeMatchText(strippedRec)
        let probes = [rawNorm, strippedNorm, String(strippedNorm.prefix(16))].filter { $0.count >= 3 }
        guard !probes.isEmpty else { return false }

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        var bestElem: AXUIElement?
        var bestFrame: CGRect?
        var bestScore = 0

        while cursor < queue.count && visited < 7500 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1

            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if let f = axFrame(elem), f.width > 12, f.height > 12 {
                // 剪枝：跳过左侧边栏与顶部标题栏，大幅提速
                if f.maxX < contentMinX || f.maxY < cardMinY {
                    if role == "AXGroup" || role == "AXScrollArea" || role == "AXWebArea" {
                        continue
                    }
                }
            }

            if role == "AXButton" || role == "AXRadioButton" || role == "AXCheckBox" || role == "AXStaticText" || role == "AXGroup" {
                let text = [
                    axStringAttribute(elem, kAXTitleAttribute as CFString),
                    axStringAttribute(elem, kAXValueAttribute as CFString),
                    axStringAttribute(elem, kAXDescriptionAttribute as CFString),
                ].compactMap { $0 }.joined(separator: " ")
                let norm = normalizeMatchText(text)
                if !norm.isEmpty && norm.count < 400, let f = axFrame(elem),
                   f.minX >= contentMinX - 20, f.midY >= cardMinY, f.height < 140 {
                    var score = 0
                    if norm == rawNorm || norm == strippedNorm {
                        score = 100
                    } else if probes.contains(where: { norm.contains($0) || $0.contains(norm) && norm.count >= 6 }) {
                        score = 80
                    }
                    if score > 0 {
                        if role == "AXButton" || role == "AXRadioButton" || role == "AXCheckBox" { score += 15 }
                        if f.midY > winFrame.minY + winFrame.height * 0.55 { score += 5 }
                        if score > bestScore {
                            bestScore = score
                            bestElem = elem
                            bestFrame = f
                            if score >= 115 { break }
                        }
                    }
                }
            }

            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 14000 {
                queue.append(contentsOf: children)
            }
        }

        guard let target = bestElem else { return false }
        let role = axStringAttribute(target, kAXRoleAttribute as CFString) ?? ""
        if (role == "AXButton" || role == "AXRadioButton" || role == "AXCheckBox"),
           AXUIElementPerformAction(target, kAXPressAction as CFString) == .success {
            return true
        }
        if let f = bestFrame, f.width > 8, f.height > 8 {
            clickPoint(CGPoint(x: min(f.maxX - 10, f.minX + 40), y: f.midY))
            return true
        }
        return false
    }

    private static func fillAntigravityOtherAnswer(in win: AXUIElement, text: String) -> Bool {
        let winFrame = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let contentMinX = winFrame.minX + min(220, winFrame.width * 0.14)
        let cardMinY = winFrame.minY + winFrame.height * 0.35

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        var otherElem: AXUIElement?
        var otherFrame: CGRect?

        while cursor < queue.count && visited < 7500 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1

            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXTextField" || role == "AXTextArea" || role == "AXButton" || role == "AXStaticText" {
                let label = composerLabel(elem) + " " + (axStringAttribute(elem, kAXValueAttribute as CFString) ?? "").lowercased()
                if (label.contains("other") || label.contains("write your answer") || label.contains("自定义")),
                   !label.contains("message input"), !label.contains("ask anything"),
                   let f = axFrame(elem), f.minX >= contentMinX - 20, f.midY >= cardMinY, f.height < 90 {
                    otherElem = elem
                    otherFrame = f
                    if role == "AXTextField" || role == "AXTextArea" { break }
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 14000 {
                queue.append(contentsOf: children)
            }
        }

        guard let elem = otherElem, let f = otherFrame else { return false }
        _ = AXUIElementSetAttributeValue(elem, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        clickPoint(CGPoint(x: min(f.maxX - 12, f.minX + 48), y: f.midY))
        Thread.sleep(forTimeInterval: 0.08)

        let savedClipboard: String? = DispatchQueue.main.sync {
            NSPasteboard.general.string(forType: .string)
        }
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
        postKeyCombo(virtualKey: 9, flags: .maskCommand) // ⌘V
        Thread.sleep(forTimeInterval: 0.08)
        if let savedClipboard {
            DispatchQueue.main.sync {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(savedClipboard, forType: .string)
            }
        }
        return true
    }

    private static func findAntigravityQuestionActionButton(in win: AXUIElement, targets: [String]) -> (AXUIElement, CGRect)? {
        let winFrame = axFrame(win) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let contentMinX = winFrame.minX + min(220, winFrame.width * 0.14)
        let cardMinY = winFrame.minY + winFrame.height * 0.35

        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0

        while cursor < queue.count && visited < 7500 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1
            let role = axStringAttribute(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" {
                let text = [
                    axStringAttribute(elem, kAXTitleAttribute as CFString),
                    axStringAttribute(elem, kAXDescriptionAttribute as CFString),
                    axStringAttribute(elem, kAXValueAttribute as CFString),
                ].compactMap { $0 }.joined(separator: " ").lowercased()
                if targets.contains(where: { text.contains($0) }),
                   let f = axFrame(elem), f.minX >= contentMinX, f.midY >= cardMinY, f.width > 24, f.height < 60 {
                    var enabledRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(elem, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                       let enabled = enabledRef as? Bool, !enabled {
                        continue
                    }
                    return (elem, f)
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 14000 {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }

    private static func clickAntigravityQuestionActionButton(in win: AXUIElement, targets: [String]) -> Bool {
        guard let (btn, f) = findAntigravityQuestionActionButton(in: win, targets: targets) else { return false }
        if AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success {
            return true
        }
        clickPoint(CGPoint(x: f.midX, y: f.midY))
        return true
    }

    // MARK: - AX Helper Primitives

    private static func axElementAttribute(_ elem: AXUIElement, _ attr: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr, &value) == .success,
              let raw = value,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return nil
        }
        return (raw as! AXUIElement)
    }

    private static func axStringAttribute(_ elem: AXUIElement, _ attr: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr, &value) == .success else { return nil }
        return value as? String
    }

    private static func axChildren(_ elem: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &value) == .success,
              let arr = value as? [AXUIElement] else {
            return []
        }
        return arr
    }

    private static func axFrame(_ elem: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, CFGetTypeID(pVal) == AXValueGetTypeID(),
              let sVal = sizeRef, CFGetTypeID(sVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sVal as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private static func clickPoint(_ pt: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.025)
        if let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) {
            up.post(tap: .cghidEventTap)
        }
    }

    private static func postKeyCombo(virtualKey: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: virtualKey, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.02)
        if let up = CGEvent(keyboardEventSource: src, virtualKey: virtualKey, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
    }
}
