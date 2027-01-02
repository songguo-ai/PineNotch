import AppKit
import Foundation
import SQLite3

struct CollectedSnapshot {
    let sessions: [AgentSessionItem]
    let quotas: [VendorQuotaItem]
    let todayTotalTokens: Int
    var hasMultiTabNonBotWorktree: Bool = false
}

enum AgentCollectors {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let maxAgeSeconds: TimeInterval = 12 * 3600
    private static let runningThreshold: TimeInterval = 25
    private static let recentThreshold: TimeInterval = 15 * 60
    /// 按 convId 缓存 Antigravity 首步信息（是否为内部子 Agent + 固定首条提问标题），避免重复读取大文件头部
    private static let agHeadLock = NSLock()
    private static var agHeadCache: [String: (isSubagent: Bool, firstUserTitle: String)] = [:]
    /// Orca 活跃事件刷新期间缓存原生三端（Claude / Codex / AGY 磁盘目录遍历）快照，彻底消除高频事件触发下的重复全盘扫描
    private static let nativeCacheLock = NSLock()
    private static var cachedNativeAt: Date = .distantPast
    private static var cachedNativeClaude: [AgentSessionItem] = []
    private static var cachedNativeCodex: [AgentSessionItem] = []
    private static var cachedNativeCodexQuotas: [VendorQuotaItem] = []
    private static var cachedNativeAgy: [AgentSessionItem] = []
    /// 主线程高频 `needsUserReplyDecision` 判定 O(1) 缓存，避免每轮刷新对历史长文重复正则匹配
    private static let decisionCacheLock = NSLock()
    private static var decisionCache: [String: Bool] = [:]

    static func collectAll(
        liveActivities: [String: LiveHookActivity],
        isExpanded: Bool = false,
        forceOrcaFresh: Bool = false,
        forceNativeFresh: Bool = false
    ) -> CollectedSnapshot {
        let thresholds = AppSettings.currentThresholds()

        var sessions: [AgentSessionItem] = []
        var quotas: [VendorQuotaItem] = []

        let orcaRunning = OrcaBridge.isOrcaRunning()
        let nativeTTL: TimeInterval = isExpanded ? 6.0 : 12.0
        let reuseCachedNative: Bool = {
            guard orcaRunning, !forceNativeFresh else { return false }
            nativeCacheLock.lock()
            defer { nativeCacheLock.unlock() }
            return Date().timeIntervalSince(cachedNativeAt) < nativeTTL
        }()

        // 并发采集 Orca 主通道与三家原生通道；当 Orca 运行且原生缓存未过期时直接复用原生快照，省去 90% 磁盘遍历 CPU
        final class ParallelBox: @unchecked Sendable {
            var orca: [AgentSessionItem] = []
            var claude: [AgentSessionItem] = []
            var codex: [AgentSessionItem] = []
            var codexQuotas: [VendorQuotaItem] = []
            var agy: [AgentSessionItem] = []
        }
        let box = ParallelBox()
        let group = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)

        if orcaRunning {
            group.enter()
            q.async {
                box.orca = collectOrca(live: liveActivities, isExpanded: isExpanded, forceFresh: forceOrcaFresh)
                group.leave()
            }
        }
        if reuseCachedNative {
            nativeCacheLock.lock()
            box.claude = cachedNativeClaude
            box.codex = cachedNativeCodex
            box.codexQuotas = cachedNativeCodexQuotas
            box.agy = cachedNativeAgy
            nativeCacheLock.unlock()
        } else {
            group.enter()
            q.async {
                box.claude = collectClaude(live: liveActivities, skipOrcaOwned: false)
                group.leave()
            }
            group.enter()
            q.async {
                let (cs, cq) = collectCodex(live: liveActivities)
                box.codex = cs
                box.codexQuotas = cq
                group.leave()
            }
            group.enter()
            q.async {
                box.agy = collectAntigravity(live: liveActivities)
                group.leave()
            }
        }
        group.wait()

        if !reuseCachedNative {
            nativeCacheLock.lock()
            cachedNativeClaude = box.claude
            cachedNativeCodex = box.codex
            cachedNativeCodexQuotas = box.codexQuotas
            cachedNativeAgy = box.agy
            cachedNativeAt = Date()
            nativeCacheLock.unlock()
        }

        var orcaSessions = box.orca
        let claudeSessions = box.claude
        let codexSessions = box.codex
        quotas.append(contentsOf: box.codexQuotas)
        let agySessions = box.agy

        // 若 Orca 正在运行：1对1吸收对应原生日志里的精确 Token 水位、模型名与进度，并剔除被 Orca 托管的重复条目
        var filteredNative: [AgentSessionItem] = []
        let nativeAll = claudeSessions + codexSessions + agySessions
        if !orcaSessions.isEmpty {
            var absorbedNativeIds = Set<String>()

            for idx in orcaSessions.indices {
                let o = orcaSessions[idx]
                guard let oCwd = o.cwd, !oCwd.isEmpty else { continue }
                // 按同 vendor + 同 cwd 查找未被占用的原生日志条目（优先标题相近 + 活跃时间最接近，1 对 1 互斥防串台）
                let candidates = nativeAll.filter { n in
                    !absorbedNativeIds.contains(n.id)
                        && n.vendor == o.vendor
                        && n.cwd == oCwd
                        && abs(n.lastActivity.timeIntervalSince(o.lastActivity)) < 1800
                }
                let bestMatch = candidates.min { lhs, rhs in
                    let lTitleHit = lhs.title.lowercased() == o.title.lowercased()
                    let rTitleHit = rhs.title.lowercased() == o.title.lowercased()
                    if lTitleHit != rTitleHit { return lTitleHit }
                    return abs(lhs.lastActivity.timeIntervalSince(o.lastActivity)) < abs(rhs.lastActivity.timeIntervalSince(o.lastActivity))
                }
                if let match = bestMatch {
                    absorbedNativeIds.insert(match.id)
                    let shouldAdoptTokens = (o.contextIsEstimated || o.contextUsedTokens == 0) && match.contextUsedTokens > 0
                    let mergedUsed = shouldAdoptTokens ? match.contextUsedTokens : o.contextUsedTokens
                    let mergedModel: String = {
                        let lower = match.model.lowercased()
                        if !match.model.isEmpty && lower != "claude" && lower != "codex" && lower != "gemini" {
                            return match.model
                        }
                        return o.model
                    }()
                    let mergedEst = shouldAdoptTokens ? match.contextIsEstimated : o.contextIsEstimated
                    let inferredWin = ContextSummaryEngine.inferContextWindow(vendor: o.vendor, model: mergedModel, usedTokens: mergedUsed)
                    let mergedWin: Int = {
                        let base = shouldAdoptTokens ? match.contextWindowTokens : o.contextWindowTokens
                        if o.vendor == .antigravity && base == 512_000 && inferredWin == 1_000_000 { return 1_000_000 }
                        return base > 0 ? base : inferredWin
                    }()
                    let mergedPct = mergedWin > 0 ? Int((Double(mergedUsed) / Double(mergedWin) * 100.0).rounded()) : 0
                    let mergedLevel: String = {
                        if o.sentinelLevel == "drift" || match.sentinelLevel == "drift" { return "drift" }
                        guard mergedUsed > 0, mergedWin > 0 else { return "normal" }
                        if mergedPct >= thresholds.critical { return "danger" }
                        if mergedPct >= thresholds.warn { return "warn" }
                        return "normal"
                    }()
                    let mergedCompact = max(o.compactCount, match.compactCount)
                    let mergedRec: SentinelRecommendation? = {
                        guard mergedLevel == "warn" || mergedLevel == "danger" || mergedLevel == "drift" else { return nil }
                        if mergedLevel == "danger" || mergedLevel == "drift" || mergedCompact >= 2 {
                            return .switchSession
                        }
                        return .compact
                    }()
                    orcaSessions[idx] = AgentSessionItem(
                        id: o.id,
                        rawSessionId: o.rawSessionId,
                        vendor: o.vendor,
                        title: o.title,
                        cwd: o.cwd,
                        gitBranch: o.gitBranch ?? match.gitBranch,
                        sentinelLevel: mergedLevel,
                        sentinelRecommendation: mergedRec,
                        compactCount: mergedCompact,
                        model: mergedModel,
                        state: o.state,
                        currentTool: o.currentTool ?? match.currentTool,
                        contextUsedTokens: mergedUsed,
                        contextWindowTokens: mergedWin,
                        contextIsEstimated: mergedEst,
                        taskProgress: o.taskProgress ?? match.taskProgress,
                        recentTools: o.recentTools.isEmpty ? match.recentTools : o.recentTools,
                        latestReply: o.latestReply ?? match.latestReply,
                        finalTurnReply: o.finalTurnReply,
                        replyImagePaths: o.replyImagePaths.isEmpty ? match.replyImagePaths : o.replyImagePaths,
                        lastSummaryParagraph: o.lastSummaryParagraph ?? match.lastSummaryParagraph,
                        recentUserPrompt: o.recentUserPrompt ?? match.recentUserPrompt,
                        pendingQuestions: o.pendingQuestions,
                        pendingQuestionId: o.pendingQuestionId,
                        orcaSessionId: o.orcaSessionId,
                        orcaWorkspace: o.orcaWorkspace,
                        orcaRepo: o.orcaRepo,
                        orcaWorktreeId: o.orcaWorktreeId,
                        orcaIsBot: o.orcaIsBot,
                        orcaUnread: o.orcaUnread,
                        orcaNeedsYouTitle: o.orcaNeedsYouTitle,
                        orcaNeedsYouFingerprint: o.orcaNeedsYouFingerprint,
                        isExplicitBlockingWait: o.isExplicitBlockingWait,
                        orcaBotName: o.orcaBotName,
                        orcaIsBotHome: o.orcaIsBotHome,
                        orcaIsBotWorker: o.orcaIsBotWorker,
                        orcaTabLabel: o.orcaTabLabel,
                        activeSubagentHint: o.activeSubagentHint,
                        conciseSummaryLine: o.conciseSummaryLine ?? match.conciseSummaryLine,
                        lastErrorText: o.lastErrorText,
                        lastActivity: max(o.lastActivity, match.lastActivity),
                        statusDetail: o.statusDetail
                    )
                }
            }

            for n in nativeAll {
                if absorbedNativeIds.contains(n.id) { continue }
                // 仅跳过已被 Orca 托管的影子 Claude 会话（不无差别吞掉独立原生同目录会话）
                if n.orcaWorkspace == "__orca_native_shadow__" { continue }
                filteredNative.append(n)
            }
            sessions.append(contentsOf: orcaSessions)
            sessions.append(contentsOf: filteredNative)
        } else {
            // 若 Orca 正在运行但单次 CLI 超时为空，仍屏蔽 Orca 影子 Claude 会话，严防误降级发往老客户端
            for n in nativeAll {
                if orcaRunning && n.orcaWorkspace == "__orca_native_shadow__" { continue }
                filteredNative.append(n)
            }
            sessions.append(contentsOf: filteredNative)
        }

        sessions.sort { lhs, rhs in
            let lRank = sortRank(lhs)
            let rRank = sortRank(rhs)
            if lRank != rRank { return lRank < rRank }
            return lhs.lastActivity > rhs.lastActivity
        }

        // 按 session.id 去重（保留状态最活跃、时间最新的一条），防止同会话跨文件/跨日 rollout 产生重复 id 引发字典崩溃或列表异常
        var seenIds = Set<String>()
        sessions = sessions.filter { seenIds.insert($0.id).inserted }

        if sessions.count > 24 {
            // 为独立三端原生 App（独立 Claude / Codex / Antigravity）预留最多 6 个槽位，防止被 Orca 20+ Worktree 挤掉
            let nativePart = Array(sessions.filter { !$0.isOrcaSession }.prefix(6))
            let nativeIds = Set(nativePart.map(\.id))
            let orcaPart = Array(sessions.filter { !nativeIds.contains($0.id) }.prefix(max(0, 24 - nativePart.count)))
            sessions = (orcaPart + nativePart).sorted { lhs, rhs in
                let lRank = sortRank(lhs)
                let rRank = sortRank(rhs)
                if lRank != rRank { return lRank < rRank }
                return lhs.lastActivity > rhs.lastActivity
            }
        }

        let startOfToday = Calendar.current.startOfDay(for: Date())
        let todayTokens = sessions
            .filter { $0.lastActivity >= startOfToday }
            .reduce(0) { $0 + $1.contextUsedTokens }

        let activeNonBotWts = Set(orcaSessions.compactMap { $0.orcaIsBot ? nil : $0.orcaWorktreeId })
        let hasMultiTabNonBot = orcaRunning ? OrcaBridge.hasMultiTabNonBotWorktree(activeWorktreeIds: activeNonBotWts) : false

        return CollectedSnapshot(
            sessions: sessions,
            quotas: quotas,
            todayTotalTokens: todayTokens,
            hasMultiTabNonBotWorktree: hasMultiTabNonBot
        )
    }

    private static func sortRank(_ item: AgentSessionItem) -> Int {
        if item.orcaNeedsYouTitle != nil || item.state == .waitingApproval { return 0 }
        if item.lastErrorText != nil && !item.orcaIsBotWorker { return 0 }
        if item.state == .running { return 1 }
        // 仅非子工人且 24h 内未读才享高优先级，避免 108h 前旧未读子任务插队压过 5 分钟前的活跃会话
        if item.orcaUnread && !item.orcaIsBotWorker && Date().timeIntervalSince(item.lastActivity) < 24 * 3600 { return 2 }
        return 3
    }

    private static func stateRank(_ state: AgentRunState) -> Int {
        switch state {
        case .waitingApproval: return 0
        case .running: return 1
        case .completed: return 2
        case .recent: return 3
        case .idle: return 4
        }
    }

    /// 精确状态判定：
    /// - 正在阻塞等待用户回答选择题/确认（isWaitingUserInput == true）：立即返回 `.waitingApproval`（绝不误标为执行中或因超时掉回静默）
    /// - 已整轮收尾（isTurnFinished == true）：立刻退出运行态（绝不因刚写完文件被误算为“运行中”）
    /// - 明确在执行中（isTurnInFlight == true：刚发用户指令在思考、或工具调用尚未收尾）且 3 分钟内活跃：准确判定为 `.running`
    private static func resolveState(
        modDate: Date,
        isTurnInFlight: Bool = false,
        isTurnFinished: Bool = false,
        isWaitingUserInput: Bool = false,
        live: LiveHookActivity?
    ) -> (AgentRunState, String?, String?) {
        let now = Date()
        let age = now.timeIntervalSince(modDate)

        if isWaitingUserInput {
            return (.waitingApproval, nil, nil)
        }

        if let live, now.timeIntervalSince(live.timestamp) < 120 {
            if live.eventName == "PermissionRequest" {
                return (.waitingApproval, live.toolName, live.toolSummary)
            }
            if live.eventName == "Stop", now.timeIntervalSince(live.timestamp) < 90 {
                return (.completed, nil, "本轮任务已完成")
            }
            // 用户刚提交指令 / 模型刚启动调用：若时间晚于日志最后更新时间，0ms 立刻亮蓝灯
            if (live.eventName == "UserPromptSubmit" || live.eventName == "PreInvocation"),
               (!isTurnFinished || live.timestamp > modDate.addingTimeInterval(-1.0)),
               now.timeIntervalSince(live.timestamp) < 60 {
                return (.running, live.toolName, live.toolSummary ?? "思考中…")
            }
            if !isTurnFinished && live.eventName == "PreToolUse" {
                return (.running, live.toolName, live.toolSummary)
            }
            if !isTurnFinished && live.eventName == "PostToolUse", now.timeIntervalSince(live.timestamp) < 25 {
                return (.running, live.toolName, live.toolSummary)
            }
        }

        if isTurnFinished {
            if age < 60 { return (.completed, nil, nil) }
            if age < recentThreshold { return (.recent, nil, nil) }
            return (.idle, nil, nil)
        }
        if isTurnInFlight && age < 180 {
            return (.running, nil, nil)
        }
        if age < runningThreshold { return (.running, nil, nil) }
        if age < recentThreshold { return (.recent, nil, nil) }
        return (.idle, nil, nil)
    }

    /// 严格按 sessionId 精确匹配实时 Hook，禁止用 cwd/vendor 广播给多条历史会话导致“假 6 个运行中”
    private static func matchLive(
        vendor: AgentVendor,
        sessionId: String,
        cwd: String?,
        live: [String: LiveHookActivity],
        allowDefaultFallback: Bool = false
    ) -> LiveHookActivity? {
        let prefix = vendor.rawValue.lowercased()
        let exact = "\(prefix):\(sessionId)"
        if let hit = live[exact] { return hit }
        // 仅当 Hook 本身未上报 session_id（退化为 default）且当前会话是该厂商最新一条时，最多 1 对 1 匹配
        if allowDefaultFallback, let fallback = live["\(prefix):default"] {
            if let cwd, let fCwd = fallback.cwd, !fCwd.isEmpty, fCwd != cwd {
                return nil
            }
            return fallback
        }
        return nil
    }

    // MARK: - Orca 统一宿主（Bots + 项目 Worktree + Codex/Claude/AGY 多引擎主力通道）

    /// 按精确 orcaSessionId 即时构造单条焦点会话（供用户切到超出默认前 N 条的历史/Codex/Bot 会话时秒补全）
    static func buildSingleOrcaSession(orcaSessionId: String) -> AgentSessionItem? {
        let records = OrcaBridge.listAgents()
        guard let rec = records.first(where: { $0.orcaSessionId == orcaSessionId }) else { return nil }
        let needsYouMap = OrcaBridge.readBotNeedsYouMap()
        let botItemComments = OrcaBridge.readLatestBotItemComments()
        let domainHandles = OrcaBridge.readSessionDomainHandles()
        let tabLabels = OrcaBridge.readAllUnifiedTabLabels()
        return buildOrcaSessionItem(
            rec: rec,
            now: Date(),
            live: [:],
            needsYouMap: needsYouMap,
            botItemComments: botItemComments,
            domainHandles: domainHandles,
            tabLabels: tabLabels
        )
    }

    private static func collectOrca(
        live: [String: LiveHookActivity],
        isExpanded: Bool = false,
        forceFresh: Bool = false
    ) -> [AgentSessionItem] {
        // cacheTTL 严格小于 Timer 兜底周期（3.0s / 5.0s），杜绝 Timer 醒来命中旧缓存造成双倍延迟倒挂；
        // 当事件驱动（FSEvents / Hook / 用户操作）传入 forceFresh=true 时直接绕过缓存。
        let cacheTTL: TimeInterval = isExpanded ? 2.0 : 3.5

        // 并发拉取 `orca agent list` 与 `orca worktree ps`（将 105ms + 190ms 串行压至 ~190ms）
        final class OrcaFetchBox: @unchecked Sendable {
            var records: [OrcaBridge.OrcaAgentRecord] = []
        }
        let fetchBox = OrcaFetchBox()
        let fetchGroup = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)
        fetchGroup.enter()
        q.async {
            fetchBox.records = OrcaBridge.listAgents(force: forceFresh, cacheTTL: cacheTTL)
            fetchGroup.leave()
        }
        fetchGroup.enter()
        q.async {
            _ = OrcaBridge.activeWorktreeState(force: forceFresh, cacheTTL: cacheTTL)
            fetchGroup.leave()
        }
        fetchGroup.wait()

        let records = fetchBox.records
        guard !records.isEmpty else { return [] }

        let needsYouMap = OrcaBridge.readBotNeedsYouMap(force: forceFresh)
        let botItemComments = OrcaBridge.readLatestBotItemComments(force: forceFresh)
        let domainHandles = OrcaBridge.readSessionDomainHandles(force: forceFresh)
        let tabLabels = OrcaBridge.readAllUnifiedTabLabels(force: forceFresh)
        let liveFocus = OrcaBridge.readLiveFocusFromProfileDB()
        let showBotsAndUnread = AppSettings.currentOrcaShowBotsAndUnread()

        let now = Date()
        let sevenDays: TimeInterval = 7 * 86400

        func priorityTier(_ rec: OrcaBridge.OrcaAgentRecord) -> Int {
            let wtMeta = OrcaBridge.worktreeAgentMeta(for: rec.orcaSessionId)
            let lower = rec.state.lowercased()
            if needsYouMap[rec.orcaSessionId] != nil
                || lower == "waiting" || lower == "awaiting_approval" || lower == "needs_input" {
                return 0
            }
            if lower == "working" || lower == "running" {
                return 1
            }
            if wtMeta?.isUnread == true {
                return 2
            }
            if liveFocus?.activeOrcaSessionId == rec.orcaSessionId {
                return 3
            }
            return 4
        }

        // 豁免 12 小时硬截断的规则：
        // ① 运行中 / 等待交互 / Bot Needs You / Orca 未读 / 当前激活 Tab 永久豁免；
        // ② 非 Antigravity 引擎（Codex / Claude）7 天内豁免，彻底修复 Codex 100% 失踪；
        // ③ Bots 开启时 7 天内每个 Bot 至少保留最近活跃会话。
        var keptPerBot: [String: Int] = [:]
        var nonAgyKeptCount = 0
        let sortedAll = records.sorted { lhs, rhs in
            let lt = priorityTier(lhs)
            let rt = priorityTier(rhs)
            if lt != rt { return lt < rt }
            return lhs.updatedAt > rhs.updatedAt
        }

        var selectedRecords: [OrcaBridge.OrcaAgentRecord] = []
        for rec in sortedAll {
            let recEffectiveAt = max(rec.updatedAt, botItemComments[rec.orcaSessionId]?.createdAt ?? .distantPast)
            let age = now.timeIntervalSince(recEffectiveAt)
            let tier = priorityTier(rec)
            let isProtected = (tier <= 3)

            var include = false
            if isProtected {
                include = true
            } else if age < maxAgeSeconds {
                include = true
            } else if rec.vendor != .antigravity && age < sevenDays && nonAgyKeptCount < 4 {
                include = true
                nonAgyKeptCount += 1
            } else if showBotsAndUnread && rec.isBot && age < sevenDays {
                let botKey = OrcaBridge.worktreeAgentMeta(for: rec.orcaSessionId)?.botName ?? rec.workspace ?? rec.orcaSessionId
                let cnt = keptPerBot[botKey, default: 0]
                if cnt < 1 {
                    include = true
                    keptPerBot[botKey] = cnt + 1
                }
            }

            if include {
                selectedRecords.append(rec)
                if !isProtected && selectedRecords.count >= 20 { break }
            }
        }

        // 多条记录未命中 transcript 缓存时最多 4 路并发预热，消除多会话同时完工时的串行阻塞
        OrcaBridge.prefetchRecentTranscripts(for: selectedRecords, limit: 36)

        var results: [AgentSessionItem] = []
        for rec in selectedRecords {
            results.append(buildOrcaSessionItem(
                rec: rec,
                now: now,
                live: live,
                needsYouMap: needsYouMap,
                botItemComments: botItemComments,
                domainHandles: domainHandles,
                tabLabels: tabLabels
            ))
        }
        return results
    }

    private static func buildOrcaSessionItem(
        rec: OrcaBridge.OrcaAgentRecord,
        now: Date,
        live: [String: LiveHookActivity],
        needsYouMap: [String: OrcaBridge.BotNeedsYouInfo],
        botItemComments: [String: OrcaBridge.BotItemComment],
        domainHandles: [String: OrcaBridge.OrcaDomainHandle],
        tabLabels: [String: String]
    ) -> AgentSessionItem {
        let cwd = rec.resolvedCwd
        let wtMeta = OrcaBridge.worktreeAgentMeta(for: rec.orcaSessionId)
        let domainHandle = domainHandles[rec.orcaSessionId]
        let needsYouInfo = needsYouMap[rec.orcaSessionId]
        let needsYouTitle = needsYouInfo?.title
        let needsYouFingerprint = needsYouInfo?.fingerprint
        let botName = wtMeta?.botName ?? (rec.isBot ? rec.workspace : nil)
        let tabLabelForSession = tabLabels[rec.orcaSessionId]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTopic: String = {
            let genericNames: Set<String> = ["antigravity chat", "new chat", "claude", "codex"]
            if let topic = wtMeta?.topicTitle, !topic.isEmpty, !genericNames.contains(topic.lowercased()) {
                return topic
            }
            if let tl = tabLabelForSession, !tl.isEmpty, !genericNames.contains(tl.lowercased()) {
                return tl
            }
            return rec.title
        }()
        // 仅当会话自身标题或 unifiedTabs 实名就是 Home / 主聊天（或新建 Bot 尚未同步 topicTitle 且标题等于 Bot 名）时视作 Bot 主聊天
        let homeCandidates = [rawTopic, tabLabelForSession].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        let isExplicitHome = homeCandidates.contains { cand in
            cand.caseInsensitiveCompare("Home") == .orderedSame
                || cand.caseInsensitiveCompare("Home Chat") == .orderedSame
                || cand == "主聊天"
        }
        let isImplicitNewBotHome = (wtMeta?.topicTitle == nil && tabLabelForSession == nil
            && botName != nil && rawTopic == botName)
        let isBotHome = rec.isBot && (isExplicitHome || isImplicitNewBotHome)
        let displayTitle: String = {
            if isBotHome, let bn = botName, !bn.isEmpty {
                return "\(bn) · 主聊天"
            }
            return rawTopic
        }()

        let transcript = OrcaBridge.readRecentTranscript(
            orcaSessionId: rec.orcaSessionId,
            updatedAt: rec.updatedAt,
            recordState: rec.state,
            lastAssistantHint: rec.lastAssistantMessage,
            limit: 36
        )
        let botItemComment = botItemComments[rec.orcaSessionId]
        let preferBotItemReply: Bool = {
            guard let bc = botItemComment else { return false }
            if transcript?.endedWithProtocolSilent == true { return true }
            if transcript?.fullReply == nil { return true }
            return bc.createdAt >= rec.updatedAt.addingTimeInterval(-120)
        }()
        let rawReplyCandidate: String? = preferBotItemReply
            ? botItemComment?.text
            : (transcript?.fullReply ?? botItemComment?.text ?? rec.lastAssistantMessage)
        let effectiveLastActivity: Date = {
            if let bc = botItemComment, bc.createdAt > rec.updatedAt {
                return bc.createdAt
            }
            return rec.updatedAt
        }()
        let rawFullReply: String? = {
            guard let r = rawReplyCandidate?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else { return nil }
            let upper = r.uppercased()
            if upper == "NO_REPLY" || upper == "HEARTBEAT_OK" { return nil }
            return r
        }()
        let cleanedReply = rawFullReply.map { cleanReplyBlock($0) }

        // 精准匹配该 Orca 会话对应的实时 Hook（优先 nativeId / convId，再退回 orcaSessionId）
        let matchedLive: LiveHookActivity? = {
            if let nid = domainHandle?.nativeId, !nid.isEmpty,
               let hit = matchLive(vendor: rec.vendor, sessionId: nid, cwd: cwd, live: live) {
                return hit
            }
            return matchLive(vendor: rec.vendor, sessionId: rec.orcaSessionId, cwd: cwd, live: live)
        }()
        let liveAge = matchedLive.map { now.timeIntervalSince($0.timestamp) } ?? .infinity
        let liveIsFreshVsRecord = matchedLive.map { $0.timestamp > effectiveLastActivity.addingTimeInterval(-1.5) } ?? false
        let liveSignalsApproval = (matchedLive?.eventName == "PermissionRequest" && liveAge < 120)
        let liveSignalsRunning = liveIsFreshVsRecord && liveAge < 45 && (
            matchedLive?.eventName == "UserPromptSubmit"
            || matchedLive?.eventName == "PreInvocation"
            || matchedLive?.eventName == "PreToolUse"
            || (matchedLive?.eventName == "PostToolUse" && liveAge < 20)
        )
        let liveSignalsStop = (matchedLive?.eventName == "Stop" && liveAge < 45 && liveIsFreshVsRecord)

        let lowerState = rec.state.lowercased()
        let readState = (transcript?.readState ?? "").lowercased()
        let effectiveTool: String? = {
            if liveSignalsRunning, let t = matchedLive?.toolName, !t.isEmpty, t != "update_focus", t != "update_steps" {
                return t
            }
            if let liveT = wtMeta?.liveToolName, !liveT.isEmpty, liveT != "update_focus", liveT != "update_steps" {
                return liveT
            }
            return transcript?.lastTool
        }()
        let isWorking = !liveSignalsStop && (lowerState == "working" || lowerState == "running" || readState == "working" || liveSignalsRunning)
        let isExplicitBlockingWait = (liveSignalsApproval
            || lowerState == "waiting" || lowerState == "awaiting_approval" || lowerState == "needs_input"
            || effectiveTool == "AskUserQuestion" || effectiveTool == "ask_question")
        let isWaiting = (isExplicitBlockingWait || (!isWorking && needsYouTitle != nil))
        let isDone = !isWaiting && !isWorking && (lowerState == "done" || lowerState == "idle" || lowerState == "completed" || liveSignalsStop)
        let isUnread = (wtMeta?.isUnread == true)

        let age = now.timeIntervalSince(effectiveLastActivity)
        let state: AgentRunState = {
            if isWaiting { return .waitingApproval }
            if isWorking { return .running }
            if isDone {
                if age < 90 || isUnread { return .completed }
                if age < recentThreshold { return .recent }
                return .idle
            }
            return age < recentThreshold ? .recent : .idle
        }()

        // Orca Bot 产出 needs_you 待拍板时虽处于等待拍板态，但已产生完整终稿，必须保留 finalTurnReply 以便正常弹出完成/拍板通知！
        // 若最新一轮以 Orca `kind == "error"` 中断且无后续恢复回复，合成显式报错终稿以触发灵动岛异常告警
        let turnErrorText: String? = (!isWorking ? transcript?.lastErrorText : nil)
        let effectiveFullReply: String? = {
            if let err = turnErrorText, !err.isEmpty {
                return "⚠️ 执行报错：\(err)"
            }
            return rawFullReply
        }()
        let finalTurnReply: String? = ((isDone || turnErrorText != nil || (!isWorking && needsYouTitle != nil)) && effectiveFullReply != nil && !(effectiveFullReply!.isEmpty)) ? effectiveFullReply : nil

        // Orca 托管 Antigravity 优先按精确 nativeId 直读主会话 transcript_full.jsonl（已过滤子 Agent 并附带活跃子 Agent 提示）
        let agyMetrics: OrcaBridge.OrcaAgyMetrics? = (rec.vendor == .antigravity)
            ? OrcaBridge.readOrcaAntigravityMetrics(paneKey: rec.paneKey, preferredNativeId: domainHandle?.nativeId)
            : nil

        let modelName: String = {
            if let m = agyMetrics?.model, !m.isEmpty { return shortModelName(m) }
            if let m = domainHandle?.model, !m.isEmpty { return shortModelName(m) }
            switch rec.vendor {
            case .antigravity: return "Gemini"
            case .claude: return "Claude"
            case .codex: return "Codex"
            }
        }()

        let usedTokens = agyMetrics?.usedTokens ?? transcript?.estimatedTokens ?? 0
        let isEstimatedTokens: Bool = (agyMetrics == nil)
        let windowTokens = ContextSummaryEngine.inferContextWindow(vendor: rec.vendor, model: modelName, usedTokens: usedTokens)

        // 按用户设置页阈值（默认 65/82%）实时计算健康档位
        let th = AppSettings.currentThresholds()
        let pct = windowTokens > 0 ? Int((Double(usedTokens) / Double(windowTokens) * 100.0).rounded()) : 0
        let resolvedLevel: String = {
            guard usedTokens > 0, windowTokens > 0 else { return "normal" }
            if pct >= th.critical { return "danger" }
            if pct >= th.warn { return "warn" }
            return "normal"
        }()
        let resolvedCompactCount = agyMetrics?.compactCount ?? 0
        let resolvedRecommendation: SentinelRecommendation? = {
            guard resolvedLevel == "warn" || resolvedLevel == "danger" else { return nil }
            if resolvedLevel == "danger" || resolvedCompactCount >= 2 {
                return .switchSession
            }
            return .compact
        }()

        let recentPrompt: String? = {
            let candidates = [transcript?.lastUserPrompt, wtMeta?.livePrompt]
            for rawPrompt in candidates {
                guard let u = rawPrompt else { continue }
                let trimmed = u.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("──── From: ORCA:")
                    || trimmed.contains("From: ORCA:ITEMS")
                    || trimmed.hasPrefix("Your owner updated (item ") {
                    continue
                }
                let cleaned = cleanSnippet(trimmed)
                if !cleaned.isEmpty && cleaned != displayTitle && cleaned != rec.title {
                    return cleaned
                }
            }
            return nil
        }()

        let conciseConclusion: String? = {
            if let err = turnErrorText, !err.isEmpty {
                return "⚠️ 执行报错：\(cleanSnippet(err))"
            }
            if let ny = needsYouTitle, !ny.isEmpty {
                return "需你拍板：\(ny)"
            }
            if isWorking, let sub = agyMetrics?.activeSubagentHint, !sub.isEmpty {
                return "协作助手：\(sub)"
            }
            return rawFullReply.flatMap { ContextSummaryEngine.extractConciseOneLineSummary($0) }
        }()

        let detail: String = {
            if let err = turnErrorText, !err.isEmpty {
                return "Orca · 执行报错：\(cleanSnippet(err))"
            }
            if let ny = needsYouTitle, !ny.isEmpty {
                return "Orca Bot · 需你拍板：\(ny)"
            }
            if isWaiting {
                return "Orca · 等待你确认/拍板"
            }
            if isWorking {
                if let sub = agyMetrics?.activeSubagentHint, !sub.isEmpty {
                    return "Orca · 协作助手（\(sub)）执行中"
                }
                if let tool = effectiveTool, !tool.isEmpty {
                    return "Orca · \(tool) 执行中"
                }
                return "Orca · \(rec.badgeText) 执行中"
            }
            return "Orca · \(rec.badgeText)"
        }()

        let isBotWorker: Bool = {
            // 1) Orca 官方元数据：挂在某 Bot 名下但不是 Bot 主文件夹的子 Worktree（如 worker-a / fix-bug / task-sync）
            if wtMeta?.botName != nil && wtMeta?.isBotHome == false {
                return true
            }
            // 2) 确定性内部 Worker 标题与汇报标记（orchestrator 派发子任务 / 合入分支 worker）
            let t = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("Task:") || t.hasPrefix("Task：") || t.hasPrefix("合入 ") {
                return true
            }
            if let r = rawFullReply {
                let headTail = String(r.prefix(180)) + " " + String(r.suffix(220))
                let workerMarkers = ["worker_done", "向协调器汇报", "已向总控回传", "向协调者发送", "等待协调者", "STRUCTWORKER_"]
                if workerMarkers.contains(where: { headTail.contains($0) }) {
                    return true
                }
            }
            return false
        }()

        return AgentSessionItem(
            id: "orca:\(rec.orcaSessionId)",
            rawSessionId: rec.orcaSessionId,
            vendor: rec.vendor,
            title: displayTitle,
            cwd: cwd,
            gitBranch: rec.isBot ? nil : (rec.workspace ?? cwd.flatMap(readGitBranch)),
            sentinelLevel: resolvedLevel,
            sentinelRecommendation: resolvedRecommendation,
            compactCount: resolvedCompactCount,
            model: modelName,
            state: state,
            currentTool: (isWorking || (isWaiting && needsYouTitle == nil)) ? effectiveTool : nil,
            contextUsedTokens: usedTokens,
            contextWindowTokens: windowTokens,
            contextIsEstimated: isEstimatedTokens,
            taskProgress: nil,
            recentTools: transcript?.recentTools ?? [],
            latestReply: turnErrorText != nil ? effectiveFullReply : cleanedReply,
            finalTurnReply: finalTurnReply,
            replyImagePaths: extractLocalImagePaths(from: rawFullReply),
            lastSummaryParagraph: effectiveFullReply.map { ContextSummaryEngine.extractLastParagraphSummary($0) },
            recentUserPrompt: recentPrompt,
            orcaSessionId: rec.orcaSessionId,
            orcaWorkspace: rec.workspace,
            orcaRepo: rec.repo,
            orcaWorktreeId: rec.worktreeId,
            orcaIsBot: rec.isBot,
            orcaUnread: isUnread,
            orcaNeedsYouTitle: needsYouTitle,
            orcaNeedsYouFingerprint: needsYouFingerprint,
            isExplicitBlockingWait: isExplicitBlockingWait,
            orcaBotName: botName,
            orcaIsBotHome: isBotHome,
            orcaIsBotWorker: isBotWorker,
            orcaTabLabel: tabLabels[rec.orcaSessionId],
            activeSubagentHint: isWorking ? agyMetrics?.activeSubagentHint : nil,
            conciseSummaryLine: conciseConclusion,
            lastErrorText: turnErrorText,
            lastActivity: effectiveLastActivity,
            statusDetail: detail
        )
    }

    // MARK: - Claude Code

    private static func collectClaude(
        live: [String: LiveHookActivity],
        skipOrcaOwned: Bool = false
    ) -> [AgentSessionItem] {
        let root = home.appendingPathComponent(".claude/projects")
        // 放宽候选窗口至 40 个文件：后端脚本/测试密集调用 sdk-cli 时会短时间产生几十个无头日志，避免挤掉真实人工对话
        let files = recentFiles(under: root, suffix: ".jsonl", maxDepth: 2, limit: 40)
        var results: [AgentSessionItem] = []

        for (url, modDate) in files {
            if results.count >= 8 { break }
            let kind = classifyClaudeEntrypoint(url: url)
            // 过滤非人工交互的 Claude 无头 SDK/脚本调用（entrypoint == "sdk-cli"）与内部子链（isSidechain == true）
            if kind == .headlessOrSidechain { continue }
            if skipOrcaOwned && kind == .orcaManaged { continue }
            let isOrcaShadow = (kind == .orcaManaged)

            let sessionId = url.deletingPathExtension().lastPathComponent
            let tail = readTailLines(url: url, maxBytes: 85_000)
            var model = "claude"
            var cwd: String? = nil
            var usedTokens = 0
            var lastDetail = "等待下一轮指令"
            var lastUserPrompt: String?
            var rawLatestReply: String?
            var finalTurnRawReply: String?
            var seenInFlightTurn = false
            var seenPostAssistantEvent = false
            var isWaitingClaudeQuestion = false
            var hasPendingBackgroundClaude = false
            var lastTool: String?
            var lastStopReason: String?
            var taskProgress: AgentTaskProgress?
            var recentTools: [String] = []

            // 先顺向扫描一次本轮（自最近一次真实 user 输入起）是否有未收尾的后台任务/定时器
            for line in tail {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let msg = obj["message"] as? [String: Any] else { continue }
                let role = (msg["role"] as? String) ?? (obj["type"] as? String) ?? ""
                if role == "user" {
                    if let s = msg["content"] as? String {
                        if s.contains("<task-notification>") {
                            hasPendingBackgroundClaude = false
                        } else if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            hasPendingBackgroundClaude = false
                        }
                    } else if let blocks = msg["content"] as? [[String: Any]] {
                        let hasToolResult = blocks.contains { ($0["type"] as? String) == "tool_result" }
                        if !hasToolResult { hasPendingBackgroundClaude = false }
                    }
                } else if role == "assistant", let blocks = msg["content"] as? [[String: Any]] {
                    for b in blocks where (b["type"] as? String) == "tool_use" {
                        let name = (b["name"] as? String) ?? ""
                        let inp = (b["input"] as? [String: Any]) ?? [:]
                        if (inp["run_in_background"] as? Bool) == true
                            || name == "ScheduleWakeup" || name == "Monitor" || name == "CronCreate" {
                            hasPendingBackgroundClaude = true
                        }
                    }
                }
            }

            for line in tail.reversed() {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                if cwd == nil, let c = obj["cwd"] as? String, !c.isEmpty { cwd = c }

                if let msg = obj["message"] as? [String: Any] {
                    let role = (msg["role"] as? String) ?? (obj["type"] as? String) ?? ""
                    let isAssistant = (role == "assistant")
                    let stopReason = msg["stop_reason"] as? String
                    if let m = msg["model"] as? String, !m.isEmpty, model == "claude" { model = m }
                    if isAssistant && lastStopReason == nil, let sr = stopReason { lastStopReason = sr }
                    if usedTokens == 0, let usage = msg["usage"] as? [String: Any] {
                        let totalIn = ((usage["input_tokens"] as? Int) ?? 0)
                            + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
                            + ((usage["cache_read_input_tokens"] as? Int) ?? 0)
                        if totalIn > 0 { usedTokens = totalIn }
                    }
                    // 若最新消息是用户刚发的新指令或正在执行 tool_use，说明本轮尚未真正结束
                    if role == "user" {
                        seenPostAssistantEvent = true
                        if let contentStr = msg["content"] as? String {
                            let cleanUser = cleanSnippet(contentStr)
                            if !cleanUser.isEmpty {
                                if lastUserPrompt == nil { lastUserPrompt = cleanUser }
                                if finalTurnRawReply == nil { seenInFlightTurn = true }
                            }
                        } else if let blocks = msg["content"] as? [[String: Any]] {
                            let hasToolResult = blocks.contains { ($0["type"] as? String) == "tool_result" }
                            if !hasToolResult {
                                if lastUserPrompt == nil,
                                   let txt = blocks.compactMap({ ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }).first {
                                    let cleanUser = cleanSnippet(txt)
                                    if !cleanUser.isEmpty { lastUserPrompt = cleanUser }
                                }
                                if finalTurnRawReply == nil { seenInFlightTurn = true }
                            }
                        }
                    }
                    if isAssistant, let content = msg["content"] as? [[String: Any]] {
                        let hasToolUse = content.contains { ($0["type"] as? String) == "tool_use" }
                        let hasAskUserQuestion = content.contains {
                            ($0["type"] as? String) == "tool_use" && ($0["name"] as? String) == "AskUserQuestion"
                        }
                        if !seenPostAssistantEvent && finalTurnRawReply == nil && hasAskUserQuestion {
                            isWaitingClaudeQuestion = true
                        } else if finalTurnRawReply == nil && (hasToolUse || stopReason == "tool_use") {
                            seenInFlightTurn = true
                        }
                        seenPostAssistantEvent = true
                        var assistantTexts: [String] = []
                        for block in content.reversed() {
                            let bType = block["type"] as? String ?? ""
                            if bType == "tool_use", let name = block["name"] as? String {
                                if taskProgress == nil && name == "TodoWrite",
                                   let inp = block["input"] as? [String: Any],
                                   let todos = inp["todos"] as? [[String: Any]] {
                                    taskProgress = parseTodos(todos)
                                }
                                let sub = extractInputHint(block["input"] as? [String: Any])
                                let label = sub.isEmpty ? name : "\(name) · \(sub)"
                                if recentTools.count < 5 { recentTools.append(label) }
                                if lastTool == nil { lastTool = name }
                                if lastDetail == "等待下一轮指令" {
                                    lastDetail = sub.isEmpty ? "执行 \(name)" : "\(name): \(sub)"
                                }
                            } else if bType == "text", let text = block["text"] as? String {
                                let clean = cleanSnippet(text)
                                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty {
                                    assistantTexts.append(trimmed)
                                    if rawLatestReply == nil { rawLatestReply = trimmed }
                                }
                                if lastDetail == "等待下一轮指令", !clean.isEmpty {
                                    lastDetail = clean
                                }
                            }
                        }
                        if !seenInFlightTurn && !hasPendingBackgroundClaude && finalTurnRawReply == nil && !hasToolUse && stopReason == "end_turn" && !assistantTexts.isEmpty {
                            finalTurnRawReply = assistantTexts.reversed().joined(separator: "\n\n")
                        }
                    }
                }
            }

            // 仅当清单仍有进行中步骤且本轮回复明显是“等待后台/稍候继续”的极短过渡句时才抑制；实质性收尾总结一律正常弹出
            if let reply = finalTurnRawReply,
               let prog = taskProgress,
               prog.items.contains(where: { $0.status == .inProgress }),
               !isAskingUserDecision(reply),
               isBriefWaitTransition(reply) {
                finalTurnRawReply = nil
            }

            let finalUsed = usedTokens
            let finalWindow = inferClaudeContextWindow(model: model, usedTokens: finalUsed)
            let finalRawReply = finalTurnRawReply ?? rawLatestReply
            let finalReply = finalRawReply.map { cleanReplyBlock($0) }
            let title: String = cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? sessionId

            let matchedLive = matchLive(vendor: .claude, sessionId: sessionId, cwd: cwd, live: live)
            let (state, liveTool, liveDetail) = resolveState(
                modDate: modDate,
                isTurnInFlight: !isWaitingClaudeQuestion && ((seenInFlightTurn && finalTurnRawReply == nil) || hasPendingBackgroundClaude || lastStopReason == "tool_use"),
                isTurnFinished: finalTurnRawReply != nil,
                isWaitingUserInput: isWaitingClaudeQuestion,
                live: matchedLive
            )

            let finalDetail: String = {
                if let liveDetail, !liveDetail.isEmpty {
                    if let liveTool { return "\(liveTool): \(cleanSnippet(liveDetail))" }
                    return cleanSnippet(liveDetail)
                }
                return lastDetail
            }()

            let th = AppSettings.currentThresholds()
            let pct = finalWindow > 0 ? Int((Double(finalUsed) / Double(finalWindow) * 100.0).rounded()) : 0
            let lvl = finalUsed > 0 ? (pct >= th.critical ? "danger" : (pct >= th.warn ? "warn" : "normal")) : "normal"
            let rec: SentinelRecommendation? = lvl == "danger" ? .switchSession : (lvl == "warn" ? .compact : nil)

            results.append(AgentSessionItem(
                id: "claude:\(sessionId)",
                rawSessionId: sessionId,
                vendor: .claude,
                title: title,
                cwd: cwd,
                gitBranch: cwd.flatMap(readGitBranch),
                sentinelLevel: lvl,
                sentinelRecommendation: rec,
                compactCount: 0,
                model: shortModelName(model),
                state: state,
                currentTool: state == .running || state == .waitingApproval ? (liveTool ?? lastTool) : nil,
                contextUsedTokens: finalUsed,
                contextWindowTokens: finalWindow,
                contextIsEstimated: false,
                taskProgress: taskProgress,
                recentTools: recentTools.reversed(),
                latestReply: finalReply,
                finalTurnReply: finalTurnRawReply,
                replyImagePaths: extractLocalImagePaths(from: finalRawReply),
                lastSummaryParagraph: finalRawReply.map { ContextSummaryEngine.extractLastParagraphSummary($0) },
                recentUserPrompt: lastUserPrompt,
                orcaWorkspace: isOrcaShadow ? "__orca_native_shadow__" : nil,
                lastActivity: max(modDate, matchedLive?.timestamp ?? .distantPast),
                statusDetail: finalDetail
            ))
        }
        return results
    }

    private static func inferClaudeContextWindow(model: String, usedTokens: Int) -> Int {
        let lower = model.lowercased()
        if usedTokens > 200_000 || lower.contains("opus-5") || lower.contains("opus-4-6") || lower.contains("1m") {
            return 1_000_000
        }
        return 200_000
    }

    // MARK: - OpenAI Codex

    private static func collectCodex(
        live: [String: LiveHookActivity]
    ) -> ([AgentSessionItem], [VendorQuotaItem]) {
        let root = home.appendingPathComponent(".codex/sessions")
        // 放宽候选扫描上限到 45，避免后台批量 codex_exec 子任务挤掉真实人工对话
        let files = recentFiles(under: root, suffix: ".jsonl", maxDepth: 4, limit: 45)
        let threadMetaMap = loadCodexThreadMeta()
        var results: [AgentSessionItem] = []
        var latestQuota: VendorQuotaItem?

        for (url, modDate) in files {
            if results.count >= 8 { break }
            let fileStem = url.deletingPathExtension().lastPathComponent
            // Codex Desktop 的首行 session_meta 含完整系统指令（实测常达 22KB~45KB），必须用 64KB 头部读取防截断！
            let head = readHeadLines(url: url, maxBytes: 65_536)
            let tail = readTailLines(url: url, maxBytes: 96_000)

            var sessionId = extractUUIDSuffix(from: fileStem) ?? fileStem
            var cwd: String?
            var model = "codex"
            var usedTokens = 0
            var windowTokens = 200_000
            var lastDetail = "会话就绪"
            var lastUserPrompt: String?
            var latestReply: String?
            var finalTurnRawReply: String?
            var seenTaskComplete = false
            var seenInFlightCodex = false
            var lastTool: String?
            var taskProgress: AgentTaskProgress?
            var recentTools: [String] = []

            var isHeadlessExecWorker = false
            for line in head {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let payload = obj["payload"] as? [String: Any] else { continue }
                if let id = payload["id"] as? String, !id.isEmpty { sessionId = id }
                if let c = payload["cwd"] as? String, !c.isEmpty { cwd = c }
                if let m = payload["model"] as? String, !m.isEmpty { model = m }
                let src = (payload["source"] as? String)?.lowercased() ?? ""
                let orig = (payload["originator"] as? String)?.lowercased() ?? ""
                let isSubagentSource = (payload["source"] is [String: Any])
                if src == "exec" || orig == "codex_exec" || isSubagentSource {
                    isHeadlessExecWorker = true
                }
            }

            // 过滤后台一次性无头子任务（codex exec / guardian 子 Agent / Claude 派工 scratchpad），不污染交互会话列表与待回复红点
            if isHeadlessExecWorker || (cwd?.contains("/private/tmp/claude-") == true) || (cwd?.hasPrefix("/tmp/") == true) {
                continue
            }

            let dbMeta = threadMetaMap[sessionId]
            if cwd == nil, let dbCwd = dbMeta?.cwd, !dbCwd.isEmpty {
                cwd = dbCwd
            }

            for line in tail.reversed() {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                let topType = obj["type"] as? String ?? ""
                let payload = obj["payload"] as? [String: Any] ?? [:]

                if topType == "turn_context" {
                    if model == "codex", let m = payload["model"] as? String, !m.isEmpty { model = m }
                    if cwd == nil, let c = payload["cwd"] as? String, !c.isEmpty { cwd = c }
                }

                if taskProgress == nil,
                   let name = payload["name"] as? String, name == "update_plan",
                   let argsStr = payload["arguments"] as? String,
                   let argsData = argsStr.data(using: .utf8),
                   let argsObj = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any],
                   let plan = argsObj["plan"] as? [[String: Any]] {
                    taskProgress = parseCodexPlan(plan)
                }

                if let pType = payload["type"] as? String, pType == "token_count" {
                    if usedTokens == 0, let info = payload["info"] as? [String: Any] {
                        if let cw = info["model_context_window"] as? Int, cw > 0 { windowTokens = cw }
                        if let lastUsage = info["last_token_usage"] as? [String: Any],
                           let inp = lastUsage["input_tokens"] as? Int, inp > 0 {
                            usedTokens = inp
                        }
                    }
                    if latestQuota == nil,
                       let rl = payload["rate_limits"] as? [String: Any],
                       let primary = rl["primary"] as? [String: Any],
                       let item = makeCodexQuotaItem(bucket: primary, idSuffix: "primary", snapshotDate: modDate) {
                        latestQuota = item
                    }
                }

                let pType = payload["type"] as? String ?? ""
                if pType == "task_complete" {
                    seenTaskComplete = true
                } else if pType == "user_message", let msg = payload["message"] as? String {
                    let clean = cleanSnippet(msg)
                    if lastUserPrompt == nil && !clean.isEmpty { lastUserPrompt = clean }
                    if finalTurnRawReply == nil && !seenTaskComplete { seenInFlightCodex = true }
                } else if topType == "response_item", pType == "message" {
                    let phase = payload["phase"] as? String ?? ""
                    let role = payload["role"] as? String ?? ""
                    if role == "user" {
                        if lastUserPrompt == nil, let blocks = payload["content"] as? [[String: Any]] {
                            let texts = blocks.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                            if let first = texts.first {
                                let clean = cleanSnippet(first)
                                if !clean.isEmpty && !clean.hasPrefix("#") && !clean.hasPrefix("<") {
                                    lastUserPrompt = clean
                                }
                            }
                        }
                        if finalTurnRawReply == nil { seenInFlightCodex = true }
                    } else if role == "assistant", let blocks = payload["content"] as? [[String: Any]] {
                        let texts = blocks.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        if !texts.isEmpty {
                            let joined = texts.joined(separator: "\n\n")
                            if latestReply == nil { latestReply = joined }
                            if !seenInFlightCodex && finalTurnRawReply == nil && (phase == "final_answer" || seenTaskComplete) {
                                finalTurnRawReply = joined
                            }
                        }
                    }
                } else if pType == "agent_message", let msg = payload["message"] as? String {
                    let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        if latestReply == nil { latestReply = trimmed }
                        if !seenInFlightCodex && seenTaskComplete && finalTurnRawReply == nil {
                            finalTurnRawReply = trimmed
                        }
                    }
                    if lastDetail == "会话就绪" {
                        let clean = cleanSnippet(msg)
                        if !clean.isEmpty { lastDetail = clean }
                    }
                } else if pType == "function_call" || pType == "custom_tool_call" || pType == "local_shell_call" {
                    if finalTurnRawReply == nil && !seenTaskComplete { seenInFlightCodex = true }
                    if let name = payload["name"] as? String, !name.isEmpty {
                        if recentTools.count < 5 { recentTools.append(name) }
                        if lastTool == nil { lastTool = name }
                        if lastDetail == "会话就绪" { lastDetail = "执行 \(name)" }
                    }
                } else if let name = payload["name"] as? String, !name.isEmpty {
                    if recentTools.count < 5 { recentTools.append(name) }
                    if lastTool == nil { lastTool = name }
                    if lastDetail == "会话就绪" { lastDetail = "执行 \(name)" }
                }
            }

            let finalUsed = usedTokens
            let finalWindow = windowTokens
            let finalRawReply = finalTurnRawReply ?? latestReply
            let finalReply = finalRawReply.map { cleanReplyBlock($0) }
            // 优先采用 Codex Desktop (state_5.sqlite threads.name) 真实线程标题，与 ChatGPT.app 窗口标题/侧边栏 1:1 对应
            let title: String = {
                if let dbName = dbMeta?.name, !dbName.isEmpty { return dbName }
                return cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Codex"
            }()
            let matchedLive = matchLive(vendor: .codex, sessionId: sessionId, cwd: cwd, live: live)
            let (state, liveTool, liveDetail) = resolveState(
                modDate: modDate,
                isTurnInFlight: seenInFlightCodex && finalTurnRawReply == nil,
                isTurnFinished: finalTurnRawReply != nil || seenTaskComplete,
                live: matchedLive
            )

            let th = AppSettings.currentThresholds()
            let pct = finalWindow > 0 ? Int((Double(finalUsed) / Double(finalWindow) * 100.0).rounded()) : 0
            let lvl = finalUsed > 0 ? (pct >= th.critical ? "danger" : (pct >= th.warn ? "warn" : "normal")) : "normal"
            let rec: SentinelRecommendation? = lvl == "danger" ? .switchSession : (lvl == "warn" ? .compact : nil)

            results.append(AgentSessionItem(
                id: "codex:\(sessionId)",
                rawSessionId: sessionId,
                vendor: .codex,
                title: title,
                cwd: cwd,
                gitBranch: cwd.flatMap(readGitBranch),
                sentinelLevel: lvl,
                sentinelRecommendation: rec,
                compactCount: 0,
                model: shortModelName(model),
                state: state,
                currentTool: state == .running || state == .waitingApproval ? (liveTool ?? lastTool) : nil,
                contextUsedTokens: finalUsed,
                contextWindowTokens: finalWindow,
                contextIsEstimated: false,
                taskProgress: taskProgress,
                recentTools: recentTools.reversed(),
                latestReply: finalReply,
                finalTurnReply: finalTurnRawReply,
                replyImagePaths: extractLocalImagePaths(from: finalRawReply),
                lastSummaryParagraph: finalRawReply.map { ContextSummaryEngine.extractLastParagraphSummary($0) },
                recentUserPrompt: (lastUserPrompt != nil && lastUserPrompt != title) ? lastUserPrompt : nil,
                lastActivity: max(modDate, matchedLive?.timestamp ?? .distantPast),
                statusDetail: liveDetail.map { cleanSnippet($0) } ?? lastDetail
            ))
        }

        // 若近 12 小时内未打开过 Codex，仍从最近 7 天最新会话日志里提取真实 7 天配额，防止额度页丢失 Codex 卡片
        var codexQuotas: [VendorQuotaItem] = latestQuota.map { [$0] } ?? []
        if codexQuotas.isEmpty {
            codexQuotas = readLatestCodexQuotas(under: root)
        }

        return (results, codexQuotas)
    }

    /// 跨 7 天回溯读取最近一次 Codex `rate_limits`（支持 primary + secondary 双窗口，并自动识别已过重置点的旧周期快照）
    private static func readLatestCodexQuotas(under root: URL) -> [VendorQuotaItem] {
        let recent7d = recentFiles(under: root, suffix: ".jsonl", maxDepth: 4, limit: 3, maxAge: 7 * 86400)
        for (url, modDate) in recent7d {
            let tail = readTailLines(url: url, maxBytes: 120_000)
            for line in tail.reversed() {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let payload = obj["payload"] as? [String: Any],
                      (payload["type"] as? String) == "token_count",
                      let rl = payload["rate_limits"] as? [String: Any] else { continue }

                var items: [VendorQuotaItem] = []
                if let primary = rl["primary"] as? [String: Any],
                   let item = makeCodexQuotaItem(bucket: primary, idSuffix: "primary", snapshotDate: modDate) {
                    items.append(item)
                }
                if let secondary = rl["secondary"] as? [String: Any],
                   let item = makeCodexQuotaItem(bucket: secondary, idSuffix: "secondary", snapshotDate: modDate) {
                    items.append(item)
                }
                if !items.isEmpty { return items }
            }
        }
        return []
    }

    private static func makeCodexQuotaItem(bucket: [String: Any], idSuffix: String, snapshotDate: Date) -> VendorQuotaItem? {
        guard let pct = bucket["used_percent"] as? Double else { return nil }
        let winMins = (bucket["window_minutes"] as? Int) ?? 0
        let label = winMins >= 10000 ? NotchCopyNormalizer.sevenDayQuotaLabel : (winMins >= 240 ? "\(winMins / 60)小时额度" : "当前额度")
        let winSec: TimeInterval? = winMins > 0 ? TimeInterval(winMins * 60) : nil
        var resetDate: Date?
        if let ts = bucket["resets_at"] as? Double {
            resetDate = Date(timeIntervalSince1970: ts)
        } else if let ts = bucket["resets_at"] as? Int {
            resetDate = Date(timeIntervalSince1970: Double(ts))
        }

        if let resetDate, resetDate.timeIntervalSinceNow <= 0 {
            let sec = max(0, Int(Date().timeIntervalSince(snapshotDate)))
            let ageStr = sec < 3600 ? "\(max(1, sec / 60))分钟前" : (sec < 86400 ? "\(sec / 3600)小时前" : "\(sec / 86400)天前")
            let lastPct = Int(pct.rounded())
            return VendorQuotaItem(
                id: "codex-\(idSuffix)",
                vendor: .codex,
                label: label,
                usedPercent: 0,
                resetAt: resetDate,
                windowSeconds: winSec,
                valueOverrideText: "已重置（上次 \(lastPct)%）",
                footnoteText: "\(ageStr)快照 · 周期已重置，Codex 发任意消息后同步新周期",
                statusBadgeText: "已重置",
                isStaleReset: true
            )
        }

        return VendorQuotaItem(
            id: "codex-\(idSuffix)",
            vendor: .codex,
            label: label,
            usedPercent: pct,
            resetAt: resetDate,
            windowSeconds: winSec
        )
    }

    // MARK: - Google Antigravity

    private static func collectAntigravity(
        live: [String: LiveHookActivity]
    ) -> [AgentSessionItem] {
        let brainRoot = home.appendingPathComponent(".gemini/antigravity/brain")
        let fm = FileManager.default
        guard let convDirs = try? fm.contentsOfDirectory(
            at: brainRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var candidates: [(convId: String, logURL: URL, modDate: Date)] = []
        let now = Date()

        for dir in convDirs {
            let logURL = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard let attrs = try? fm.attributesOfItem(atPath: logURL.path),
                  let modDate = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modDate) < maxAgeSeconds else { continue }
            candidates.append((dir.lastPathComponent, logURL, modDate))
        }

        candidates.sort { $0.modDate > $1.modDate }
        var results: [AgentSessionItem] = []

        // 放宽候选窗口到 45，先过滤内部子 Agent 再保留前 8 条真实主会话
        for item in candidates.prefix(45) {
            // 1. 过滤 Antigravity 内部子 Agent（如 browser/research subagent，step=0 为 SYSTEM_MESSAGE，无 USER_EXPLICIT）
            let headInfo = readAntigravityHeadInfo(convId: item.convId, logURL: item.logURL)
            if headInfo.isSubagent { continue }
            if results.count >= 8 { break }

            let tail = readTailLines(url: item.logURL, maxBytes: 85_000)
            var stepIndex = 0
            var lastStatus = ""
            var lastUserText = ""
            var latestReply: String?
            var finalTurnRawReply: String?
            var replyMediaPaths: [String] = []
            var seenInFlightTurn = false
            var lastToolName: String?
            var taskProgress: AgentTaskProgress?
            var recentTools: [String] = []

            // 先顺向扫描 tail：精确追踪自最近一次 USER_INPUT 以来是否仍有未回执的后台任务 / schedule 定时器 / 子 Agent / 工作流
            var activeBgTaskIds = Set<String>()
            var hasPendingAsyncWakeup = false
            let asyncTools = Set(["schedule", "invoke_subagent", "run_workflow", "swarm"])

            for line in tail {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let rowType = (obj["type"] as? String) ?? ""
                let content = (obj["content"] as? String) ?? ""

                if rowType == "USER_INPUT" {
                    // 用户发起了全新一轮显式提问，清空旧轮次挂起标记，确保直接回答用户问题时能正常弹出
                    activeBgTaskIds.removeAll()
                    hasPendingAsyncWakeup = false
                } else if rowType == "PLANNER_RESPONSE" {
                    let calls = (obj["tool_calls"] as? [[String: Any]]) ?? []
                    for tc in calls {
                        let name = (tc["name"] as? String) ?? ""
                        if asyncTools.contains(name) {
                            hasPendingAsyncWakeup = true
                        }
                    }
                } else if rowType == "GENERIC" {
                    if content.contains("Tool is running as a background task") {
                        hasPendingAsyncWakeup = true
                        if let tid = extractBackgroundTaskId(from: content) {
                            activeBgTaskIds.insert(tid)
                        }
                    }
                } else if rowType == "SYSTEM_MESSAGE" {
                    if content.contains("finished") || content.contains("Timer") || content.contains("subagent")
                        || content.contains("[Message]") || content.contains("completed") {
                        if let tid = extractFinishedTaskId(from: content) {
                            activeBgTaskIds.remove(tid)
                        }
                        if activeBgTaskIds.isEmpty {
                            hasPendingAsyncWakeup = false
                        }
                    }
                }
            }

            // 若最后一条有效消息已经是无 tool_calls 且状态 DONE 的实质性收尾回复（非短过渡等待语），不因历史异步唤醒标记卡死不弹
            for line in tail.reversed() {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let rowType = (obj["type"] as? String) ?? ""
                if rowType == "PLANNER_RESPONSE" {
                    let calls = (obj["tool_calls"] as? [[String: Any]]) ?? []
                    let status = (obj["status"] as? String) ?? ""
                    let content = ((obj["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if calls.isEmpty && status == "DONE" && !content.isEmpty && !isBriefWaitTransition(content) && activeBgTaskIds.isEmpty {
                        hasPendingAsyncWakeup = false
                    }
                    break
                } else if rowType == "USER_INPUT" || rowType == "GENERIC" {
                    break
                }
            }

            var seenPostPlannerStep = false
            var pendingAskQuestions: [QuestionPromptItem] = []
            var pendingAskQuestionId: String? = nil

            for line in tail.reversed() {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let rowStepIdx = (obj["step_index"] as? Int) ?? 0
                if stepIndex == 0, rowStepIdx > 0 { stepIndex = rowStepIdx }
                let rowStatus = (obj["status"] as? String) ?? ""
                if lastStatus.isEmpty, !rowStatus.isEmpty { lastStatus = rowStatus }
                let rowType = obj["type"] as? String ?? ""

                if rowType == "GENERIC" {
                    seenPostPlannerStep = true
                }

                if rowType == "SYSTEM_MESSAGE" {
                    let sysContent = (obj["content"] as? String) ?? ""
                    let isRestartNotice = sysContent.contains("server restart") || sysContent.contains("MESSAGE_PRIORITY_LOW")
                    let isWakeup = !isRestartNotice && (
                        sysContent.contains("finished") || sysContent.contains("Task id")
                            || sysContent.contains("Timer") || sysContent.contains("subagent")
                            || sysContent.contains("MESSAGE_PRIORITY_HIGH")
                    )
                    if isWakeup {
                        // 后台任务/子代理/定时器刚回执唤醒模型，模型正思考下一步：绝不回溯把之前的过渡播报误弹成「已完成」
                        seenPostPlannerStep = true
                        if finalTurnRawReply == nil { seenInFlightTurn = true }
                    }
                }

                if rowType == "USER_INPUT" {
                    seenPostPlannerStep = true
                    if finalTurnRawReply == nil { seenInFlightTurn = true }
                    if lastUserText.isEmpty, let content = obj["content"] as? String {
                        lastUserText = cleanSnippet(content)
                    }
                }

                let calls = (obj["tool_calls"] as? [[String: Any]]) ?? []
                if rowType == "PLANNER_RESPONSE" {
                    let askCall = calls.first(where: { ($0["name"] as? String) == "ask_question" })
                    if !seenPostPlannerStep && finalTurnRawReply == nil, let askCall {
                        // Antigravity 正在通过 ask_question 等待用户交互选择，绝不误判为执行中！
                        var parsed = parseAntigravityAskQuestions(toolCall: askCall, stepIndex: rowStepIdx)
                        if parsed.isEmpty && rowStepIdx > 0 {
                            let fullLog = item.logURL.deletingLastPathComponent().appendingPathComponent("transcript_full.jsonl")
                            if let fullObj = readAntigravityStepObject(fullLogURL: fullLog, stepIndex: rowStepIdx),
                               let fullCalls = fullObj["tool_calls"] as? [[String: Any]],
                               let fullAsk = fullCalls.first(where: { ($0["name"] as? String) == "ask_question" }) {
                                parsed = parseAntigravityAskQuestions(toolCall: fullAsk, stepIndex: rowStepIdx)
                            }
                        }
                        if !parsed.isEmpty {
                            pendingAskQuestions = parsed
                            pendingAskQuestionId = "agy-ask:\(item.convId):\(rowStepIdx)"
                        } else {
                            // 即使参数极端异常无法解析具体选项，也标记为待交互等待用户，不误报“ask_question 执行中”
                            pendingAskQuestions = [
                                QuestionPromptItem(
                                    id: "agy-q-\(rowStepIdx)-0",
                                    header: "待确认",
                                    questionText: "Antigravity 正在窗口中等待你回答问题",
                                    options: [],
                                    multiSelect: false
                                )
                            ]
                            pendingAskQuestionId = "agy-ask:\(item.convId):\(rowStepIdx)"
                        }
                    } else if !calls.isEmpty || rowStatus == "RUNNING" || rowStatus == "IN_PROGRESS" {
                        // 带工具调用的中间步骤（例如 update_steps / run_command）绝对不算整轮完成
                        if finalTurnRawReply == nil { seenInFlightTurn = true }
                    } else if !seenInFlightTurn && !hasPendingAsyncWakeup && finalTurnRawReply == nil && rowStatus == "DONE" {
                        var rawText = (obj["content"] as? String) ?? ""
                        let truncated = (obj["truncated_fields"] as? [String]) ?? []
                        if truncated.contains("content"), let idx = obj["step_index"] as? Int {
                            let fullLog = item.logURL.deletingLastPathComponent().appendingPathComponent("transcript_full.jsonl")
                            if let full = readAntigravityStepContent(fullLogURL: fullLog, stepIndex: idx) {
                                rawText = full
                            }
                        }
                        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            finalTurnRawReply = trimmed
                        }
                        if let media = obj["media"] as? [[String: Any]] {
                            for m in media {
                                if let uri = m["uri"] as? String, !uri.isEmpty {
                                    replyMediaPaths.append(uri)
                                }
                            }
                        }
                    }

                    seenPostPlannerStep = true
                    if latestReply == nil, let content = obj["content"] as? String {
                        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { latestReply = trimmed }
                    }
                }

                if !calls.isEmpty {
                    for tc in calls.reversed() {
                        let name = (tc["name"] as? String) ?? ""
                        if !name.isEmpty && name != "update_focus" && name != "update_steps" {
                            if recentTools.count < 5 { recentTools.append(name) }
                            if lastToolName == nil { lastToolName = name }
                        }
                        if taskProgress == nil && name == "update_steps",
                           let args = (tc["arguments"] as? [String: Any]) ?? (tc["args"] as? [String: Any]),
                           let steps = args["steps"] as? [[String: Any]] {
                            taskProgress = parseAgySteps(steps)
                        }
                    }
                }
            }

            let isWaitingAskQuestion = (pendingAskQuestionId != nil)

            // 仅当清单仍有进行中步骤且当前回复明显是极短过渡等待语时才抑制；实质性收尾报告一律正常判定完成弹出
            if let reply = finalTurnRawReply,
               let prog = taskProgress,
               prog.items.contains(where: { $0.status == .inProgress }),
               !isAskingUserDecision(reply),
               isBriefWaitTransition(reply) {
                finalTurnRawReply = nil
            }

            let usedTokens = min(420_000, stepIndex * 900)
            let agModel = "Antigravity"
            let windowTokens = ContextSummaryEngine.inferContextWindow(vendor: .antigravity, model: agModel, usedTokens: usedTokens)
            let isEstimated = true
            let finalRawReply = finalTurnRawReply ?? latestReply
            let finalReply = finalRawReply.map { cleanReplyBlock($0) }
            let title: String = {
                if !headInfo.firstUserTitle.isEmpty {
                    return headInfo.firstUserTitle
                }
                return "AGY-\(item.convId.prefix(6))"
            }()
            let recentPrompt: String? = {
                guard !lastUserText.isEmpty, lastUserText != title else { return nil }
                return lastUserText
            }()

            let matchedLive = matchLive(vendor: .antigravity, sessionId: item.convId, cwd: nil, live: live)
            let running = !isWaitingAskQuestion && (
                (seenInFlightTurn && finalTurnRawReply == nil)
                    || hasPendingAsyncWakeup
                    || lastStatus == "RUNNING" || lastStatus == "IN_PROGRESS"
            )
            let (state, liveTool, liveDetail) = resolveState(
                modDate: item.modDate,
                isTurnInFlight: running,
                isTurnFinished: finalTurnRawReply != nil,
                isWaitingUserInput: isWaitingAskQuestion,
                live: matchedLive
            )

            let detail: String = {
                if isWaitingAskQuestion {
                    let qCount = pendingAskQuestions.count
                    if let qText = pendingAskQuestions.first?.questionText, !qText.isEmpty {
                        return qCount > 1 ? "等你回答（\(qCount)题）· \(qText)" : "等你回答 · \(qText)"
                    }
                    return "等你回答（共 \(qCount) 题）"
                }
                if let liveDetail, !liveDetail.isEmpty {
                    if let liveTool { return "\(liveTool): \(cleanSnippet(liveDetail))" }
                    return cleanSnippet(liveDetail)
                }
                if let lastToolName { return "第 \(stepIndex) 步 · \(lastToolName)" }
                return "第 \(stepIndex) 步"
            }()

            let displayTool: String? = {
                if isWaitingAskQuestion {
                    return pendingAskQuestions.count > 1 ? "等你回答(\(pendingAskQuestions.count)题)" : "等你回答"
                }
                return state == .running ? (liveTool ?? lastToolName) : nil
            }()

            let th = AppSettings.currentThresholds()
            let pct = windowTokens > 0 ? Int((Double(usedTokens) / Double(windowTokens) * 100.0).rounded()) : 0
            let lvl = usedTokens > 0 ? (pct >= th.critical ? "danger" : (pct >= th.warn ? "warn" : "normal")) : "normal"
            let rec: SentinelRecommendation? = lvl == "danger" ? .switchSession : (lvl == "warn" ? .compact : nil)

            results.append(AgentSessionItem(
                id: "agy:\(item.convId)",
                rawSessionId: item.convId,
                vendor: .antigravity,
                title: title,
                cwd: nil,
                gitBranch: nil,
                sentinelLevel: lvl,
                sentinelRecommendation: rec,
                compactCount: 0,
                model: agModel,
                state: state,
                currentTool: displayTool,
                contextUsedTokens: usedTokens,
                contextWindowTokens: windowTokens,
                contextIsEstimated: isEstimated,
                taskProgress: taskProgress,
                recentTools: recentTools.reversed(),
                latestReply: finalReply,
                finalTurnReply: finalTurnRawReply,
                replyImagePaths: extractLocalImagePaths(from: finalRawReply, extraMedia: replyMediaPaths),
                lastSummaryParagraph: finalRawReply.map { ContextSummaryEngine.extractLastParagraphSummary($0) },
                recentUserPrompt: recentPrompt,
                pendingQuestions: pendingAskQuestions,
                pendingQuestionId: pendingAskQuestionId,
                conciseSummaryLine: finalRawReply.flatMap { ContextSummaryEngine.extractConciseOneLineSummary($0) },
                lastActivity: max(item.modDate, matchedLive?.timestamp ?? .distantPast),
                statusDetail: detail
            ))
        }

        return results
    }

    private static func readGitBranch(for cwd: String) -> String? {
        let fm = FileManager.default
        var current = URL(fileURLWithPath: cwd)
        for _ in 0..<5 {
            let headURL = current.appendingPathComponent(".git/HEAD")
            if fm.fileExists(atPath: headURL.path),
               let content = try? String(contentsOf: headURL, encoding: .utf8) {
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("ref: refs/heads/") {
                    return String(trimmed.dropFirst("ref: refs/heads/".count))
                }
                if trimmed.count >= 7 { return String(trimmed.prefix(7)) }
                return nil
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    private static func parseTodos(_ raw: [[String: Any]]) -> AgentTaskProgress? {
        let steps: [AgentTaskStep] = raw.enumerated().compactMap { idx, item in
            let title = (item["activeForm"] as? String) ?? (item["content"] as? String) ?? (item["title"] as? String) ?? ""
            guard !title.isEmpty else { return nil }
            return AgentTaskStep(id: "t-\(idx)", title: cleanSnippet(title), status: parseStepStatus(item["status"] as? String))
        }
        return steps.isEmpty ? nil : AgentTaskProgress(items: steps)
    }

    private static func parseCodexPlan(_ raw: [[String: Any]]) -> AgentTaskProgress? {
        let steps: [AgentTaskStep] = raw.enumerated().compactMap { idx, item in
            guard let title = item["step"] as? String, !title.isEmpty else { return nil }
            return AgentTaskStep(id: "p-\(idx)", title: cleanSnippet(title), status: parseStepStatus(item["status"] as? String))
        }
        return steps.isEmpty ? nil : AgentTaskProgress(items: steps)
    }

    private static func parseAgySteps(_ raw: [[String: Any]]) -> AgentTaskProgress? {
        let steps: [AgentTaskStep] = raw.enumerated().compactMap { idx, item in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            return AgentTaskStep(id: "a-\(idx)", title: cleanSnippet(title), status: parseStepStatus(item["status"] as? String))
        }
        return steps.isEmpty ? nil : AgentTaskProgress(items: steps)
    }

    private static func parseStepStatus(_ raw: String?) -> AgentTaskStep.StepStatus {
        switch (raw ?? "").lowercased() {
        case "completed", "done", "finished": return .completed
        case "in_progress", "inprogress", "running", "active": return .inProgress
        default: return .pending
        }
    }

    private static func extractInputHint(_ input: [String: Any]?) -> String {
        guard let input else { return "" }
        if let cmd = input["command"] as? String, !cmd.isEmpty { return cleanSnippet(cmd) }
        if let p = (input["file_path"] as? String) ?? (input["path"] as? String), !p.isEmpty {
            return URL(fileURLWithPath: p).lastPathComponent
        }
        if let q = input["pattern"] as? String, !q.isEmpty { return cleanSnippet(q) }
        return ""
    }

    private static func recentFiles(under root: URL, suffix: String, maxDepth: Int, limit: Int, maxAge: TimeInterval = maxAgeSeconds) -> [(URL, Date)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let now = Date()
        var found: [(URL, Date)] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth,
                  let entries = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                  ) else { return }

            for url in entries {
                guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]) else { continue }
                if vals.isDirectory == true {
                    walk(url, depth: depth + 1)
                } else if url.lastPathComponent.hasSuffix(suffix),
                          let modDate = vals.contentModificationDate,
                          now.timeIntervalSince(modDate) < maxAge {
                    found.append((url, modDate))
                }
            }
        }

        walk(root, depth: 0)
        found.sort { $0.1 > $1.1 }
        return Array(found.prefix(limit))
    }

    private struct CodexThreadMeta {
        let name: String?
        let cwd: String?
    }

    /// 只读查询 `~/.codex/state_5.sqlite` 的 `threads` 表（< 1ms），获取 Codex Desktop 线程真实标题与目录
    private static func loadCodexThreadMeta() -> [String: CodexThreadMeta] {
        let dbPath = home.appendingPathComponent(".codex/state_5.sqlite").path
        guard FileManager.default.fileExists(atPath: dbPath) else { return [:] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return [:]
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)

        var stmt: OpaquePointer?
        let sql = "SELECT id, name, cwd FROM threads ORDER BY updated_at DESC LIMIT 200"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }

        var map: [String: CodexThreadMeta] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(stmt, 0) else { continue }
            let id = String(cString: idPtr)
            let name = sqlite3_column_text(stmt, 1).map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
            let cwd = sqlite3_column_text(stmt, 2).map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
            map[id] = CodexThreadMeta(
                name: (name?.isEmpty == false) ? name : nil,
                cwd: (cwd?.isEmpty == false) ? cwd : nil
            )
        }
        return map
    }

    /// 查询指定 Codex 会话在桌面端侧边栏/窗口栏显示的真实标题
    static func codexThreadTitle(sessionId: String) -> String? {
        guard !sessionId.isEmpty else { return nil }
        return loadCodexThreadMeta()[sessionId]?.name
    }

    /// 根据 Codex / ChatGPT 桌面端窗口标题反查精确线程 UUID（供前台焦点与防错发核验使用）
    static func codexThreadId(matchingTitle title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "codex", trimmed.lowercased() != "chatgpt" else { return nil }
        let meta = loadCodexThreadMeta()
        if let exact = meta.first(where: { $0.value.name == trimmed }) {
            return exact.key
        }
        let lower = trimmed.lowercased()
        if let fuzzy = meta.first(where: {
            guard let n = $0.value.name?.lowercased(), n.count >= 3 else { return false }
            return lower.contains(n) || n.contains(lower)
        }) {
            return fuzzy.key
        }
        return nil
    }

    /// 从 `rollout-YYYY-MM-DDTHH-MM-SS-<UUID>` 文件名尾段提取纯 UUID，防止首行超大截断时退化成整串 rollout 文件名
    private static func extractUUIDSuffix(from fileStem: String) -> String? {
        guard let re = try? NSRegularExpression(
            pattern: #"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})$"#
        ),
              let m = re.firstMatch(in: fileStem, range: NSRange(fileStem.startIndex..., in: fileStem)),
              let r = Range(m.range(at: 1), in: fileStem) else {
            return nil
        }
        return String(fileStem[r])
    }

    /// 返回 Antigravity 某会话的首条原始提问标题（供侧边栏匹配，防止摘要改名后找不到侧边栏原链接）
    static func antigravityFirstPromptTitle(convId: String) -> String? {
        agHeadLock.lock()
        let hit = agHeadCache[convId]?.firstUserTitle
        agHeadLock.unlock()
        if let hit, !hit.isEmpty { return hit }
        let logURL = home
            .appendingPathComponent(".gemini/antigravity/brain")
            .appendingPathComponent(convId)
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")
        guard FileManager.default.fileExists(atPath: logURL.path) else { return nil }
        let info = readAntigravityHeadInfo(convId: convId, logURL: logURL)
        return info.firstUserTitle.isEmpty ? nil : info.firstUserTitle
    }

    /// 读取并缓存 Antigravity transcript.jsonl 首步信息：判断是否为内部子 Agent + 提取固定首条提问作为会话标题
    private static func readAntigravityHeadInfo(convId: String, logURL: URL) -> (isSubagent: Bool, firstUserTitle: String) {
        agHeadLock.lock()
        if let cached = agHeadCache[convId] {
            agHeadLock.unlock()
            return cached
        }
        agHeadLock.unlock()

        let headLines = readHeadLines(url: logURL, maxBytes: 65_536)
        var isSubagent = false
        var firstTitle = ""
        for (idx, line) in headLines.prefix(6).enumerated() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let rowType = (obj["type"] as? String) ?? ""
            let source = (obj["source"] as? String) ?? ""
            if idx == 0 && (source == "SYSTEM" || rowType == "SYSTEM_MESSAGE") {
                isSubagent = true
                break
            }
            if rowType == "USER_INPUT", let content = obj["content"] as? String {
                let clean = cleanSnippet(content)
                if !clean.isEmpty {
                    firstTitle = clean
                    break
                }
            }
        }

        let res = (isSubagent, firstTitle)
        // 新会话刚创建瞬间若 transcript 尚未落盘首条 USER_INPUT，绝不把空标题写进缓存，下一轮扫描会自动补全真实标题
        if isSubagent || !firstTitle.isEmpty {
            agHeadLock.lock()
            agHeadCache[convId] = res
            agHeadLock.unlock()
        }
        return res
    }

    /// 判断一轮终稿是否明确在向用户提问或等待拍板（排除内部 Worker 汇报与「收到，随时告诉我」等客套收尾；带 O(1) 记忆化缓存）
    static func needsUserReplyDecision(_ text: String) -> Bool {
        let cacheKey = "\(text.count):\(text.prefix(48))|\(text.suffix(48))"
        decisionCacheLock.lock()
        if let hit = decisionCache[cacheKey] {
            decisionCacheLock.unlock()
            return hit
        }
        decisionCacheLock.unlock()

        let result = computeNeedsUserReplyDecision(text)
        decisionCacheLock.lock()
        if decisionCache.count > 160 {
            decisionCache.removeAll(keepingCapacity: true)
        }
        decisionCache[cacheKey] = result
        decisionCacheLock.unlock()
        return result
    }

    private static func computeNeedsUserReplyDecision(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // 1) 内部子工人向总控/协调器的汇报绝不算“等你回复”
        let headTail = String(trimmed.prefix(180)) + " " + String(trimmed.suffix(220))
        let workerMarkers = ["worker_done", "向协调器汇报", "已向总控回传", "向协调者发送", "等待协调者", "STRUCTWORKER_"]
        if workerMarkers.contains(where: { headTail.contains($0) }) {
            return false
        }

        // 2) 极短礼貌确认（如「收到，需要记账时随时告诉我。」）直接判定为纯知会
        if trimmed.count < 48 && !trimmed.contains("？") && !trimmed.contains("?") {
            let politeStarts = ["收到", "好的", "明白", "已收到", "了解", "ok"]
            if politeStarts.contains(where: { trimmed.lowercased().hasPrefix($0) }) {
                return false
            }
        }

        // 3) 聚焦最后 520 字（真正决定性的收尾提问/待你选择/唯一动作段），安全剥离 URL / 单行短行内代码 / 括号注脚 / Markdown 加粗 / 客套收尾
        //    注意：行内代码正则严格限制单行且 <=64 字（`[^`\n]{1,64}`），彻底杜绝 suffix 恰好切在反引号中间时反吞整段中文正文！
        var tail = String(trimmed.suffix(520))
        if let urlRe = try? NSRegularExpression(pattern: #"https?://\S+|file://\S+|`[^`\n]{1,64}`|\*\([^)\n]{1,120}\)\*|（详见[^）\n]{1,100}）|\(详见[^)\n]{1,100}\)"#) {
            tail = urlRe.stringByReplacingMatches(in: tail, range: NSRange(location: 0, length: (tail as NSString).length), withTemplate: " ")
        }
        tail = tail.replacingOccurrences(of: "**", with: "")
        for c in ContextSummaryEngine.politeClosingPhrases {
            tail = tail.replacingOccurrences(of: c, with: " ", options: .caseInsensitive)
        }

        let lower = tail.lowercased()
        // 严格只匹配真实疑问句与明确面向用户的二选一/标准「待你选择」收尾/回复指令/索要回执或截图请求
        let strongMarkers = [
            "？", "?", "请你拍板", "需要你拍板", "等你拍板", "待你拍板", "拍板下一步", "请拍板", "你拍板", "条目拍板", "由你拍板",
            "请确认", "请你确认", "等你确认", "待你确认",
            "请选择", "请你选择", "待你选择", "需要你选择", "选择下一步", "选定下面", "选定以下", "回复序号", "请选", "点选",
            "请回复", "等你回复", "请直接回复", "直接回复",
            "回复我", "回复你的", "回复「", "回「", "回我", "落盘指令",
            "请告知", "告诉我", "发给我", "发我", "贴回来", "贴给我", "发回来", "回传给我", "粘贴给我", "粘给我", "回执贴",
            "截图给我", "截个图给我", "发截图", "截张图",
            "你对一下", "给个关键词", "叫我开工", "等你决定", "等你选", "等你指令",
            "检验题", "思考题", "练习题", "试着写", "请写出", "用自己的话",
            "是否需要", "是否同意", "要不要", "需要你决定", "选哪", "你倾向",
            "同意吗", "可以吗", "行吗", "勾选意见", "请指示", "怎么处理", "如何处理",
            "please confirm", "would you like", "should i", "which option", "reply to confirm"
        ]
        if strongMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        // 上下文感知识别 `🧭 当前唯一动作`：明确交给用户操作的动作返回 true，明确「等我几分钟/无需操作」的等待态返回 false
        if lower.contains("当前唯一动作") {
            let waitBotPhrases = ["等我几分钟", "等我处理", "等我补齐", "等我跑完", "无需操作", "不用操作", "无需你", "不用你", "静候", "稍等我", "你先忙"]
            let isWaitingForBot = waitBotPhrases.contains { lower.contains($0) }
            let userActionCues = ["拍板", "点选", "打开", "听一下", "看一下", "核对", "验看", "确认", "选择", "回复", "贴回", "贴给", "试一下", "运行", "执行", "检查", "勾选", "填写"]
            if !isWaitingForBot && userActionCues.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func isAskingUserDecision(_ text: String) -> Bool {
        needsUserReplyDecision(text)
    }

    private enum ClaudeEntryKind {
        case interactive
        case orcaManaged
        case headlessOrSidechain
    }

    /// 快速识别 Claude 会话入口类型：区分真实人工交互（claude-desktop/cli）、Orca 宿主托管（orca）、以及程序化无头调用（sdk-cli）/子链
    private static func classifyClaudeEntrypoint(url: URL) -> ClaudeEntryKind {
        let headLines = readHeadLines(url: url, maxBytes: 16_384)
        for line in headLines.prefix(12) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if (obj["isSidechain"] as? Bool) == true {
                return .headlessOrSidechain
            }
            if let ep = obj["entrypoint"] as? String {
                let lower = ep.lowercased()
                if lower == "sdk-cli" || lower == "sdk" || lower == "headless" {
                    return .headlessOrSidechain
                }
                if lower == "orca" {
                    return .orcaManaged
                }
                if lower == "claude-desktop" || lower == "cli" {
                    return .interactive
                }
            }
        }
        return .interactive
    }

    private static func isBriefWaitTransition(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < 95 else { return false }
        let markers = ["正在编译", "正在构建", "正在部署", "正在运行", "正在执行", "正在完成", "正在测试", "正在验证", "等待打包", "等待构建", "等待完成", "随后立刻", "随后会", "稍候", "稍后", "后台运行中", "完成后会"]
        return markers.contains { trimmed.contains($0) }
    }

    private static func extractBackgroundTaskId(from content: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"task id:\s*([A-Za-z0-9_\-\/]+)"#),
              let m = re.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)),
              m.numberOfRanges > 1 else { return nil }
        return (content as NSString).substring(with: m.range(at: 1))
    }

    private static func extractFinishedTaskId(from content: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"Task id\s+\"([A-Za-z0-9_\-\/]+)\""#),
              let m = re.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)),
              m.numberOfRanges > 1 else { return nil }
        return (content as NSString).substring(with: m.range(at: 1))
    }

    /// 从回复文本与日志 media 中提取真实存在的本机图片路径（支持 Markdown 图片、file:// 链接与绝对路径）
    private static func extractLocalImagePaths(from raw: String?, extraMedia: [String] = []) -> [String] {
        let fm = FileManager.default
        let exts = Set(["png", "jpg", "jpeg", "webp", "gif"])
        var candidates: [String] = []
        candidates.append(contentsOf: extraMedia)

        if let raw, !raw.isEmpty {
            let pattern = #"(?:file://)?(/[A-Za-z0-9._\-\/\u{4E00}-\u{9FFF} %]+?\.(?:png|jpg|jpeg|webp|gif))"#
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let ns = raw as NSString
                let matches = re.matches(in: raw, range: NSRange(location: 0, length: ns.length))
                for m in matches {
                    if m.numberOfRanges > 1 {
                        candidates.append(ns.substring(with: m.range(at: 1)))
                    }
                }
            }
        }

        var result: [String] = []
        var seen = Set<String>()
        for c in candidates {
            var p = c.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.hasPrefix("file://") {
                p = URL(string: p)?.path ?? String(p.dropFirst(7))
            } else if p.contains("%") {
                p = p.removingPercentEncoding ?? p
            }
            let ext = URL(fileURLWithPath: p).pathExtension.lowercased()
            guard exts.contains(ext), !seen.contains(p), fm.fileExists(atPath: p) else { continue }
            seen.insert(p)
            result.append(p)
            if result.count >= 4 { break }
        }
        return result
    }

    private static func readAntigravityStepContent(fullLogURL: URL, stepIndex: Int) -> String? {
        readAntigravityStepObject(fullLogURL: fullLogURL, stepIndex: stepIndex)?["content"] as? String
    }

    private static func readAntigravityStepObject(fullLogURL: URL, stepIndex: Int) -> [String: Any]? {
        let lines = readTailLines(url: fullLogURL, maxBytes: 220_000)
        for line in lines.reversed() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["step_index"] as? Int) == stepIndex else { continue }
            return obj
        }
        return nil
    }

    /// 解析 Antigravity `ask_question` 工具参数（兼容 `args.questions` 为 JSON 字符串或原生数组两种形态）
    private static func parseAntigravityAskQuestions(toolCall: [String: Any], stepIndex: Int) -> [QuestionPromptItem] {
        let args = (toolCall["args"] as? [String: Any]) ?? (toolCall["arguments"] as? [String: Any]) ?? [:]
        var rawQuestions: [[String: Any]] = []
        if let arr = args["questions"] as? [[String: Any]] {
            rawQuestions = arr
        } else if let str = args["questions"] as? String,
                  let data = str.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            rawQuestions = parsed
        }
        guard !rawQuestions.isEmpty else { return [] }

        var items: [QuestionPromptItem] = []
        for (qIdx, q) in rawQuestions.enumerated() {
            let questionText = ((q["question"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !questionText.isEmpty else { continue }
            let multiSelect = (q["is_multi_select"] as? Bool) ?? (q["multiSelect"] as? Bool) ?? false

            var options: [QuestionOptionItem] = []
            if let strOpts = q["options"] as? [String] {
                for (oIdx, rawOpt) in strOpts.enumerated() {
                    let trimmed = rawOpt.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    options.append(QuestionOptionItem(
                        id: "agy-\(stepIndex)-\(qIdx)-\(oIdx)",
                        label: trimmed,
                        description: nil
                    ))
                }
            } else if let dictOpts = q["options"] as? [[String: Any]] {
                for (oIdx, optDict) in dictOpts.enumerated() {
                    let label = ((optDict["label"] as? String) ?? (optDict["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !label.isEmpty else { continue }
                    let desc = (optDict["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    options.append(QuestionOptionItem(
                        id: "agy-\(stepIndex)-\(qIdx)-\(oIdx)",
                        label: label,
                        description: (desc?.isEmpty == true) ? nil : desc
                    ))
                }
            }

            let rawHeader = ((q["header"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let header: String = {
                if !rawHeader.isEmpty { return rawHeader }
                let cleaned = questionText
                    .replacingOccurrences(of: "当前", with: "")
                    .replacingOccurrences(of: "请问", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let short = String(cleaned.prefix(6))
                return short.isEmpty ? "问题\(qIdx + 1)" : short
            }()

            items.append(QuestionPromptItem(
                id: "agy-q-\(stepIndex)-\(qIdx)",
                header: header,
                questionText: questionText,
                options: options,
                multiSelect: multiSelect
            ))
        }
        return items
    }

    private static func readTailLines(url: URL, maxBytes: UInt64) -> [String] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        let offset = fileSize > maxBytes ? fileSize - maxBytes : 0
        try? fh.seek(toOffset: offset)
        let data = fh.readDataToEndOfFile()
        guard !data.isEmpty else { return [] }
        // 用 String(decoding:as:) 避免按字节偏移切在中文 UTF-8 字符中间时整个返回 nil
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.components(separatedBy: .newlines)
        if offset > 0 && !lines.isEmpty { lines.removeFirst() }
        return lines.filter { !$0.isEmpty }
    }

    private static func readHeadLines(url: URL, maxBytes: Int) -> [String] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let data = fh.readData(ofLength: maxBytes)
        guard !data.isEmpty else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.components(separatedBy: .newlines)
        // 若截断在最后一行中途，丢弃不完整的尾行（保留完整的前几行）
        if data.count == maxBytes && lines.count > 1 { lines.removeLast() }
        return lines.filter { !$0.isEmpty }
    }

    private static func cleanSnippet(_ raw: String) -> String {
        var cleaned = raw
        // 若包含完整的 <USER_REQUEST>...</USER_REQUEST>，直接仅提取正文，彻底杜绝后续 <ADDITIONAL_METADATA> 或截断残留的 <USER_... 混入标题
        if let re = try? NSRegularExpression(pattern: #"<USER_REQUEST>([\s\S]*?)</USER_REQUEST>"#),
           let m = re.firstMatch(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length)),
           m.numberOfRanges > 1 {
            cleaned = (cleaned as NSString).substring(with: m.range(at: 1))
        } else {
            cleaned = cleaned
                .replacingOccurrences(of: "<ADDITIONAL_METADATA>[\\s\\S]*?</ADDITIONAL_METADATA>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "<CONTEXT_SUMMARY>[\\s\\S]*?</CONTEXT_SUMMARY>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "</?USER_REQUEST>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "<[A-Z_]{2,}[A-Za-z0-9_]*[\\s\\S]*$", with: "", options: .regularExpression)
        }
        // 识别 Orca 跨会话 Handoff / Bot Worker 编排信封头，彻底杜绝 `──── From: STRUCTWORKER_...` / `From: ORCA_SESSION_ID:` 泄露
        if cleaned.contains("ORCA_SESSION_ID:") || cleaned.contains("From: ORCA_")
            || cleaned.contains("STRUCTWORKER_") || cleaned.contains("From: WORKER_")
            || cleaned.contains("──── From:") || cleaned.contains("---- From:") {
            if let subRe = try? NSRegularExpression(pattern: #"Subject:\s*([^\n\r]+)"#, options: [.caseInsensitive]),
               let m = subRe.firstMatch(in: cleaned, range: NSRange(location: 0, length: (cleaned as NSString).length)),
               m.numberOfRanges > 1 {
                let subj = (cleaned as NSString).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !subj.isEmpty { cleaned = subj }
            } else {
                // 提取信封分隔线后的第一行可读业务正文
                let bodyLines = cleaned.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { line in
                        guard line.count >= 4 else { return false }
                        let lower = line.lowercased()
                        if line.hasPrefix("────") || line.hasPrefix("----") { return false }
                        if lower.hasPrefix("from:") || lower.hasPrefix("to:") || lower.hasPrefix("type:")
                            || lower.hasPrefix("dispatch:") || lower.hasPrefix("task:") || lower.hasPrefix("run:") {
                            return false
                        }
                        return true
                    }
                cleaned = bodyLines.first ?? "内部协作回传"
            }
        }
        cleaned = cleaned
            // 清洗系统内部 XML 通知/粘贴块（小写与大写）及所有图片占位符（含 `[Image #1]` 与尾部 `[image]`）
            .replacingOccurrences(of: #"<task-notification>[\s\S]*?</task-notification>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"</?(?:pasted_content|task-notification|task-id|output-file|status|summary|result|system-reminder)(?:\s[^>]*)?>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\[Image\s*#\d+\]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\[image\]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\[附件图片:[^\]]+\]"#, with: "", options: .regularExpression)
            // 清洗 Orca Bot / 本地文件 Markdown 提及语法，避免把原始 bot:UUID 暴露在「最近：」副标题中
            .replacingOccurrences(of: #"\[Bot:\s*([^\]]+)\]\(bot:[^)]+\)"#, with: "@$1", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\((?:file|bot|orca):[^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 36 { return cleaned }
        return String(cleaned.prefix(35)) + "…"
    }

    private static func cleanReplyBlock(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count <= 3600 { return trimmed }
        return String(trimmed.prefix(1400)) + "\n…（已省略中段）…\n" + String(trimmed.suffix(2100))
    }

    private static func shortModelName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "claude-", with: "")
    }
}

enum WindowActivator {
    private static func bringToFront(_ app: NSRunningApplication) {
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

    static func activate(for item: AgentSessionItem, onHint: (@Sendable (String) -> Void)? = nil) {
        if item.isOrcaSession {
            OrcaBridge.activateSession(
                worktreeId: item.orcaWorktreeId,
                orcaSessionId: item.orcaSessionId,
                title: item.title,
                tabLabel: item.orcaTabLabel,
                isBot: item.orcaIsBot,
                botName: item.orcaIsBot ? (item.orcaBotName ?? item.orcaWorkspace) : nil,
                isBotHome: item.orcaIsBotHome
            ) { ok, hint in
                if !ok, let hint, !hint.isEmpty {
                    onHint?(hint)
                }
            }
            return
        }
        let workspace = NSWorkspace.shared
        let running = workspace.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }

        switch item.vendor {
        case .antigravity:
            if let app = running.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains("antigravity") || ($0.localizedName ?? "").lowercased().contains("antigravity") }) {
                bringToFront(app)
                return
            }
        case .claude:
            if let claudeDesktop = running.first(where: {
                ($0.bundleIdentifier ?? "").lowercased().contains("anthropic.claudefordesktop")
                    || ($0.localizedName ?? "") == "Claude"
            }) {
                bringToFront(claudeDesktop)
                return
            }
            if let cwd = item.cwd {
                let folder = URL(fileURLWithPath: cwd).lastPathComponent
                if focusMatchingTerminalWindow(keyword: folder, running: running) { return }
            }
            activateFallbackTerminal(running: running)
        case .codex:
            if let codexApp = running.first(where: {
                let bid = ($0.bundleIdentifier ?? "").lowercased()
                let name = ($0.localizedName ?? "").lowercased()
                return bid == "com.openai.codex" || bid == "com.openai.chat" || name == "codex" || name == "chatgpt"
            }) {
                bringToFront(codexApp)
                return
            }
            if let cwd = item.cwd {
                let folder = URL(fileURLWithPath: cwd).lastPathComponent
                if focusMatchingTerminalWindow(keyword: folder, running: running) { return }
            }
            activateFallbackTerminal(running: running)
        }

        if let cwd = item.cwd {
            workspace.open(URL(fileURLWithPath: cwd))
        }
    }

    private static func activateFallbackTerminal(running: [NSRunningApplication]) {
        let preferredBundles = [
            "com.mitchellh.ghostty",
            "com.googlecode.iterm2",
            "dev.warp.Warp-Stable",
            "com.apple.Terminal",
            "com.todesktop.230313mzl4w4u92",
            "com.microsoft.VSCode",
        ]
        for bid in preferredBundles {
            if let app = running.first(where: { $0.bundleIdentifier == bid }) {
                app.activate(options: [.activateAllWindows])
                return
            }
        }
    }

    private static func focusMatchingTerminalWindow(keyword: String, running: [NSRunningApplication]) -> Bool {
        let escaped = keyword.replacingOccurrences(of: "\"", with: "\\\"")
        if running.contains(where: { $0.bundleIdentifier == "com.apple.Terminal" }) {
            let script = """
            tell application "Terminal"
                repeat with w in windows
                    if name of w contains "\(escaped)" then
                        set index of w to 1
                        activate
                        return "OK"
                    end if
                end repeat
            end tell
            """
            if runAppleScript(script) == "OK" { return true }
        }
        return false
    }

    private static func runAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var err: NSDictionary?
        let res = script.executeAndReturnError(&err)
        guard err == nil else { return nil }
        return res.stringValue
    }

    static func openFile(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
    }
}
