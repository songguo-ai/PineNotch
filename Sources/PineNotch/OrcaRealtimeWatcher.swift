import CoreServices
import Foundation
import SQLite3

/// Orca 存储层毫秒级事件驱动监听器（CoreServices FSEvents + ~2ms 只读 SQLite 状态跃迁门控）
///
/// 设计原则：
/// 1. 监听目录而非单文件 vnode：SQLite WAL checkpoint 会截断/删除重建 `-wal`，目录级 `FSEventStream`
///    （`FileEvents | NoDefer`，latency `0.05s`）在 WAL 重建后永不断联，且内核级唤醒在纯空闲期 0% CPU；
/// 2. 路径白名单微秒级剪枝：仅放行 `agent-session-domain.db*`、`bot-items.sqlite*`、`profile-state.db*`，
///    其余日志/缓存/附件写入全部微秒丢弃；
/// 3. 两级漏斗防风暴：
///    - 高优跃迁（会话开工 idle→open、会话完工 open→settled、endedTurnTotal 递增、`needs_you` 增减、
///      Bot 右侧评论新增、焦点 Tab 切换）→ `70ms` 防抖后立即触发 `onUrgentTransition` 绕过缓存秒刷；
///    - 低优流式中间态（仅 `last_sequence` 推进但无状态跃迁）→ 节流 `2.5s` 触发 `onSoftProgress` 更新工具进度，
///      杜绝流式输出期间狂起 CLI 子进程拖高 CPU。
final class OrcaRealtimeWatcher: @unchecked Sendable {
    struct SignalChange: Sendable {
        let domainTransition: Bool
        let botTransition: Bool
        let focusChanged: Bool
        let softProgressOnly: Bool
    }

    private struct DomainFingerprint: Equatable {
        let openSessions: Set<String>
        let endedTurnTotal: Int64
        let totalSequence: Int64
    }

    private struct BotFingerprint: Equatable {
        let needsYouPairs: [String]
        let latestCommentMs: Int64
        let waitingAsksCount: Int64
        let waitingAsksMaxAt: Int64
    }

    private struct FocusFingerprint: Equatable {
        let activeWorktreeId: String?
        let activeTabId: String?
        let activeOrcaSessionId: String?
    }

    var onSignalChange: (@Sendable (SignalChange) -> Void)?

    private let watchQueue = DispatchQueue(label: "ai.songguo.pinenotch.orca.fsevents", qos: .userInitiated)
    private let watchQueueKey = DispatchSpecificKey<UInt8>()
    private var stream: FSEventStreamRef?
    private var started = false

    private var dirtyDomain = false
    private var dirtyBot = false
    private var dirtyFocus = false
    private var probeWorkItem: DispatchWorkItem?

    private var lastDomainFP: DomainFingerprint?
    private var lastBotFP: BotFingerprint?
    private var lastFocusFP: FocusFingerprint?
    private var lastSoftEmitAt: Date = .distantPast
    private let softThrottleInterval: TimeInterval = 4.5

    init() {
        watchQueue.setSpecific(key: watchQueueKey, value: 1)
    }

    private static var orcaSupportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/orca")
    }

    deinit {
        stop()
    }

    func start() {
        watchQueue.async { [weak self] in
            self?.startLocked()
        }
    }

    func stop() {
        let teardown = {
            self.probeWorkItem?.cancel()
            self.probeWorkItem = nil
            if let s = self.stream {
                FSEventStreamStop(s)
                FSEventStreamInvalidate(s)
                FSEventStreamRelease(s)
                self.stream = nil
            }
            self.started = false
        }
        if DispatchQueue.getSpecific(key: watchQueueKey) != nil {
            teardown()
        } else {
            watchQueue.sync(execute: teardown)
        }
    }

    private func startLocked() {
        guard !started else { return }
        let rootPath = Self.orcaSupportDir.path
        guard FileManager.default.fileExists(atPath: rootPath) else { return }

        // 启动时先抓取一次基线指纹，避免首条事件误判为全量跃迁
        lastDomainFP = readDomainFingerprint()
        lastBotFP = readBotFingerprint()
        lastFocusFP = readFocusFingerprint()

        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let paths = [rootPath] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer
            | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagIgnoreSelf
        )

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.fsEventsCallback,
            &ctx,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(created, watchQueue)
        if FSEventStreamStart(created) {
            stream = created
            started = true
        } else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
        }
    }

    private static let fsEventsCallback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, _, _ in
        guard let clientInfo, numEvents > 0 else { return }
        let watcher = Unmanaged<OrcaRealtimeWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
        let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
        guard let paths = cfArray as? [String] else { return }
        watcher.handlePathsOnWatchQueue(paths)
    }

    private func handlePathsOnWatchQueue(_ paths: [String]) {
        var hitDomain = false
        var hitBot = false
        var hitFocus = false

        for p in paths {
            // 微秒级白名单过滤：只响应 3 份核心状态 DB 及其 WAL 写入，跳过 logs/agy-sessions/Cache 等高频噪音
            if p.hasSuffix("/agent-session-domain.db") || p.hasSuffix("/agent-session-domain.db-wal") {
                hitDomain = true
            } else if p.hasSuffix("/bot-items.sqlite") || p.hasSuffix("/bot-items.sqlite-wal") {
                hitBot = true
            } else if p.hasSuffix("/profile-state.db") || p.hasSuffix("/profile-state.db-wal") {
                hitFocus = true
            }
        }

        guard hitDomain || hitBot || hitFocus else { return }
        if hitDomain { dirtyDomain = true }
        if hitBot { dirtyBot = true }
        if hitFocus { dirtyFocus = true }

        // 极短 70ms 事务合并防抖：把同一事务的 .db + .db-wal 连写合成一次 ~2ms 只读 SQLite 指纹检查
        probeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.evaluateDirtySignals()
        }
        probeWorkItem = work
        watchQueue.asyncAfter(deadline: .now() + 0.07, execute: work)
    }

    private func evaluateDirtySignals() {
        let checkDomain = dirtyDomain
        let checkBot = dirtyBot
        let checkFocus = dirtyFocus
        dirtyDomain = false
        dirtyBot = false
        dirtyFocus = false

        guard OrcaBridge.isOrcaRunning() else { return }

        var domainTransition = false
        var softProgress = false
        var botTransition = false
        var focusChanged = false

        if checkDomain, let fresh = readDomainFingerprint() {
            if let prev = lastDomainFP {
                if fresh.openSessions != prev.openSessions || fresh.endedTurnTotal != prev.endedTurnTotal {
                    domainTransition = true
                } else if fresh.totalSequence != prev.totalSequence && !fresh.openSessions.isEmpty {
                    softProgress = true
                }
            }
            lastDomainFP = fresh
        }

        if checkBot, let fresh = readBotFingerprint() {
            if let prev = lastBotFP, fresh != prev {
                botTransition = true
            }
            lastBotFP = fresh
        }

        if checkFocus, let fresh = readFocusFingerprint() {
            if let prev = lastFocusFP, fresh != prev {
                focusChanged = true
            }
            lastFocusFP = fresh
        }

        if domainTransition || botTransition || focusChanged {
            lastSoftEmitAt = Date()
            onSignalChange?(SignalChange(
                domainTransition: domainTransition,
                botTransition: botTransition,
                focusChanged: focusChanged,
                softProgressOnly: false
            ))
            return
        }

        if softProgress {
            let now = Date()
            if now.timeIntervalSince(lastSoftEmitAt) >= softThrottleInterval {
                lastSoftEmitAt = now
                onSignalChange?(SignalChange(
                    domainTransition: false,
                    botTransition: false,
                    focusChanged: false,
                    softProgressOnly: true
                ))
            }
        }
    }

    // MARK: - 极速只读 SQLite 状态指纹探针（零子进程、单次 < 2.5ms）

    private static func openSQLiteReadOnly(_ path: String) -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 120)
        return db
    }

    private func readDomainFingerprint() -> DomainFingerprint? {
        let dbPath = Self.orcaSupportDir.appendingPathComponent("agent-session-domain.db").path
        guard let db = Self.openSQLiteReadOnly(dbPath) else { return nil }
        defer { sqlite3_close(db) }

        var openSet = Set<String>()
        var endedTotal: Int64 = 0
        var totalSeq: Int64 = 0

        // 1. 仅扫描包含 "state":"open" 的极少数行（通常 0~3 条）并做精确 JSON 字段验证，防止心跳刷新误报
        var stmtOpen: OpaquePointer?
        let sqlOpen = """
        SELECT session_id, record_json FROM agent_session_records
        WHERE record_json LIKE '%"state":"open"%' OR record_json LIKE '%"state": "open"%'
        """
        if sqlite3_prepare_v2(db, sqlOpen, -1, &stmtOpen, nil) == SQLITE_OK, let stmt = stmtOpen {
            defer { sqlite3_finalize(stmt) }
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW {
                if let sidPtr = sqlite3_column_text(stmt, 0),
                   let jsonPtr = sqlite3_column_text(stmt, 1) {
                    let sid = String(cString: sidPtr)
                    let raw = String(cString: jsonPtr)
                    if let data = raw.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let lastTurn = obj["lastTurn"] as? [String: Any],
                       (lastTurn["state"] as? String) == "open" {
                        openSet.insert(sid)
                    }
                }
                rc = sqlite3_step(stmt)
            }
            guard rc == SQLITE_DONE else { return nil }
        } else {
            return nil
        }

        // 2. 统计全局已结束轮次总数（极速聚合，任何超短回合即便跳过 open 也能 100% 捕获完成态）
        var stmtEnded: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(count), 0) FROM journal_ended_turn_counts", -1, &stmtEnded, nil) == SQLITE_OK,
           let stmt = stmtEnded {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                endedTotal = sqlite3_column_int64(stmt, 0)
            }
        }

        // 3. 聚合全局 journal sequence（仅在 open 会话存在时用于节流工具进度刷新）
        var stmtSeq: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(last_sequence), 0) FROM journal_chat_state", -1, &stmtSeq, nil) == SQLITE_OK,
           let stmt = stmtSeq {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                totalSeq = sqlite3_column_int64(stmt, 0)
            }
        }

        return DomainFingerprint(openSessions: openSet, endedTurnTotal: endedTotal, totalSequence: totalSeq)
    }

    private func readBotFingerprint() -> BotFingerprint? {
        let dbPath = Self.orcaSupportDir.appendingPathComponent("bot-items.sqlite").path
        guard let db = Self.openSQLiteReadOnly(dbPath) else { return nil }
        defer { sqlite3_close(db) }

        var pairs: [String] = []
        var stmtNeeds: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT chat_id, title FROM items WHERE status = 'needs_you' ORDER BY chat_id, title", -1, &stmtNeeds, nil) == SQLITE_OK,
           let stmt = stmtNeeds {
            defer { sqlite3_finalize(stmt) }
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW {
                let cid = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                pairs.append("\(cid)::\(title)")
                rc = sqlite3_step(stmt)
            }
            guard rc == SQLITE_DONE else { return nil }
        }

        var latestCommentMs: Int64 = 0
        var stmtComment: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(created_at), 0) FROM item_events WHERE kind = 'commented'", -1, &stmtComment, nil) == SQLITE_OK,
           let stmt = stmtComment {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                latestCommentMs = sqlite3_column_int64(stmt, 0)
            }
        }

        var askCount: Int64 = 0
        var askMaxAt: Int64 = 0
        var stmtAsks: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*), COALESCE(MAX(at), 0) FROM item_waiting_asks", -1, &stmtAsks, nil) == SQLITE_OK,
           let stmt = stmtAsks {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                askCount = sqlite3_column_int64(stmt, 0)
                askMaxAt = sqlite3_column_int64(stmt, 1)
            }
        }

        return BotFingerprint(
            needsYouPairs: pairs,
            latestCommentMs: latestCommentMs,
            waitingAsksCount: askCount,
            waitingAsksMaxAt: askMaxAt
        )
    }

    private func readFocusFingerprint() -> FocusFingerprint? {
        guard let live = OrcaBridge.readLiveFocusFromProfileDB() else { return nil }
        return FocusFingerprint(
            activeWorktreeId: live.activeWorktreeId,
            activeTabId: live.activeTabId,
            activeOrcaSessionId: live.activeOrcaSessionId
        )
    }
}
