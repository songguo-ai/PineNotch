import Foundation

/// 只读调用 OpenAI 官方 Codex 用量接口（`GET https://chatgpt.com/backend-api/wham/usage`），
/// 复用 `~/.codex/auth.json` 中的 `access_token` 与 `account_id`，绝不消耗 `refresh_token` 或修改任何本地凭证。
/// 实现 Codex 7 天/5 小时额度与积分余额的 0 切窗全自动实时更新（无需再等发消息写 JSONL）。
enum CodexQuotaFetcher {
    private static let endpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    private static let authURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/auth.json")
    private static var cacheURL: URL {
        PineNotchPaths.supportDir.appendingPathComponent("codex-quota-cache.json")
    }

    static func fetchQuotas() async -> [VendorQuotaItem] {
        guard let cred = loadReadOnlyCredential() else {
            return loadCachedQuotas()
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(cred.accessToken)", forHTTPHeaderField: "Authorization")
        if let acct = cred.accountId, !acct.isEmpty {
            req.setValue(acct, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("codex-cli", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return loadCachedQuotas()
        }

        let items = parseUsageJSON(data)
        if !items.isEmpty {
            saveCachedQuotas(items)
            return items
        }
        return loadCachedQuotas()
    }

    private struct CodexCredential {
        let accessToken: String
        let accountId: String?
    }

    private static func loadReadOnlyCredential() -> CodexCredential? {
        guard let data = try? Data(contentsOf: authURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = obj["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String, !token.isEmpty else {
            return nil
        }
        let acct = tokens["account_id"] as? String
        return CodexCredential(accessToken: token, accountId: acct)
    }

    private static func parseUsageJSON(_ data: Data) -> [VendorQuotaItem] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rl = obj["rate_limit"] as? [String: Any] else {
            return []
        }

        let creditNote: String? = {
            guard let credits = obj["credits"] as? [String: Any],
                  (credits["has_credits"] as? Bool) == true else { return nil }
            if let balStr = credits["balance"] as? String, let val = Double(balStr) {
                return String(format: "余额 %.2f 积分", val)
            }
            if let balNum = credits["balance"] as? NSNumber {
                return String(format: "余额 %.2f 积分", balNum.doubleValue)
            }
            return nil
        }()

        var items: [VendorQuotaItem] = []
        if let primary = rl["primary_window"] as? [String: Any],
           let item = makeWindowItem(window: primary, idSuffix: "primary", creditNote: creditNote) {
            items.append(item)
        }
        if let secondary = rl["secondary_window"] as? [String: Any],
           let item = makeWindowItem(window: secondary, idSuffix: "secondary", creditNote: nil) {
            items.append(item)
        }
        return items
    }

    private static func makeWindowItem(
        window: [String: Any],
        idSuffix: String,
        creditNote: String?
    ) -> VendorQuotaItem? {
        guard let pct = parseDouble(window["used_percent"]) else { return nil }
        let winSec = parseDouble(window["limit_window_seconds"])
        let label: String = {
            guard let s = winSec, s > 0 else { return "当前额度" }
            if s >= 5 * 86400 { return NotchCopyNormalizer.sevenDayQuotaLabel }
            if s >= 3600 { return "\(Int((s / 3600).rounded()))小时额度" }
            return "当前额度"
        }()

        var resetDate: Date? = nil
        if let ts = parseDouble(window["reset_at"]), ts > 0 {
            resetDate = Date(timeIntervalSince1970: ts)
        } else if let after = parseDouble(window["reset_after_seconds"]), after > 0 {
            resetDate = Date().addingTimeInterval(after)
        }

        let resetPart: String = {
            guard let resetDate else { return "" }
            let diff = resetDate.timeIntervalSinceNow
            if diff <= 0 { return "即将重置" }
            let totalMins = Int(diff / 60)
            let days = totalMins / (24 * 60)
            let hours = (totalMins % (24 * 60)) / 60
            let mins = totalMins % 60
            if days > 0 { return "\(days)天\(hours)h 后重置" }
            if hours > 0 { return "\(hours)h\(mins)m 后重置" }
            return "\(max(1, mins))m 后重置"
        }()

        let footnote: String? = {
            var parts: [String] = []
            if !resetPart.isEmpty { parts.append(resetPart) }
            if let creditNote { parts.append(creditNote) }
            parts.append("实时同步")
            return parts.joined(separator: " · ")
        }()

        return VendorQuotaItem(
            id: "codex-\(idSuffix)",
            vendor: .codex,
            label: label,
            usedPercent: pct,
            resetAt: resetDate,
            windowSeconds: winSec,
            footnoteText: footnote
        )
    }

    // MARK: - 磁盘持久化缓存

    private struct CachedPayload: Codable {
        struct Entry: Codable {
            let id: String
            let label: String
            let usedPercent: Double
            let resetAtEpoch: Double?
            let windowSeconds: Double?
            let creditNote: String?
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
            entries: items.map { item in
                let credit = item.footnoteText?
                    .components(separatedBy: " · ")
                    .first(where: { $0.contains("余额") })
                return CachedPayload.Entry(
                    id: item.id,
                    label: item.label,
                    usedPercent: item.usedPercent,
                    resetAtEpoch: item.resetAt?.timeIntervalSince1970,
                    windowSeconds: item.windowSeconds,
                    creditNote: credit
                )
            }
        )
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    static func loadCachedQuotas() -> [VendorQuotaItem] {
        guard let data = try? Data(contentsOf: cacheURL),
              let payload = try? JSONDecoder().decode(CachedPayload.self, from: data) else {
            return []
        }
        let fetchedAt = Date(timeIntervalSince1970: payload.fetchedAtEpoch)
        let sec = max(0, Int(Date().timeIntervalSince(fetchedAt)))
        let ageStr = sec < 60 ? "刚刚同步" : (sec < 3600 ? "\(sec / 60)分钟前同步" : (sec < 86400 ? "\(sec / 3600)小时前同步" : "\(sec / 86400)天前同步"))

        return payload.entries.map { entry in
            let resetDate = entry.resetAtEpoch.map { Date(timeIntervalSince1970: $0) }
            if let resetDate, resetDate.timeIntervalSinceNow <= 0 {
                let lastPct = Int(entry.usedPercent.rounded())
                return VendorQuotaItem(
                    id: entry.id,
                    vendor: .codex,
                    label: entry.label,
                    usedPercent: 0,
                    resetAt: resetDate,
                    windowSeconds: entry.windowSeconds,
                    valueOverrideText: "已过重置（上次 \(lastPct)%）",
                    footnoteText: "\(ageStr) · 周期已重置，点右上角同步刷新",
                    statusBadgeText: "待刷新",
                    isStaleReset: true
                )
            }
            var parts: [String] = []
            if let resetDate {
                let diff = max(0, resetDate.timeIntervalSinceNow)
                let totalMins = Int(diff / 60)
                let days = totalMins / (24 * 60)
                let hours = (totalMins % (24 * 60)) / 60
                let mins = totalMins % 60
                if days > 0 { parts.append("\(days)天\(hours)h 后重置") }
                else if hours > 0 { parts.append("\(hours)h\(mins)m 后重置") }
                else { parts.append("\(max(1, mins))m 后重置") }
            }
            if let c = entry.creditNote { parts.append(c) }
            parts.append(ageStr)
            return VendorQuotaItem(
                id: entry.id,
                vendor: .codex,
                label: entry.label,
                usedPercent: entry.usedPercent,
                resetAt: resetDate,
                windowSeconds: entry.windowSeconds,
                footnoteText: parts.joined(separator: " · ")
            )
        }
    }

    private static func parseDouble(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }
}
