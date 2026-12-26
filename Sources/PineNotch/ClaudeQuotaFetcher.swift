import AppKit
import ApplicationServices
import Foundation

enum ClaudeQuotaFetchState: Sendable {
    case ok([VendorQuotaItem])
    case tokenExpired(cached: [VendorQuotaItem], cachedAt: Date?)
    case unavailable(cached: [VendorQuotaItem], cachedAt: Date?)
}

/// 从本机 Claude Code 凭证（Keychain 或 ~/.claude/.credentials.json）无弹窗读取 OAuth Token，
/// 请求 Anthropic 官方 `/api/oauth/usage` 获取 5 小时与 7 天套餐额度，并缓存最近一次成功结果。
/// 严格只读，绝不刷新/覆盖 Claude Code 自身的凭证。
enum ClaudeQuotaFetcher {
    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private static let keychainService = "Claude Code-credentials"
    private static var cacheURL: URL {
        PineNotchPaths.supportDir.appendingPathComponent("claude-quota-cache.json")
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func fetchQuotaState() async -> ClaudeQuotaFetchState {
        let (cachedItems, cachedAt) = loadCachedQuotas()

        guard let cred = loadAccessCredential() else {
            return .unavailable(cached: cachedItems, cachedAt: cachedAt)
        }

        // 若本地凭证明确已过期，先快速返回 tokenExpired 状态（避免无意义 401 报错）
        if let expMs = cred.expiresAtMs, expMs > 0, Date().timeIntervalSince1970 * 1000 > expMs {
            return .tokenExpired(cached: cachedItems, cachedAt: cachedAt)
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(cred.token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("PineNotch", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else {
            return .unavailable(cached: cachedItems, cachedAt: cachedAt)
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            return .tokenExpired(cached: cachedItems, cachedAt: cachedAt)
        }

        guard (200..<300).contains(http.statusCode) else {
            return .unavailable(cached: cachedItems, cachedAt: cachedAt)
        }

        let items = parseUsageJSON(data)
        if !items.isEmpty {
            saveCachedQuotas(items)
            return .ok(items)
        }
        return .unavailable(cached: cachedItems, cachedAt: cachedAt)
    }

    /// 兼容旧调用，直接返回实时或缓存的 Claude 额度列表
    static func fetchQuotas() async -> [VendorQuotaItem] {
        switch await fetchQuotaState() {
        case .ok(let items):
            return items
        case .tokenExpired(let cached, _), .unavailable(let cached, _):
            return cached
        }
    }

    private struct OAuthCredential {
        let token: String
        let expiresAtMs: Double?
    }

    private static func loadAccessCredential() -> OAuthCredential? {
        if let kcData = readKeychainViaSecurityTool(), let cred = parseCredential(from: kcData) {
            return cred
        }
        let fallbackURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
        if let fileData = try? Data(contentsOf: fallbackURL), let cred = parseCredential(from: fileData) {
            return cred
        }
        return nil
    }

    /// 通过 `/usr/bin/security` 读取，复用 Claude Code 写入时的 ACL，避免触发系统密码授权弹窗
    private static func readKeychainViaSecurityTool() -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", keychainService, "-w"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice

        do { try proc.run() } catch { return nil }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }

        var trimmed = data
        while let last = trimmed.last, last == UInt8(ascii: "\n") || last == UInt8(ascii: "\r") {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseCredential(from data: Data) -> OAuthCredential? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return nil
        }
        let expMs = parseDouble(oauth["expiresAt"])
        return OAuthCredential(token: token, expiresAtMs: expMs)
    }

    // MARK: - 磁盘持久化缓存（防止令牌短暂过期或断网时额度卡片直接消失）

    private struct CachedPayload: Codable {
        struct Entry: Codable {
            let id: String
            let label: String
            let usedPercent: Double
            let resetAtEpoch: Double?
            let windowSeconds: Double?
        }
        let fetchedAtEpoch: Double
        let entries: [Entry]
    }

    static func saveExternalQuotas(_ items: [VendorQuotaItem]) {
        guard !items.isEmpty else { return }
        saveCachedQuotas(items)
    }

    private static func saveCachedQuotas(_ items: [VendorQuotaItem]) {
        let payload = CachedPayload(
            fetchedAtEpoch: Date().timeIntervalSince1970,
            entries: items.map {
                CachedPayload.Entry(
                    id: $0.id,
                    label: $0.label,
                    usedPercent: $0.usedPercent,
                    resetAtEpoch: $0.resetAt?.timeIntervalSince1970,
                    windowSeconds: $0.windowSeconds
                )
            }
        )
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    private static func formatCacheAge(_ date: Date) -> String {
        let sec = max(0, Int(Date().timeIntervalSince(date)))
        if sec < 60 { return "刚刚" }
        if sec < 3600 { return "\(sec / 60)分钟前" }
        if sec < 86400 { return "\(sec / 3600)小时前" }
        return "\(sec / 86400)天前"
    }

    static func loadCachedQuotas() -> ([VendorQuotaItem], Date?) {
        guard let data = try? Data(contentsOf: cacheURL),
              let payload = try? JSONDecoder().decode(CachedPayload.self, from: data) else {
            return ([], nil)
        }
        let fetchedAt = Date(timeIntervalSince1970: payload.fetchedAtEpoch)
        let ageSec = max(0, Date().timeIntervalSince(fetchedAt))
        let ageStr = formatCacheAge(fetchedAt)
        let isFresh = ageSec < 1800
        let items: [VendorQuotaItem] = payload.entries.map { entry in
            let resetDate = entry.resetAtEpoch.map { Date(timeIntervalSince1970: $0) }
            let pastReset = (resetDate != nil && resetDate!.timeIntervalSinceNow <= 0)
            let lastPct = Int(entry.usedPercent.rounded())
            if pastReset {
                return VendorQuotaItem(
                    id: entry.id,
                    vendor: .claude,
                    label: entry.label,
                    usedPercent: 0,
                    resetAt: resetDate,
                    windowSeconds: entry.windowSeconds,
                    valueOverrideText: "已过重置（上次 \(lastPct)%）",
                    footnoteText: "\(ageStr)同步 · 窗口已重置，点右上角「同步」刷新",
                    statusBadgeText: "待刷新",
                    isStaleReset: true
                )
            }
            let resetPart: String = {
                guard let resetDate else { return "" }
                let diff = max(0, resetDate.timeIntervalSinceNow)
                let totalMins = Int(diff / 60)
                let days = totalMins / (24 * 60)
                let hours = (totalMins % (24 * 60)) / 60
                let mins = totalMins % 60
                if days > 0 { return "\(days)天\(hours)h 后重置" }
                if hours > 0 { return "\(hours)h\(mins)m 后重置" }
                return "\(max(1, mins))m 后重置"
            }()
            let note: String = {
                if isFresh {
                    let syncLabel = ageSec < 60 ? "刚刚同步" : "\(ageStr)同步"
                    return resetPart.isEmpty ? syncLabel : "\(resetPart) · \(syncLabel)"
                }
                return resetPart.isEmpty ? "\(ageStr)缓存 · 点右上角「同步」更新" : "\(resetPart) · \(ageStr)缓存"
            }()
            return VendorQuotaItem(
                id: entry.id,
                vendor: .claude,
                label: entry.label,
                usedPercent: entry.usedPercent,
                resetAt: resetDate,
                windowSeconds: entry.windowSeconds,
                footnoteText: note,
                statusBadgeText: isFresh ? nil : "缓存",
                isStaleReset: false
            )
        }
        return (items, fetchedAt)
    }

    private static func parseUsageJSON(_ data: Data) -> [VendorQuotaItem] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var items: [VendorQuotaItem] = []

        if let limits = obj["limits"] as? [[String: Any]] {
            for entry in limits {
                guard let kind = entry["kind"] as? String,
                      let pct = parseDouble(entry["percent"]) else { continue }
                let label: String
                let winSec: TimeInterval?
                switch kind {
                case "session":
                    label = "5小时额度"
                    winSec = 5 * 3600
                case "weekly_all":
                    label = NotchCopyNormalizer.sevenDayQuotaLabel
                    winSec = 7 * 86400
                case "weekly_scoped":
                    let modelName = ((entry["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                    label = "\(modelName ?? "旗舰模型")周额度"
                    winSec = 7 * 86400
                default:
                    label = kind
                    winSec = nil
                }
                items.append(VendorQuotaItem(
                    id: "claude-\(kind)",
                    vendor: .claude,
                    label: label,
                    usedPercent: pct,
                    resetAt: parseDate(entry["resets_at"]),
                    windowSeconds: winSec
                ))
            }
        }

        if items.isEmpty {
            func appendLegacy(_ key: String, label: String, winSec: TimeInterval) {
                guard let entry = obj[key] as? [String: Any],
                      let util = parseDouble(entry["utilization"]) else { return }
                items.append(VendorQuotaItem(
                    id: "claude-\(key)",
                    vendor: .claude,
                    label: label,
                    usedPercent: util,
                    resetAt: parseDate(entry["resets_at"]),
                    windowSeconds: winSec
                ))
            }
            appendLegacy("five_hour", label: "5小时额度", winSec: 5 * 3600)
            appendLegacy("seven_day", label: NotchCopyNormalizer.sevenDayQuotaLabel, winSec: 7 * 86400)
            appendLegacy("seven_day_opus", label: "Opus 周额度", winSec: 7 * 86400)
            if !items.contains(where: { $0.id == "claude-seven_day_opus" }) {
                appendLegacy("seven_day_sonnet", label: "Sonnet 周额度", winSec: 7 * 86400)
            }
        }

        return items
    }

    private static func parseDouble(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    private static func parseDate(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        return isoFractional.date(from: s) ?? isoPlain.date(from: s)
    }
}

/// Claude Desktop（`Claude.app`）`Settings → Usage` 实时配额同步器：
/// - 解决仅使用 Claude Desktop 时 Keychain `Claude Code-credentials` 令牌过期导致额度卡在旧缓存的问题
/// - 优先走 0 切窗官方 API；令牌过期时自动从 Claude Desktop `Settings → Usage` 无障碍读取真实 5h / 7天额度并自动退回原界面与原应用
enum ClaudeDesktopQuotaSyncer {
    private static let claudeBundleId = "com.anthropic.claudefordesktop"

    /// 0 切窗被动抓取：仅当用户本人正在 Claude Desktop 的 Usage 页面时静默抓取最新 5h / 7天额度
    static func tryPassiveSyncFromFrontmostClaude() -> [VendorQuotaItem]? {
        guard AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              (front.bundleIdentifier ?? "").lowercased() == claudeBundleId else {
            return nil
        }
        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        guard let win = mainWindow(of: axApp) else { return nil }
        let items = parseUsageFromWindow(win)
        guard !items.isEmpty else { return nil }
        ClaudeQuotaFetcher.saveExternalQuotas(items)
        return ClaudeQuotaFetcher.loadCachedQuotas().0
    }

    /// 全自动同步入口：先试 0 切窗 OAuth API，令牌过期则自动切到 Claude Desktop → Settings → Usage 抓取 → 退回对话页并归位
    @MainActor
    static func syncNowInteractive(
        returnToApp: NSRunningApplication?,
        completion: @escaping @MainActor (Bool, String, [VendorQuotaItem]) -> Void
    ) {
        Task.detached(priority: .userInitiated) {
            // 1. 优先尝试 0 切窗官方 OAuth API（Keychain 令牌有效时直接秒更）
            let apiState = await ClaudeQuotaFetcher.fetchQuotaState()
            if case .ok(let liveItems) = apiState, !liveItems.isEmpty {
                await MainActor.run {
                    completion(true, "已实时同步 Claude 5h / 7天配额 ✓", liveItems)
                }
                return
            }

            // 2. 令牌过期时，通过 Claude Desktop Settings → Usage 全自动抓取
            guard AXIsProcessTrusted() else {
                let fallback = ClaudeQuotaFetcher.loadCachedQuotas().0
                await MainActor.run {
                    completion(false, "未授辅助功能权限，无法从 Claude 桌面端读取 Usage", fallback)
                }
                return
            }

            let claudeApp: NSRunningApplication? = await MainActor.run {
                NSWorkspace.shared.runningApplications.first {
                    $0.activationPolicy == .regular
                        && !$0.isTerminated
                        && (($0.bundleIdentifier ?? "").lowercased() == claudeBundleId || ($0.localizedName ?? "") == "Claude")
                }
            }
            guard let claudeApp else {
                let fallback = ClaudeQuotaFetcher.loadCachedQuotas().0
                await MainActor.run {
                    completion(false, "Claude 桌面端未运行且 CLI 令牌已过期，请先打开 Claude", fallback)
                }
                return
            }

            let pid = claudeApp.processIdentifier
            let prevBid: String? = await MainActor.run {
                guard let prev = returnToApp, !prev.isTerminated, prev.processIdentifier != pid else { return nil }
                return prev.bundleIdentifier
            }

            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

            // 跨全屏 Space 可靠切到 Claude Desktop
            openBundle(claudeBundleId)
            var mainWin: AXUIElement? = nil
            for _ in 0..<52 {
                let isFront: Bool = await MainActor.run {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                }
                if isFront, let w = mainWindow(of: axApp) {
                    mainWin = w
                    break
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            guard let win = mainWin else {
                if let prevBid { openBundle(prevBid) }
                let fallback = ClaudeQuotaFetcher.loadCachedQuotas().0
                await MainActor.run {
                    completion(false, "未能切到 Claude 窗口同步额度", fallback)
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(120))

            // 先检查当前是否已经在 Usage 页面
            var items = parseUsageFromWindow(win)
            var openedSettingsByUs = false

            if items.isEmpty {
                // 按 ⌘, 打开 Settings，再点击左侧 Usage
                postKeyCombo(virtualKey: 43, flags: .maskCommand)
                openedSettingsByUs = true
                try? await Task.sleep(for: .milliseconds(450))

                let sw = mainWindow(of: axApp) ?? win
                if clickUsageNavItem(in: sw) {
                    for _ in 0..<14 {
                        try? await Task.sleep(for: .milliseconds(140))
                        items = parseUsageFromWindow(sw)
                        if !items.isEmpty { break }
                    }
                } else {
                    items = parseUsageFromWindow(sw)
                }
            }

            // 如果是我们打开的 Settings，自动点顶部 Code / 返回按钮退回对话界面，保持窗口整洁
            if openedSettingsByUs, let sw = mainWindow(of: axApp) {
                exitSettingsToCode(in: sw)
                try? await Task.sleep(for: .milliseconds(100))
            }

            if let prevBid {
                openBundle(prevBid)
            }

            if !items.isEmpty {
                ClaudeQuotaFetcher.saveExternalQuotas(items)
                let fresh = ClaudeQuotaFetcher.loadCachedQuotas().0
                await MainActor.run {
                    completion(true, "已自动同步 Claude 5h / 7天配额 ✓", fresh)
                }
            } else {
                let fallback = ClaudeQuotaFetcher.loadCachedQuotas().0
                await MainActor.run {
                    completion(false, "未能在 Claude Settings → Usage 读到额度文本，请稍后重试", fallback)
                }
            }
        }
    }

    // MARK: - AX 解析与导航辅助

    private static func parseUsageFromWindow(_ win: AXUIElement) -> [VendorQuotaItem] {
        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        var texts: [String] = []
        var seenUsageHint = false

        while cursor < queue.count && visited < 5500 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1
            let role = axStr(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXStaticText" || role == "AXHeading" {
                let raw = (axStr(elem, kAXValueAttribute as CFString) ?? axStr(elem, kAXTitleAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    let low = raw.lowercased()
                    if low.contains("% used") || low.contains("current session") || low.contains("your usage")
                        || raw.contains("已用") || raw.contains("当前会话") {
                        seenUsageHint = true
                    }
                    texts.append(raw)
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 11000 {
                queue.append(contentsOf: children)
            }
        }

        guard seenUsageHint else { return [] }

        let pctRe = try? NSRegularExpression(pattern: #"(\d{1,3})\s*%\s*(?:used|已用|已使用)"#, options: [.caseInsensitive])
        var parsedPairs: [(pct: Double, resetLine: String?)] = []

        for (idx, line) in texts.enumerated() {
            guard let pctRe,
                  let m = pctRe.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let r = Range(m.range(at: 1), in: line),
                  let pct = Double(line[r]), pct >= 0, pct <= 100 else { continue }

            // 向前/向后邻近 2 行寻找对应的 "Resets ..." 行
            var resetLine: String? = nil
            for offset in [-1, 1, -2, 2] {
                let j = idx + offset
                guard j >= 0 && j < texts.count else { continue }
                let cand = texts[j]
                let low = cand.lowercased()
                if low.hasPrefix("resets ") || cand.contains("重置") {
                    resetLine = cand
                    break
                }
            }
            parsedPairs.append((pct, resetLine))
            if parsedPairs.count >= 2 { break }
        }

        guard !parsedPairs.isEmpty else { return [] }

        var result: [VendorQuotaItem] = []
        for (idx, pair) in parsedPairs.enumerated() {
            let isWeekly: Bool = {
                if let rl = pair.resetLine?.lowercased() {
                    let weekdays = ["mon", "tue", "wed", "thu", "fri", "sat", "sun", "周一", "周二", "周三", "周四", "周五", "周六", "周日", "星期"]
                    if weekdays.contains(where: { rl.contains($0) }) { return true }
                }
                return idx >= 1
            }()
            let id = isWeekly ? "claude-weekly_all" : "claude-session"
            let label = isWeekly ? NotchCopyNormalizer.sevenDayQuotaLabel : NotchCopyNormalizer.fiveHourQuotaLabel
            let winSec: TimeInterval = isWeekly ? 7 * 86400 : 5 * 3600
            let resetDate = pair.resetLine.flatMap { parseClaudeResetDate($0) }
            result.append(VendorQuotaItem(
                id: id,
                vendor: .claude,
                label: label,
                usedPercent: pair.pct,
                resetAt: resetDate,
                windowSeconds: winSec
            ))
        }
        return result
    }

    /// 解析 Claude Desktop Usage 页重置文本：
    /// - `Resets at 7:30 PM` / `Resets at 19:30`
    /// - `Resets in 2 hr 15 min` / `Resets in 45 min`
    /// - `Resets Friday 10:00 PM` / `Resets Fri 10:00 PM`
    private static func parseClaudeResetDate(_ raw: String) -> Date? {
        let now = Date()
        let cal = Calendar.current
        let lower = raw.lowercased()

        // 1. 相对倒计时：Resets in 2 hr 15 min
        if lower.contains(" in ") {
            var totalSec: TimeInterval = 0
            if let re = try? NSRegularExpression(pattern: #"(\d+)\s*(?:d|day|days|天)"#, options: [.caseInsensitive]),
               let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let r = Range(m.range(at: 1), in: raw), let v = Double(raw[r]) {
                totalSec += v * 86400
            }
            if let re = try? NSRegularExpression(pattern: #"(\d+)\s*(?:hr|hrs|hour|hours|h|小时)"#, options: [.caseInsensitive]),
               let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let r = Range(m.range(at: 1), in: raw), let v = Double(raw[r]) {
                totalSec += v * 3600
            }
            if let re = try? NSRegularExpression(pattern: #"(\d+)\s*(?:min|mins|minute|minutes|m|分钟)"#, options: [.caseInsensitive]),
               let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let r = Range(m.range(at: 1), in: raw), let v = Double(raw[r]) {
                totalSec += v * 60
            }
            if totalSec > 0 { return now.addingTimeInterval(totalSec) }
        }

        // 提取时分（如 7:30 PM / 10:00 PM / 19:30）
        guard let timeRe = try? NSRegularExpression(pattern: #"(\d{1,2}):(\d{2})\s*(am|pm)?"#, options: [.caseInsensitive]),
              let tm = timeRe.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let hRange = Range(tm.range(at: 1), in: raw),
              let mRange = Range(tm.range(at: 2), in: raw),
              var hour = Int(raw[hRange]),
              let minute = Int(raw[mRange]) else {
            return nil
        }
        if tm.range(at: 3).location != NSNotFound, let ampmRange = Range(tm.range(at: 3), in: raw) {
            let ampm = raw[ampmRange].lowercased()
            if ampm == "pm" && hour < 12 { hour += 12 }
            if ampm == "am" && hour == 12 { hour = 0 }
        }

        // 2. 带星期：Resets Friday 10:00 PM
        let weekdayMap: [(String, Int)] = [
            ("sunday", 1), ("sun", 1), ("周日", 1), ("星期日", 1),
            ("monday", 2), ("mon", 2), ("周一", 2), ("星期一", 2),
            ("tuesday", 3), ("tue", 3), ("周二", 3), ("星期二", 3),
            ("wednesday", 4), ("wed", 4), ("周三", 4), ("星期三", 4),
            ("thursday", 5), ("thu", 5), ("周四", 5), ("星期四", 5),
            ("friday", 6), ("fri", 6), ("周五", 6), ("星期五", 6),
            ("saturday", 7), ("sat", 7), ("周六", 7), ("星期六", 7),
        ]
        if let hit = weekdayMap.first(where: { lower.contains($0.0) }) {
            var comps = DateComponents()
            comps.weekday = hit.1
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            return cal.nextDate(after: now, matching: comps, matchingPolicy: .nextTime)
        }

        // 3. 仅时间：Resets at 7:30 PM（今天或明天）
        var todayComps = cal.dateComponents([.year, .month, .day], from: now)
        todayComps.hour = hour
        todayComps.minute = minute
        todayComps.second = 0
        if let candidate = cal.date(from: todayComps) {
            return candidate > now ? candidate : cal.date(byAdding: .day, value: 1, to: candidate)
        }
        return nil
    }

    private static func clickUsageNavItem(in win: AXUIElement) -> Bool {
        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        var target: (AXUIElement, CGRect)? = nil
        while cursor < queue.count && visited < 4500 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1
            let role = axStr(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" || role == "AXLink" || role == "AXRadioButton" || role == "AXStaticText" {
                let t = [
                    axStr(elem, kAXTitleAttribute as CFString),
                    axStr(elem, kAXValueAttribute as CFString),
                    axStr(elem, kAXDescriptionAttribute as CFString),
                ].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if (t == "usage" || t == "使用情况" || t == "用量"),
                   let f = axFrame(elem), f.minX < 550, f.height < 52 {
                    target = (elem, f)
                    if role != "AXStaticText" { break }
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 9000 { queue.append(contentsOf: children) }
        }
        guard let (el, f) = target else { return false }
        if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return true }
        clickPoint(CGPoint(x: f.midX, y: f.midY))
        return true
    }

    private static func exitSettingsToCode(in win: AXUIElement) {
        var queue: [AXUIElement] = [win]
        var cursor = 0
        var visited = 0
        while cursor < queue.count && visited < 3000 {
            let elem = queue[cursor]
            cursor += 1
            visited += 1
            let role = axStr(elem, kAXRoleAttribute as CFString) ?? ""
            if role == "AXButton" || role == "AXLink" {
                let t = (axStr(elem, kAXTitleAttribute as CFString) ?? axStr(elem, kAXDescriptionAttribute as CFString) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if (t == "code" || t.contains("back") || t == "返回"),
                   let f = axFrame(elem), f.minY < 140, f.minX < 400 {
                    if AXUIElementPerformAction(elem, kAXPressAction as CFString) != .success {
                        clickPoint(CGPoint(x: f.midX, y: f.midY))
                    }
                    return
                }
            }
            let children = axChildren(elem)
            if !children.isEmpty && queue.count < 6000 { queue.append(contentsOf: children) }
        }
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

    private static func mainWindow(of axApp: AXUIElement) -> AXUIElement? {
        var wRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &wRef) == .success,
              let wins = wRef as? [AXUIElement] else { return nil }
        return wins.filter { (axFrame($0)?.width ?? 0) >= 300 && (axFrame($0)?.height ?? 0) >= 240 }
            .max(by: { ((axFrame($0)?.width ?? 0) * (axFrame($0)?.height ?? 0)) < ((axFrame($1)?.width ?? 0) * (axFrame($1)?.height ?? 0)) })
    }

    private static func axStr(_ el: AXUIElement, _ attr: CFString) -> String? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr, &v) == .success ? (v as? String) : nil
    }

    private static func axChildren(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success ? ((v as? [AXUIElement]) ?? []) : []
    }

    private static func axFrame(_ el: AXUIElement) -> CGRect? {
        var pRef: CFTypeRef?
        var sRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sRef) == .success,
              let pv = pRef, let sv = sRef,
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sv as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    private static func clickPoint(_ pt: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.025)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private static func postKeyCombo(virtualKey: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        if let d = CGEvent(keyboardEventSource: src, virtualKey: virtualKey, keyDown: true) { d.flags = flags; d.post(tap: .cghidEventTap) }
        Thread.sleep(forTimeInterval: 0.02)
        if let u = CGEvent(keyboardEventSource: src, virtualKey: virtualKey, keyDown: false) { u.flags = flags; u.post(tap: .cghidEventTap) }
    }
}
