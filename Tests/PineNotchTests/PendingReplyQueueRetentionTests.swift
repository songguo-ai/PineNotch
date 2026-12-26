import Foundation
import Testing
@testable import PineNotch

@Suite("NotchStore 持久化队列留存与防裁切测试")
@MainActor
struct PendingReplyQueueRetentionTests {
    private func makeSession(
        id: String,
        title: String,
        ageSeconds: TimeInterval,
        now: Date,
        state: AgentRunState = .waitingApproval,
        needsYouTitle: String? = nil,
        needsYouFingerprint: String? = nil,
        finalTurnReply: String? = "请确认是否执行方案 A？",
        orcaUnread: Bool = false,
        orcaIsBotWorker: Bool = false,
        lastErrorText: String? = nil
    ) -> AgentSessionItem {
        AgentSessionItem(
            id: id,
            rawSessionId: id.replacingOccurrences(of: "orca:", with: ""),
            vendor: .antigravity,
            title: title,
            cwd: "/tmp/test",
            gitBranch: nil,
            sentinelLevel: "normal",
            sentinelRecommendation: nil,
            compactCount: 0,
            model: "Gemini",
            state: state,
            currentTool: nil,
            contextUsedTokens: 10_000,
            contextWindowTokens: 1_000_000,
            contextIsEstimated: false,
            taskProgress: nil,
            recentTools: [],
            latestReply: finalTurnReply,
            finalTurnReply: finalTurnReply,
            replyImagePaths: [],
            lastSummaryParagraph: finalTurnReply,
            recentUserPrompt: nil,
            pendingQuestions: [],
            pendingQuestionId: nil,
            orcaSessionId: id.replacingOccurrences(of: "orca:", with: ""),
            orcaWorkspace: "DemoBot",
            orcaRepo: "Bots",
            orcaWorktreeId: nil,
            orcaIsBot: true,
            orcaUnread: orcaUnread,
            orcaNeedsYouTitle: needsYouTitle,
            orcaNeedsYouFingerprint: needsYouFingerprint,
            isExplicitBlockingWait: false,
            orcaBotName: "DemoBot",
            orcaIsBotHome: false,
            orcaIsBotWorker: orcaIsBotWorker,
            orcaTabLabel: title,
            activeSubagentHint: nil,
            conciseSummaryLine: needsYouTitle.map { "需你拍板：\($0)" },
            lastErrorText: lastErrorText,
            lastActivity: now.addingTimeInterval(-ageSeconds),
            statusDetail: "Orca Bot"
        )
    }

    private func makeIsolatedStore() -> NotchStore {
        let store = NotchStore()
        store.pendingReviewFingerprints = [:]
        store.confirmedReviewFingerprints = [:]
        store.pinnedSessionIds = []
        store.pendingReplies = []
        store.activeReplyIndex = 0
        return store
    }

    @Test("核心回归：4 条拍板任务中最右侧旧任务（36 小时前）经后台刷新绝不蒸发")
    func rightmostOldNeedsYouSurvivesBackgroundPrune() {
        let now = Date()
        let store = makeIsolatedStore()
        let s1 = makeSession(id: "orca:ny-1", title: "Task One", ageSeconds: 300, now: now, needsYouTitle: "Decision 1", needsYouFingerprint: "u1:e10:t1")
        let s2 = makeSession(id: "orca:ny-2", title: "Task Two", ageSeconds: 12 * 3600, now: now, needsYouTitle: "Decision 2", needsYouFingerprint: "u2:e20:t2")
        let s3 = makeSession(id: "orca:ny-3", title: "Task Three", ageSeconds: 14 * 3600, now: now, needsYouTitle: "Decision 3", needsYouFingerprint: "u3:e30:t3")
        let s4 = makeSession(id: "orca:ny-4", title: "Task Four Old", ageSeconds: 36 * 3600, now: now, needsYouTitle: "Decision 4", needsYouFingerprint: "u4:e40:t4")

        store.rawSessions = [s1, s2, s3, s4]
        store.presentationMode = .banner(260)
        store.openUrgentBanner()

        #expect(store.scopedPendingReplies.count == 4)
        #expect(store.scopedPendingReplies.map(\.sessionItemId) == ["orca:ny-1", "orca:ny-2", "orca:ny-3", "orca:ny-4"])

        store.pruneAndSyncPendingReplies(with: store.sessions, now: now)
        store.pruneAndSyncPendingReplies(with: store.sessions, now: now.addingTimeInterval(30))

        #expect(store.scopedPendingReplies.count == 4)
        #expect(store.scopedPendingReplies.last?.sessionItemId == "orca:ny-4")
    }

    @Test("同源边界：关闭手动确认模式、缺失终稿与已读态下的待拍板项仍不被 TTL 驱逐")
    func needsYouSurvivesManualConfirmOffAndNilFinalReply() {
        let now = Date()
        let store = makeIsolatedStore()
        let originalFlag = store.settings.requireManualReviewConfirm
        store.settings.requireManualReviewConfirm = false
        defer { store.settings.requireManualReviewConfirm = originalFlag }

        let s1 = makeSession(id: "orca:ny-recent", title: "Decision A", ageSeconds: 60, now: now, needsYouTitle: "Item A", needsYouFingerprint: "u1:e1:t1")
        let s2 = makeSession(id: "orca:ny-no-reply", title: "Decision B", ageSeconds: 7200, now: now, needsYouTitle: "Item B", needsYouFingerprint: "u2:e2:t2", finalTurnReply: nil, orcaUnread: false)

        store.rawSessions = [s1, s2]
        store.presentationMode = .banner(260)
        store.openUrgentBanner()

        #expect(store.scopedPendingReplies.count == 2)

        store.pruneAndSyncPendingReplies(with: store.sessions, now: now)
        #expect(store.scopedPendingReplies.count == 2)
        #expect(store.scopedPendingReplies.contains(where: { $0.sessionItemId == "orca:ny-no-reply" }))
    }

    @Test("同源边界：超过 24 小时的手动钉住与未读报错保留，普通超时聊天正常清理")
    func pinnedAndUnreadErrorSurviveWhileExpiredRegularChatPruned() {
        let now = Date()
        let store = makeIsolatedStore()
        let pinnedSession = makeSession(id: "orca:pinned-old", title: "Pinned Session", ageSeconds: 48 * 3600, now: now, state: .completed, needsYouTitle: nil, finalTurnReply: "请确认是否继续？")
        let unreadErrorSession = makeSession(id: "orca:err-old", title: "Old Error Session", ageSeconds: 30 * 3600, now: now, state: .completed, needsYouTitle: nil, finalTurnReply: "⚠️ 执行报错：timeout", orcaUnread: true, lastErrorText: "timeout")
        let expiredChatSession = makeSession(id: "orca:chat-expired", title: "Expired Chat", ageSeconds: 30 * 3600, now: now, state: .completed, needsYouTitle: nil, finalTurnReply: "你要不要继续？")

        store.pinnedSessionIds = [pinnedSession.id]
        store.rawSessions = [pinnedSession, unreadErrorSession, expiredChatSession]
        store.presentationMode = .expanded
        store.bannerReplyScope = .all

        store.pendingReplies = [
            NewReplyBanner(id: "b1", sessionItemId: expiredChatSession.id, rawSessionId: "chat-expired", vendor: .antigravity, title: expiredChatSession.title, cwd: nil, summaryParagraph: "s", fullReply: "你要不要继续？", imagePaths: [], recommendation: nil, contextLabel: nil, orcaSessionId: "chat-expired", orcaWorktreeId: nil, orcaBadgeText: nil, needsUserReply: true, isErrorAlert: false, timestamp: expiredChatSession.lastActivity),
            NewReplyBanner(id: "b2", sessionItemId: pinnedSession.id, rawSessionId: "pinned-old", vendor: .antigravity, title: pinnedSession.title, cwd: nil, summaryParagraph: "s", fullReply: "请确认是否继续？", imagePaths: [], recommendation: nil, contextLabel: nil, orcaSessionId: "pinned-old", orcaWorktreeId: nil, orcaBadgeText: nil, needsUserReply: true, isErrorAlert: false, timestamp: pinnedSession.lastActivity),
            NewReplyBanner(id: "b3", sessionItemId: unreadErrorSession.id, rawSessionId: "err-old", vendor: .antigravity, title: unreadErrorSession.title, cwd: nil, summaryParagraph: "s", fullReply: "⚠️ 执行报错：timeout", imagePaths: [], recommendation: nil, contextLabel: nil, orcaSessionId: "err-old", orcaWorktreeId: nil, orcaBadgeText: nil, needsUserReply: false, isErrorAlert: true, timestamp: unreadErrorSession.lastActivity)
        ]
        store.activeReplyIndex = 1

        store.pruneAndSyncPendingReplies(with: store.sessions, now: now)

        let keptIds = Set(store.pendingReplies.map(\.sessionItemId))
        #expect(keptIds.contains(pinnedSession.id))
        #expect(keptIds.contains(unreadErrorSession.id))
        #expect(!keptIds.contains(expiredChatSession.id))
    }

    @Test("纵向防护：混合队列超过 10 条时绝不裁掉尾部拍板任务")
    func trimProtectsAllNeedsYouBeyondTenCap() {
        let now = Date()
        let store = makeIsolatedStore()

        var allSessions: [AgentSessionItem] = []
        var banners: [NewReplyBanner] = []

        for i in 1...11 {
            let s = makeSession(id: "orca:chat-\(i)", title: "Chat \(i)", ageSeconds: TimeInterval(i * 60), now: now, state: .completed, needsYouTitle: nil, finalTurnReply: "请确认第 \(i) 条？")
            allSessions.append(s)
            banners.append(NewReplyBanner(id: "bc-\(i)", sessionItemId: s.id, rawSessionId: "chat-\(i)", vendor: .antigravity, title: s.title, cwd: nil, summaryParagraph: "s", fullReply: "请确认？", imagePaths: [], recommendation: nil, contextLabel: nil, orcaSessionId: "chat-\(i)", orcaWorktreeId: nil, orcaBadgeText: nil, needsUserReply: true, isErrorAlert: false, timestamp: s.lastActivity))
        }
        for i in 1...4 {
            let s = makeSession(id: "orca:ny-\(i)", title: "Decision \(i)", ageSeconds: TimeInterval((24 + i * 6) * 3600), now: now, state: .waitingApproval, needsYouTitle: "NeedsYou \(i)", needsYouFingerprint: "u\(i):e\(i):t\(i)")
            allSessions.append(s)
            banners.append(NewReplyBanner(id: "bn-\(i)", sessionItemId: s.id, rawSessionId: "ny-\(i)", vendor: .antigravity, title: s.title, cwd: nil, summaryParagraph: "s", fullReply: "请拍板", imagePaths: [], recommendation: nil, contextLabel: nil, orcaSessionId: "ny-\(i)", orcaWorktreeId: nil, orcaBadgeText: nil, needsUserReply: true, isErrorAlert: false, timestamp: s.lastActivity))
        }

        store.rawSessions = allSessions
        store.pendingReplies = banners
        store.trimPendingRepliesIfNeeded(protectingSessionId: nil, using: store.sessions, maxRegularCount: 10, now: now)

        let keptIds = store.pendingReplies.map(\.sessionItemId)
        for i in 1...4 {
            #expect(keptIds.contains("orca:ny-\(i)"))
        }
        #expect(keptIds.contains("orca:chat-10"))
        #expect(!keptIds.contains("orca:chat-11"))
        #expect(keptIds.count == 14)
    }

    @Test("作用域实时对齐：拍板单卡停留时补齐新结束运行的拍板项，且已暂缓项绝不复活")
    func urgentBannerBackfillsActiveAndRespectsSnoozed() {
        let now = Date()
        let store = makeIsolatedStore()
        let s1 = makeSession(id: "orca:ny-1", title: "Decision 1", ageSeconds: 120, now: now, needsYouTitle: "Item 1", needsYouFingerprint: "u1:e1:t1")
        let s2 = makeSession(id: "orca:ny-2", title: "Decision 2", ageSeconds: 40 * 3600, now: now, needsYouTitle: "Item 2", needsYouFingerprint: "u2:e2:t2")
        let s3Snoozed = makeSession(id: "orca:ny-3", title: "Snoozed Decision", ageSeconds: 10 * 3600, now: now, needsYouTitle: "Item 3", needsYouFingerprint: "u3:e3:t3")

        store.confirmedReviewFingerprints[s3Snoozed.id] = store.replyFingerprint(for: s3Snoozed)
        store.rawSessions = [s1, s3Snoozed]
        store.presentationMode = .banner(260)
        store.openUrgentBanner()
        #expect(store.scopedPendingReplies.map(\.sessionItemId) == ["orca:ny-1"])

        store.rawSessions = [s1, s2, s3Snoozed]
        store.pruneAndSyncPendingReplies(with: store.sessions, now: now)

        #expect(store.scopedPendingReplies.map(\.sessionItemId) == ["orca:ny-1", "orca:ny-2"])
        #expect(store.activeScopedReplyBanner?.sessionItemId == "orca:ny-1")
        #expect(!store.scopedPendingReplies.contains(where: { $0.sessionItemId == "orca:ny-3" }))
    }
}
