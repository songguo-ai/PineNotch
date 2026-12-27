import AppKit
import Foundation
import Observation

/// 版本更新检测相关的偏好存储键（统一真源，避免分散硬编码）
enum UpdateCheckerKeys {
    static let autoCheckEnabled = "pinenotch.update.autoCheckEnabled"
    static let lastCheckedAt = "pinenotch.update.lastCheckedAt"
    static let skippedVersion = "pinenotch.update.skippedVersion"
    static let etag = "pinenotch.update.etag"
    static let cachedRelease = "pinenotch.update.cachedRelease"
}

/// 严格数字语义化版本号（SemVer 比较器）
/// - 自动剥离单个前导 `v` / `V`
/// - 按数值逐段比较（如 `1.10.0 > 1.2.0`、`1.2 > 1.1.9`、`1.1.1 == v1.1.1`）
/// - 安全处理预发布后缀（`-beta.1` < 正式版）与构建元数据（`+build.4` 不参与大小比较）
/// - 非法、溢出或非标准格式安全返回 `nil`，永不崩溃
struct SemanticVersion: Equatable, Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    var shortString: String {
        if let prerelease, !prerelease.isEmpty {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    var displayTag: String {
        "v\(shortString)"
    }

    var description: String { shortString }

    var isPrerelease: Bool {
        if let prerelease, !prerelease.isEmpty { return true }
        return false
    }

    init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        let cleaned = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prerelease = (cleaned?.isEmpty == false) ? cleaned : nil
    }

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 仅剥离单个前导 v / V（拒绝 vv1.0.0 等异常串）
        if text.first == "v" || text.first == "V" {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        // 剥离构建元数据 (+build...)，不参与版本大小比较
        if let plusIdx = text.firstIndex(of: "+") {
            let buildPart = text[text.index(after: plusIdx)...]
            guard !buildPart.isEmpty else { return nil }
            text = String(text[..<plusIdx])
        }

        // 拆分预发布后缀 (-beta.1 / -rc1 等)
        var parsedPrerelease: String? = nil
        if let hyphenIdx = text.firstIndex(of: "-") {
            let suffix = String(text[text.index(after: hyphenIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !suffix.isEmpty else { return nil }
            parsedPrerelease = suffix
            text = String(text[..<hyphenIdx])
        }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        // 至少包含主版本与次版本（例如 1.2 或 1.2.3），避免把纯年份/纯数字误判为版本号
        guard parts.count >= 2 && parts.count <= 3 else { return nil }

        var numbers: [Int] = []
        numbers.reserveCapacity(3)
        for (idx, partSub) in parts.enumerated() {
            let part = String(partSub)
            guard !part.isEmpty else { return nil }

            // 容错：最后一段紧跟非标准字母后缀（如 1.2.3rc1）时拆分出数字与非标准后缀，避免崩溃
            if idx == parts.count - 1,
               parsedPrerelease == nil,
               let firstNonDigit = part.firstIndex(where: { !$0.isASCII || !$0.isNumber }),
               firstNonDigit > part.startIndex {
                let digits = String(part[..<firstNonDigit])
                let trailing = String(part[firstNonDigit...])
                guard let value = Int(digits), value >= 0 else { return nil }
                numbers.append(value)
                parsedPrerelease = trailing
                continue
            }

            guard part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), value >= 0 else {
                return nil
            }
            numbers.append(value)
        }

        self.major = numbers[0]
        self.minor = numbers[1]
        self.patch = numbers.count >= 3 ? numbers[2] : 0
        self.prerelease = parsedPrerelease
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // 预发布版严格低于同号正式版
            return true
        case (nil, _?):
            return false
        case let (lPre?, rPre?):
            return comparePrerelease(lPre, rPre)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let rParts = rhs.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let count = min(lParts.count, rParts.count)
        for i in 0..<count {
            let a = lParts[i]
            let b = rParts[i]
            if a == b { continue }
            let aNum = a.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(a) : nil
            let bNum = b.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(b) : nil
            switch (aNum, bNum) {
            case let (x?, y?):
                return x < y
            case (_?, nil):
                // SemVer 2.0.0: 纯数字标识符优先级低于非数字标识符
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return a.localizedStandardCompare(b) == .orderedAscending
            }
        }
        return lParts.count < rParts.count
    }
}

/// 当前应用版本号真源解析器
/// 仅认 PineNotch 自身的 `CFBundleShortVersionString`（开发 CLI / 单测环境支持显式注入或回退读取仓库 `Info.plist`，绝不在源码中二次硬编码版本号）
enum AppVersionProvider {
    static let expectedBundleIdentifier = "ai.songguo.pinenotch"
    static let expectedBundleName = "PineNotch"

    static func currentVersion(
        override: String? = nil,
        bundle: Bundle = .main,
        fallbackPlistURLs: [URL]? = nil
    ) -> String {
        if let override = cleanedVersion(override) {
            return override
        }
        if let resolved = resolve(
            infoDictionary: bundle.infoDictionary,
            fallbackPlistURLs: fallbackPlistURLs ?? defaultFallbackPlistURLs(bundle: bundle)
        ) {
            return resolved
        }
        return "0.0.0"
    }

    static func resolve(
        infoDictionary: [String: Any]?,
        fallbackPlistURLs: [URL] = []
    ) -> String? {
        if let dict = infoDictionary, isPineNotchInfoDictionary(dict),
           let ver = cleanedVersion(dict["CFBundleShortVersionString"] as? String) {
            return ver
        }
        for url in fallbackPlistURLs {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  isPineNotchInfoDictionary(plist),
                  let ver = cleanedVersion(plist["CFBundleShortVersionString"] as? String) else {
                continue
            }
            return ver
        }
        return nil
    }

    private static func isPineNotchInfoDictionary(_ dict: [String: Any]) -> Bool {
        if let bid = dict["CFBundleIdentifier"] as? String, bid == expectedBundleIdentifier {
            return true
        }
        if let name = dict["CFBundleName"] as? String, name == expectedBundleName {
            return true
        }
        return false
    }

    private static func cleanedVersion(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, SemanticVersion(trimmed) != nil else { return nil }
        return trimmed
    }

    private static func defaultFallbackPlistURLs(bundle: Bundle) -> [URL] {
        var candidates: [URL] = []
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Info.plist"))
        if let execURL = bundle.executableURL {
            var dir = execURL.deletingLastPathComponent()
            for _ in 0..<5 {
                candidates.append(dir.appendingPathComponent("Info.plist"))
                dir.deleteLastPathComponent()
            }
        }
        return candidates
    }
}

/// 经过安全校验与归一化后的 GitHub Release 信息
struct GitHubReleaseInfo: Equatable, Codable, Sendable {
    let tagName: String
    let version: SemanticVersion
    let htmlURL: URL
    let name: String?
    let notesSummary: String?
    let publishedAt: String?

    var displayTag: String {
        version.displayTag
    }
}

/// 原始 HTTP 响应抽象（便于单测完全隔离网络）
struct UpdateHTTPResponse: Sendable {
    let statusCode: Int
    let data: Data
    let etag: String?
}

/// 更新检查失败分类（对外只暴露克制简洁的中文提示）
enum UpdateCheckError: Error, Equatable, Sendable {
    case networkError
    case rateLimited
    case httpError(Int)
    case invalidResponse

    var userFriendlyMessage: String {
        switch self {
        case .networkError:
            return "暂时无法连接 GitHub，请稍后重试"
        case .rateLimited:
            return "GitHub 请求频率受限，请稍后再试"
        case .httpError:
            return "暂时无法获取最新版本信息，请稍后重试"
        case .invalidResponse:
            return "版本信息解析失败，请稍后重试"
        }
    }
}

/// 单次版本检查的确定性结果
enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(latestVersion: SemanticVersion?)
    case updateAvailable(GitHubReleaseInfo)
    case skipped(GitHubReleaseInfo)
    case throttled
    case failed(UpdateCheckError)
}

/// 打开下载页的确定性结果（区分无可用更新、链接未通过安全校验与系统浏览器打开失败）
enum UpdateDownloadOpenResult: Equatable, Sendable {
    case opened
    case noAvailableUpdate
    case untrustedURL
    case openFailed
}

/// UI 展示态（可观测）
enum UpdateCheckStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date?)
    case available(GitHubReleaseInfo)
    case skipped(GitHubReleaseInfo)
    case failed(String)
}

/// GitHub Release JSON 解析与安全校验纯逻辑层
enum GitHubReleaseParser {
    static let repoSlug = "songguo-ai/PineNotch"

    static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!
    }

    static var installCommand: String {
        "curl -fsSL https://raw.githubusercontent.com/\(repoSlug)/main/scripts/install.sh | bash"
    }

    private struct RawPayload: Decodable {
        let tagName: String?
        let htmlURL: String?
        let name: String?
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let publishedAt: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case name
            case body
            case draft
            case prerelease
            case publishedAt = "published_at"
        }
    }

    enum ParsedRelease: Equatable, Sendable {
        case release(GitHubReleaseInfo)
        case ignoredPreOrDraft
    }

    /// 严格校验允许打开的下载链接：仅允许 `https://github.com/songguo-ai/PineNotch/...`
    /// 防御 scheme 降级、域名后缀欺骗、仓库前缀欺骗、userinfo 伪装与路径穿越
    static func isAllowedReleaseURL(_ url: URL, repoSlug: String = GitHubReleaseParser.repoSlug) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        guard url.host?.lowercased() == "github.com" else { return false }
        guard url.user == nil && url.password == nil && url.port == nil else { return false }

        // 先拒绝原始路径中显式包含 ".." 段，再基于标准化路径做严格前缀匹配
        if url.pathComponents.contains("..") {
            return false
        }
        let normalizedPath = url.standardized.path.lowercased()
        let requiredPrefix = "/\(repoSlug.lowercased())/"
        return normalizedPath.hasPrefix(requiredPrefix) && normalizedPath.count > requiredPrefix.count
    }

    static func parse(
        data: Data,
        repoSlug: String = GitHubReleaseParser.repoSlug
    ) throws -> ParsedRelease {
        let payload: RawPayload
        do {
            payload = try JSONDecoder().decode(RawPayload.self, from: data)
        } catch {
            throw UpdateCheckError.invalidResponse
        }

        if payload.draft == true || payload.prerelease == true {
            return .ignoredPreOrDraft
        }

        guard let rawTag = payload.tagName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTag.isEmpty,
              let version = SemanticVersion(rawTag) else {
            throw UpdateCheckError.invalidResponse
        }

        if version.isPrerelease {
            return .ignoredPreOrDraft
        }

        guard let rawURL = payload.htmlURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let htmlURL = URL(string: rawURL),
              isAllowedReleaseURL(htmlURL, repoSlug: repoSlug) else {
            throw UpdateCheckError.invalidResponse
        }

        let cleanedName = payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = summarizeReleaseNotes(payload.body)

        return .release(
            GitHubReleaseInfo(
                tagName: rawTag,
                version: version,
                htmlURL: htmlURL,
                name: (cleanedName?.isEmpty == false) ? cleanedName : nil,
                notesSummary: summary,
                publishedAt: payload.publishedAt
            )
        )
    }

    /// 提取克制的 1–2 行更新摘要，避免把整段 Markdown 塞进灵动岛紧凑卡片
    static func summarizeReleaseNotes(_ rawBody: String?, maxChars: Int = 110) -> String? {
        guard let rawBody, !rawBody.isEmpty else { return nil }
        // 移除 HTML 注释
        let withoutComments = rawBody.replacingOccurrences(
            of: #"<!--[\s\S]*?-->"#,
            with: "",
            options: .regularExpression
        )
        var picked: [String] = []
        for rawLine in withoutComments.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            // 跳过纯分割线、代码块围栏、表格线或图片链接
            if line.hasPrefix("```") || line.hasPrefix("---") || line.hasPrefix("|") || line.hasPrefix("![") {
                continue
            }
            // 跳过纯标题行（如果有后续正文项会更清晰；若整篇只有标题则兜底）
            if line.hasPrefix("#") { continue }

            // 清理列表项符号与粗体/代码包裹
            line = line.replacingOccurrences(of: #"^[-*•+]\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            picked.append(line)
            if picked.count >= 2 { break }
        }
        guard !picked.isEmpty else { return nil }
        let joined = picked.joined(separator: " · ")
        if joined.count <= maxChars { return joined }
        return String(joined.prefix(maxChars - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    static func makeRequest(
        currentVersion: String,
        etag: String?,
        apiURL: URL = GitHubReleaseParser.latestReleaseAPIURL,
        timeoutInterval: TimeInterval = 10
    ) -> URLRequest {
        var req = URLRequest(url: apiURL)
        req.httpMethod = "GET"
        req.timeoutInterval = timeoutInterval
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PineNotch/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        return req
    }
}

/// 更新状态持久化存储抽象（生产环境走 `PineNotchPaths.defaults`，单测可注入纯内存实现，绝不向 `~/Library/Preferences/` 写入残留 plist）
protocol UpdatePreferencesStorage: AnyObject, Sendable {
    func double(forKey key: String) -> Double
    func string(forKey key: String) -> String?
    func data(forKey key: String) -> Data?
    func set(_ value: Double, forKey key: String)
    func set(_ value: String, forKey key: String)
    func set(_ value: Data, forKey key: String)
    func removeObject(forKey key: String)
}

final class UserDefaultsUpdateStorage: UpdatePreferencesStorage, @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = PineNotchPaths.defaults) {
        self.defaults = defaults
    }

    func double(forKey key: String) -> Double { defaults.double(forKey: key) }
    func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    func set(_ value: Double, forKey key: String) { defaults.set(value, forKey: key) }
    func set(_ value: String, forKey key: String) { defaults.set(value, forKey: key) }
    func set(_ value: Data, forKey key: String) { defaults.set(value, forKey: key) }
    func removeObject(forKey key: String) { defaults.removeObject(forKey: key) }
}

/// 轻量、克制、零重依赖的 GitHub Releases 版本检测与提醒状态管理器
/// - 无高频定时器：冷启动后单次延迟 15 秒静默检查，24 小时冷却节流
/// - 绝不自动下载覆盖，仅展示清晰状态与「前往下载 / 复制一键升级命令 / 忽略此版本」
@MainActor
@Observable
final class UpdateChecker {
    typealias FetchHandler = @Sendable (URLRequest) async throws -> UpdateHTTPResponse

    nonisolated static let defaultStartupDelaySeconds: TimeInterval = 15
    nonisolated static let defaultCooldownSeconds: TimeInterval = 24 * 60 * 60

    var status: UpdateCheckStatus = .idle
    var lastCheckedAt: Date?
    var copiedInstallCommand: Bool = false
    /// 可观测的请求进行中标志（自动检查进行中也能在界面如实展示「正在检查…」，不静默吞点击）
    private(set) var isChecking: Bool = false

    @ObservationIgnored private let storage: any UpdatePreferencesStorage
    @ObservationIgnored private let cachedCurrentVersionString: String
    @ObservationIgnored private let cachedCurrentVersion: SemanticVersion?
    @ObservationIgnored private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private let fetchHandler: FetchHandler
    @ObservationIgnored private let autoCheckEnabledProvider: @MainActor () -> Bool
    @ObservationIgnored private let openURLHandler: @MainActor (URL) -> Bool
    @ObservationIgnored private let copyTextHandler: @MainActor (String) -> Void
    @ObservationIgnored private let repoSlug: String
    @ObservationIgnored private let apiURL: URL
    @ObservationIgnored private let startupDelaySeconds: TimeInterval
    @ObservationIgnored private let cooldownSeconds: TimeInterval
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var copyResetWorkItem: DispatchWorkItem?

    /// 独立无磁盘缓存 URLSession（不写 HTTP 磁盘缓存，且限制单次请求与整资源超时防止慢速挂起）
    nonisolated private static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    var currentVersionString: String {
        cachedCurrentVersionString
    }

    var currentVersion: SemanticVersion? {
        cachedCurrentVersion
    }

    var currentVersionDisplay: String {
        if let semver = cachedCurrentVersion {
            return semver.displayTag
        }
        let raw = cachedCurrentVersionString.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return "未知版本" }
        return raw.hasPrefix("v") || raw.hasPrefix("V") ? raw : "v\(raw)"
    }

    var availableRelease: GitHubReleaseInfo? {
        if case .available(let info) = status { return info }
        return nil
    }

    /// 仅当发现新版本且未被用户忽略时为 true（用于克制红/绿点提示）
    var hasUnacknowledgedUpdate: Bool {
        availableRelease != nil
    }

    init(
        storage: any UpdatePreferencesStorage = UserDefaultsUpdateStorage(),
        currentVersionProvider: @escaping @Sendable () -> String = { AppVersionProvider.currentVersion() },
        now: @escaping @Sendable () -> Date = { Date() },
        fetch: @escaping FetchHandler = { try await UpdateChecker.liveFetch($0) },
        autoCheckEnabled: @escaping @MainActor () -> Bool = { AppSettings.shared.autoCheckUpdates },
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        copyText: @escaping @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        },
        repoSlug: String = GitHubReleaseParser.repoSlug,
        apiURL: URL = GitHubReleaseParser.latestReleaseAPIURL,
        startupDelaySeconds: TimeInterval = UpdateChecker.defaultStartupDelaySeconds,
        cooldownSeconds: TimeInterval = UpdateChecker.defaultCooldownSeconds
    ) {
        self.storage = storage
        let resolvedVersion = currentVersionProvider()
        self.cachedCurrentVersionString = resolvedVersion
        self.cachedCurrentVersion = SemanticVersion(resolvedVersion)
        self.nowProvider = now
        self.fetchHandler = fetch
        self.autoCheckEnabledProvider = autoCheckEnabled
        self.openURLHandler = openURL
        self.copyTextHandler = copyText
        self.repoSlug = repoSlug
        self.apiURL = apiURL
        self.startupDelaySeconds = max(0, startupDelaySeconds)
        self.cooldownSeconds = max(0, cooldownSeconds)

        let savedTs = storage.double(forKey: UpdateCheckerKeys.lastCheckedAt)
        if savedTs > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: savedTs)
        }

        // 若本地已有近期检查缓存且确有未忽略的新版，冷启动直接恢复克制角标（零网络开销）
        hydrateFromCacheIfEligible()
    }

    /// 冷启动延迟单次检查（无周期轮询定时器，不影响 12fps 待机功耗）
    func scheduleStartupAutoCheck() {
        scheduleDelayedAutoCheck(delaySeconds: startupDelaySeconds)
    }

    /// 系统唤醒后延迟单次检查（复用单次可取消任务合并连续唤醒事件，避开刚唤醒 Wi-Fi 未就绪瞬间，零额外 Timer）
    func scheduleWakeAutoCheck(delaySeconds: TimeInterval? = nil) {
        guard shouldRunAutoCheck() else { return }
        scheduleDelayedAutoCheck(delaySeconds: delaySeconds ?? startupDelaySeconds)
    }

    func cancelScheduledCheck() {
        startupTask?.cancel()
        startupTask = nil
    }

    /// 系统唤醒后的节流检查入口（默认延迟 15 秒待网络就绪，单测可传 0 秒即时验证）
    @discardableResult
    func handleSystemWake(delaySeconds: TimeInterval = UpdateChecker.defaultStartupDelaySeconds) async -> UpdateCheckResult {
        guard shouldRunAutoCheck() else { return .throttled }
        let delay = max(0, delaySeconds)
        if delay > 0 {
            let ns = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return .throttled }
        }
        return await checkForUpdates(manual: false)
    }

    private func scheduleDelayedAutoCheck(delaySeconds: TimeInterval) {
        cancelScheduledCheck()
        guard autoCheckEnabledProvider() else { return }
        let delay = max(0, delaySeconds)
        startupTask = Task { [weak self] in
            if delay > 0 {
                let ns = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
            guard !Task.isCancelled, let self else { return }
            _ = await self.checkForUpdates(manual: false)
        }
    }

    func shouldRunAutoCheck(now: Date? = nil) -> Bool {
        guard autoCheckEnabledProvider() else { return false }
        let current = now ?? nowProvider()
        if let last = lastCheckedAt {
            let elapsed = current.timeIntervalSince(last)
            if elapsed >= 0 && elapsed < cooldownSeconds {
                return false
            }
        }
        return true
    }

    func skippedVersionString() -> String? {
        storage.string(forKey: UpdateCheckerKeys.skippedVersion)
    }

    func isVersionSkipped(_ version: SemanticVersion) -> Bool {
        guard let raw = skippedVersionString(), let skipped = SemanticVersion(raw) else {
            return false
        }
        return skipped == version
    }

    /// 执行一次更新检查（manual == false 受自动开关与 24h 冷却节流，且失败静默吞错）
    @discardableResult
    func checkForUpdates(manual: Bool) async -> UpdateCheckResult {
        if !manual && !shouldRunAutoCheck() {
            return .throttled
        }
        if isChecking {
            return .throttled
        }

        let previousStatus = status
        let preserveAvailableOnError: Bool = {
            if case .available = previousStatus { return true }
            return false
        }()
        isChecking = true
        if manual && !preserveAvailableOnError {
            status = .checking
        }
        defer { isChecking = false }

        func applyFailure(_ err: UpdateCheckError) -> UpdateCheckResult {
            // 若当前已展示已发现的新版，手动重查失败时保留原新版与下载/复制按钮，不覆盖为 .failed
            if manual && !preserveAvailableOnError {
                status = .failed(err.userFriendlyMessage)
            } else {
                status = previousStatus
            }
            return .failed(err)
        }

        guard let currentSemVer = cachedCurrentVersion else {
            return applyFailure(.invalidResponse)
        }

        // 只有同时存在有效缓存 Release 与 ETag 时才携带 If-None-Match，确保 304 可无损还原版本信息
        let cachedRelease = loadCachedRelease()
        let etagToSend = (cachedRelease != nil) ? storage.string(forKey: UpdateCheckerKeys.etag) : nil
        let request = GitHubReleaseParser.makeRequest(
            currentVersion: currentSemVer.shortString,
            etag: etagToSend,
            apiURL: apiURL,
            timeoutInterval: 10
        )

        let response: UpdateHTTPResponse
        do {
            response = try await fetchHandler(request)
        } catch {
            return applyFailure(.networkError)
        }

        let checkedAt = nowProvider()

        switch response.statusCode {
        case 304:
            recordLastCheckedAt(checkedAt)
            return evaluateRelease(cachedRelease, currentVersion: currentSemVer, manual: manual, checkedAt: checkedAt)

        case 200:
            let parsed: GitHubReleaseParser.ParsedRelease
            do {
                parsed = try GitHubReleaseParser.parse(data: response.data, repoSlug: repoSlug)
            } catch let err as UpdateCheckError {
                return applyFailure(err)
            } catch {
                return applyFailure(.invalidResponse)
            }

            recordLastCheckedAt(checkedAt)

            switch parsed {
            case .ignoredPreOrDraft:
                // 跳过 draft / prerelease：同时清除旧 ETag，避免后续继续携带过期条件请求
                storage.removeObject(forKey: UpdateCheckerKeys.etag)
                status = .upToDate(checkedAt: checkedAt)
                return .upToDate(latestVersion: nil)

            case .release(let release):
                saveCachedRelease(release, etag: response.etag)
                return evaluateRelease(release, currentVersion: currentSemVer, manual: manual, checkedAt: checkedAt)
            }

        case 403, 429:
            return applyFailure(.rateLimited)

        default:
            return applyFailure(.httpError(response.statusCode))
        }
    }

    /// 忽略当前发现的版本：静默收起自动提醒；出现更高版本或手动点「检查更新」仍会正常展示
    func skipCurrentAvailableUpdate() {
        guard case .available(let release) = status else { return }
        storage.set(release.version.shortString, forKey: UpdateCheckerKeys.skippedVersion)
        status = .skipped(release)
    }

    /// 安全打开 GitHub Release 下载页（打开前再次校验白名单域名与仓库前缀，并区分各类失败原因）
    @discardableResult
    func openDownloadPage() -> UpdateDownloadOpenResult {
        guard let release = availableRelease else { return .noAvailableUpdate }
        guard GitHubReleaseParser.isAllowedReleaseURL(release.htmlURL, repoSlug: repoSlug) else {
            return .untrustedURL
        }
        return openURLHandler(release.htmlURL) ? .opened : .openFailed
    }

    /// 复制一键升级命令到剪贴板并给出简短已复制反馈
    func copyInstallCommand() {
        copyTextHandler(GitHubReleaseParser.installCommand)
        copiedInstallCommand = true
        copyResetWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.copiedInstallCommand = false
        }
        copyResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    // MARK: - 内部状态归并

    private func evaluateRelease(
        _ release: GitHubReleaseInfo?,
        currentVersion: SemanticVersion,
        manual: Bool,
        checkedAt: Date
    ) -> UpdateCheckResult {
        guard let release else {
            status = .upToDate(checkedAt: checkedAt)
            return .upToDate(latestVersion: nil)
        }

        if release.version > currentVersion {
            if !manual && isVersionSkipped(release.version) {
                status = .skipped(release)
                return .skipped(release)
            }
            status = .available(release)
            return .updateAvailable(release)
        }

        status = .upToDate(checkedAt: checkedAt)
        return .upToDate(latestVersion: release.version)
    }

    private func hydrateFromCacheIfEligible() {
        guard autoCheckEnabledProvider(),
              let current = currentVersion,
              let cached = loadCachedRelease(),
              GitHubReleaseParser.isAllowedReleaseURL(cached.htmlURL, repoSlug: repoSlug),
              cached.version > current,
              !isVersionSkipped(cached.version) else {
            return
        }
        status = .available(cached)
    }

    private func recordLastCheckedAt(_ date: Date) {
        lastCheckedAt = date
        storage.set(date.timeIntervalSince1970, forKey: UpdateCheckerKeys.lastCheckedAt)
    }

    private func saveCachedRelease(_ release: GitHubReleaseInfo, etag: String?) {
        if let encoded = try? JSONEncoder().encode(release) {
            storage.set(encoded, forKey: UpdateCheckerKeys.cachedRelease)
        }
        if let etag = etag?.trimmingCharacters(in: .whitespacesAndNewlines), !etag.isEmpty {
            storage.set(etag, forKey: UpdateCheckerKeys.etag)
        } else {
            storage.removeObject(forKey: UpdateCheckerKeys.etag)
        }
    }

    private func loadCachedRelease() -> GitHubReleaseInfo? {
        guard let data = storage.data(forKey: UpdateCheckerKeys.cachedRelease),
              let release = try? JSONDecoder().decode(GitHubReleaseInfo.self, from: data),
              GitHubReleaseParser.isAllowedReleaseURL(release.htmlURL, repoSlug: repoSlug) else {
            return nil
        }
        return release
    }

    nonisolated static func liveFetch(_ request: URLRequest) async throws -> UpdateHTTPResponse {
        let (data, response) = try await ephemeralSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.invalidResponse
        }
        let etag = http.value(forHTTPHeaderField: "ETag")
        return UpdateHTTPResponse(statusCode: http.statusCode, data: data, etag: etag)
    }
}
