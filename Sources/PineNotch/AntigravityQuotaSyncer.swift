import AppKit
import ApplicationServices
import Foundation

/// 通过 macOS 官方 Accessibility API 读取 Antigravity 客户端设置页可见的「Five Hour Limit Remaining」与「Weekly Limit Remaining」文字，
/// 持久化缓存到 `~/.pinenotch/antigravity-quota-cache.json`，并在额度页与 Claude / Codex 同屏实时倒计时展示。
/// 严格只读可见 UI 文本，不探测任何未公开本地端口/内部服务，不接触任何凭证。
enum AntigravityQuotaSyncer {
    private static var cacheURL: URL {
        PineNotchPaths.supportDir.appendingPathComponent("antigravity-quota-cache.json")
    }

    struct CachedQuota: Codable, Equatable {
        let id: String
        let label: String
        let usedPercent: Double
        let remainingPercent: Double
        let resetAtEpoch: Double?
        let windowSeconds: Double
    }

    struct CachedPayload: Codable {
        let syncedAtEpoch: Double
        let entries: [CachedQuota]
    }

    /// 从本地缓存加载最近一次同步的反重力 5h / 7天配额（重置时间随系统时钟实时倒计时）
    static func loadCachedQuotas() -> ([VendorQuotaItem], Date?) {
        guard let data = try? Data(contentsOf: cacheURL),
              let payload = try? JSONDecoder().decode(CachedPayload.self, from: data) else {
            return ([], nil)
        }
        let syncedAt = Date(timeIntervalSince1970: payload.syncedAtEpoch)
        let syncNote = formatSyncAge(syncedAt)
        let items: [VendorQuotaItem] = payload.entries.map { e in
            let resetDate = e.resetAtEpoch.map { Date(timeIntervalSince1970: $0) }
            let pastReset = (resetDate != nil && resetDate!.timeIntervalSinceNow <= 0)
            if pastReset {
                return VendorQuotaItem(
                    id: e.id,
                    vendor: .antigravity,
                    label: e.label,
                    usedPercent: 0,
                    resetAt: resetDate,
                    windowSeconds: e.windowSeconds,
                    valueOverrideText: "已过重置（上次 \(Int(e.usedPercent.rounded()))%）",
                    footnoteText: "已到刷新时间，点右上角「同步」更新 · \(syncNote)",
                    statusBadgeText: "待同步",
                    isStaleReset: true
                )
            }
            return VendorQuotaItem(
                id: e.id,
                vendor: .antigravity,
                label: e.label,
                usedPercent: e.usedPercent,
                resetAt: resetDate,
                windowSeconds: e.windowSeconds,
                valueOverrideText: "\(Int(e.usedPercent.rounded()))% 已用 · 剩\(Int(e.remainingPercent.rounded()))%",
                footnoteText: buildFootnote(resetEpoch: e.resetAtEpoch, syncNote: syncNote),
                statusBadgeText: nil,
                isStaleReset: false
            )
        }
        return (items, syncedAt)
    }

    private static func buildFootnote(resetEpoch: Double?, syncNote: String) -> String {
        if let resetEpoch {
            let diff = Int(Date(timeIntervalSince1970: resetEpoch).timeIntervalSinceNow)
            let resetStr: String
            if diff <= 0 {
                resetStr = "已到刷新时间，点同步更新"
            } else {
                let d = diff / 86400
                let h = (diff % 86400) / 3600
                let m = (diff % 3600) / 60
                if d > 0 { resetStr = "\(d)天\(h)h 后刷新" }
                else if h > 0 { resetStr = "\(h)h\(m)m 后刷新" }
                else { resetStr = "\(max(1, m))m 后刷新" }
            }
            return "\(resetStr) · \(syncNote)"
        }
        return syncNote
    }

    private static func formatSyncAge(_ date: Date) -> String {
        let sec = max(0, Int(Date().timeIntervalSince(date)))
        if sec < 60 { return "刚刚同步" }
        if sec < 3600 { return "\(sec / 60)分钟前同步" }
        if sec < 86400 { return "\(sec / 3600)小时前同步" }
        return "\(sec / 86400)天前同步"
    }

    /// 被动静默扫描：当用户正在看 Antigravity 设置页且已授辅助功能权限时，顺手抓取最新 5h/7d 配额并落盘
    static func tryPassiveSyncFromFrontmostAntigravity() -> [VendorQuotaItem]? {
        guard AXIsProcessTrusted() else { return nil }
        guard let front = NSWorkspace.shared.frontmostApplication,
              isAntigravityApp(front) else { return nil }
        return scrapeAndSave(pid: front.processIdentifier)
    }

    /// 全自动一键同步（零手动操作）：
    /// - 同桌面 Space 优先 0 切窗后台完成：自动点 Settings → 自动切 Models → 读取 5h/7天官方配额 → 自动点 Close 关回原对话
    /// - 跨桌面 Space 时自动临时激活读取、关回设置弹窗后自动切回原应用
    @MainActor
    static func syncNowInteractive(
        returnToApp: NSRunningApplication? = nil,
        completion: @escaping @MainActor (Bool, String, [VendorQuotaItem]) -> Void
    ) {
        guard AXIsProcessTrusted() else {
            let (cached, _) = loadCachedQuotas()
            completion(false, "请先完成辅助功能授权（删除旧条目重加并重启），再一键同步反重力配额", cached)
            return
        }
        guard let app = findAntigravityApp() else {
            let (cached, _) = loadCachedQuotas()
            completion(false, "未找到运行中的 Antigravity 窗口", cached)
            return
        }

        let pid = app.processIdentifier
        let agyBid = app.bundleIdentifier ?? "com.google.antigravity"
        let prevBid: String? = (returnToApp?.processIdentifier != pid && returnToApp?.isTerminated == false) ? returnToApp?.bundleIdentifier : nil

        DispatchQueue.global(qos: .userInitiated).async {
            let appElem = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

            var didActivateAgy = false
            var openedSettingsByUs = false

            func finish(ok: Bool, msg: String, items: [VendorQuotaItem]) {
                // 若设置弹窗是我们自动点开的，读完立刻自动关回原对话，不给用户留弹窗
                if openedSettingsByUs {
                    _ = clickCloseSettingsButtonIfPresent(appElem: appElem)
                }
                // 若因跨 Space 临时激活了 Antigravity，同步完用 /usr/bin/open -b 稳定切回原应用
                if didActivateAgy, let prevBid, !prevBid.isEmpty {
                    Thread.sleep(forTimeInterval: 0.08)
                    openBundle(prevBid)
                }
                DispatchQueue.main.async {
                    completion(ok, msg, items)
                }
            }

            // 0. 检查当前桌面能否直接拿到 Antigravity 窗口；若在另一 Space 拿不到窗口，才用 /usr/bin/open -b 跨 Space 激活
            if focusedWindow(of: appElem) == nil {
                didActivateAgy = true
                openBundle(agyBid)
                for _ in 0..<48 {
                    Thread.sleep(forTimeInterval: 0.025)
                    if focusedWindow(of: appElem) != nil { break }
                }
                Thread.sleep(forTimeInterval: 0.12)
            }

            // 1. 先检查 Settings 弹窗是否已经打开（找 Models tab）；若已在 Models 页先点一次「Refresh quota and credits data」拉云端最新值
            var modelsTab = findModelsTabButton(appElem: appElem)
            if modelsTab != nil {
                let refreshed = clickRefreshQuotaButtonIfPresent(appElem: appElem)
                if refreshed {
                    Thread.sleep(forTimeInterval: 0.60)
                    for _ in 1...18 {
                        if let hit = scrapeAndSave(pid: pid), hit.count >= 2 {
                            finish(ok: true, msg: "已刷新并同步 Antigravity 5h / 7天实时配额 ✓", items: hit)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                }
                if let hit = scrapeAndSave(pid: pid), !hit.isEmpty {
                    finish(ok: true, msg: "已同步 Antigravity 5h / 7天官方配额 ✓", items: hit)
                    return
                }
            }

            // 2. 若 Settings 弹窗尚未打开，倒序扫描精准命中左下角客户端 Settings 按钮并点击，等待 Models tab 出现
            if modelsTab == nil {
                if clickSettingsButtonIfPresent(appElem: appElem) {
                    openedSettingsByUs = true
                    for _ in 1...8 {
                        Thread.sleep(forTimeInterval: 0.20)
                        if let m = findModelsTabButton(appElem: appElem) {
                            modelsTab = m
                            break
                        }
                    }
                }
            }

            // 3. 点击已找到的「Models」tab → 点击页面内「Refresh quota and credits data」拉云端最新值 → 等待重新渲染完成读取
            if let m = modelsTab {
                if pressElementOrParent(m) {
                    Thread.sleep(forTimeInterval: 0.40)
                    var clickedRefresh = false
                    for _ in 1...4 {
                        if clickRefreshQuotaButtonIfPresent(appElem: appElem) {
                            clickedRefresh = true
                            break
                        }
                        Thread.sleep(forTimeInterval: 0.15)
                    }
                    if clickedRefresh {
                        // 等待页面进入 loading 并由云端重新回填（避免瞬间读到刷新前的本地陈旧 UI 缓存）
                        Thread.sleep(forTimeInterval: 0.65)
                        for _ in 1...18 {
                            if let hit = scrapeAndSave(pid: pid), hit.count >= 2 {
                                finish(ok: true, msg: "已刷新并同步 Antigravity 5h / 7天实时配额 ✓", items: hit)
                                return
                            }
                            Thread.sleep(forTimeInterval: 0.25)
                        }
                    }
                    for _ in 1...6 {
                        if let hit = scrapeAndSave(pid: pid), !hit.isEmpty {
                            finish(ok: true, msg: "已自动同步 Antigravity 5h / 7天配额 ✓", items: hit)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                }
            }

            // 4. 兜底：若后台因未激活未响应 AXPress，用 /usr/bin/open -b 激活 Antigravity 重试一次自动点击
            if !didActivateAgy {
                didActivateAgy = true
                openBundle(agyBid)
                for _ in 0..<40 {
                    Thread.sleep(forTimeInterval: 0.025)
                    if focusedWindow(of: appElem) != nil { break }
                }
                Thread.sleep(forTimeInterval: 0.25)
                var m2 = findModelsTabButton(appElem: appElem)
                if m2 == nil, clickSettingsButtonIfPresent(appElem: appElem) {
                    openedSettingsByUs = true
                    for _ in 1...8 {
                        Thread.sleep(forTimeInterval: 0.20)
                        if let found = findModelsTabButton(appElem: appElem) {
                            m2 = found
                            break
                        }
                    }
                }
                if let m2, pressElementOrParent(m2) {
                    Thread.sleep(forTimeInterval: 0.40)
                    if clickRefreshQuotaButtonIfPresent(appElem: appElem) {
                        Thread.sleep(forTimeInterval: 0.65)
                        for _ in 1...18 {
                            if let hit = scrapeAndSave(pid: pid), hit.count >= 2 {
                                finish(ok: true, msg: "已刷新并同步 Antigravity 5h / 7天实时配额 ✓", items: hit)
                                return
                            }
                            Thread.sleep(forTimeInterval: 0.25)
                        }
                    }
                    for _ in 1...6 {
                        if let hit = scrapeAndSave(pid: pid), !hit.isEmpty {
                            finish(ok: true, msg: "已自动同步 Antigravity 5h / 7天配额 ✓", items: hit)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                }
            }

            let (cached, _) = loadCachedQuotas()
            finish(ok: false, msg: "自动同步未读到配额文字（请确认 Antigravity 窗口未最小化后重试）", items: cached)
        }
    }

    // MARK: - Accessibility 可见文本提取与解析

    private static func isAntigravityApp(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular else { return false }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        return bid == "com.google.antigravity" || name == "antigravity"
    }

    private static func findAntigravityApp() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { isAntigravityApp($0) && !$0.isTerminated }
    }

    private static func scrapeAndSave(pid: pid_t) -> [VendorQuotaItem]? {
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        guard let win = focusedWindow(of: appElem) else { return nil }
        let texts = collectVisibleTexts(root: win, maxNodes: 24000)
        guard !texts.isEmpty else { return nil }

        let parsed = parseQuotas(from: texts)
        guard !parsed.isEmpty else { return nil }

        saveCache(parsed)
        let (items, _) = loadCachedQuotas()
        return items
    }

    /// 解析 Antigravity Settings → Models & Usage 弹窗内的 Gemini Models 配额：
    /// 1. 严格锚定最后一次出现的「Gemini Models」（或「Models & Usage」）区块，杜绝被聊天窗口/终端日志里的历史百分比污染；
    /// 2. 遇到「Claude and GPT models」立刻截断，不跨模型组误吞另一组 100%；
    /// 3. 精确匹配整句标题并在下一项标题前截断，杜绝某项未渲染时跨行串位。
    static func parseQuotas(from texts: [String]) -> [CachedQuota] {
        // 先找所有包含真实配额标题的段落，优先锁定最后一次 "gemini models" 且紧邻配额标题的 Portal 弹窗区块
        var startIndex: Int?
        for i in stride(from: texts.count - 1, through: 0, by: -1) {
            let lower = texts[i].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "gemini models" {
                let lookAheadEnd = min(texts.count, i + 10)
                let hasLimitNearby = texts[i..<lookAheadEnd].contains { seg in
                    let l = seg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return l == "weekly limit remaining" || l == "five hour limit remaining" || l == "5-hour limit remaining"
                }
                if hasLimitNearby {
                    startIndex = i + 1
                    break
                }
            }
        }
        if startIndex == nil {
            for i in stride(from: texts.count - 1, through: 0, by: -1) {
                let lower = texts[i].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if lower.hasPrefix("models & usage") {
                    let lookAheadEnd = min(texts.count, i + 40)
                    let hasLimitNearby = texts[i..<lookAheadEnd].contains { seg in
                        let l = seg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        return l == "weekly limit remaining" || l == "five hour limit remaining" || l == "5-hour limit remaining"
                    }
                    if hasLimitNearby {
                        startIndex = i + 1
                        break
                    }
                }
            }
        }
        // 未找到 Settings → Models & Usage 弹窗锚点时直接返回空，绝不从普通聊天正文误抓取
        guard let start = startIndex else { return [] }

        var fiveHour: CachedQuota?
        var weekly: CachedQuota?

        for i in start..<texts.count {
            let lower = texts[i].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // 进入第二模型组（Claude and GPT models）时立刻停止，避免串组
            if lower == "claude and gpt models" || lower.hasPrefix("claude and gpt") {
                break
            }

            let isFiveHour = (lower == "five hour limit remaining" || lower == "5-hour limit remaining")
            let isWeekly = (lower == "weekly limit remaining")

            guard isFiveHour || isWeekly else { continue }
            if isFiveHour && fiveHour != nil { continue }
            if isWeekly && weekly != nil { continue }

            // 仅在紧邻该标题的最多 4 条文本内查找倒计时与纯百分比，遇下一个标题行立即终止防串位
            let sliceEnd = min(texts.count, i + 5)
            var remainingPct: Double?
            var resetAtEpoch: Double?

            for j in (i + 1)..<sliceEnd {
                let seg = texts[j].trimmingCharacters(in: .whitespacesAndNewlines)
                let segLower = seg.lowercased()
                if segLower == "weekly limit remaining"
                    || segLower == "five hour limit remaining"
                    || segLower == "5-hour limit remaining"
                    || segLower == "claude and gpt models"
                    || segLower == "gemini models" {
                    break
                }
                if remainingPct == nil, let pct = extractStrictPercent(from: seg) {
                    remainingPct = pct
                }
                if resetAtEpoch == nil, let resetDate = extractResetDate(from: seg) {
                    resetAtEpoch = resetDate.timeIntervalSince1970
                }
            }

            guard let rem = remainingPct else { continue }
            let clampedRem = max(0, min(100, rem))
            let used = max(0, min(100, 100.0 - clampedRem))

            if isFiveHour {
                fiveHour = CachedQuota(
                    id: "agy-five-hour",
                    label: "5小时额度",
                    usedPercent: used,
                    remainingPercent: clampedRem,
                    resetAtEpoch: resetAtEpoch,
                    windowSeconds: 5 * 3600
                )
            } else if isWeekly {
                weekly = CachedQuota(
                    id: "agy-weekly",
                    label: NotchCopyNormalizer.sevenDayQuotaLabel,
                    usedPercent: used,
                    remainingPercent: clampedRem,
                    resetAtEpoch: resetAtEpoch,
                    windowSeconds: 7 * 86400
                )
            }
        }

        var result: [CachedQuota] = []
        if let fh = fiveHour { result.append(fh) }
        if let wk = weekly { result.append(wk) }
        return result
    }

    /// 仅匹配纯百分比标签（例如 "93%"、"45%"、"100%"），避免从说明文案或聊天句子里误抓取数字
    private static func extractStrictPercent(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let re = try? NSRegularExpression(pattern: #"^(\d{1,3}(?:\.\d+)?)\s*%$"#),
              let m = re.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
              m.numberOfRanges > 1 else { return nil }
        let s = (trimmed as NSString).substring(with: m.range(at: 1))
        guard let v = Double(s), v >= 0, v <= 100 else { return nil }
        return v
    }

    private static func extractResetDate(from text: String) -> Date? {
        let lower = text.lowercased()
        guard lower.contains("refresh in") || lower.contains("reset in") || lower.contains("后刷新") else { return nil }
        var totalSeconds: TimeInterval = 0
        func matchNum(_ pattern: String) -> Double {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: lower, range: NSRange(location: 0, length: (lower as NSString).length)),
                  m.numberOfRanges > 1 else { return 0 }
            return Double((lower as NSString).substring(with: m.range(at: 1))) ?? 0
        }
        totalSeconds += matchNum(#"(\d+)\s*day"#) * 86400
        totalSeconds += matchNum(#"(\d+)\s*hour"#) * 3600
        totalSeconds += matchNum(#"(\d+)\s*min"#) * 60
        totalSeconds += matchNum(#"(\d+)\s*天"#) * 86400
        totalSeconds += matchNum(#"(\d+)\s*小时"#) * 3600
        totalSeconds += matchNum(#"(\d+)\s*分钟"#) * 60
        guard totalSeconds > 0 else { return nil }
        return Date().addingTimeInterval(totalSeconds)
    }

    /// 供 Orca 聚合额度等可信外部数据源同步落盘（保证离线/重启后立即展示最新 5h / 7天配额）
    static func saveExternalQuotas(_ entries: [CachedQuota]) {
        guard !entries.isEmpty else { return }
        saveCache(entries)
    }

    private static func saveCache(_ entries: [CachedQuota]) {
        let payload = CachedPayload(syncedAtEpoch: Date().timeIntervalSince1970, entries: entries)
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    // MARK: - AX 遍历原语

    private static func focusedWindow(of appElem: AXUIElement) -> AXUIElement? {
        func isSubstantial(_ el: AXUIElement) -> Bool {
            let f = axFrame(el)
            return f.width >= 300 && f.height >= 240
        }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &value) == .success,
           let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let w = raw as! AXUIElement
            if isSubstantial(w) { return w }
        }
        if AXUIElementCopyAttributeValue(appElem, kAXMainWindowAttribute as CFString, &value) == .success,
           let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let w = raw as! AXUIElement
            if isSubstantial(w) { return w }
        }
        if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &value) == .success,
           let wins = value as? [AXUIElement], !wins.isEmpty {
            let big = wins.filter(isSubstantial)
            if let largest = (big.isEmpty ? wins : big).max(by: {
                let f1 = axFrame($0); let f2 = axFrame($1)
                return f1.width * f1.height < f2.width * f2.height
            }) {
                return largest
            }
        }
        return nil
    }

    private static func axFrame(_ elem: AXUIElement) -> CGRect {
        var pRef: CFTypeRef?
        var sRef: CFTypeRef?
        AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &pRef)
        AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sRef)
        var pt = CGPoint.zero
        var sz = CGSize.zero
        if let pRef, CFGetTypeID(pRef) == AXValueGetTypeID() {
            AXValueGetValue(pRef as! AXValue, .cgPoint, &pt)
        }
        if let sRef, CFGetTypeID(sRef) == AXValueGetTypeID() {
            AXValueGetValue(sRef as! AXValue, .cgSize, &sz)
        }
        return CGRect(origin: pt, size: sz)
    }

    private static func openBundle(_ bid: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-b", bid]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }

    /// 倒序优先扫描并按按钮自身坐标锁死左下角客户端「Settings」按钮：
    /// 不对父容器做 minX 剪枝（避免误杀 Electron 祖先容器），同时过滤掉右侧内嵌 WebView/预览网页里同名的「设置/Settings」按钮。
    private static func clickSettingsButtonIfPresent(appElem: AXUIElement) -> Bool {
        guard let win = focusedWindow(of: appElem) else { return false }
        let wf = axFrame(win)
        var queue: [AXUIElement] = [win]
        var idx = 0
        var visited = 0
        var fallbackCandidate: AXUIElement?
        while idx < queue.count && visited < 24000 {
            let elem = queue[idx]
            idx += 1
            visited += 1

            let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" || role == "AXLink" {
                let title = (axString(elem, kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if title == "settings" || desc == "settings" || title == "设置" {
                    let f = axFrame(elem)
                    let inBottomLeftSidebar = f.minX >= wf.minX && f.minX < wf.minX + 120
                        && f.minY > wf.maxY - 120 && f.width >= 24 && f.height >= 20 && f.height <= 64
                    if inBottomLeftSidebar {
                        return AXUIElementPerformAction(elem, kAXPressAction as CFString) == .success
                    }
                    // 兜底仅保留英文 "settings" 且位于左半窗底部的按钮，避免误点预览网页里的「设置」
                    if fallbackCandidate == nil && (title == "settings" || desc == "settings")
                        && f.minX < wf.midX && f.minY > wf.midY && f.width >= 24 && f.height >= 20 {
                        fallbackCandidate = elem
                    }
                }
            }
            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &cRef) == .success,
               let children = cRef as? [AXUIElement], queue.count < 48000 {
                queue.append(contentsOf: children.reversed())
            }
        }
        if let fallbackCandidate {
            return AXUIElementPerformAction(fallbackCandidate, kAXPressAction as CFString) == .success
        }
        return false
    }

    private static func findModelsTabButton(appElem: AXUIElement) -> AXUIElement? {
        guard let win = focusedWindow(of: appElem) else { return nil }
        let wf = axFrame(win)
        var queue: [AXUIElement] = [win]
        var idx = 0
        var visited = 0
        var fallbackCandidate: AXUIElement?
        while idx < queue.count && visited < 24000 {
            let elem = queue[idx]
            idx += 1
            visited += 1

            let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" || role == "AXLink" || role == "AXRadioButton" || role == "AXTab" {
                let title = (axString(elem, kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if title == "models" || desc == "models" || title == "模型" {
                    let f = axFrame(elem)
                    // Settings 弹窗左侧菜单栏中的 Models 按钮（过滤右侧内嵌网页中同名按钮）
                    let inSettingsNav = f.minX >= wf.minX + 100 && f.minX < wf.midX
                        && f.minY >= wf.minY + 80 && f.minY <= wf.maxY - 80
                        && f.width >= 60 && f.height >= 20 && f.height <= 48
                    if inSettingsNav && (title == "models" || desc == "models") {
                        return elem
                    }
                    if fallbackCandidate == nil && inSettingsNav {
                        fallbackCandidate = elem
                    }
                }
            }
            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &cRef) == .success,
               let children = cRef as? [AXUIElement], queue.count < 48000 {
                queue.append(contentsOf: children.reversed())
            }
        }
        return fallbackCandidate
    }

    private static func pressElementOrParent(_ elem: AXUIElement) -> Bool {
        if AXUIElementPerformAction(elem, kAXPressAction as CFString) == .success {
            return true
        }
        var parentRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXParentAttribute as CFString, &parentRef) == .success,
           let raw = parentRef, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            return AXUIElementPerformAction(raw as! AXUIElement, kAXPressAction as CFString) == .success
        }
        return false
    }

    /// 点击 Models & Usage 页面顶部的「Refresh quota and credits data」按钮，强制客户端从云端拉取最新配额，避免读到陈旧 UI 缓存
    private static func clickRefreshQuotaButtonIfPresent(appElem: AXUIElement) -> Bool {
        guard let win = focusedWindow(of: appElem) else { return false }
        let wf = axFrame(win)
        var queue: [AXUIElement] = [win]
        var idx = 0
        var visited = 0
        while idx < queue.count && visited < 24000 {
            let elem = queue[idx]
            idx += 1
            visited += 1

            let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" {
                let title = (axString(elem, kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if title.contains("refresh quota") || desc.contains("refresh quota") {
                    let f = axFrame(elem)
                    if f.minX >= wf.minX + 360 && f.minY >= wf.minY + 60 && f.minY < wf.midY && f.width <= 48 && f.height <= 48 {
                        return AXUIElementPerformAction(elem, kAXPressAction as CFString) == .success
                    }
                }
            }
            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &cRef) == .success,
               let children = cRef as? [AXUIElement], queue.count < 48000 {
                queue.append(contentsOf: children.reversed())
            }
        }
        return false
    }

    /// 同步完成后自动关闭由我们打开的 Settings 弹窗（精准匹配弹窗右上角 Close 按钮，倒序遍历秒命中 Portal 弹窗）
    private static func clickCloseSettingsButtonIfPresent(appElem: AXUIElement) -> Bool {
        guard let win = focusedWindow(of: appElem) else { return false }
        let wf = axFrame(win)
        var queue: [AXUIElement] = [win]
        var idx = 0
        var visited = 0
        while idx < queue.count && visited < 24000 {
            let elem = queue[idx]
            idx += 1
            visited += 1

            let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" {
                let title = (axString(elem, kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if desc == "close" || title == "close" || title == "关闭" {
                    let f = axFrame(elem)
                    // 设置弹窗右上角 Close 按钮位于窗口内部右上区域（排除左上角红绿灯与底部区域）
                    if f.minX > wf.midX && f.minY > wf.minY + 40 && f.minY < wf.minY + 260 && f.width <= 48 && f.height <= 48 {
                        return AXUIElementPerformAction(elem, kAXPressAction as CFString) == .success
                    }
                }
            }
            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &cRef) == .success,
               let children = cRef as? [AXUIElement], queue.count < 48000 {
                queue.append(contentsOf: children.reversed())
            }
        }
        return false
    }

    private static func collectVisibleTexts(root: AXUIElement, maxNodes: Int) -> [String] {
        var result: [String] = []
        var queue: [AXUIElement] = [root]
        var idx = 0
        var visited = 0

        while idx < queue.count && visited < maxNodes {
            let elem = queue[idx]
            idx += 1
            visited += 1

            let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXStaticText" || role == "AXHeading" || role == "AXGroup" || role == "AXButton" {
                for attr in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                    if let s = axString(elem, attr as CFString)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !s.isEmpty, s.count <= 160 {
                        if result.last != s { result.append(s) }
                    }
                }
            }

            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &cRef) == .success,
               let children = cRef as? [AXUIElement], queue.count < maxNodes * 2 {
                queue.append(contentsOf: children)
            }
        }
        return result
    }

    private static func axString(_ elem: AXUIElement, _ attr: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr, &value) == .success else { return nil }
        return value as? String
    }
}
