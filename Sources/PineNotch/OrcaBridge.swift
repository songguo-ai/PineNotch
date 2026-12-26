import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SQLite3

/// Orca 官方 CLI（/usr/local/bin/orca）确定性桥接层：
/// - 统一采集 Orca 中的 Bots 与项目 Worktree 活跃会话（`orca agent list --json`）
/// - 按 `updatedAt` 增量缓存读取结构化最新回复与工具轨迹（`orca agent read --json`）
/// - 零切窗后台确定性发送消息，支持排队与 `--now` 插话纠偏（`orca agent send --json`）
/// - 一键拉起并切换至对应 Orca 工作区（`orca worktree activate` + `open -b com.stablyai.orca`）
/// - 一次读取 Claude / Antigravity / Codex 三家实时官方额度（`orca account list --json`）
enum OrcaBridge {
    static let bundleIdentifier = "com.stablyai.orca"

    struct OrcaAgentRecord: Equatable, Sendable {
        let orcaSessionId: String
        let kind: String // "chat" | "terminal"
        let agent: String // "antigravity" | "claude" | "codex" | "pi"
        let state: String // "working" | "done" | ...
        let worktreeId: String?
        let workspace: String?
        let repo: String?
        let paneKey: String?
        let title: String
        let lastAssistantMessage: String?
        let updatedAt: Date

        var isBot: Bool {
            if let wt = worktreeId, wt.hasPrefix("folder:") { return true }
            return (repo ?? "").isEmpty
        }

        /// 从 `repoId::/abs/path` 形态中提取真实本机目录路径
        var resolvedCwd: String? {
            guard let wt = worktreeId else { return nil }
            if let range = wt.range(of: "::/") {
                return String(wt[wt.index(after: wt.index(after: range.lowerBound))...])
            }
            if wt.hasPrefix("/") { return wt }
            return nil
        }

        var vendor: AgentVendor {
            let lower = agent.lowercased()
            if lower.contains("codex") { return .codex }
            if lower.contains("claude") { return .claude }
            return .antigravity
        }

        var badgeText: String {
            if isBot {
                let name = (workspace?.isEmpty == false) ? workspace! : title
                if name == title || title.contains(name) {
                    return "Bot"
                }
                return "Bot · \(name)"
            }
            let r = (repo ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let w = (workspace ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !r.isEmpty && !w.isEmpty {
                if r.lowercased().contains(w.lowercased()) { return r }
                if (w == "main" || w == "master") && r.count > 12 { return r }
                return "\(r) · \(w)"
            }
            if !r.isEmpty { return r }
            if !w.isEmpty { return w }
            return "Orca"
        }
    }

    struct OrcaAgyMetrics: Sendable {
        let usedTokens: Int
        let model: String?
        let compactCount: Int
        let activeSubagentHint: String?
    }

    struct OrcaDomainHandle: Sendable {
        let provider: String
        let nativeId: String?
        let model: String?
    }

    struct OrcaLiveFocus: Sendable {
        let activeWorktreeId: String?
        let activeTabId: String?
        let activeTabType: String?
        let activeOrcaSessionId: String?
        let isNonAgentOrBlankTab: Bool
    }

    struct WorktreeAgentMeta: Sendable {
        let topicTitle: String?
        let livePrompt: String?
        let liveToolName: String?
        let isUnread: Bool
        let activityStatus: String?
        let botName: String?
        let isBotHome: Bool
        let worktreeUnread: Bool
    }

    enum ActiveWorktreeState: Sendable {
        /// 当前激活工作区下存在一个或多个已有会话
        case hasSessions([String])
        /// 当前激活工作区明确存在，但尚未开始任何会话（例如空白新建 Chat）
        case emptyActiveWorktree
        /// 无法确认（Orca 未运行、CLI 超时或无 isActive 标记）
        case unknown
    }

    struct TranscriptSummary: Sendable {
        let updatedAt: Date
        let recordState: String
        let lastAssistantHint: String?
        let fullReply: String?
        let lastTool: String?
        let recentTools: [String]
        let lastUserPrompt: String?
        let readState: String?
        let estimatedTokens: Int
        let endedWithProtocolSilent: Bool
        /// 最新一轮若以 Orca `kind == "error"` 中断且无后续成功回复，记录该报错文案
        var lastErrorText: String? = nil
    }

    struct BotNeedsYouInfo: Sendable, Equatable {
        let uid: String
        let title: String
        let lastEventId: Int64
        let lastActivityAtMs: Int64

        var fingerprint: String {
            "\(uid):e\(lastEventId):t\(lastActivityAtMs)"
        }
    }

    struct BotItemComment: Sendable {
        let text: String
        let createdAt: Date
        let itemTitle: String
    }

    struct RateLimitsSnapshot: Sendable {
        let claude: [VendorQuotaItem]
        let antigravity: [VendorQuotaItem]
        let antigravityRaw: [AntigravityQuotaSyncer.CachedQuota]
        let codex: [VendorQuotaItem]
        let fetchedAt: Date
    }

    private static let cacheLock = NSLock()
    private static var transcriptCache: [String: TranscriptSummary] = [:]
    private static var cachedAgents: [OrcaAgentRecord] = []
    private static var cachedAgentsAt: Date = .distantPast
    private static var cachedActiveWtState: ActiveWorktreeState = .unknown
    private static var cachedActiveWtAt: Date = .distantPast
    private static var cachedWtAgentMeta: [String: WorktreeAgentMeta] = [:]
    private static var cachedOrcaRunning: Bool = false
    private static var cachedOrcaRunningAt: Date = .distantPast
    private static var cachedAgyDirNames: [String] = []
    private static var cachedAgyDirScanAt: Date = .distantPast
    private static var cachedAgyMetrics: [String: (mtime: TimeInterval, size: UInt64, metrics: OrcaAgyMetrics)] = [:]
    private static var cachedDomainHandles: [String: OrcaDomainHandle] = [:]
    private static var cachedDomainHandlesAt: Date = .distantPast
    private static var cachedNeedsYouMap: [String: BotNeedsYouInfo] = [:]
    private static var cachedNeedsYouAt: Date = .distantPast
    private static var cachedBotComments: [String: BotItemComment] = [:]
    private static var cachedBotCommentsAt: Date = .distantPast
    private static var cachedTabLabels: [String: String] = [:]
    private static var cachedTabLabelsAt: Date = .distantPast
    private static var cachedProfileDBPath: String?
    private static var cachedProfileDBPathAt: Date = .distantPast

    private static var orcaSupportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/orca")
    }

    /// 定位 Orca 当前活跃 profile 的 `profile-state.db`（5s 缓存）
    private static func resolveProfileStateDBPath() -> String? {
        cacheLock.lock()
        if Date().timeIntervalSince(cachedProfileDBPathAt) < 5.0, let p = cachedProfileDBPath {
            cacheLock.unlock()
            return p
        }
        cacheLock.unlock()

        let fm = FileManager.default
        let indexURL = orcaSupportDir.appendingPathComponent("orca-profile-index.json")
        var profileId = "local-default"
        if let data = try? Data(contentsOf: indexURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let active = root["activeProfileId"] as? String, !active.isEmpty {
            profileId = active
        }
        let dbPath = orcaSupportDir
            .appendingPathComponent("profiles")
            .appendingPathComponent(profileId)
            .appendingPathComponent("profile-state.db").path
        guard fm.fileExists(atPath: dbPath) else { return nil }

        cacheLock.lock()
        cachedProfileDBPath = dbPath
        cachedProfileDBPathAt = Date()
        cacheLock.unlock()
        return dbPath
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func openSQLiteReadOnly(_ path: String) -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 250)
        return db
    }

    /// 0.3ms 只读 SQLite 直读 Orca 当前激活的 Worktree 与精确激活 Chat Tab（零子进程、零 AX 遍历）
    static func readLiveFocusFromProfileDB() -> OrcaLiveFocus? {
        guard let dbPath = resolveProfileStateDBPath(),
              let db = openSQLiteReadOnly(dbPath) else { return nil }
        defer { sqlite3_close(db) }

        func queryPart(_ partKey: String) -> String? {
            var stmt: OpaquePointer?
            let sql = "SELECT payload FROM profile_state_document_parts WHERE domain='workspaceSession' AND part_key=? LIMIT 1"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            _ = partKey.withCString { sqlite3_bind_text(stmt, 1, $0, -1, sqliteTransient) }
            if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
                return String(cString: ptr)
            }
            return nil
        }

        func decodeJSONString(_ raw: String?) -> String? {
            guard let raw, !raw.isEmpty, raw != "null", let data = raw.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(String.self, from: data)
        }

        func makePartKey(_ key: String, _ wt: String) -> String? {
            // 必须开启 .withoutEscapingSlashes：SQLite 内 part_key 存的是原始 `/` 而非 `\/`！
            guard let data = try? JSONSerialization.data(withJSONObject: [key, wt], options: [.withoutEscapingSlashes]) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        let activeWt = decodeJSONString(queryPart(#"["activeWorktreeId"]"#))
        guard let activeWt, !activeWt.isEmpty else {
            return OrcaLiveFocus(activeWorktreeId: nil, activeTabId: nil, activeTabType: nil, activeOrcaSessionId: nil, isNonAgentOrBlankTab: false)
        }

        let activeGroupId = makePartKey("activeGroupIdByWorktree", activeWt).flatMap { decodeJSONString(queryPart($0)) }
        let fallbackTabId = makePartKey("activeTabIdByWorktree", activeWt).flatMap { decodeJSONString(queryPart($0)) }
        let activeTabType = makePartKey("activeTabTypeByWorktree", activeWt).flatMap { decodeJSONString(queryPart($0)) }

        var resolvedTabId: String? = nil
        if let tgKey = makePartKey("tabGroups", activeWt),
           let tgPayload = queryPart(tgKey),
           let data = tgPayload.data(using: .utf8),
           let groups = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            if let gid = activeGroupId,
               let group = groups.first(where: { ($0["id"] as? String) == gid }),
               let tid = group["activeTabId"] as? String, !tid.isEmpty {
                resolvedTabId = tid
            } else if let firstTid = groups.first?["activeTabId"] as? String, !firstTid.isEmpty {
                resolvedTabId = firstTid
            }
        }
        if resolvedTabId == nil {
            resolvedTabId = fallbackTabId
        }

        var resolvedSessionId: String? = nil
        var resolvedContentType: String? = activeTabType
        if let tabsKey = makePartKey("unifiedTabs", activeWt),
           let tabsPayload = queryPart(tabsKey),
           let data = tabsPayload.data(using: .utf8),
           let tabs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            if let tid = resolvedTabId,
               let tab = tabs.first(where: { ($0["id"] as? String) == tid }) {
                resolvedContentType = (tab["contentType"] as? String) ?? resolvedContentType
                if resolvedContentType == "agent-session" {
                    if let entity = tab["entityId"] as? String, !entity.isEmpty {
                        resolvedSessionId = entity
                    } else if tid.hasPrefix("structured-agent-session-") {
                        let stripped = String(tid.dropFirst("structured-agent-session-".count))
                        if !stripped.isEmpty { resolvedSessionId = stripped }
                    }
                }
            } else if resolvedTabId == nil && tabs.isEmpty {
                resolvedContentType = "empty"
            }
        }

        if resolvedSessionId == nil,
           let tid = resolvedTabId,
           tid.hasPrefix("structured-agent-session-"),
           (resolvedContentType == nil || resolvedContentType == "agent-session") {
            let stripped = String(tid.dropFirst("structured-agent-session-".count))
            if !stripped.isEmpty { resolvedSessionId = stripped }
        }

        let isNonAgentOrBlank = (resolvedSessionId == nil)
        return OrcaLiveFocus(
            activeWorktreeId: activeWt,
            activeTabId: resolvedTabId,
            activeTabType: resolvedContentType,
            activeOrcaSessionId: resolvedSessionId,
            isNonAgentOrBlankTab: isNonAgentOrBlank
        )
    }

    /// 读取所有工作区 `unifiedTabs` 中的 `[orcaSessionId: tabLabel]` 映射（5s 缓存，跳转时可 force 直读 0.3ms）
    static func readAllUnifiedTabLabels(force: Bool = false) -> [String: String] {
        cacheLock.lock()
        if !force, Date().timeIntervalSince(cachedTabLabelsAt) < 5.0, !cachedTabLabels.isEmpty {
            let snap = cachedTabLabels
            cacheLock.unlock()
            return snap
        }
        cacheLock.unlock()

        guard let dbPath = resolveProfileStateDBPath(),
              let db = openSQLiteReadOnly(dbPath) else {
            cacheLock.lock()
            let fallback = cachedTabLabels
            cacheLock.unlock()
            return fallback
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT payload FROM profile_state_document_parts WHERE domain='workspaceSession' AND part_key LIKE '[\"unifiedTabs\",%'"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            cacheLock.lock()
            let fallback = cachedTabLabels
            cacheLock.unlock()
            return fallback
        }
        defer { sqlite3_finalize(stmt) }

        var map: [String: String] = [:]
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 0) {
                let raw = String(cString: ptr)
                if let data = raw.data(using: .utf8),
                   let tabs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    for tab in tabs {
                        guard (tab["contentType"] as? String) == "agent-session",
                              let entityId = tab["entityId"] as? String, !entityId.isEmpty else { continue }
                        let custom = (tab["customLabel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = (tab["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let best = (custom?.isEmpty == false ? custom : label), !best.isEmpty {
                            map[entityId] = best
                        }
                    }
                }
            }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else {
            cacheLock.lock()
            let fallback = cachedTabLabels
            cacheLock.unlock()
            return fallback
        }

        cacheLock.lock()
        cachedTabLabels = map
        cachedTabLabelsAt = Date()
        cacheLock.unlock()
        return map
    }

    /// 0.2ms 只读 SQLite 读取 Orca Bots 的活跃 `needs_you` 待拍板事项（自动过滤 Orca 内 `snoozed_until > now` 暂缓项，携带 `uid + last_event_id` 指纹供灵动岛「暂缓已阅」与新进展自动复现；WAL 忙锁时严格回退上次缓存绝不丢态）
    static func readBotNeedsYouMap(force: Bool = false) -> [String: BotNeedsYouInfo] {
        cacheLock.lock()
        if !force, Date().timeIntervalSince(cachedNeedsYouAt) < 4.5 {
            let snap = cachedNeedsYouMap
            cacheLock.unlock()
            return snap
        }
        let fallbackSnap = cachedNeedsYouMap
        cacheLock.unlock()

        let dbPath = orcaSupportDir.appendingPathComponent("bot-items.sqlite").path
        guard let db = openSQLiteReadOnly(dbPath) else { return fallbackSnap }
        defer { sqlite3_close(db) }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var stmt: OpaquePointer?
        let sql = """
        SELECT chat_id, uid, title, last_event_id, last_activity_at
        FROM items
        WHERE status = 'needs_you'
          AND (snoozed_until IS NULL OR snoozed_until <= ?)
        ORDER BY last_activity_at DESC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return fallbackSnap }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, nowMs)

        var map: [String: BotNeedsYouInfo] = [:]
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let cidPtr = sqlite3_column_text(stmt, 0),
               let uidPtr = sqlite3_column_text(stmt, 1),
               let titlePtr = sqlite3_column_text(stmt, 2) {
                let cid = String(cString: cidPtr)
                let uid = String(cString: uidPtr)
                let title = String(cString: titlePtr).trimmingCharacters(in: .whitespacesAndNewlines)
                let lastEventId = sqlite3_column_int64(stmt, 3)
                let lastActivityAtMs = sqlite3_column_int64(stmt, 4)
                if !cid.isEmpty && !title.isEmpty && map[cid] == nil {
                    map[cid] = BotNeedsYouInfo(
                        uid: uid,
                        title: title,
                        lastEventId: lastEventId,
                        lastActivityAtMs: lastActivityAtMs
                    )
                }
            }
            rc = sqlite3_step(stmt)
        }
        // 严禁在 SQLITE_BUSY / 读锁冲突时把空 map 写入缓存导致「需拍板」闪烁消失！
        guard rc == SQLITE_DONE else { return fallbackSnap }

        cacheLock.lock()
        cachedNeedsYouMap = map
        cachedNeedsYouAt = Date()
        cacheLock.unlock()
        return map
    }

    /// 0.3ms 只读 SQLite 读取 Orca Bots 最近 48h 在右侧事项卡（`bot-items.sqlite` `item_events`）发表的真实回复：
    /// 专门解决 Bot 在右侧卡片回复长文、主聊天只输出 `NO_REPLY` 时，灵动岛读不到真实回复而漏进「待处理」的问题。
    /// 仅保留晚于（或等于）用户最新一条评论的 Bot 回复，避免旧历史评论误回潮。
    static func readLatestBotItemComments(force: Bool = false) -> [String: BotItemComment] {
        cacheLock.lock()
        if !force, Date().timeIntervalSince(cachedBotCommentsAt) < 4.5 {
            let snap = cachedBotComments
            cacheLock.unlock()
            return snap
        }
        let fallbackSnap = cachedBotComments
        cacheLock.unlock()

        let dbPath = orcaSupportDir.appendingPathComponent("bot-items.sqlite").path
        guard let db = openSQLiteReadOnly(dbPath) else { return fallbackSnap }
        defer { sqlite3_close(db) }

        let cutoffMs = Int64((Date().timeIntervalSince1970 - 48 * 3600) * 1000)
        var stmt: OpaquePointer?
        let sql = """
        SELECT i.chat_id, i.title, e.actor, e.data, e.created_at
        FROM item_events e
        JOIN items i ON i.uid = e.item_uid
        WHERE e.kind = 'commented' AND e.created_at > ?
        ORDER BY e.created_at DESC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return fallbackSnap }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cutoffMs)

        var latestOwnerMs: [String: Int64] = [:]
        var latestBotRaw: [String: (text: String, ms: Int64, title: String)] = [:]

        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let cidPtr = sqlite3_column_text(stmt, 0),
               let titlePtr = sqlite3_column_text(stmt, 1),
               let actorPtr = sqlite3_column_text(stmt, 2),
               let dataPtr = sqlite3_column_text(stmt, 3) {
                let cid = String(cString: cidPtr)
                let title = String(cString: titlePtr).trimmingCharacters(in: .whitespacesAndNewlines)
                let actorRaw = String(cString: actorPtr)
                let dataRaw = String(cString: dataPtr)
                let createdMs = sqlite3_column_int64(stmt, 4)

                if !cid.isEmpty,
                   let actorData = actorRaw.data(using: .utf8),
                   let actorObj = try? JSONSerialization.jsonObject(with: actorData) as? [String: Any],
                   let actorKind = actorObj["kind"] as? String,
                   let msgData = dataRaw.data(using: .utf8),
                   let msgObj = try? JSONSerialization.jsonObject(with: msgData) as? [String: Any],
                   let text = (msgObj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty,
                   !text.hasPrefix("You said in chat:") {
                    if actorKind == "owner" {
                        if latestOwnerMs[cid] == nil {
                            latestOwnerMs[cid] = createdMs
                        }
                    } else if actorKind == "bot" {
                        if latestBotRaw[cid] == nil {
                            latestBotRaw[cid] = (text, createdMs, title)
                        }
                    }
                }
            }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else { return fallbackSnap }

        var result: [String: BotItemComment] = [:]
        for (cid, entry) in latestBotRaw {
            let ownerMs = latestOwnerMs[cid] ?? 0
            if entry.ms >= ownerMs {
                result[cid] = BotItemComment(
                    text: entry.text,
                    createdAt: Date(timeIntervalSince1970: Double(entry.ms) / 1000.0),
                    itemTitle: entry.title
                )
            }
        }

        cacheLock.lock()
        cachedBotComments = result
        cachedBotCommentsAt = Date()
        cacheLock.unlock()
        return result
    }

    /// 1ms 只读 SQLite 读取 `agent-session-domain.db` 的精确 `nativeId / threadId` 与 `model`（避免多会话盲匹配与错误估算）
    static func readSessionDomainHandles(force: Bool = false) -> [String: OrcaDomainHandle] {
        cacheLock.lock()
        if !force, Date().timeIntervalSince(cachedDomainHandlesAt) < 6.0, !cachedDomainHandles.isEmpty {
            let snap = cachedDomainHandles
            cacheLock.unlock()
            return snap
        }
        let fallbackSnap = cachedDomainHandles
        cacheLock.unlock()

        let dbPath = orcaSupportDir.appendingPathComponent("agent-session-domain.db").path
        guard let db = openSQLiteReadOnly(dbPath) else { return fallbackSnap }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT session_id, record_json FROM agent_session_records"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return fallbackSnap }
        defer { sqlite3_finalize(stmt) }

        var map: [String: OrcaDomainHandle] = [:]
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            if let sidPtr = sqlite3_column_text(stmt, 0),
               let jsonPtr = sqlite3_column_text(stmt, 1) {
                let sid = String(cString: sidPtr)
                let raw = String(cString: jsonPtr)
                if let data = raw.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let provider = (obj["provider"] as? String) ?? ""
                    var nativeId: String? = nil
                    var model: String? = nil
                    if let chain = obj["providerHandleChain"] as? [[String: Any]],
                       let lastHandle = chain.last?["handle"] as? [String: Any] {
                        nativeId = (lastHandle["nativeId"] as? String)
                            ?? (lastHandle["threadId"] as? String)
                            ?? (lastHandle["sessionId"] as? String)
                        if let rcStr = lastHandle["resumeCursor"] as? String,
                           rcStr.hasPrefix("{"),
                           let rcData = rcStr.data(using: .utf8),
                           let rcObj = try? JSONSerialization.jsonObject(with: rcData) as? [String: Any],
                           let m = rcObj["model"] as? String, !m.isEmpty {
                            model = m
                        }
                    }
                    if model == nil, let opts = obj["options"] as? [String: Any], let m = opts["model"] as? String, !m.isEmpty {
                        model = m
                    }
                    map[sid] = OrcaDomainHandle(provider: provider, nativeId: nativeId, model: model)
                }
            }
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else { return fallbackSnap }

        cacheLock.lock()
        cachedDomainHandles = map
        cachedDomainHandlesAt = Date()
        cacheLock.unlock()
        return map
    }

    /// 读取 `brain/<cid>` 日志首行判断是否为内部 Subagent（`source == "SYSTEM"` 或 `type == "SYSTEM_MESSAGE"`）
    private static func isSubagentLogFile(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let head = fh.readData(ofLength: 1024)
        guard !head.isEmpty else { return false }
        let text = String(decoding: head, as: UTF8.self)
        guard let firstLine = text.components(separatedBy: .newlines).first, !firstLine.isEmpty else { return false }
        if firstLine.contains("\"source\":\"SYSTEM\"") || firstLine.contains("\"source\": \"SYSTEM\"")
            || firstLine.contains("\"type\":\"SYSTEM_MESSAGE\"") || firstLine.contains("\"type\": \"SYSTEM_MESSAGE\"") {
            return true
        }
        return false
    }

    /// 读取 subagent 日志首行提取显式角色名（绝不从提示词正文乱抓「退出」等无关引号词）
    private static func readSubagentRoleHint(_ url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let head = fh.readData(ofLength: 1024)
        guard !head.isEmpty else { return nil }
        let text = String(decoding: head, as: UTF8.self)
        if let re = try? NSRegularExpression(pattern: #""role"\s*:\s*"([^"]{2,28})""#),
           let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
           m.numberOfRanges > 1 {
            let v = (text as NSString).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty && v.lowercased() != "system" && v.lowercased() != "user" { return v }
        }
        return "多个协作助手运行中"
    }

    /// 统计主会话日志中 `CHECKPOINT`（上下文压缩）出现次数（只扫描尾部最多 2MB 或整文件，受 mtime+size 缓存保护不重复读盘）
    private static func countCheckpointsInLog(_ url: URL) -> Int {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        guard fileSize > 0 else { return 0 }
        let maxRead: UInt64 = 4 * 1024 * 1024
        let start = fileSize > maxRead ? (fileSize - maxRead) : 0
        try? fh.seek(toOffset: start)
        let data = fh.readDataToEndOfFile()
        guard !data.isEmpty else { return 0 }
        let text = String(decoding: data, as: UTF8.self)
        var count = 0
        var searchStart = text.startIndex
        while let r = text.range(of: "\"CHECKPOINT\"", range: searchStart..<text.endIndex) {
            count += 1
            searchStart = r.upperBound
        }
        return count
    }

    /// 直读 Orca 托管 Antigravity 主会话的 `transcript_full.jsonl` 尾部，获取真实 `input_tokens + cache_read_tokens`、精确模型名、压缩次数与活跃子 Agent 提示（优先按 `preferredNativeId` 精确锁定主会话，彻底过滤子 Agent）
    static func readOrcaAntigravityMetrics(paneKey: String?, preferredNativeId: String? = nil) -> OrcaAgyMetrics? {
        guard let paneKey, let colonIdx = paneKey.lastIndex(of: ":") else { return nil }
        let rawUuid = String(paneKey[paneKey.index(after: colonIdx)...])
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        guard rawUuid.count >= 24 else { return nil }

        let fm = FileManager.default
        let agyRoot = orcaSupportDir.appendingPathComponent("agy-sessions")

        let dirNames: [String] = {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            if Date().timeIntervalSince(cachedAgyDirScanAt) < 8.0, !cachedAgyDirNames.isEmpty {
                return cachedAgyDirNames
            }
            let list = (try? fm.contentsOfDirectory(atPath: agyRoot.path)) ?? []
            cachedAgyDirNames = list
            cachedAgyDirScanAt = Date()
            return list
        }()

        // Orca 会保留 UUID 前 12 位与后 12 位 hex，仅对中间 version/variant 位做标准化，因此优先精确匹配，其次首尾 12 位匹配
        let prefix12 = String(rawUuid.prefix(12))
        let suffix12 = String(rawUuid.suffix(12))
        guard let matchedDir = dirNames.first(where: { $0.lowercased() == rawUuid })
            ?? dirNames.first(where: { d in
                let lower = d.lowercased()
                return lower.count == 32 && lower.hasPrefix(prefix12) && lower.hasSuffix(suffix12)
            }) else {
            return nil
        }

        let brainDir = agyRoot.appendingPathComponent(matchedDir).appendingPathComponent("brain")
        guard let convIds = try? fm.contentsOfDirectory(atPath: brainDir.path), !convIds.isEmpty else {
            return nil
        }

        let nowTs = Date().timeIntervalSince1970
        var latestLogURL: URL?
        var latestMtime: TimeInterval = 0
        var latestSize: UInt64 = 0
        var activeSubagentHint: String? = nil
        var activeSubagentCount = 0

        // 先扫描检测近期 45s 内活跃的 subagent，同时按 preferredNativeId 优先定位主会话日志
        for cid in convIds {
            let logsDir = brainDir
                .appendingPathComponent(cid)
                .appendingPathComponent(".system_generated/logs")
            let fullLog = logsDir.appendingPathComponent("transcript_full.jsonl")
            let compactLog = logsDir.appendingPathComponent("transcript.jsonl")
            let candidate = fm.fileExists(atPath: fullLog.path) ? fullLog : (fm.fileExists(atPath: compactLog.path) ? compactLog : nil)
            guard let logURL = candidate,
                  let attrs = try? fm.attributesOfItem(atPath: logURL.path) else { continue }
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0

            if isSubagentLogFile(logURL) {
                if (nowTs - mtime) < 45.0 {
                    activeSubagentCount += 1
                    if activeSubagentHint == nil {
                        activeSubagentHint = readSubagentRoleHint(logURL)
                    }
                }
                continue
            }

            if let pref = preferredNativeId, !pref.isEmpty, cid.caseInsensitiveCompare(pref) == .orderedSame {
                latestLogURL = logURL
                latestMtime = mtime
                latestSize = size
                // 继续扫完其余目录以捕获活跃 subagent，但不覆盖主日志
                continue
            }
            if preferredNativeId == nil || latestLogURL?.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent.caseInsensitiveCompare(preferredNativeId ?? "") != .orderedSame {
                if mtime >= latestMtime {
                    latestMtime = mtime
                    latestSize = size
                    latestLogURL = logURL
                }
            }
        }
        if activeSubagentCount > 1, let hint = activeSubagentHint {
            activeSubagentHint = "\(hint) 等 \(activeSubagentCount) 个协作助手"
        }

        guard let logURL = latestLogURL, latestSize > 0 else { return nil }
        let cacheKey = logURL.path
        cacheLock.lock()
        if let hit = cachedAgyMetrics[cacheKey], abs(hit.mtime - latestMtime) < 0.01, hit.size == latestSize {
            let m = hit.metrics
            cacheLock.unlock()
            return OrcaAgyMetrics(
                usedTokens: m.usedTokens,
                model: m.model,
                compactCount: m.compactCount,
                activeSubagentHint: activeSubagentHint
            )
        }
        cacheLock.unlock()

        // 仅读取文件尾部最多 256KB，定位最后一条带精确 token 用量与模型名的 PLANNER_RESPONSE（跳过瞬态 CHECKPOINT 行）
        guard let fh = try? FileHandle(forReadingFrom: logURL) else { return nil }
        defer { try? fh.close() }
        let readWindow: UInt64 = 256 * 1024
        let startOffset = latestSize > readWindow ? (latestSize - readWindow) : 0
        do {
            try fh.seek(toOffset: startOffset)
        } catch {
            return nil
        }
        let tailData = fh.readDataToEndOfFile()
        guard !tailData.isEmpty else { return nil }
        let cleanData: Data
        if startOffset > 0, let firstNL = tailData.firstIndex(of: 0x0A) {
            let nextIdx = tailData.index(after: firstNL)
            cleanData = nextIdx < tailData.endIndex ? Data(tailData[nextIdx...]) : tailData
        } else {
            cleanData = tailData
        }
        let tailText = String(decoding: cleanData, as: UTF8.self)
        guard !tailText.isEmpty else { return nil }

        let lines = tailText.split(separator: "\n", omittingEmptySubsequences: true)
        var parsedTokens: Int?
        var parsedModel: String?
        var fallbackTokens: Int?
        for lineSub in lines.reversed() {
            if !lineSub.contains("\"input_tokens\"") && !lineSub.contains("\"cache_read_tokens\"") {
                continue
            }
            guard let lineData = lineSub.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }
            let rowType = (obj["type"] as? String) ?? ""
            let inp = (obj["input_tokens"] as? Int) ?? (obj["input_tokens"] as? NSNumber)?.intValue ?? 0
            let cacheRead = (obj["cache_read_tokens"] as? Int) ?? (obj["cache_read_tokens"] as? NSNumber)?.intValue ?? 0
            let outTok = (obj["output_tokens"] as? Int) ?? (obj["output_tokens"] as? NSNumber)?.intValue ?? 0
            let totalCtx = (inp + cacheRead) > 0 ? (inp + cacheRead) : outTok
            guard totalCtx > 0 else { continue }
            let rowModel = (obj["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }

            if rowType == "CHECKPOINT" {
                if fallbackTokens == nil { fallbackTokens = totalCtx }
                continue
            }
            parsedTokens = totalCtx
            parsedModel = rowModel
            break
        }

        guard let usedTokens = parsedTokens ?? fallbackTokens else { return nil }
        let compactCount = countCheckpointsInLog(logURL)
        let metrics = OrcaAgyMetrics(
            usedTokens: usedTokens,
            model: parsedModel,
            compactCount: compactCount,
            activeSubagentHint: activeSubagentHint
        )
        cacheLock.lock()
        cachedAgyMetrics[cacheKey] = (latestMtime, latestSize, metrics)
        if cachedAgyMetrics.count > 48 {
            cachedAgyMetrics.removeAll()
            cachedAgyMetrics[cacheKey] = (latestMtime, latestSize, metrics)
        }
        cacheLock.unlock()
        return metrics
    }

    /// 定位本机 `orca` 可执行文件（不依赖 launchd 精简 PATH）
    static func resolveExecutablePath() -> String? {
        let fm = FileManager.default
        if let envCmd = ProcessInfo.processInfo.environment["ORCA_CLI_COMMAND"], !envCmd.isEmpty, fm.isExecutableFile(atPath: envCmd) {
            return envCmd
        }
        let candidates = [
            "/usr/local/bin/orca",
            "/opt/homebrew/bin/orca",
            "/Applications/Orca.app/Contents/Resources/bin/orca",
            "\(NSHomeDirectory())/.local/bin/orca",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    static func isOrcaRunning() -> Bool {
        cacheLock.lock()
        if Date().timeIntervalSince(cachedOrcaRunningAt) < 10.0 {
            let v = cachedOrcaRunning
            cacheLock.unlock()
            return v
        }
        cacheLock.unlock()
        let running = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }
        cacheLock.lock()
        cachedOrcaRunning = running
        cachedOrcaRunningAt = Date()
        cacheLock.unlock()
        return running
    }

    /// 列出 Orca 中当前活跃的聊天/终端 Agent 会话（内置自适应缓存，显著降低折叠态后台空载 CPU）
    static func listAgents(force: Bool = false, cacheTTL: TimeInterval = 5.5) -> [OrcaAgentRecord] {
        guard isOrcaRunning() else {
            cacheLock.lock()
            cachedAgents = []
            cachedAgentsAt = .distantPast
            cacheLock.unlock()
            return []
        }
        cacheLock.lock()
        if !force, Date().timeIntervalSince(cachedAgentsAt) < cacheTTL {
            let snap = cachedAgents
            cacheLock.unlock()
            return snap
        }
        cacheLock.unlock()

        guard let data = runOrcaCLI(arguments: ["agent", "list", "--json"], timeout: 4.0),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let result = root["result"] as? [String: Any],
              let agents = result["agents"] as? [[String: Any]] else {
            cacheLock.lock()
            let fallback = cachedAgents
            cacheLock.unlock()
            return fallback
        }

        var records: [OrcaAgentRecord] = []
        for item in agents {
            guard let sid = item["orcaSessionId"] as? String, !sid.isEmpty else { continue }
            let kind = (item["kind"] as? String) ?? "chat"
            let agent = (item["agent"] as? String) ?? "antigravity"
            let state = (item["state"] as? String) ?? "done"
            let worktreeId = item["worktreeId"] as? String
            let workspace = item["workspace"] as? String
            let repo = item["repo"] as? String
            let paneKey = item["paneKey"] as? String
            let rawTitle = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackTitle = (workspace?.isEmpty == false ? workspace! : (repo ?? "Orca 会话"))
            let title = rawTitle.isEmpty ? fallbackTitle : rawTitle
            let lastMsg = (item["lastAssistantMessage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let updatedMs = (item["updatedAt"] as? Double) ?? Double((item["updatedAt"] as? Int64) ?? 0)
            let updatedAt = updatedMs > 1_000_000_000_000
                ? Date(timeIntervalSince1970: updatedMs / 1000.0)
                : (updatedMs > 0 ? Date(timeIntervalSince1970: updatedMs) : Date())

            records.append(OrcaAgentRecord(
                orcaSessionId: sid,
                kind: kind,
                agent: agent,
                state: state,
                worktreeId: worktreeId,
                workspace: workspace,
                repo: repo,
                paneKey: paneKey,
                title: title,
                lastAssistantMessage: (lastMsg?.isEmpty == false) ? lastMsg : nil,
                updatedAt: updatedAt
            ))
        }
        cacheLock.lock()
        cachedAgents = records
        cachedAgentsAt = Date()
        cacheLock.unlock()
        return records
    }

    /// 清除 Orca 会话列表缓存（在发消息/新建会话/点击刷新后立刻拉新状态）
    static func invalidateAgentListCache() {
        cacheLock.lock()
        cachedAgentsAt = .distantPast
        cachedActiveWtAt = .distantPast
        cachedNeedsYouAt = .distantPast
        cachedBotCommentsAt = .distantPast
        cachedTabLabelsAt = .distantPast
        cachedDomainHandlesAt = .distantPast
        cacheLock.unlock()
    }

    /// 强制失效活跃工作区缓存（供外部点击/切窗触发焦点探测时立即拉新）
    static func invalidateActiveWorktreeCache() {
        cacheLock.lock()
        cachedActiveWtAt = .distantPast
        cachedTabLabelsAt = .distantPast
        cacheLock.unlock()
    }

    /// 读取最近一次 `orca worktree ps` 同步到的实时子话题名、未读状态、Bot 身份与实时工具名
    static func worktreeAgentMeta(for orcaSessionId: String) -> WorktreeAgentMeta? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedWtAgentMeta[orcaSessionId]
    }

    /// 查询 Orca 当前选中的活跃项目 Worktree 及其会话状态（同时提取全量会话的 `activity.title`/`unread`/`bot`/`botHome`/`prompt`/`toolName`）
    static func activeWorktreeState(force: Bool = false, cacheTTL: TimeInterval = 5.0) -> ActiveWorktreeState {
        guard isOrcaRunning() else { return .unknown }
        cacheLock.lock()
        if !force, Date().timeIntervalSince(cachedActiveWtAt) < cacheTTL {
            let state = cachedActiveWtState
            cacheLock.unlock()
            return state
        }
        cacheLock.unlock()

        guard let data = runOrcaCLI(arguments: ["worktree", "ps", "--limit", "60", "--json"], timeout: 4.0),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let result = root["result"] as? [String: Any],
              let wts = result["worktrees"] as? [[String: Any]] else {
            return .unknown
        }

        // 提取所有 worktree 下每个 agent 的真实子话题名、未读标记、Bot 名称与实时工具名
        var metaMap: [String: WorktreeAgentMeta] = [:]
        for wt in wts {
            let wtUnread = (wt["unread"] as? Bool) == true
            let wtBotName = (wt["bot"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let wtBotHome = (wt["botHome"] as? Bool) == true
            guard let agents = wt["agents"] as? [[String: Any]] else { continue }
            for ag in agents {
                guard let sid = ag["orcaSessionId"] as? String, !sid.isEmpty else { continue }
                let activity = ag["activity"] as? [String: Any]
                let rawTopic = ((activity?["title"] as? String) ?? (ag["title"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rawPrompt = ((ag["prompt"] as? String) ?? (activity?["prompt"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTool = ((ag["toolName"] as? String) ?? (activity?["toolName"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let actUnread = (activity?["unread"] as? Bool) == true
                let actStatus = (activity?["status"] as? String)
                metaMap[sid] = WorktreeAgentMeta(
                    topicTitle: rawTopic.isEmpty ? nil : rawTopic,
                    livePrompt: rawPrompt.isEmpty ? nil : rawPrompt,
                    liveToolName: rawTool.isEmpty ? nil : rawTool,
                    isUnread: actUnread,
                    activityStatus: actStatus,
                    botName: wtBotName,
                    isBotHome: wtBotHome,
                    worktreeUnread: wtUnread
                )
            }
        }

        let resolved: ActiveWorktreeState
        if let activeWt = wts.first(where: { ($0["isActive"] as? Bool) == true }) {
            let agents = (activeWt["agents"] as? [[String: Any]]) ?? []
            let sids = agents.compactMap { $0["orcaSessionId"] as? String }.filter { !$0.isEmpty }
            resolved = sids.isEmpty ? .emptyActiveWorktree : .hasSessions(sids)
        } else {
            resolved = .unknown
        }
        cacheLock.lock()
        cachedActiveWtState = resolved
        cachedActiveWtAt = Date()
        if !metaMap.isEmpty {
            cachedWtAgentMeta = metaMap
        }
        cacheLock.unlock()
        return resolved
    }

    /// 兼容旧调用：查询 Orca 当前选中的活跃项目 Worktree 对应的首个 orcaSessionId
    static func activeWorktreeSessionId() -> String? {
        if case .hasSessions(let sids) = activeWorktreeState() {
            return sids.first
        }
        return nil
    }

    /// 并发预热缓存未命中的多条会话尾段（最多 4 路并发），避免多会话同时完工时串行起 `orca agent read` 累积延迟
    static func prefetchRecentTranscripts(for records: [OrcaAgentRecord], limit: Int = 36) {
        var misses: [OrcaAgentRecord] = []
        cacheLock.lock()
        for rec in records {
            if !isTranscriptCacheFreshLocked(
                orcaSessionId: rec.orcaSessionId,
                updatedAt: rec.updatedAt,
                recordState: rec.state,
                lastAssistantHint: rec.lastAssistantMessage
            ) {
                misses.append(rec)
            }
        }
        cacheLock.unlock()

        guard misses.count > 1 else { return }
        let group = DispatchGroup()
        let sem = DispatchSemaphore(value: 4)
        let queue = DispatchQueue.global(qos: .userInitiated)
        for rec in misses {
            group.enter()
            queue.async {
                sem.wait()
                defer {
                    sem.signal()
                    group.leave()
                }
                _ = readRecentTranscript(
                    orcaSessionId: rec.orcaSessionId,
                    updatedAt: rec.updatedAt,
                    recordState: rec.state,
                    lastAssistantHint: rec.lastAssistantMessage,
                    limit: limit
                )
            }
        }
        group.wait()
    }

    private static func isTranscriptCacheFreshLocked(
        orcaSessionId: String,
        updatedAt: Date,
        recordState: String,
        lastAssistantHint: String?
    ) -> Bool {
        guard let cached = transcriptCache[orcaSessionId] else { return false }
        let recLower = recordState.lowercased()
        let cachedRecLower = cached.recordState.lowercased()
        let cachedReadLower = (cached.readState ?? "").lowercased()
        // 外层状态已变化（如 working → done），或者缓存仍滞留在 working 而外层已不再 working 时，必须立即击穿缓存！
        if recLower != cachedRecLower { return false }
        if recLower != "working" && recLower != "running" && (cachedReadLower == "working" || cachedReadLower == "running") {
            return false
        }
        if cached.lastAssistantHint != lastAssistantHint { return false }
        return abs(cached.updatedAt.timeIntervalSince(updatedAt)) < 0.05
    }

    /// 增量读取完整会话尾段（严格校验 `updatedAt + recordState + lastAssistantHint`，绝不因 0.5s 容差吞掉瞬时 working→done 翻转）
    static func readRecentTranscript(
        orcaSessionId: String,
        updatedAt: Date,
        recordState: String = "",
        lastAssistantHint: String? = nil,
        limit: Int = 36
    ) -> TranscriptSummary? {
        cacheLock.lock()
        if isTranscriptCacheFreshLocked(
            orcaSessionId: orcaSessionId,
            updatedAt: updatedAt,
            recordState: recordState,
            lastAssistantHint: lastAssistantHint
        ), let cached = transcriptCache[orcaSessionId] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let data = runOrcaCLI(
            arguments: ["agent", "read", "orca_session_id:\(orcaSessionId)", "--limit", "\(limit)", "--json"],
            timeout: 4.5
        ),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let result = root["result"] as? [String: Any],
              let entries = result["entries"] as? [[String: Any]] else {
            return nil
        }

        var fullReply: String?
        var lastTool: String?
        var recentTools: [String] = []
        var lastUserPrompt: String?
        let readState = result["state"] as? String
        let isLimited = (result["limited"] as? Bool) == true

        // 保守估算无原生日志会话的上下文 Token（消除新会话动辄 ~64K 随后骤降至 29K 的 2.2 倍虚高跳变）
        var totalChars = 0
        var toolCount = 0
        for entry in entries {
            let kind = (entry["kind"] as? String) ?? ""
            if kind == "tool" {
                toolCount += 1
                totalChars += ((entry["name"] as? String)?.count ?? 0) + 120
            } else if let text = entry["text"] as? String {
                totalChars += text.count
            }
        }
        let rawEst = Int(Double(totalChars) * 0.65) + toolCount * 180 + (isLimited ? 14_000 : 3_000)
        let estimatedTokens = entries.isEmpty ? 0 : max(2_000, min(420_000, rawEst))

        var sawNewestAssistant = false
        var endedWithProtocolSilent = false
        var sawNewestOutcome = false
        var lastErrorText: String? = nil
        for entry in entries.reversed() {
            let kind = (entry["kind"] as? String) ?? ""
            if kind == "error" {
                let errText = ((entry["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !sawNewestOutcome && !errText.isEmpty {
                    lastErrorText = errText
                    sawNewestOutcome = true
                }
            } else if kind == "message" {
                let role = (entry["role"] as? String) ?? ""
                let text = ((entry["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let upper = text.uppercased()
                let isProtocolSilent = upper == "NO_REPLY" || upper == "HEARTBEAT_OK"
                if role == "assistant" && !text.isEmpty {
                    if !sawNewestAssistant {
                        sawNewestAssistant = true
                        endedWithProtocolSilent = isProtocolSilent
                    }
                    if !isProtocolSilent && !sawNewestOutcome {
                        sawNewestOutcome = true
                    }
                    if fullReply == nil && !isProtocolSilent {
                        fullReply = text
                    }
                } else if role == "user" && !text.isEmpty {
                    if !sawNewestOutcome {
                        sawNewestOutcome = true
                    }
                    if lastUserPrompt == nil {
                        let isInternalWake = text.hasPrefix("──── From: ORCA:")
                            || text.contains("From: ORCA:ITEMS")
                            || text.hasPrefix("Your owner updated (item ")
                        if !isInternalWake {
                            lastUserPrompt = text
                        }
                    }
                }
            } else if kind == "tool" {
                let name = (entry["name"] as? String) ?? ""
                if !name.isEmpty && name != "update_focus" {
                    if lastTool == nil && name != "update_steps" { lastTool = name }
                    if recentTools.count < 5 { recentTools.append(name) }
                }
            }
        }

        let summary = TranscriptSummary(
            updatedAt: updatedAt,
            recordState: recordState,
            lastAssistantHint: lastAssistantHint,
            fullReply: fullReply,
            lastTool: lastTool,
            // 反转为时间正序（旧 → 新），与 Claude / Codex 保持一致
            recentTools: recentTools.reversed(),
            lastUserPrompt: lastUserPrompt,
            readState: readState,
            estimatedTokens: estimatedTokens,
            endedWithProtocolSilent: endedWithProtocolSilent,
            lastErrorText: lastErrorText
        )
        cacheLock.lock()
        transcriptCache[orcaSessionId] = summary
        if transcriptCache.count > 48 {
            transcriptCache.removeAll()
            transcriptCache[orcaSessionId] = summary
        }
        cacheLock.unlock()
        return summary
    }

    /// 零切窗后台确定性发送消息到指定 Orca 会话（支持排队发送或 `--now` 立即插话纠偏）
    static func sendMessage(
        orcaSessionId: String,
        text: String,
        interruptNow: Bool = false,
        completion: @escaping @Sendable (Bool, String) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(false, "发送内容不能为空")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var args = ["agent", "send", "orca_session_id:\(orcaSessionId)", "--text", trimmed, "--json"]
            if interruptNow {
                args.insert("--now", at: 3)
            }
            guard let data = runOrcaCLI(arguments: args, timeout: 10.0) else {
                completion(false, "无法连接 Orca CLI（请确认 Orca 正在运行）")
                return
            }
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if (root["ok"] as? Bool) == true {
                    invalidateAgentListCache()
                    let modeHint = interruptNow ? "已插话送达 Orca ✓" : "已直发至 Orca ✓"
                    completion(true, modeHint)
                    return
                }
                if let err = root["error"] as? [String: Any],
                   let msg = err["message"] as? String, !msg.isEmpty {
                    completion(false, "Orca 发送失败：\(msg)")
                    return
                }
            }
            completion(false, "Orca 发送返回异常，请重试")
        }
    }

    /// 在 Orca 指定工作区/Bot 内新开干净聊天会话并自动发送接续词（`orca agent launch --surface chat --focus`）
    static func launchNewSession(
        vendor: AgentVendor,
        worktreeId: String?,
        cwd: String?,
        prompt: String,
        completion: @escaping @Sendable (Bool, String) -> Void
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(false, "接续内容不能为空")
            return
        }
        let agentId: String = {
            switch vendor {
            case .antigravity: return "antigravity"
            case .claude: return "claude"
            case .codex: return "codex"
            }
        }()
        let worktreeSelector: String? = {
            if let wt = worktreeId, !wt.isEmpty {
                if wt.hasPrefix("folder:") { return wt }
                if wt.contains("::/") { return "id:\(wt)" }
                if wt.hasPrefix("/") { return "path:\(wt)" }
                return wt
            }
            if let cwd, !cwd.isEmpty { return "path:\(cwd)" }
            return nil
        }()

        DispatchQueue.global(qos: .userInitiated).async {
            var args = ["agent", "launch", "--agent", agentId, "--surface", "chat", "--focus", "--prompt", trimmed, "--json"]
            if let sel = worktreeSelector {
                args.insert(contentsOf: ["--worktree", sel], at: 4)
            }
            guard let data = runOrcaCLI(arguments: args, timeout: 12.0) else {
                completion(false, "无法连接 Orca CLI 新开接续会话")
                return
            }
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if (root["ok"] as? Bool) == true {
                    invalidateAgentListCache()
                    completion(true, "已在 Orca 新开干净会话并发送接续词 ✓")
                    return
                }
                if let err = root["error"] as? [String: Any],
                   let msg = err["message"] as? String, !msg.isEmpty {
                    completion(false, "Orca 新建接续会话失败：\(msg)")
                    return
                }
            }
            completion(false, "Orca 新建接续会话返回异常")
        }
    }

    /// 拉起 Orca 至前台（NSRunningApplication + open -b 双保险，兼容同 Space 瞬切与跨 macOS Space 切屏动画）
    private static func bringOrcaToFront() {
        if let orcaApp = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }) {
            _ = orcaApp.activate(options: [.activateAllWindows])
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-b", bundleIdentifier]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }

    /// 通过 Orca 官方确定性控制面 `orca bot chats open <chat-id> --bot <name> --focus --json` 直达 Bot 主聊天/支线聊天：
    /// - ~0.13-0.20s 确定性直达，完全免疫 Electron AXWebArea 休眠（ch=0）、隐藏侧边栏、任务/自动化/活动/编辑器全屏页、滚出视口与已关闭标签
    /// - 若遇旧版 Orca 不支持或 Bot 名缓存滞后，调用方自动校准并无缝降级至加固版 AX 路由
    private static func openBotChatViaCLI(sessionId: String, botName: String) -> Bool {
        let trimmedSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBot = botName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSid.isEmpty, !trimmedBot.isEmpty else { return false }
        guard let data = runOrcaCLI(
            arguments: ["bot", "chats", "open", trimmedSid, "--bot", trimmedBot, "--focus", "--json"],
            timeout: 4.0
        ),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        (root["ok"] as? Bool) == true else {
            return false
        }
        if let result = root["result"] as? [String: Any] {
            if let focused = result["focused"] as? Bool {
                return focused
            }
            return result["chatId"] != nil || result["sessionId"] != nil
        }
        return true
    }

    /// 检查非 Bot Worktree 在 `profile-state.db` 中是否仅有唯一标签且正是目标 `agent-session`（且非 editor/browser/terminal 激活态）
    private static func isSoleActiveAgentTabInWorktree(worktreeId: String, sessionId: String) -> Bool {
        guard let dbPath = resolveProfileStateDBPath(),
              let db = openSQLiteReadOnly(dbPath) else { return false }
        defer { sqlite3_close(db) }

        func queryPart(_ key: String) -> String? {
            guard let keyData = try? JSONSerialization.data(withJSONObject: [key, worktreeId], options: [.withoutEscapingSlashes]),
                  let partKey = String(data: keyData, encoding: .utf8) else { return nil }
            var stmt: OpaquePointer?
            let sql = "SELECT payload FROM profile_state_document_parts WHERE domain='workspaceSession' AND part_key=? LIMIT 1"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            _ = partKey.withCString { sqlite3_bind_text(stmt, 1, $0, -1, sqliteTransient) }
            if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
                return String(cString: ptr)
            }
            return nil
        }

        if let rawType = queryPart("activeTabTypeByWorktree"),
           let data = rawType.data(using: .utf8),
           let tabType = try? JSONDecoder().decode(String.self, from: data),
           !tabType.isEmpty, tabType != "agent-session" {
            return false
        }
        guard let rawTabs = queryPart("unifiedTabs"),
              let data = rawTabs.data(using: .utf8),
              let tabs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              tabs.count == 1,
              let only = tabs.first,
              (only["contentType"] as? String) == "agent-session" else {
            return false
        }
        if let entityId = only["entityId"] as? String, entityId == sessionId {
            return true
        }
        if let tid = only["id"] as? String, tid == "structured-agent-session-\(sessionId)" {
            return true
        }
        return false
    }

    /// 精准切到 Orca 对应工作区 AND 目标具体 Chat Tab（同时支持多 Tab Worktree 与 Bots 主/支线聊天）
    /// 三层确定性防线：
    /// 1) Bot 优先走官方 `orca bot chats open <sid> --bot <name> --focus`；非 Bot Git Worktree 始终执行 `orca worktree activate`（强制退出任务/自动化页，绝不盲信延迟 DB 短路）
    /// 2) Electron `AXWebArea` 休眠（ch=0）脉冲自愈 + `AXStandardWindow` 主窗锁定
    /// 3) 加固版语义 DOM 容器 DFS 扫描与多 Tab 精准切换
    static func activateSession(
        worktreeId: String?,
        orcaSessionId: String?,
        title: String,
        tabLabel: String? = nil,
        isBot: Bool = false,
        botName: String? = nil,
        isBotHome: Bool = false,
        completion: (@Sendable (Bool, String?) -> Void)? = nil
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let initialFocus = readLiveFocusFromProfileDB()
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let initialWtMeta = orcaSessionId.flatMap { worktreeAgentMeta(for: $0) }
            var resolvedBotName: String? = (botName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? botName?.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
                ?? initialWtMeta?.botName

            // 1. Bot 通道：优先通过官方控制面 `orca bot chats open --focus` 0.15s 确定性直达
            //    绝不用 `initialFocus == orcaSessionId` 提前短路（停在任务/自动化/活动/编辑器页或 1s DB 防抖期内会造成原地卡死假成功！）
            if isBot, let sid = orcaSessionId, !sid.isEmpty {
                if resolvedBotName == nil {
                    _ = activeWorktreeState(force: true)
                    resolvedBotName = worktreeAgentMeta(for: sid)?.botName
                        ?? trimmedTitle.replacingOccurrences(of: " · 主聊天", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let bn = resolvedBotName, !bn.isEmpty {
                    var cliOpened = openBotChatViaCLI(sessionId: sid, botName: bn)
                    if !cliOpened {
                        // 若 Bot 曾改名导致缓存滞后，强制拉新一次 worktree 元数据再补发
                        _ = activeWorktreeState(force: true)
                        if let freshBotName = worktreeAgentMeta(for: sid)?.botName,
                           !freshBotName.isEmpty, freshBotName != bn {
                            resolvedBotName = freshBotName
                            cliOpened = openBotChatViaCLI(sessionId: sid, botName: freshBotName)
                        }
                    }
                    if cliOpened {
                        bringOrcaToFront()
                        invalidateActiveWorktreeCache()
                        completion?(true, nil)
                        return
                    }
                }
            }

            // 2. 非 Bot Git Worktree 通道：无条件执行 `orca worktree activate`（仅 ~0.13s），确保强制退出「任务/自动化」页并激活目标工作区
            var cliWorktreeActivated = false
            if !isBot, let wt = worktreeId, !wt.isEmpty, !wt.hasPrefix("folder:") {
                let selector: String = wt.contains("::/") ? "id:\(wt)" : (wt.hasPrefix("/") ? "path:\(wt)" : wt)
                if let data = runOrcaCLI(arguments: ["worktree", "activate", "--worktree", selector, "--json"], timeout: 3.5),
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (root["ok"] as? Bool) == true {
                    cliWorktreeActivated = true
                }
                if initialFocus?.activeWorktreeId != wt {
                    for _ in 0..<8 {
                        Thread.sleep(forTimeInterval: 0.05)
                        if readLiveFocusFromProfileDB()?.activeWorktreeId == wt { break }
                    }
                }
            }

            // 3. 把 Orca 拉至前台
            bringOrcaToFront()

            // 若是非 Bot Worktree 且 CLI 已确认激活，且无具体子 Tab 诉求或该工作区仅有唯一活跃的此聊天 Tab，直接确定性完成（免疫 AXWebArea ch=0）
            if !isBot, cliWorktreeActivated, let wt = worktreeId, !wt.isEmpty {
                if orcaSessionId == nil {
                    invalidateActiveWorktreeCache()
                    completion?(true, nil)
                    return
                }
                if let sid = orcaSessionId, !sid.isEmpty,
                   isSoleActiveAgentTabInWorktree(worktreeId: wt, sessionId: sid) {
                    invalidateActiveWorktreeCache()
                    completion?(true, nil)
                    return
                }
            }

            // 等待 Orca 主窗口及 AXWebArea 就绪（含 AXWebArea ch=0 脉冲自愈，最多 1.15s）
            waitUntilOrcaMainWindowReady(maxWait: 1.15)

            // 4. 多 Tab 项目 Worktree（或 Bot CLI 不可用时的兜底）：通过 DFS 无障碍精准定位顶栏 Tab / 左侧栏会话按钮
            let liveTabLabel = orcaSessionId.flatMap { readAllUnifiedTabLabels(force: true)[$0] }
            let liveWtMeta = orcaSessionId.flatMap { worktreeAgentMeta(for: $0) } ?? initialWtMeta
            resolvedBotName = resolvedBotName ?? liveWtMeta?.botName
            let homeTokens: Set<String> = ["home", "home chat", "主聊天"]
            let effectiveIsBotHome: Bool = isBotHome || (isBot && (
                trimmedTitle.hasSuffix(" · 主聊天")
                || trimmedTitle.hasSuffix("·主聊天")
                || [liveTabLabel, tabLabel, liveWtMeta?.topicTitle]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .contains(where: { homeTokens.contains($0) })
                || (liveTabLabel == nil && tabLabel == nil && liveWtMeta?.topicTitle == nil
                    && resolvedBotName != nil
                    && trimmedTitle == resolvedBotName!.trimmingCharacters(in: .whitespacesAndNewlines))
            ))

            var candidates: [String] = []
            for raw in [title, tabLabel, liveTabLabel, liveWtMeta?.topicTitle] {
                if let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    let clean = t.replacingOccurrences(of: " · 主聊天", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !candidates.contains(t) { candidates.append(t) }
                    if !clean.isEmpty && !candidates.contains(clean) { candidates.append(clean) }
                }
            }

            var switched = false
            var enteredTargetBotInThisFlow = false
            var consecutiveNotFound = 0
            // 仅当起跳前 DB 确实不在目标会话时，重试间隙的新 DB 匹配才可信（避免任务/自动化页旧 DB 造成假成功）
            let dbInitiallyDiffered = (orcaSessionId != nil && initialFocus?.activeOrcaSessionId != orcaSessionId)

            // 最多 7 轮：覆盖「隐藏侧边栏 → 停在活动/任务/自动化页 → Bots 总组折叠 → 目标 Bot 折叠 → 进目标 Bot → 切顶栏子标签」组合恢复 + 冷 AX 复扫
            for attempt in 0..<7 {
                if attempt > 0 {
                    if dbInitiallyDiffered, let sid = orcaSessionId,
                       readLiveFocusFromProfileDB()?.activeOrcaSessionId == sid {
                        switched = true
                        break
                    }
                    if consecutiveNotFound > 0 {
                        // AX 树疑似休眠（ch=0）时主动脉冲重激后再复扫
                        pulseWakeOrcaAccessibilityIfNeeded()
                        Thread.sleep(forTimeInterval: 0.28)
                    } else {
                        Thread.sleep(forTimeInterval: 0.22)
                    }
                }
                let result = clickOrcaTargetTabOrSidebar(
                    worktreeId: worktreeId,
                    orcaSessionId: orcaSessionId,
                    candidateTitles: candidates,
                    isBot: isBot,
                    botName: resolvedBotName,
                    isBotHome: effectiveIsBotHome,
                    enteredTargetBotInThisFlow: enteredTargetBotInThisFlow
                )
                switch result {
                case .switched:
                    switched = true
                case .enteredTargetBot:
                    enteredTargetBotInThisFlow = true
                    consecutiveNotFound = 0
                    continue
                case .retryNeeded:
                    consecutiveNotFound = 0
                    continue
                case .notFound:
                    consecutiveNotFound += 1
                    if consecutiveNotFound >= 2 {
                        break
                    }
                    continue
                }
                if switched || consecutiveNotFound >= 2 { break }
            }

            // 非 Bot Worktree 兜底：若 CLI 已成功激活目标 Worktree，且 DB 确认该 Worktree 当前激活的正是目标会话（只是 Chromium AXWebArea 休眠导致无法扫描顶栏），视作已到位
            if !switched, !isBot, cliWorktreeActivated, let sid = orcaSessionId, !sid.isEmpty {
                let afterFocus = readLiveFocusFromProfileDB()
                if afterFocus?.activeWorktreeId == worktreeId && afterFocus?.activeOrcaSessionId == sid {
                    switched = true
                }
            }

            if switched {
                invalidateActiveWorktreeCache()
                completion?(true, nil)
            } else {
                let fallbackHint = isBot
                    ? "已切回 Orca，请在左侧栏点选「\(resolvedBotName ?? title)」"
                    : "已切回 Orca 工作区，若标签页已关闭请在左侧栏打开「\(title)」"
                completion?(false, fallbackHint)
            }
        }
    }

    private enum OrcaJumpAttemptResult {
        case switched
        case enteredTargetBot
        case retryNeeded
        case notFound
    }

    /// 获取 Orca 真正的主窗口：优先选择 `AXStandardWindow` 且标题为 `"Orca"` 的主窗口，杜绝辅助弹窗/浮层误劫持
    private static func resolveOrcaMainWindow(appEl: AXUIElement) -> AXUIElement? {
        func windowSize(_ el: AXUIElement) -> CGSize {
            var sRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sRef) == .success,
                  let sRef, CFGetTypeID(sRef) == AXValueGetTypeID() else { return .zero }
            var sz = CGSize.zero
            AXValueGetValue(sRef as! AXValue, .cgSize, &sz)
            return sz
        }
        func windowStr(_ el: AXUIElement, _ attr: CFString) -> String {
            var v: CFTypeRef?
            return (AXUIElementCopyAttributeValue(el, attr, &v) == .success ? v as? String : nil) ?? ""
        }
        func isPrimaryOrcaWindow(_ el: AXUIElement) -> Bool {
            let sz = windowSize(el)
            guard sz.width >= 300 && sz.height >= 200 else { return false }
            let subrole = windowStr(el, kAXSubroleAttribute as CFString)
            let title = windowStr(el, kAXTitleAttribute as CFString)
            return subrole == "AXStandardWindow" || title == "Orca"
        }

        // 先检查主窗与焦点窗（优先标准主窗口）
        for attr in [kAXMainWindowAttribute as CFString, kAXFocusedWindowAttribute as CFString] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, attr, &ref) == .success,
               let raw = ref, CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let candidate = (raw as! AXUIElement)
                if isPrimaryOrcaWindow(candidate) {
                    return candidate
                }
            }
        }
        var wRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &wRef) == .success,
           let wins = wRef as? [AXUIElement] {
            let validWins = wins.filter {
                let sz = windowSize($0)
                return sz.width >= 300 && sz.height >= 200
            }
            if let namedStandard = validWins.first(where: {
                windowStr($0, kAXTitleAttribute as CFString) == "Orca"
                    && windowStr($0, kAXSubroleAttribute as CFString) == "AXStandardWindow"
            }) {
                return namedStandard
            }
            if let named = validWins.first(where: { windowStr($0, kAXTitleAttribute as CFString) == "Orca" }) {
                return named
            }
            return validWins.max(by: {
                let a = windowSize($0); let b = windowSize($1)
                return a.width * a.height < b.width * b.height
            })
        }
        return nil
    }

    private static func hasHydratedWebContent(_ win: AXUIElement) -> Bool {
        var q: [AXUIElement] = [win]
        var i = 0
        while i < q.count && i < 40 {
            let el = q[i]; i += 1
            var rRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &rRef) == .success,
               let role = rRef as? String, role == "AXWebArea" {
                var cRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cRef) == .success,
                   let cs = cRef as? [AXUIElement], !cs.isEmpty {
                    return true
                }
            }
            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cRef) == .success,
               let cs = cRef as? [AXUIElement] {
                q.append(contentsOf: cs.prefix(6))
            }
        }
        return false
    }

    /// 当 Electron/Chromium `AXWebArea` 休眠为 `ch=0` 时，通过聚焦探测 + `AXManualAccessibility false→true` 脉冲重激无障碍树
    private static func pulseWakeOrcaAccessibilityIfNeeded() {
        guard AXIsProcessTrusted(),
              let orcaApp = NSWorkspace.shared.runningApplications.first(where: {
                  $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
              }) else { return }
        let appEl = AXUIElementCreateApplication(orcaApp.processIdentifier)
        if let win = resolveOrcaMainWindow(appEl: appEl), hasHydratedWebContent(win) {
            return
        }
        var focusedRef: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanFalse)
        Thread.sleep(forTimeInterval: 0.06)
        _ = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// 等待 Orca 主窗口及 Chromium 无障碍树就绪（同 Space 已预热时立即返回；遇 `AXWebArea ch=0` 休眠自动脉冲重激）
    private static func waitUntilOrcaMainWindowReady(maxWait: TimeInterval) {
        guard AXIsProcessTrusted(),
              let orcaApp = NSWorkspace.shared.runningApplications.first(where: {
                  $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
              }) else {
            Thread.sleep(forTimeInterval: 0.08)
            return
        }
        let appEl = AXUIElementCreateApplication(orcaApp.processIdentifier)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        let startedAt = Date()
        let deadline = startedAt.addingTimeInterval(maxWait)
        var didPulseWake = false
        while Date() < deadline {
            if let win = resolveOrcaMainWindow(appEl: appEl) {
                if hasHydratedWebContent(win) {
                    Thread.sleep(forTimeInterval: 0.05)
                    return
                }
                if !didPulseWake && Date().timeIntervalSince(startedAt) >= 0.22 {
                    didPulseWake = true
                    pulseWakeOrcaAccessibilityIfNeeded()
                }
            }
            Thread.sleep(forTimeInterval: 0.08)
        }
    }

    /// 兼容旧调用：切到 Orca 工作区
    static func activateWorkspace(worktreeId: String?) {
        activateSession(worktreeId: worktreeId, orcaSessionId: nil, title: "")
    }

    /// 在 Orca 主窗口内通过「语义 DOM 容器隔离 + DFS 文档序无障碍扫描 + AXScrollToVisible + AXPress」精准激活目标顶栏 Tab 或左侧栏会话/Bot 按钮：
    /// - 优先按 Orca DOM 容器边界（`workspace-list-region` / `bot-sidebar-scrollbar` / `worktree-sidebar-scrollbar` / `group/tab-group`）严格隔离左侧栏、顶栏 Tab 与右侧栏，彻底杜绝侧边栏顶部的「折叠/展开 Bot」按钮被顶栏区像素框吞噬或右侧栏按钮误命中
    /// - 兼容侧边栏滚动出视口（`y<120` 或 `h=0/1`）的 Bot 项（先 AXScrollToVisible 等滚入再 AXPress）
    /// - 严格隔离跨 Bot 顶栏同名标签（如「主聊天」），仅在确认已处目标 Bot 工作区时允许点顶栏 Tab
    /// - 兼容中英文标签与标点/状态后缀差异（`主聊天, 主聊天：...`、`话题, 支线聊天：...`、`· 正在回复`、省略号截断）
    private static func clickOrcaTargetTabOrSidebar(
        worktreeId: String?,
        orcaSessionId: String?,
        candidateTitles: [String],
        isBot: Bool,
        botName: String?,
        isBotHome: Bool,
        enteredTargetBotInThisFlow: Bool
    ) -> OrcaJumpAttemptResult {
        guard AXIsProcessTrusted(),
              let orcaApp = NSWorkspace.shared.runningApplications.first(where: {
                  $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
              }) else {
            return .notFound
        }

        let appEl = AXUIElementCreateApplication(orcaApp.processIdentifier)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        enum ScanZone: Equatable {
            case root
            case sidebarWorkspaceList
            case sidebarBotsList
            case sidebarProjectsList
            case mainTabGroup(minY: CGFloat, maxX: CGFloat)
        }

        func axFrame(_ el: AXUIElement) -> CGRect {
            var p: CFTypeRef?; var s: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p)
            AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s)
            var pt = CGPoint.zero; var sz = CGSize.zero
            if let p, CFGetTypeID(p) == AXValueGetTypeID() { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
            if let s, CFGetTypeID(s) == AXValueGetTypeID() { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
            return CGRect(origin: pt, size: sz)
        }
        func axStr(_ el: AXUIElement, _ a: CFString) -> String? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, a, &v) == .success ? v as? String : nil
        }
        func axBool(_ el: AXUIElement, _ a: CFString) -> Bool? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, a, &v) == .success ? (v as? NSNumber)?.boolValue : nil
        }
        func axDomClasses(_ el: AXUIElement) -> [String] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, "AXDOMClassList" as CFString, &ref) == .success,
               let arr = ref as? [String] {
                return arr
            }
            return []
        }
        func axActions(_ el: AXUIElement) -> [String] {
            var a: CFArray?
            if AXUIElementCopyActionNames(el, &a) == .success, let arr = a as? [String] { return arr }
            return []
        }
        func axParent(_ el: AXUIElement) -> AXUIElement? {
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
               let pRaw = parentRef, CFGetTypeID(pRaw) == AXUIElementGetTypeID() {
                return (pRaw as! AXUIElement)
            }
            return nil
        }
        /// 仅精准拦截系统功能/危险控件，绝不误杀以「关闭/删除/移除/更多/为」开头的真实用户聊天标题
        func isUnsafeActionLabel(_ label: String, role: String = "", frame: CGRect = .zero, domClasses: [String] = []) -> Bool {
            if role == "AXPopUpButton" { return true }
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return false }
            let lower = trimmed.lowercased()
            let blockedPrefixes = [
                "关闭选项卡", "close tab",
                "聊天操作", "chat actions",
                "窗格操作", "pane actions",
                "bot 选项", "bot options",
                "工作区选项", "workspace options",
                "新标签页", "new tab",
                "新建 bot", "新工作区", "new workspace",
                "折叠所有", "collapse all", "展开所有", "expand all",
                "标为未读", "mark as unread", "标为已读", "mark as read",
                "搜索 bots", "search bots",
                "切换右侧边栏", "toggle right sidebar",
                "隐藏导航栏", "hide navigation",
                "交接给智能体", "向右拆分", "split right",
                "移除工作区", "删除工作区", "remove workspace", "delete workspace",
            ]
            if blockedPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
            if trimmed.contains("的项目操作") { return true }
            if trimmed.hasPrefix("为 ") && trimmed.contains("创建") { return true }
            if role == "AXButton" && frame.width > 0 && frame.width < 26
                && (trimmed.contains("关闭") || lower.contains("close") || domClasses.contains("z-10")) {
                return true
            }
            return false
        }
        /// 零防抖判断目标 DOM 节点（或其直接父卡片）是否已切为活跃态（Orca React 同步挂载 `bg-sidebar-accent` / `bg-pill-active-bg`）
        func isElementVisuallyActive(_ el: AXUIElement) -> Bool {
            func hasActiveClass(_ node: AXUIElement) -> Bool {
                let cls = axDomClasses(node)
                if cls.contains("bg-sidebar-accent")
                    || cls.contains("bg-pill-active-bg")
                    || cls.contains("text-tab-active-foreground") {
                    return true
                }
                return axBool(node, kAXSelectedAttribute as CFString) == true
            }
            if hasActiveClass(el) { return true }
            if let parent = axParent(el), hasActiveClass(parent) { return true }
            return false
        }
        /// 沿元素自身或最多 3 层父节点查找支持 AXPress 的安全按钮；若被滚出视口（h<12）先 AXScrollToVisible 等滚入再 AXPress，返回实际触发的节点
        func scrollAndAXPress(_ el: AXUIElement) -> AXUIElement? {
            var cur: AXUIElement? = el
            for _ in 0..<4 {
                guard let node = cur else { break }
                let role = axStr(node, kAXRoleAttribute as CFString) ?? ""
                let frame = axFrame(node)
                let domClasses = axDomClasses(node)
                let label = [
                    axStr(node, kAXTitleAttribute as CFString),
                    axStr(node, kAXDescriptionAttribute as CFString),
                ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: { !$0.isEmpty }) ?? ""
                if !isUnsafeActionLabel(label, role: role, frame: frame, domClasses: domClasses) {
                    let actions = axActions(node)
                    if actions.contains(kAXPressAction as String) {
                        if (frame.height < 12 || frame.width < 12), actions.contains("AXScrollToVisible") {
                            _ = AXUIElementPerformAction(node, "AXScrollToVisible" as CFString)
                            var becameVisible = false
                            for _ in 0..<7 {
                                Thread.sleep(forTimeInterval: 0.05)
                                let updated = axFrame(node)
                                if updated.height >= 12 && updated.width >= 12 {
                                    becameVisible = true
                                    break
                                }
                            }
                            if !becameVisible, let p = axParent(node), axActions(p).contains("AXScrollToVisible") {
                                _ = AXUIElementPerformAction(p, "AXScrollToVisible" as CFString)
                                Thread.sleep(forTimeInterval: 0.08)
                                _ = AXUIElementPerformAction(node, "AXScrollToVisible" as CFString)
                                Thread.sleep(forTimeInterval: 0.08)
                            }
                        } else if actions.contains("AXScrollToVisible") {
                            _ = AXUIElementPerformAction(node, "AXScrollToVisible" as CFString)
                        }
                        if AXUIElementPerformAction(node, kAXPressAction as CFString) == .success {
                            return node
                        }
                    }
                }
                cur = axParent(node)
            }
            return nil
        }

        /// 等待确认跳转生效：并行检测 profile-state.db 与 React DOM 活跃态类（零防抖）；仅在精确可见目标上才放行兜底
        func waitSwitchConfirmation(
            pressedEl: AXUIElement,
            expectedSessionId: String?,
            pressSucceededOnExactTarget: Bool
        ) -> Bool {
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.05)
                if let sid = expectedSessionId, !sid.isEmpty,
                   readLiveFocusFromProfileDB()?.activeOrcaSessionId == sid {
                    return true
                }
                if isElementVisuallyActive(pressedEl) {
                    return true
                }
            }
            let finalFrame = axFrame(pressedEl)
            let isVisibleOrNoDomClass = finalFrame.height >= 12 || axDomClasses(pressedEl).isEmpty
            return pressSucceededOnExactTarget && isVisibleOrNoDomClass
        }

        guard let win = resolveOrcaMainWindow(appEl: appEl) else { return .notFound }

        func normalizedTitle(_ raw: String) -> String {
            var s = raw
                .replacingOccurrences(of: "未读的智能体完成", with: "")
                .replacingOccurrences(of: "完成 · 未读", with: "")
                .replacingOccurrences(of: "工作中", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // 截断 Orca 顶栏 / 侧边栏附加的说明与关闭提示（含中英文）
            let cutTokens = [
                "关闭选项卡", "Close tab", "close tab",
                ", 主聊天：", "，主聊天：", ", 主聊天:", ", Home:", ", Home：", ", home:",
                ", 支线聊天：", "，支线聊天：", ", 支线聊天:", ", Side chat:", ", Side chat：", ", side chat:",
                " · 支线聊天", "·支线聊天", " · Side chat", " · side chat",
            ]
            for token in cutTokens {
                if let r = s.range(of: token, options: .caseInsensitive) {
                    s = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let sideRange = s.range(of: "支线聊天") {
                s = String(s[..<sideRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            // 循环剥离尾部相对时间与实时状态（如 " · 现在" / " · 正在回复" / " · 10小时" / " · 1天" / " · 5m"）
            while let dotRange = s.range(of: " · ", options: .backwards) {
                let tail = String(s[dotRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let tailLower = tail.lowercased()
                let isRelativeTimeOrStatus = tail == "现在" || tail == "正在回复" || tail == "工作中"
                    || tailLower == "just now" || tailLower == "replying" || tailLower == "working"
                    || tail.hasSuffix("分钟") || tail.hasSuffix("小时") || tail.hasSuffix("天") || tail.hasSuffix("秒")
                    || (tailLower.count >= 2 && tailLower.count <= 4
                        && ["s", "m", "h", "d"].contains(String(tailLower.suffix(1)))
                        && tailLower.dropLast().allSatisfy({ $0.isNumber }))
                if isRelativeTimeOrStatus {
                    s = String(s[..<dotRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    break
                }
            }

            while s.hasSuffix("...") { s = String(s.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines) }
            while s.hasSuffix("…") { s = String(s.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
            let trimPunct = CharacterSet(charactersIn: ",，·•:： ")
            s = s.trimmingCharacters(in: trimPunct)
            return s.lowercased()
        }

        func compactMatchKey(_ raw: String) -> String {
            let norm = normalizedTitle(raw)
            let stripped = norm.unicodeScalars.filter { scalar in
                !CharacterSet.whitespacesAndNewlines.contains(scalar)
                    && scalar != "·" && scalar != "•" && scalar != "　"
                    && scalar != "," && scalar != "，" && scalar != "…"
            }
            return String(String.UnicodeScalarView(stripped))
        }

        func scoreTitleMatch(rawLabel: String, targetPairs: [(norm: String, compact: String)]) -> Int {
            let norm = normalizedTitle(rawLabel)
            let comp = compactMatchKey(rawLabel)
            guard !comp.isEmpty || !norm.isEmpty else { return 0 }
            var score = 0
            for target in targetPairs {
                if comp == target.compact || norm == target.norm {
                    score = max(score, 100)
                } else if target.compact.count >= 4 && (comp.contains(target.compact) || (comp.count >= 4 && target.compact.contains(comp))) {
                    score = max(score, 82)
                } else if target.compact.count >= 10 && comp.count >= 10 {
                    let prefixLen = min(14, min(target.compact.count, comp.count))
                    if comp.prefix(prefixLen) == target.compact.prefix(prefixLen) {
                        score = max(score, 80)
                    }
                } else if target.norm.count >= 4 && (norm.contains(target.norm) || (norm.count >= 4 && target.norm.contains(norm))) {
                    score = max(score, 78)
                }
            }
            return score
        }

        func botMatchesKey(_ ownerComp: String?, _ targetComp: String?) -> Bool {
            guard let o = ownerComp, !o.isEmpty, let b = targetComp, !b.isEmpty else { return false }
            return o == b || o.contains(b) || b.contains(o)
        }

        let wf = axFrame(win)
        guard wf.width >= 300, wf.height >= 200 else { return .notFound }

        let targetPairs: [(norm: String, compact: String)] = candidateTitles.compactMap { raw in
            let n = normalizedTitle(raw)
            let c = compactMatchKey(raw)
            guard n.count >= 2 || c.count >= 2 else { return nil }
            return (n, c)
        }
        let botCompactKey = botName.map { compactMatchKey($0) }
        let sidebarMaxWidth = max(420.0, min(wf.width * 0.38, 540.0))

        // DFS 文档序扫描：按语义 DOM 容器（workspace-list-region / bot-sidebar-scrollbar / group/tab-group）严格分区
        var topTabMatches: [(score: Int, frame: CGRect, el: AXUIElement)] = []
        var botHomeTopTab: (frame: CGRect, el: AXUIElement)? = nil
        var sidebarMatches: [(score: Int, frame: CGRect, el: AXUIElement)] = []
        var botHomeByOwner: [String: (frame: CGRect, el: AXUIElement)] = [:]
        var botHeaderCardByOwner: [String: (frame: CGRect, el: AXUIElement)] = [:]
        var matchedWorktreeSidebarOption: AXUIElement? = nil
        var matchedBotExpanded = false
        var collapsedTargetBotButton: AXUIElement? = nil
        var collapsedBotsSectionButton: AXUIElement? = nil
        var toggleSidebarButton: AXUIElement? = nil
        var workspaceNavButton: AXUIElement? = nil
        var sawWorkspaceListRegion = false
        var sawTabGroupRegion = false
        var tabGroupMinX: CGFloat = .greatestFiniteMagnitude
        var tabGroupMaxX: CGFloat = 0
        var sawAnySidebarItem = false
        var sawBotsOrProjectsSection = false
        var currentBotOwnerCompact: String? = nil

        var stack: [(AXUIElement, ScanZone)] = [(win, .root)]
        var visited = 0
        while let (e, zone) = stack.popLast(), visited < 3200 {
            visited += 1
            let role = axStr(e, kAXRoleAttribute as CFString) ?? ""
            let subrole = axStr(e, kAXSubroleAttribute as CFString) ?? ""
            let domId = axStr(e, "AXDOMIdentifier" as CFString) ?? ""
            let domClasses = axDomClasses(e)
            let f = axFrame(e)

            let rawLabel = [
                axStr(e, kAXTitleAttribute as CFString),
                axStr(e, kAXDescriptionAttribute as CFString),
                axStr(e, kAXValueAttribute as CFString),
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first(where: { !$0.isEmpty }) ?? ""
            let lowerRaw = rawLabel.lowercased()

            // 剪枝 1：跳过庞大聊天正文容器与文档正文节点，保证单次扫描控制在 ~250 节点内
            if (rawLabel == "对话" || lowerRaw == "conversation" || lowerRaw == "messages") && f.height > 120 {
                continue
            }
            if subrole == "AXDocumentArticle" {
                continue
            }

            // 确定当前子树所属语义域
            var childZone = zone
            if domId == "workspace-list-region" {
                sawWorkspaceListRegion = true
                childZone = .sidebarWorkspaceList
            } else if domClasses.contains("bot-sidebar-scrollbar") {
                sawWorkspaceListRegion = true
                sawBotsOrProjectsSection = true
                sawAnySidebarItem = true
                childZone = .sidebarBotsList
            } else if (zone == .sidebarWorkspaceList || zone == .root)
                        && ((role == "AXList" && (rawLabel == "工作树" || lowerRaw == "worktrees"))
                            || (role == "AXList" && domClasses.contains("worktree-sidebar-scrollbar"))) {
                sawWorkspaceListRegion = true
                sawBotsOrProjectsSection = true
                sawAnySidebarItem = true
                currentBotOwnerCompact = nil
                childZone = .sidebarProjectsList
            } else if domClasses.contains("group/tab-group") {
                sawTabGroupRegion = true
                tabGroupMinX = min(tabGroupMinX, f.minX)
                tabGroupMaxX = max(tabGroupMaxX, f.maxX)
                childZone = .mainTabGroup(minY: f.minY, maxX: f.maxX)
            }

            // 剪枝 2：进入主标签组后，仅扫描其顶部标签栏（y <= tabGroup.minY + 60），直接跳过下方正文/编辑器/终端
            if case .mainTabGroup(let tgMinY, _) = childZone, !domClasses.contains("group/tab-group") {
                if f.minY > tgMinY + 60 {
                    continue
                }
            }
            // 剪枝 3：右侧栏（Bot 主页/事项详情/文件树，位于已知主标签组右侧且非另一标签组）直接跳过下方正文
            if childZone == .root && sawTabGroupRegion && tabGroupMaxX > wf.minX + 360
                && f.minX >= tabGroupMaxX - 2 && f.minY > wf.minY + 42 && f.width < wf.width * 0.55 {
                continue
            }

            if role == "AXButton" && (rawLabel == "切换侧边栏" || lowerRaw == "toggle sidebar") && f.minY <= wf.minY + 90 {
                toggleSidebarButton = e
            }
            if role == "AXButton" && (rawLabel == "工作区" || lowerRaw == "workspaces") && f.minX <= wf.minX + 80 {
                workspaceNavButton = e
            }

            // 项目列表 DOM ID 精确匹配（兜底 CLI 激活失败或普通 folder: 工作区）
            if childZone == .sidebarProjectsList, !isBot, let wt = worktreeId, !wt.isEmpty,
               matchedWorktreeSidebarOption == nil, domId.hasPrefix("worktree-list-option-") {
                let decoded = domId.removingPercentEncoding ?? domId
                if decoded.contains(wt) {
                    matchedWorktreeSidebarOption = e
                }
            }

            let isDangerousOrMenu = isUnsafeActionLabel(rawLabel, role: role, frame: f, domClasses: domClasses)

            if !isDangerousOrMenu && !rawLabel.isEmpty {
                let isInSemanticSidebar: Bool = {
                    switch childZone {
                    case .sidebarWorkspaceList, .sidebarBotsList, .sidebarProjectsList:
                        return true
                    case .mainTabGroup:
                        return false
                    case .root:
                        // 仅在未命中新 DOM 容器标记时才启用非重叠几何回退（y > 42 与顶栏 y <= 42 严格互斥！）
                        if sawWorkspaceListRegion || sawTabGroupRegion { return false }
                        return f.minX >= wf.minX && f.minX <= wf.minX + sidebarMaxWidth
                            && f.minY > wf.minY + 42 && f.minY <= wf.maxY - 12
                            && f.width >= 20 && f.width <= sidebarMaxWidth
                            && f.height >= 0 && f.height <= 96
                    }
                }()

                let isInSemanticTopTabs: Bool = {
                    switch childZone {
                    case .mainTabGroup(let tgMinY, _):
                        return f.minY >= tgMinY - 2 && f.minY <= tgMinY + 48
                            && f.width >= 24 && f.width <= 460
                            && f.height >= 12 && f.height <= 46
                    case .sidebarWorkspaceList, .sidebarBotsList, .sidebarProjectsList:
                        return false
                    case .root:
                        // 仅在未命中 DOM 容器标记时才启用非重叠几何回退（严格限定在顶栏 42px 条带内）
                        if sawWorkspaceListRegion || sawTabGroupRegion { return false }
                        return f.minY >= wf.minY && f.minY <= wf.minY + 42
                            && f.minX >= wf.minX + 310
                            && f.width >= 24 && f.width <= 440
                            && f.height >= 12 && f.height <= 40
                    }
                }()

                if isInSemanticTopTabs && (role == "AXButton" || subrole.lowercased().contains("sortable") || axActions(e).contains(kAXPressAction as String)) {
                    let comp = compactMatchKey(rawLabel)
                    if (comp == "主聊天" || comp == "home" || comp == "homechat") && role == "AXButton" && botHomeTopTab == nil {
                        botHomeTopTab = (f, e)
                    }
                    var score = scoreTitleMatch(rawLabel: rawLabel, targetPairs: targetPairs)
                    if score > 0 {
                        if role == "AXButton" { score += 30 }
                        if f.width <= 380 { score += 10 }
                        if subrole.lowercased().contains("sortable") { score += 5 }
                        topTabMatches.append((score, f, e))
                    }
                } else if isInSemanticSidebar {
                    sawAnySidebarItem = true

                    // 1) 检测顶部「Bots / 项目」分组边界（兼容中英文）
                    if role == "AXButton" && (lowerRaw.hasPrefix("展开 bots") || lowerRaw.hasPrefix("展开bots") || lowerRaw.hasPrefix("expand bots")) {
                        sawBotsOrProjectsSection = true
                        collapsedBotsSectionButton = e
                    } else if lowerRaw.hasPrefix("折叠 bots") || lowerRaw.hasPrefix("折叠bots") || lowerRaw.hasPrefix("collapse bots") {
                        sawBotsOrProjectsSection = true
                    } else if lowerRaw.hasPrefix("折叠 项目") || lowerRaw.hasPrefix("展开 项目")
                                || lowerRaw.hasPrefix("collapse projects") || lowerRaw.hasPrefix("expand projects")
                                || rawLabel == "工作树" || lowerRaw == "worktrees" {
                        sawBotsOrProjectsSection = true
                        currentBotOwnerCompact = nil
                    }

                    // 2) 检测单个 Bot 标题的折叠/展开按钮（严格校验父节点为 `group/bot-row`，防止支线聊天子工作树 `24x24` 展开按钮污染 currentBotOwnerCompact）
                    let botToggleInfo: (isCollapsed: Bool, sectionName: String)? = {
                        guard role == "AXButton" else { return nil }
                        let parentClasses = axParent(e).map { axDomClasses($0) } ?? []
                        let isBotRowToggle = parentClasses.contains("group/bot-row")
                            || parentClasses.contains("@container/bot-row")
                            || (parentClasses.isEmpty && f.width >= 32)
                        guard isBotRowToggle else { return nil }
                        let rest: String
                        let collapsedByLabel: Bool
                        if lowerRaw.hasPrefix("折叠 ") {
                            rest = String(rawLabel.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                            collapsedByLabel = false
                        } else if lowerRaw.hasPrefix("展开 ") {
                            rest = String(rawLabel.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                            collapsedByLabel = true
                        } else if lowerRaw.hasPrefix("collapse ") {
                            rest = String(rawLabel.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
                            collapsedByLabel = false
                        } else if lowerRaw.hasPrefix("expand ") {
                            rest = String(rawLabel.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                            collapsedByLabel = true
                        } else {
                            return nil
                        }
                        let lowerRest = rest.lowercased()
                        if rest.isEmpty || lowerRest.hasPrefix("bots") || lowerRest.hasPrefix("项目")
                            || lowerRest.hasPrefix("projects") || lowerRest == "主聊天" || lowerRest == "home"
                            || lowerRest.hasPrefix("所有") || lowerRest.hasPrefix("all") {
                            return nil
                        }
                        let isCollapsed = collapsedByLabel || (axBool(e, "AXExpanded" as CFString) == false)
                        return (isCollapsed, rest)
                    }()

                    if let info = botToggleInfo {
                        let sectionComp = compactMatchKey(info.sectionName)
                        currentBotOwnerCompact = sectionComp
                        if let headerCard = axParent(e), axActions(headerCard).contains(kAXPressAction as String) {
                            botHeaderCardByOwner[sectionComp] = (axFrame(headerCard), headerCard)
                        }
                        if isBot && botMatchesKey(sectionComp, botCompactKey) {
                            if info.isCollapsed {
                                collapsedTargetBotButton = e
                            } else {
                                matchedBotExpanded = true
                            }
                        }
                    } else if (role == "AXButton" || domClasses.contains("group/bot-chat"))
                                && (lowerRaw == "主聊天" || lowerRaw.hasPrefix("主聊天 ·") || lowerRaw.hasPrefix("主聊天·")
                                    || lowerRaw == "home" || lowerRaw.hasPrefix("home ·") || lowerRaw.hasPrefix("home·")) {
                        if let owner = currentBotOwnerCompact, !owner.isEmpty, botHomeByOwner[owner] == nil {
                            botHomeByOwner[owner] = (f, e)
                        }
                    }

                    // 3) 侧边栏会话 / Bot 支线聊天匹配（仅匹配真实可点按钮/列表行，跨 Bot 时严格按所属 Bot 过滤防同名串台）
                    let isClickableSidebarItem = (role == "AXButton" || role == "AXRow" || role == "AXCell" || domClasses.contains("group/bot-chat"))
                    let isFolderOrToggle = botToggleInfo != nil
                        || lowerRaw.hasPrefix("折叠 ") || lowerRaw.hasPrefix("展开 ")
                        || lowerRaw.hasPrefix("collapse ") || lowerRaw.hasPrefix("expand ")
                        || lowerRaw.hasPrefix("折叠bots") || lowerRaw.hasPrefix("展开bots")
                        || lowerRaw.hasPrefix("隐藏 ") || lowerRaw.contains("的项目操作")
                    if isClickableSidebarItem && !isFolderOrToggle {
                        let belongsToOtherBot: Bool = {
                            guard isBot, let bk = botCompactKey, !bk.isEmpty, let owner = currentBotOwnerCompact, !owner.isEmpty else {
                                return false
                            }
                            return !botMatchesKey(owner, bk)
                        }()
                        if !belongsToOtherBot {
                            var score = scoreTitleMatch(rawLabel: rawLabel, targetPairs: targetPairs)
                            if score > 0 {
                                if role == "AXButton" || role == "AXRow" { score += 30 }
                                if lowerRaw.contains("支线聊天") || lowerRaw.contains("side chat") { score += 10 }
                                if isBot && botMatchesKey(currentBotOwnerCompact, botCompactKey) {
                                    score += 40
                                }
                                sidebarMatches.append((score, f, e))
                            }
                        }
                    }
                }
            }

            // DFS 按子节点逆序入栈，保证遍历严格遵循界面从上到下的文档顺序
            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &cRef) == .success,
               let cs = cRef as? [AXUIElement], !cs.isEmpty {
                for child in cs.reversed() {
                    stack.append((child, childZone))
                }
            }
        }

        // 查找目标 Bot 对应的「主聊天」按钮与头部卡片（供 Bot 主聊天直达 & Bot 顶栏子标签两步路由复用）
        let matchedBotHome: (frame: CGRect, el: AXUIElement)? = {
            guard isBot, let bk = botCompactKey, !bk.isEmpty else { return nil }
            if let exact = botHomeByOwner[bk] { return exact }
            return botHomeByOwner.first(where: { botMatchesKey($0.key, bk) })?.value
        }()
        let matchedBotHeaderCard: (frame: CGRect, el: AXUIElement)? = {
            guard isBot, let bk = botCompactKey, !bk.isEmpty else { return nil }
            if let exact = botHeaderCardByOwner[bk] { return exact }
            return botHeaderCardByOwner.first(where: { botMatchesKey($0.key, bk) })?.value
        }()

        // 0) 若左侧栏整体被隐藏、或左侧停留在「活动/任务/自动化」而非「工作区」、或 Bots 总组被折叠，先自动恢复再复扫
        let sidebarPhysicallyOpen = sawWorkspaceListRegion || (sawTabGroupRegion && tabGroupMinX >= wf.minX + 140)
        if !sawAnySidebarItem {
            if sidebarPhysicallyOpen, let wsNav = workspaceNavButton {
                _ = scrollAndAXPress(wsNav)
                return .retryNeeded
            }
            if !sidebarPhysicallyOpen, let toggleBtn = toggleSidebarButton {
                _ = scrollAndAXPress(toggleBtn)
                return .retryNeeded
            }
        }
        if !sawBotsOrProjectsSection, let wsNav = workspaceNavButton {
            _ = scrollAndAXPress(wsNav)
            return .retryNeeded
        }
        if isBot, !matchedBotExpanded, collapsedTargetBotButton == nil, matchedBotHome == nil, matchedBotHeaderCard == nil,
           let expandBotsBtn = collapsedBotsSectionButton {
            _ = scrollAndAXPress(expandBotsBtn)
            return .retryNeeded
        }

        let liveWt = readLiveFocusFromProfileDB()?.activeWorktreeId
        let isConfirmedInTargetBotWorkspace = isBot && (enteredTargetBotInThisFlow || (worktreeId != nil && liveWt == worktreeId))

        // 1) 顶栏 Tab 优先直达：
        //    - 非 Bot Worktree：直接点顶栏匹配标签（若该顶栏标签已在工作区中呈活跃态，直接零点击确认到位！）
        //    - Bot：仅在确认已处于目标 Bot 工作区内时才允许点顶栏 Tab（彻底杜绝跨 Bot 误点同名「主聊天」！）
        if isBot && isBotHome && isConfirmedInTargetBotWorkspace, let homeTab = botHomeTopTab {
            if sawTabGroupRegion && isElementVisuallyActive(homeTab.el) {
                return .switched
            }
            if let pressed = scrollAndAXPress(homeTab.el),
               waitSwitchConfirmation(pressedEl: pressed, expectedSessionId: orcaSessionId, pressSucceededOnExactTarget: true) {
                return .switched
            }
        }
        if let bestTab = topTabMatches.max(by: { $0.score < $1.score }) {
            let allowTopTab = !isBot || isConfirmedInTargetBotWorkspace
            if allowTopTab && sawTabGroupRegion && bestTab.score >= 110 && isElementVisuallyActive(bestTab.el) {
                return .switched
            }
            if allowTopTab, let pressed = scrollAndAXPress(bestTab.el) {
                if waitSwitchConfirmation(pressedEl: pressed, expectedSessionId: orcaSessionId, pressSucceededOnExactTarget: bestTab.score >= 110) {
                    return .switched
                }
            }
        }

        // 2) 目标 Bot 在侧边栏处于折叠态：先展开一次再交由外层复扫点击其主聊天/支线聊天
        if isBot, !matchedBotExpanded, let collapsed = collapsedTargetBotButton {
            _ = scrollAndAXPress(collapsed)
            return .retryNeeded
        }

        // 3) Bot 主聊天：优先点 DFS 精确绑定的该 Bot「主聊天」按钮，缺失时兜底点 Bot 头部卡片
        if isBot && isBotHome {
            if let home = matchedBotHome, let pressed = scrollAndAXPress(home.el) {
                if waitSwitchConfirmation(pressedEl: pressed, expectedSessionId: orcaSessionId, pressSucceededOnExactTarget: true) {
                    return .switched
                }
            }
            if let card = matchedBotHeaderCard, let pressed = scrollAndAXPress(card.el) {
                if waitSwitchConfirmation(pressedEl: pressed, expectedSessionId: orcaSessionId, pressSucceededOnExactTarget: true) {
                    return .switched
                }
            }
        }

        // 4) 侧边栏会话行 / Bot 支线聊天精确直达（支持滚出视口的 h=0/1 项自动滚入并触发）
        if let bestSide = sidebarMatches.max(by: { $0.score < $1.score }) {
            if let pressed = scrollAndAXPress(bestSide.el) {
                if waitSwitchConfirmation(pressedEl: pressed, expectedSessionId: orcaSessionId, pressSucceededOnExactTarget: bestSide.score >= 110) {
                    return .switched
                }
            }
        }

        // 5) 非 Bot Worktree 侧边栏 DOM ID 精确直达兜底（解决 CLI 激活未落位或原生文件夹工作区无法被 CLI 激活）
        if !isBot, let wtOpt = matchedWorktreeSidebarOption, liveWt != worktreeId {
            // 优先点其内部的 cursor-pointer 卡片（避免误点右侧「创建新工作树」按钮）
            var clickableTarget: AXUIElement? = nil
            var q: [AXUIElement] = [wtOpt]
            var qi = 0
            while qi < q.count && qi < 16 {
                let n = q[qi]; qi += 1
                let cls = axDomClasses(n)
                let r = axStr(n, kAXRoleAttribute as CFString) ?? ""
                if r == "AXGroup" && cls.contains("cursor-pointer") && axActions(n).contains(kAXPressAction as String) {
                    clickableTarget = n
                    break
                }
                var chRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(n, kAXChildrenAttribute as CFString, &chRef) == .success,
                   let ch = chRef as? [AXUIElement] {
                    q.append(contentsOf: ch.prefix(6))
                }
            }
            if let target = clickableTarget, scrollAndAXPress(target) != nil {
                return .retryNeeded
            }
        }

        // 6) Bot 子聊天两步路由兜底：若该子聊天不在侧边栏（仅存在于该 Bot 的顶栏标签中），先切入该 Bot 主聊天/头部卡片，再交由下一轮命中第 1 步顶栏 Tab
        if isBot && !isBotHome && !isConfirmedInTargetBotWorkspace {
            if let entryEl = matchedBotHome?.el ?? matchedBotHeaderCard?.el, scrollAndAXPress(entryEl) != nil {
                return .enteredTargetBot
            }
        }

        return .notFound
    }

    /// 一次性通过 `orca account list --json` 获取 Claude / Antigravity / Codex 三家实时官方额度（0 切窗、无需打开老客户端）
    static func fetchAllRateLimits() -> RateLimitsSnapshot? {
        guard isOrcaRunning(),
              let data = runOrcaCLI(arguments: ["account", "list", "--json"], timeout: 6.5),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let result = root["result"] as? [String: Any],
              let rateLimits = result["rateLimits"] as? [String: Any] else {
            return nil
        }

        let now = Date()

        func parseWindow(_ dict: [String: Any]?) -> (used: Double, windowSec: TimeInterval, resetAt: Date?, resetDesc: String?)? {
            guard let dict, let usedAny = dict["usedPercent"] else { return nil }
            let used: Double
            if let d = usedAny as? Double { used = d }
            else if let i = usedAny as? Int { used = Double(i) }
            else { return nil }
            let winMin = (dict["windowMinutes"] as? Double) ?? Double((dict["windowMinutes"] as? Int) ?? 300)
            let resetMs = (dict["resetsAt"] as? Double) ?? Double((dict["resetsAt"] as? Int64) ?? 0)
            let resetAt = resetMs > 1_000_000_000_000 ? Date(timeIntervalSince1970: resetMs / 1000.0) : nil
            let resetDesc = dict["resetDescription"] as? String
            return (max(0, min(100, used)), max(60, winMin * 60), resetAt, resetDesc)
        }

        func formatResetFootnote(_ resetAt: Date?, fallbackDesc: String?, suffix: String) -> String {
            if let resetAt {
                let diff = Int(resetAt.timeIntervalSince(now))
                if diff <= 0 {
                    return "窗口已重置 · \(suffix)"
                }
                let d = diff / 86400
                let h = (diff % 86400) / 3600
                let m = (diff % 3600) / 60
                let resetStr: String
                if d > 0 { resetStr = "\(d)天\(h)h 后重置" }
                else if h > 0 { resetStr = "\(h)h\(m)m 后重置" }
                else { resetStr = "\(max(1, m))m 后重置" }
                return "\(resetStr) · \(suffix)"
            }
            if let fallbackDesc, !fallbackDesc.isEmpty {
                return "\(fallbackDesc) 重置 · \(suffix)"
            }
            return suffix
        }

        // 1. Claude（统一「XX% 已用 · 剩YY%」格式）
        var claudeItems: [VendorQuotaItem] = []
        if let c = rateLimits["claude"] as? [String: Any], (c["status"] as? String) == "ok" {
            if let s = parseWindow(c["session"] as? [String: Any]) {
                let rem = max(0, min(100, 100.0 - s.used))
                claudeItems.append(VendorQuotaItem(
                    id: "claude-5h",
                    vendor: .claude,
                    label: "5小时额度",
                    usedPercent: s.used,
                    resetAt: s.resetAt,
                    windowSeconds: s.windowSec,
                    valueOverrideText: "\(Int(s.used.rounded()))% 已用 · 剩\(Int(rem.rounded()))%",
                    footnoteText: s.resetAt != nil ? "Orca 实时同步" : formatResetFootnote(nil, fallbackDesc: s.resetDesc, suffix: "Orca 实时同步"),
                    statusBadgeText: nil,
                    isStaleReset: false
                ))
            }
            if let w = parseWindow(c["weekly"] as? [String: Any]) {
                let rem = max(0, min(100, 100.0 - w.used))
                claudeItems.append(VendorQuotaItem(
                    id: "claude-7d",
                    vendor: .claude,
                    label: NotchCopyNormalizer.sevenDayQuotaLabel,
                    usedPercent: w.used,
                    resetAt: w.resetAt,
                    windowSeconds: w.windowSec,
                    valueOverrideText: "\(Int(w.used.rounded()))% 已用 · 剩\(Int(rem.rounded()))%",
                    footnoteText: w.resetAt != nil ? "Orca 实时同步" : formatResetFootnote(nil, fallbackDesc: w.resetDesc, suffix: "Orca 实时同步"),
                    statusBadgeText: nil,
                    isStaleReset: false
                ))
            }
        }

        // 2. Antigravity（支持多账号感知：显示当前活跃账号并提示其他已达上限的账号）
        var agyItems: [VendorQuotaItem] = []
        var agyRaw: [AntigravityQuotaSyncer.CachedQuota] = []
        var agyActiveEmailPrefix: String? = nil
        var agyExhaustedOtherCount = 0
        if let accs = rateLimits["antigravityAccounts"] as? [[String: Any]] {
            for acc in accs {
                let isActive = (acc["active"] as? Bool) == true
                let email = (acc["email"] as? String) ?? ""
                let prefix = email.components(separatedBy: "@").first
                if isActive, let prefix, !prefix.isEmpty {
                    agyActiveEmailPrefix = prefix
                } else if !isActive, let rl = acc["rateLimits"] as? [String: Any] {
                    let sUsed = ((rl["session"] as? [String: Any])?["usedPercent"] as? Double)
                        ?? Double(((rl["session"] as? [String: Any])?["usedPercent"] as? Int) ?? 0)
                    let wUsed = ((rl["weekly"] as? [String: Any])?["usedPercent"] as? Double)
                        ?? Double(((rl["weekly"] as? [String: Any])?["usedPercent"] as? Int) ?? 0)
                    if sUsed >= 99 || wUsed >= 99 {
                        agyExhaustedOtherCount += 1
                    }
                }
            }
        }
        let agySuffix: String = {
            var parts: [String] = []
            if let p = agyActiveEmailPrefix { parts.append(p) }
            parts.append("Orca 实时同步")
            return parts.joined(separator: " · ")
        }()
        let agyExhaustedBadge: String? = agyExhaustedOtherCount > 0 ? "另\(agyExhaustedOtherCount)账号达上限" : nil

        if let a = rateLimits["antigravity"] as? [String: Any], (a["status"] as? String) == "ok" {
            if let s = parseWindow(a["session"] as? [String: Any]) {
                let rem = max(0, min(100, 100.0 - s.used))
                agyRaw.append(AntigravityQuotaSyncer.CachedQuota(
                    id: "agy-five-hour",
                    label: "5小时额度",
                    usedPercent: s.used,
                    remainingPercent: rem,
                    resetAtEpoch: s.resetAt?.timeIntervalSince1970,
                    windowSeconds: s.windowSec
                ))
                agyItems.append(VendorQuotaItem(
                    id: "agy-five-hour",
                    vendor: .antigravity,
                    label: "5小时额度",
                    usedPercent: s.used,
                    resetAt: s.resetAt,
                    windowSeconds: s.windowSec,
                    valueOverrideText: "\(Int(s.used.rounded()))% 已用 · 剩\(Int(rem.rounded()))%",
                    footnoteText: s.resetAt != nil ? agySuffix : formatResetFootnote(nil, fallbackDesc: s.resetDesc, suffix: agySuffix),
                    statusBadgeText: nil,
                    isStaleReset: false
                ))
            }
            if let w = parseWindow(a["weekly"] as? [String: Any]) {
                let rem = max(0, min(100, 100.0 - w.used))
                agyRaw.append(AntigravityQuotaSyncer.CachedQuota(
                    id: "agy-weekly",
                    label: NotchCopyNormalizer.sevenDayQuotaLabel,
                    usedPercent: w.used,
                    remainingPercent: rem,
                    resetAtEpoch: w.resetAt?.timeIntervalSince1970,
                    windowSeconds: w.windowSec
                ))
                agyItems.append(VendorQuotaItem(
                    id: "agy-weekly",
                    vendor: .antigravity,
                    label: NotchCopyNormalizer.sevenDayQuotaLabel,
                    usedPercent: w.used,
                    resetAt: w.resetAt,
                    windowSeconds: w.windowSec,
                    valueOverrideText: "\(Int(w.used.rounded()))% 已用 · 剩\(Int(rem.rounded()))%",
                    footnoteText: w.resetAt != nil ? agySuffix : formatResetFootnote(nil, fallbackDesc: w.resetDesc, suffix: agySuffix),
                    statusBadgeText: agyExhaustedBadge,
                    isStaleReset: false
                ))
            }
        }

        // 3. Codex（统一「XX% 已用 · 剩YY%」格式）
        var codexItems: [VendorQuotaItem] = []
        if let x = rateLimits["codex"] as? [String: Any], (x["status"] as? String) == "ok" {
            let balanceStr: String? = {
                if let extra = x["extraUsage"] as? [String: Any],
                   let bal = extra["balance"] as? Double {
                    return String(format: "余额 %.2f 积分", bal)
                }
                return nil
            }()
            let suffix = balanceStr != nil ? "\(balanceStr!) · Orca 实时同步" : "Orca 实时同步"
            if let s = parseWindow(x["session"] as? [String: Any]) {
                let rem = max(0, min(100, 100.0 - s.used))
                codexItems.append(VendorQuotaItem(
                    id: "codex-5h",
                    vendor: .codex,
                    label: "5小时额度",
                    usedPercent: s.used,
                    resetAt: s.resetAt,
                    windowSeconds: s.windowSec,
                    valueOverrideText: "\(Int(s.used.rounded()))% 已用 · 剩\(Int(rem.rounded()))%",
                    footnoteText: s.resetAt != nil ? suffix : formatResetFootnote(nil, fallbackDesc: s.resetDesc, suffix: suffix),
                    statusBadgeText: nil,
                    isStaleReset: false
                ))
            }
            if let w = parseWindow(x["weekly"] as? [String: Any]) {
                let rem = max(0, min(100, 100.0 - w.used))
                codexItems.append(VendorQuotaItem(
                    id: "codex-7d",
                    vendor: .codex,
                    label: "7天额度",
                    usedPercent: w.used,
                    resetAt: w.resetAt,
                    windowSeconds: w.windowSec,
                    valueOverrideText: "\(Int(w.used.rounded()))% 已用 · 剩\(Int(rem.rounded()))%",
                    footnoteText: w.resetAt != nil ? suffix : formatResetFootnote(nil, fallbackDesc: w.resetDesc, suffix: suffix),
                    statusBadgeText: nil,
                    isStaleReset: false
                ))
            }
        }

        if claudeItems.isEmpty && agyItems.isEmpty && codexItems.isEmpty {
            return nil
        }
        return RateLimitsSnapshot(
            claude: claudeItems,
            antigravity: agyItems,
            antigravityRaw: agyRaw,
            codex: codexItems,
            fetchedAt: now
        )
    }

    // MARK: - CLI 进程执行原语（带超时保护，避免 Orca 偶发重启阻塞主循环）

    private static func runOrcaCLI(arguments: [String], timeout: TimeInterval) -> Data? {
        guard let execPath = resolveExecutablePath() else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: execPath)
        proc.arguments = arguments

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        var env = ProcessInfo.processInfo.environment
        let extraPaths = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(extraPaths):\(existing)"
        } else {
            env["PATH"] = extraPaths
        }
        proc.environment = env

        let doneSem = DispatchSemaphore(value: 0)
        final class DataBox: @unchecked Sendable { var data = Data() }
        let box = DataBox()

        do {
            try proc.run()
        } catch {
            return nil
        }

        DispatchQueue.global(qos: .utility).async {
            box.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            doneSem.signal()
        }

        let waitResult = doneSem.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            if proc.isRunning { proc.terminate() }
            return nil
        }
        proc.waitUntilExit()
        return box.data.isEmpty ? nil : box.data
    }
}
