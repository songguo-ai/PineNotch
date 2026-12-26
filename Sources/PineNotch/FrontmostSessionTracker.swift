import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// 毫秒级前台焦点会话探测器（零子进程、按 mtime 缓存）
/// - Antigravity：优先窗口标题前缀 + `~/.gemini/antigravity/annotations/*.pbtxt` 的 `last_user_view_time`
/// - Claude Desktop：`~/Library/Application Support/Claude/claude-code-sessions/*.json` 的 `lastFocusedAt`
/// - Codex / ChatGPT：前台主窗口标题匹配
enum FrontmostSessionTracker {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let claudeSessionsDir = home
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    private static let agAnnotationsDir = home
        .appendingPathComponent(".gemini/antigravity/annotations")

    private struct ClaudeMeta {
        let cliSessionId: String
        let title: String
        let cwd: String
        let focusMs: Double
        let fileMtime: Double
        let archived: Bool
    }

    private struct AGAnnotationMeta {
        let convId: String
        let title: String
        let viewSeconds: Int64
        let viewNanos: Int64
        let fileMtime: Double
        let archived: Bool
    }

    private static let cacheLock = NSLock()
    private static var claudeCache: [String: ClaudeMeta] = [:]
    private static var agCache: [String: AGAnnotationMeta] = [:]

    /// 识别当前前台应用是否属于 Orca 或三大原生 AI 客户端（忽略 PineNotch 自身）
    static func frontmostTarget() -> (vendor: AgentVendor?, isOrca: Bool, isSelf: Bool) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return (nil, false, false) }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return (nil, false, true)
        }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()

        if bid == OrcaBridge.bundleIdentifier || name == "orca" {
            return (nil, true, false)
        }
        if bid.contains("antigravity") || name.contains("antigravity") {
            return (.antigravity, false, false)
        }
        if bid.contains("anthropic.claudefordesktop") || name == "claude" {
            return (.claude, false, false)
        }
        if bid == "com.openai.codex" || bid == "com.openai.chat" || name == "codex" || name == "chatgpt" {
            return (.codex, false, false)
        }
        return (nil, false, false)
    }

    /// 兼容旧调用点：识别前台原生三大 AI 客户端
    static func frontmostVendor() -> (vendor: AgentVendor?, isSelf: Bool) {
        let t = frontmostTarget()
        return (t.vendor, t.isSelf)
    }

    struct OrcaFocusResolution {
        let session: AgentSessionItem?
        /// 是否明确停留在 Orca 的空白工作区或空白新建 Chat Tab（此时收起态右耳绝不回退显示老客户端红档）
        let isExplicitEmptyOrca: Bool
    }

    /// 探测当前前台 Orca 窗口正在查看的会话：
    /// 优先 0.3ms 只读直查 Orca `profile-state.db` 的 `activeWorktreeId` + `tabGroups[activeGroupId].activeTabId` + `unifiedTabs`
    /// 作为 100% 精确的 Tab 级第一事实源（零子进程、零 AX 遍历），彻底根治同 Worktree 多 Tab 间「当前」标签乱跳；
    /// 若当前停留在浏览器 Tab、终端或空白新建 Chat Tab，严格返回 `session: nil, isExplicitEmptyOrca: true`。
    static func resolveFocusedOrcaSessionDetailed(sessions: [AgentSessionItem], forceRefresh: Bool = false) -> OrcaFocusResolution {
        let orcaSessions = sessions.filter { $0.isOrcaSession }

        if let liveFocus = OrcaBridge.readLiveFocusFromProfileDB() {
            if let activeSid = liveFocus.activeOrcaSessionId, !activeSid.isEmpty {
                if let exact = orcaSessions.first(where: { $0.orcaSessionId == activeSid }) {
                    return OrcaFocusResolution(session: exact, isExplicitEmptyOrca: false)
                }
                if let fallback = AgentCollectors.buildSingleOrcaSession(orcaSessionId: activeSid) {
                    return OrcaFocusResolution(session: fallback, isExplicitEmptyOrca: false)
                }
                return OrcaFocusResolution(session: nil, isExplicitEmptyOrca: true)
            }
            if liveFocus.isNonAgentOrBlankTab {
                return OrcaFocusResolution(session: nil, isExplicitEmptyOrca: true)
            }
        }

        switch OrcaBridge.activeWorktreeState(force: forceRefresh) {
        case .emptyActiveWorktree:
            return OrcaFocusResolution(session: nil, isExplicitEmptyOrca: true)

        case .hasSessions(let activeSids):
            let sidSet = Set(activeSids)
            let scoped = orcaSessions.filter {
                guard let sid = $0.orcaSessionId else { return false }
                return sidSet.contains(sid)
            }
            guard !scoped.isEmpty else {
                return OrcaFocusResolution(session: nil, isExplicitEmptyOrca: true)
            }
            if scoped.count == 1 {
                return OrcaFocusResolution(session: scoped[0], isExplicitEmptyOrca: false)
            }
            return OrcaFocusResolution(session: scoped.max(by: { $0.lastActivity < $1.lastActivity }), isExplicitEmptyOrca: false)

        case .unknown:
            return OrcaFocusResolution(session: nil, isExplicitEmptyOrca: false)
        }
    }

    static func resolveFocusedOrcaSession(sessions: [AgentSessionItem]) -> AgentSessionItem? {
        resolveFocusedOrcaSessionDetailed(sessions: sessions).session
    }

    /// 实时查询指定 AI 客户端当前正在打开的精确会话 ID（直读最新磁盘焦点记录，供防错发校验使用）
    static func currentActiveSessionId(for vendor: AgentVendor) -> String? {
        switch vendor {
        case .antigravity:
            return detectFocusedAntigravityMeta()?.convId
        case .claude:
            return detectFocusedClaudeMeta()?.cliSessionId
        case .codex:
            if let winTitle = detectFrontWindowTitle(owners: ["ChatGPT", "Codex"]) {
                return AgentCollectors.codexThreadId(matchingTitle: winTitle)
            }
            return nil
        }
    }

    /// 精确锁定当前前台应用正在打开的会话（支持跨出前 8 条会话的实时补全）
    static func resolveFocusedSession(
        vendor: AgentVendor,
        sessions: [AgentSessionItem]
    ) -> AgentSessionItem? {
        let vendorSessions = sessions.filter { $0.vendor == vendor }

        switch vendor {
        case .claude:
            if let meta = detectFocusedClaudeMeta() {
                if let hit = vendorSessions.first(where: { $0.rawSessionId == meta.cliSessionId }) {
                    return hit
                }
                return makeFallbackSession(vendor: .claude, sessionId: meta.cliSessionId, title: meta.title, cwd: meta.cwd)
            }
            return vendorSessions.max(by: { $0.lastActivity < $1.lastActivity })

        case .codex:
            let title = detectFrontWindowTitle(owners: ["Codex", "ChatGPT"])
            if let title {
                if let hit = matchByTitle(title, in: vendorSessions) { return hit }
                if let threadId = AgentCollectors.codexThreadId(matchingTitle: title) {
                    return makeFallbackSession(vendor: .codex, sessionId: threadId, title: title, cwd: nil)
                }
                return makeFallbackSession(vendor: .codex, sessionId: "win-\(title.prefix(24))", title: title, cwd: nil)
            }
            return vendorSessions.max(by: { $0.lastActivity < $1.lastActivity })

        case .antigravity:
            let pbtxtMeta = detectFocusedAntigravityMeta()
            let nowSec = Int64(Date().timeIntervalSince1970)
            let hasFreshView = (pbtxtMeta != nil) && (abs(nowSec - (pbtxtMeta?.viewSeconds ?? 0)) <= 12)

            if hasFreshView, let meta = pbtxtMeta {
                if let hit = vendorSessions.first(where: { $0.rawSessionId == meta.convId }) {
                    return hit
                }
                return makeFallbackSession(vendor: .antigravity, sessionId: meta.convId, title: meta.title, cwd: nil)
            }

            if let rawWinTitle = detectFrontWindowTitle(owners: ["Antigravity"]) {
                let prefixTitle = rawWinTitle.components(separatedBy: " - ").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawWinTitle
                if !prefixTitle.isEmpty, prefixTitle.lowercased() != "antigravity" {
                    if let hit = matchByTitle(prefixTitle, in: vendorSessions) { return hit }
                }
            }

            if let meta = pbtxtMeta {
                if let hit = vendorSessions.first(where: { $0.rawSessionId == meta.convId }) {
                    return hit
                }
                return makeFallbackSession(vendor: .antigravity, sessionId: meta.convId, title: meta.title, cwd: nil)
            }

            return vendorSessions.max(by: { $0.lastActivity < $1.lastActivity })
        }
    }

    // MARK: - Antigravity annotations/*.pbtxt (last_user_view_time)

    private static func detectFocusedAntigravityMeta() -> AGAnnotationMeta? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: agAnnotationsDir.path) else { return nil }

        var candidates: [AGAnnotationMeta] = []
        var seen = Set<String>()

        for file in files where file.hasSuffix(".pbtxt") {
            let fullPath = agAnnotationsDir.appendingPathComponent(file).path
            seen.insert(fullPath)
            let fileMt = (try? fm.attributesOfItem(atPath: fullPath)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

            cacheLock.lock()
            let cached = agCache[fullPath]
            cacheLock.unlock()

            if let cached, cached.fileMtime == fileMt {
                if !cached.archived { candidates.append(cached) }
                continue
            }

            guard let text = try? String(contentsOfFile: fullPath, encoding: .utf8) else { continue }
            let cid = String(file.dropLast(6))
            let parsed = parseAGAnnotation(text: text, convId: cid, fileMtime: fileMt)

            cacheLock.lock()
            agCache[fullPath] = parsed
            cacheLock.unlock()

            if !parsed.archived { candidates.append(parsed) }
        }

        cacheLock.lock()
        agCache = agCache.filter { seen.contains($0.key) }
        cacheLock.unlock()

        candidates.sort { a, b in
            if a.viewSeconds != b.viewSeconds { return a.viewSeconds > b.viewSeconds }
            if a.viewNanos != b.viewNanos { return a.viewNanos > b.viewNanos }
            return a.fileMtime > b.fileMtime
        }
        return candidates.first
    }

    private static func parseAGAnnotation(text: String, convId: String, fileMtime: Double) -> AGAnnotationMeta {
        func capture(_ pattern: String, in input: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)),
                  let r = Range(m.range(at: 1), in: input) else { return nil }
            return String(input[r])
        }

        let rawTitle = capture(#"\btitle\s*:\s*("(?:\\.|[^"\\])*")"#, in: text)
        let title = rawTitle
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(String.self, from: $0) } ?? ""
        let viewBlock = capture(#"last_user_view_time\s*:\s*\{([^}]*)\}"#, in: text) ?? ""
        let sec = capture(#"seconds\s*:\s*(\d+)"#, in: viewBlock).flatMap(Int64.init) ?? 0
        let nanos = capture(#"nanos\s*:\s*(\d+)"#, in: viewBlock).flatMap(Int64.init) ?? 0
        let archived = text.range(of: #"\barchived\s*:\s*true\b"#, options: .regularExpression) != nil

        return AGAnnotationMeta(
            convId: convId,
            title: title,
            viewSeconds: sec,
            viewNanos: nanos,
            fileMtime: fileMtime,
            archived: archived
        )
    }

    // MARK: - Claude Desktop claude-code-sessions

    private static func detectFocusedClaudeMeta() -> ClaudeMeta? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: claudeSessionsDir.path),
              let enumerator = fm.enumerator(atPath: claudeSessionsDir.path) else {
            return nil
        }

        var candidates: [ClaudeMeta] = []
        var seen = Set<String>()

        while let sub = enumerator.nextObject() as? String {
            if sub.hasPrefix("deleted_") {
                enumerator.skipDescendants()
                continue
            }
            guard sub.hasSuffix(".json"), !sub.contains("scheduled-tasks") else { continue }
            let fullPath = claudeSessionsDir.appendingPathComponent(sub).path
            seen.insert(fullPath)

            let fileMt = (try? fm.attributesOfItem(atPath: fullPath)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

            cacheLock.lock()
            let cached = claudeCache[fullPath]
            cacheLock.unlock()

            if let cached, cached.fileMtime == fileMt {
                if !cached.archived && !cached.cliSessionId.isEmpty {
                    candidates.append(cached)
                }
                continue
            }

            guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let cliId = (obj["cliSessionId"] as? String) ?? ""
            let title = (obj["title"] as? String) ?? ""
            let cwd = (obj["cwd"] as? String) ?? ""
            let focusMs = (obj["lastFocusedAt"] as? Double) ?? (obj["lastActivityAt"] as? Double) ?? 0
            let archived = (obj["isArchived"] as? Bool) ?? false

            let meta = ClaudeMeta(
                cliSessionId: cliId,
                title: title,
                cwd: cwd,
                focusMs: focusMs,
                fileMtime: fileMt,
                archived: archived
            )
            cacheLock.lock()
            claudeCache[fullPath] = meta
            cacheLock.unlock()

            if !archived && !cliId.isEmpty {
                candidates.append(meta)
            }
        }

        cacheLock.lock()
        claudeCache = claudeCache.filter { seen.contains($0.key) }
        cacheLock.unlock()

        candidates.sort { a, b in
            if a.focusMs != b.focusMs { return a.focusMs > b.focusMs }
            return a.fileMtime > b.fileMtime
        }
        return candidates.first
    }

    // MARK: - 标题与窗口辅助

    private static func matchByTitle(_ title: String, in list: [AgentSessionItem]) -> AgentSessionItem? {
        let exact = list.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        let prefix = list.filter {
            !$0.title.isEmpty && (title.localizedCaseInsensitiveContains($0.title) || $0.title.localizedCaseInsensitiveContains(title))
        }
        return prefix.count == 1 ? prefix[0] : nil
    }

    private static func makeFallbackSession(vendor: AgentVendor, sessionId: String, title: String, cwd: String?) -> AgentSessionItem {
        let prefix = vendor == .claude ? "claude" : (vendor == .codex ? "codex" : "agy")
        return AgentSessionItem(
            id: "\(prefix):\(sessionId)",
            rawSessionId: sessionId,
            vendor: vendor,
            title: title.isEmpty ? "\(vendor.badgeText)-\(sessionId.prefix(6))" : title,
            cwd: cwd?.isEmpty == false ? cwd : nil,
            gitBranch: nil,
            sentinelLevel: "normal",
            sentinelRecommendation: nil,
            compactCount: 0,
            model: vendor.rawValue,
            state: .recent,
            currentTool: nil,
            contextUsedTokens: 0,
            contextWindowTokens: 0,
            contextIsEstimated: true,
            taskProgress: nil,
            recentTools: [],
            latestReply: nil,
            lastSummaryParagraph: nil,
            lastActivity: Date(),
            statusDetail: "正在同步该会话上下文…"
        )
    }

    private static func detectFrontWindowTitle(owners: [String]) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.excludeDesktopElements, .optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let lowered = Set(owners.map { $0.lowercased() })
        for w in list {
            let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
            guard lowered.contains(owner.lowercased()) else { continue }
            let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
            let h = ((w[kCGWindowBounds as String] as? [String: Any])?["Height"] as? CGFloat) ?? 0
            let name = ((w[kCGWindowName as String] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if layer == 0 && h > 300 && !name.isEmpty && !lowered.contains(name.lowercased()) {
                return name
            }
        }
        return nil
    }
}
