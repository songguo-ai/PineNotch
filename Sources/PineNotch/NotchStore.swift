import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class NotchStore {
    let settings = AppSettings.shared
    let shelf = ShelfStore()
    let clipboard = ClipboardStore()
    let updateChecker = UpdateChecker()

    var rawSessions: [AgentSessionItem] = []
    var localQuotas: [VendorQuotaItem] = []
    var codexLiveQuotas: [VendorQuotaItem] = CodexQuotaFetcher.loadCachedQuotas()
    var claudeQuotas: [VendorQuotaItem] = ClaudeQuotaFetcher.loadCachedQuotas().0
    var claudeQuotaTokenExpired: Bool = false
    var antigravityQuotas: [VendorQuotaItem] = AntigravityQuotaSyncer.loadCachedQuotas().0
    var isSyncingAntigravityQuota: Bool = false
    var isSyncingClaudeQuota: Bool = false
    var isSyncingCodexQuota: Bool = false
    var monthlyUsage: [MonthlyVendorUsage] = []
    var todayTotalTokens: Int = 0
    /// 后台采集到的非 Bot 多标签工作区标志（避免在主线程视图渲染期同步打开 SQLite）
    var hasMultiTabNonBotWorktreeFromDB: Bool = false

    var selectedTab: NotchTab = .sessions
    var sessionFilter: SessionListFilter = .all
    var expandedSessionId: String? = nil
    var showSettingsOverlay: Bool = false
    /// 打开设置后要滚动到的分组 id（菜单栏直达用，滚动后清空）
    var pendingSettingsAnchor: String?
    var isViewingFullReply: Bool = false
    /// 展开态顶部待回复速览卡是否折叠成 2 行精简条（默认折叠释放整屏视野，点「展开直回」即刻展开）
    var isReplyBannerCollapsed: Bool = true
    /// 展开态「全部」页底部其余低水位静默会话折叠区是否展开
    var isQuietSessionsExpanded: Bool = false
    /// 展开态「纯汇报已完成」单行知会条是否展开瞄一眼
    var isFyiStripExpanded: Bool = false
    var presentationMode: NotchPresentationMode = .collapsed
    var expandedHeight: CGFloat = 280
    var isExpanded: Bool { presentationMode == .expanded }
    var isPrehover: Bool = false
    var isDropTargeted: Bool = false {
        didSet {
            if !isDropTargeted {
                dropTargetRects.removeAll(keepingCapacity: true)
                dropScrollViewportRect = .zero
                dropQuietFoldButtonRect = nil
                if oldValue && pendingRefresh && !isTypingReply {
                    let nextForce = pendingForceOrcaFresh
                    let nextNative = pendingForceNativeFresh
                    pendingRefresh = false
                    pendingForceOrcaFresh = false
                    pendingForceNativeFresh = false
                    refreshNow(forceOrcaFresh: nextForce, forceNativeFresh: nextNative)
                }
            }
        }
    }
    var activeDropZone: NotchDropZone = .shelf
    /// 拖拽期间各落点在 `"notchRoot"` 坐标系中的实时矩形表（严禁触发 SwiftUI Observation 重绘！）
    @ObservationIgnored var dropTargetRects: [NotchDropZone: CGRect] = [:]
    @ObservationIgnored var dropScrollViewportRect: CGRect = .zero
    @ObservationIgnored var dropQuietFoldButtonRect: CGRect? = nil
    /// 单卡轻弹队列的入口隔离作用域（杜绝点 🔔 拍板 / ⚠️ 报错 / 💬 待回复互相污染计数与列表）
    enum BannerReplyScope: Equatable {
        case all
        case urgentBellOnly
        case errorAlertOnly
        case regularChatOnly
    }

    var bannerReplyScope: BannerReplyScope = .all
    /// 标记是否由折叠态左耳快捷单击临时切入 `.running` 筛选（收起后自动复原为 `.all`，避免下次悬停被困在运行中子页）
    @ObservationIgnored private var leftEarQuickFilterActive: Bool = false
    /// Whisper 窄胶囊金属发丝边的不透明度（拉出时浮现，收回前 0.6s 提前渐隐消失）
    var whisperBorderOpacity: Double = 0.0
    var whisperNotice: NotchWhisperNotice? = nil
    /// 全局快捷键盲操 / 拖图直喂触发的输入框自动聚焦信号
    var replyFocusRequestId: UUID? = nil
    var replyFocusTargetSessionKey: String? = nil
    var isRefreshing: Bool = false
    /// 正在向目标 Agent 后台/极速投递回复（收起态右耳显示极简投递微反馈）
    var isDeliveringReply: Bool = false
    /// 刚刚成功发出直回的待回复条/会话 ID（用于 0.38s~0.6s 干脆「已发送 ✓」脉冲反馈）
    var justSentBannerId: String? = nil
    var justSentSessionId: String? = nil
    /// 发送成功后 4.5s 乐观标记为运行中的会话 ID（在后端轮询尚未落盘前即无缝衔接运行中波形与活体动效）
    var optimisticRunningSessionIds: Set<String> = []
    @ObservationIgnored private var optimisticRunningWorkItems: [String: DispatchWorkItem] = [:]
    var demoAnimationsActive: Bool = false
    /// 用户正在灵动岛内聚焦打字回复时置为 true：暂停列表重绘与尺寸重置，杜绝输入法断点；面板收起态下硬性强制为 false，绝不锁死后台监测
    var isTypingReply: Bool = false {
        didSet {
            if isTypingReply && !presentationMode.isOpen {
                isTypingReply = false
                return
            }
            if oldValue && !isTypingReply {
                // 结束打字/发送后立刻补刷一次最新状态（若打字期间攒下了强制事件刷新则立即带走）
                let forceFresh = pendingForceOrcaFresh
                let forceNative = pendingForceNativeFresh
                pendingRefresh = false
                pendingForceOrcaFresh = false
                pendingForceNativeFresh = false
                refreshNow(forceOrcaFresh: forceFresh, forceNativeFresh: forceNative)
            }
        }
    }
    /// 按 sessionItemId 持久化的回复草稿，避免切卡片或局部重绘时丢失已输入文本
    var replyDrafts: [String: String] = [:]
    /// 按 sessionItemId 持久化的待发图片草稿（可与文字共存，发送时一次性图文联合投递）
    var draftImages: [String: [DraftImageAttachment]] = [:]
    /// 当前正在聚焦输入的回复框所属 sessionItemId（供 ⌘V 智能附带剪贴板截图使用）
    var activeDraftSessionKey: String? = nil
    /// 纯汇报型完成卡（needsUserReply == false）中，用户手动点击「回复」展开输入框的 banner.id 集合
    var expandedReplyComposerIds: Set<String> = []

    func shouldShowComposer(for banner: NewReplyBanner) -> Bool {
        banner.needsUserReply
            || expandedReplyComposerIds.contains(banner.id)
            || !draftText(for: banner.sessionItemId).isEmpty
            || !imagesForDraft(banner.sessionItemId).isEmpty
    }

    func expandComposerForReplyBanner(_ banner: NewReplyBanner) {
        expandedReplyComposerIds.insert(banner.id)
        if presentationMode.isBanner {
            onRequestBannerPop?(estimatedReplyBannerHeight(for: banner), nil)
        }
    }

    func collapseComposerForReplyBanner(_ banner: NewReplyBanner) {
        expandedReplyComposerIds.remove(banner.id)
        isTypingReply = false
        if presentationMode.isBanner {
            onRequestBannerPop?(estimatedReplyBannerHeight(for: banner), nil)
        }
    }

    /// 逐层退出 Esc 处理：先退全文阅读 → 再退设置页；单卡态直接交外层秒收，仅主面板展开态下才收起空回复框
    func handleEscape() -> Bool {
        if isViewingFullReply {
            isViewingFullReply = false
            syncStandaloneBannerHeightIfNeeded()
            return true
        }
        if showSettingsOverlay {
            showSettingsOverlay = false
            return true
        }
        if presentationMode == .expanded,
           !isReplyBannerCollapsed,
           let active = activeReplyBanner,
           expandedReplyComposerIds.contains(active.id),
           draftText(for: active.sessionItemId).isEmpty,
           imagesForDraft(active.sessionItemId).isEmpty {
            collapseComposerForReplyBanner(active)
            return true
        }
        return false
    }

    func draftText(for key: String) -> String {
        replyDrafts[key] ?? ""
    }

    func setDraftText(_ text: String, for key: String) {
        if text.isEmpty {
            replyDrafts.removeValue(forKey: key)
        } else {
            replyDrafts[key] = text
        }
    }

    func imagesForDraft(_ key: String) -> [DraftImageAttachment] {
        draftImages[key] ?? []
    }

    func attachClipboardImage(for key: String) -> Bool {
        guard let savedPath = DirectReplyExecutor.saveClipboardImageToTempFile() else {
            showToast("剪贴板中暂无图片（可先截图或复制图片）", isWarning: true)
            return false
        }
        var list = draftImages[key] ?? []
        if list.count >= 4 {
            showToast("单条回复最多附带 4 张图片", isWarning: true)
            return false
        }
        list.append(DraftImageAttachment(id: UUID().uuidString, filePath: savedPath))
        draftImages[key] = list
        showToast("已附带图片（共 \(list.count) 张），可继续输入文字一起发送 ✓")
        return true
    }

    func removeDraftImage(id: String, for key: String) {
        guard var list = draftImages[key] else { return }
        if let hit = list.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(atPath: hit.filePath)
        }
        list.removeAll { $0.id == id }
        if list.isEmpty {
            draftImages.removeValue(forKey: key)
        } else {
            draftImages[key] = list
        }
    }

    func clearDraftImages(for key: String) {
        draftImages.removeValue(forKey: key)
    }

    /// 面板内按下 ⌘V 且剪贴板为纯图片时，自动把截图附带到当前回复草稿（与文字共存）
    func handlePasteImageShortcut() -> Bool {
        guard presentationMode.isOpen,
              DirectReplyExecutor.clipboardHasImageWithoutPlainText() else {
            return false
        }
        let targetKey = activeDraftSessionKey
            ?? activeReplyBanner?.sessionItemId
            ?? expandedSessionId
            ?? focusedSession?.id
        guard let targetKey else { return false }
        return attachClipboardImage(for: targetKey)
    }

    var toastMessage: String? = nil
    var toastIsWarning: Bool = false
    @ObservationIgnored private var toastDismissWorkItem: DispatchWorkItem?
    /// 当前进程是否已获得 macOS 辅助功能权限（岛内自动发送必需，每次展开/刷新实时同步）
    var isAccessibilityTrusted: Bool = DirectReplyExecutor.isAccessibilityTrusted

    func refreshAccessibilityTrust() {
        let trusted = DirectReplyExecutor.isAccessibilityTrusted
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
    }

    func openAccessibilitySettings() {
        DirectReplyExecutor.requestAccessibilityPermission(openSettings: true)
    }

    func relaunchApp() {
        DirectReplyExecutor.relaunchApp()
    }

    var pendingApprovals: [PendingApprovalRequest] = []
    var pendingQuestions: [PendingQuestionRequest] = []
    /// 多会话待回复队列：整轮真正完成后入队，收起刘海或切会话绝不丢失，直到回复或手动标已读才移出
    var pendingReplies: [NewReplyBanner] = []
    var activeReplyIndex: Int = 0
    /// 切会话主动触发上下文伴随卡时临时优先展示上下文卡，但不清空 pendingReplies
    var preferContextBanner: Bool = false
    /// 纯汇报任务完成时短暂优先展示 6.5s 轻量完成通知条，绝不被旧 pendingReplies 遮挡，也不锁入待处理
    var preferCompletionBanner: Bool = false
    var contextBanner: ContextSentinelBanner? = nil
    var completionNotice: CompletionNotice? = nil
    var hasUnseenCompletion: Bool = false

    var activeReplyBanner: NewReplyBanner? {
        guard !pendingReplies.isEmpty else { return nil }
        let idx = max(0, min(activeReplyIndex, pendingReplies.count - 1))
        return pendingReplies[idx]
    }

    func isUrgentBellSessionId(_ sessionId: String) -> Bool {
        guard let s = sessions.first(where: { $0.id == sessionId }) else { return false }
        return s.orcaNeedsYouTitle != nil || s.state == .waitingApproval
    }

    func isErrorAlertSessionId(_ sessionId: String) -> Bool {
        guard let s = sessions.first(where: { $0.id == sessionId }) else { return false }
        return s.lastErrorText != nil
    }

    /// 按当前入口作用域严格过滤的单卡队列（点 🔔 只看需拍板，点 ⚠️ 只看执行报错，点 💬 只看普通待回复，绝不在空集时越权回退劫持到其他作用域！）
    var scopedPendingReplies: [NewReplyBanner] {
        switch bannerReplyScope {
        case .all:
            return pendingReplies
        case .urgentBellOnly:
            return pendingReplies.filter { isUrgentBellSessionId($0.sessionItemId) }
        case .errorAlertOnly:
            return pendingReplies.filter { $0.isErrorAlert || isErrorAlertSessionId($0.sessionItemId) }
        case .regularChatOnly:
            return pendingReplies.filter { !isUrgentBellSessionId($0.sessionItemId) && !$0.isErrorAlert && !isErrorAlertSessionId($0.sessionItemId) }
        }
    }

    var scopedActiveReplyIndex: Int {
        let list = scopedPendingReplies
        guard !list.isEmpty else { return 0 }
        if let cur = activeReplyBanner, let idx = list.firstIndex(where: { $0.id == cur.id }) {
            return idx
        }
        return 0
    }

    var activeScopedReplyBanner: NewReplyBanner? {
        let list = scopedPendingReplies
        guard !list.isEmpty else { return nil }
        return list[max(0, min(scopedActiveReplyIndex, list.count - 1))]
    }

    var newReplyBanner: NewReplyBanner? {
        if preferCompletionBanner && completionNotice != nil { return nil }
        if preferContextBanner && contextBanner != nil { return nil }
        return presentationMode.isBanner ? activeScopedReplyBanner : activeReplyBanner
    }

    /// 当前前台 AI 应用聚焦的会话（切应用/切会话即时更新，即使不在前8条列表内也能完整呈现）
    var focusedVendor: AgentVendor? = nil
    var focusedSessionId: String? = nil
    var focusedSessionSnapshot: AgentSessionItem? = nil

    private var dismissedSessions: [String: Date] = [:]
    private var liveActivities: [String: LiveHookActivity] = [:]
    /// 记录各会话已读回复指纹（首次加载只基线入库不误弹；之后一旦出现新回复立刻弹出最后一段总结）
    private var seenReplyFingerprints: [String: String] = [:]
    /// 记录后台新完成的实质性纯汇报（解决 Orca 在后台时活跃 Tab 的 `orcaUnread` 仍为 false 导致 2.3s Whisper 后彻底消失的问题；看过或点「知道了」即自动消掉）
    private var recentFyiFingerprints: [String: (fp: String, at: Date)] = [:]
    /// 持久化「待处理（真卡点）」队列（sessionId -> replyFingerprint）：仅锁「需拍板 / 明确等你回复」，看过标签页不自动消失
    var pendingReviewFingerprints: [String: String] = (PineNotchPaths.defaults.dictionary(forKey: "pinenotch.pendingReview.v1") as? [String: String]) ?? [:]
    /// 持久化「已确认完成」指纹（sessionId -> replyFingerprint）：避免同轮回复反复重入，下一轮新回复自动重新进入
    var confirmedReviewFingerprints: [String: String] = (PineNotchPaths.defaults.dictionary(forKey: "pinenotch.confirmedReview.v1") as? [String: String]) ?? [:]
    /// 持久化「📌 手动钉住」会话集合：用户想留住任何纯汇报/参考对话时随手钉一下，跨重启永久锁在「待处理」直到取消钉住或确认完成
    var pinnedSessionIds: Set<String> = Set((PineNotchPaths.defaults.stringArray(forKey: "pinenotch.pinnedSessions.v1") ?? []))
    private var didBootstrapReviews = false
    /// 记录用户主动点「回窗口答」或正在提交中的日志驱动提问 ID（如 `agy-ask:<convId>:<step>`），避免重复弹出
    private var dismissedQuestionIds: Set<String> = []
    private var didBootstrapReplies = false
    /// 是否已完成首次会话/回复基线建立（供松鼠业务闸门对齐冷启动基线，避免启动空集误触发或漏首轮）
    var hasBootstrappedReplies: Bool { didBootstrapReplies }
    /// 完成事件版本号：仅在会话刷新、待回复更新或新完成入队时递增，松鼠按版本号增量读取，零空转开销且无 1.5s 滞后
    @ObservationIgnored private(set) var completionEventRevision: Int = 0
    /// 本次运行期间由 detectNewReplies 捕获的新完成回合令牌（覆盖同会话再次回复相同短句及本页纯完成，上限 64 条）
    @ObservationIgnored private var recentCompletionTokens: [String] = []
    /// 记录各会话上次上下文健康档位（normal=0, warn=1, drift/danger=2），升档时自动弹窗预警
    private var lastContextLevelRanks: [String: Int] = [:]
    private var didBootstrapLevels = false
    private var lastAnnouncedFocusKey: String? = nil
    private var lastFocusPopupAt: Date = .distantPast
    private var clickProbeWorkItem: DispatchWorkItem?
    private var clickSecondProbeWorkItem: DispatchWorkItem?
    private var isPollingFocus = false
    /// 是否正停留在 Orca 的明确空工作区或空白新建 Chat Tab（此时收起态右耳绝不回退显示老客户端历史红档）
    var isFocusedOnEmptyOrca: Bool = false
    /// 当前 macOS 前台应用本身是否为独立三端客户端（Antigravity / Claude / ChatGPT·Codex，非 Orca），防止同标题会话把独立端误判成 Orca 态
    var isFrontmostAppStandaloneClient: Bool = false

    private let hookServer = LocalHookServer()
    @ObservationIgnored private let orcaWatcher = OrcaRealtimeWatcher()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var currentTimerInterval: TimeInterval = 0
    @ObservationIgnored private var pendingRefresh: Bool = false
    @ObservationIgnored private var pendingForceOrcaFresh: Bool = false
    @ObservationIgnored private var pendingForceNativeFresh: Bool = false
    @ObservationIgnored private var lastHookToolRefreshAt: Date = .distantPast
    @ObservationIgnored private var orcaFollowUpWorkItem: DispatchWorkItem?
    @ObservationIgnored private var stopFollowUpWorkItem: DispatchWorkItem?
    @ObservationIgnored private var focusTimer: Timer?
    private var appActivateObserver: NSObjectProtocol?
    /// 记录最近一次处于前台的非 PineNotch 应用（用于在开启「发送后自动切回原应用」时精准切回）
    private(set) var lastExternalApp: NSRunningApplication? = nil
    private var lastClaudeQuotaFetch: Date = .distantPast
    private var lastCodexQuotaFetch: Date = .distantPast
    private var lastOrcaQuotaFetch: Date = .distantPast
    private var lastClaudePassiveScan: Date = .distantPast
    private var lastMonthlyUsageFetch: Date = .distantPast
    private var lastAgyQuotaPassiveScan: Date = .distantPast
    private var isFetchingMonthlyUsage = false

    var onRequestBannerPop: ((CGFloat, TimeInterval?) -> Void)?
    var onRequestWhisper: ((TimeInterval) -> Void)?
    var onRequestExpandFull: (() -> Void)?
    var onRequestCollapse: (() -> Void)?
    var onRequestCollapseWithoutRestore: (() -> Void)?
    /// 投递消息前释放面板输入焦点（并在需要穿透点击独立 GUI 窗口时临时透传鼠标，绝不粗暴关窗）
    var onPrepareDeliveryFocus: ((Bool) -> Void)?
    /// 投递结束恢复面板鼠标交互
    var onFinishDeliveryFocus: (() -> Void)?
    /// 触发全局快捷键自动聚焦激活面板
    var onActivateForKeyboardInput: (() -> Void)?

    /// 单真源会话投影：若用户已在灵动岛对当前精确 `needs_you` 事项指纹点击「暂缓已阅」，
    /// 自动将其从活跃 `🔔` / `待处理` / 琥珀呼吸态降级（同时完整保留 `orcaNeedsYouFingerprint`，确保一旦 Orca 产生新事件/新回复立刻自动复现！）
    private func projectSession(_ raw: AgentSessionItem) -> AgentSessionItem {
        guard raw.orcaNeedsYouTitle != nil, isSessionReviewConfirmed(raw) else { return raw }
        var copy = raw
        copy.orcaNeedsYouTitle = nil
        if !copy.isExplicitBlockingWait && copy.state == .waitingApproval {
            let age = Date().timeIntervalSince(copy.lastActivity)
            if age < 90 {
                copy.state = .completed
            } else if age < 1800 {
                copy.state = .recent
            } else {
                copy.state = .idle
            }
        }
        if copy.conciseSummaryLine?.hasPrefix("需你拍板：") == true {
            copy.conciseSummaryLine = (copy.finalTurnReply ?? copy.latestReply).flatMap {
                ContextSummaryEngine.extractConciseOneLineSummary($0)
            }
        }
        return copy
    }

    var sessions: [AgentSessionItem] {
        rawSessions.compactMap { item in
            if let dismissedAt = dismissedSessions[item.id], item.lastActivity <= dismissedAt {
                return nil
            }
            return projectSession(item)
        }
    }

    var idleDismissableCount: Int {
        sessions.filter { $0.state == .idle }.count
    }

    var quotas: [VendorQuotaItem] {
        var list = claudeQuotas
        // 若 Claude 官方 OAuth 额度暂时缺失（令牌过期且无缓存），透明展示 Claude 状态与本地会话实测汇总，绝不让 Claude 从额度页消失
        if list.isEmpty {
            let claudeSessions = sessions.filter { $0.vendor == .claude }
            let totalTokens = claudeSessions.reduce(0) { $0 + $1.contextUsedTokens }
            let peakSession = claudeSessions.max { $0.contextRatio < $1.contextRatio }
            let peakPct = Double(peakSession?.contextPercent ?? 0)
            let note = claudeQuotaTokenExpired
                ? "OAuth 令牌已过期 · 在 Claude Code 发任意消息后点刷新即可恢复 5h/7d"
                : "暂未拉取到官方 5h/7d 额度 · 点右上角刷新重试"
            let label = claudeSessions.isEmpty
                ? "5h / 7d 套餐额度"
                : "活跃窗口峰值 · \(claudeSessions.count)个会话"
            let valText = claudeSessions.isEmpty
                ? "待唤醒刷新"
                : "峰值 \(Int(peakPct))% · 合计 \(AgentSessionItem.shortCount(totalTokens))"
            list.append(VendorQuotaItem(
                id: "claude-status-fallback",
                vendor: .claude,
                label: label,
                usedPercent: peakPct,
                resetAt: nil,
                windowSeconds: nil,
                valueOverrideText: valText,
                footnoteText: note,
                statusBadgeText: claudeQuotaTokenExpired ? "令牌待刷新" : "本地实测"
            ))
        }
        // Codex 优先采用 0 切窗实时 `wham/usage` 接口数据，离线时优雅降级为本地 JSONL 快照
        if !codexLiveQuotas.isEmpty {
            list.append(contentsOf: codexLiveQuotas)
            list.append(contentsOf: localQuotas.filter { $0.vendor != .codex })
        } else {
            list.append(contentsOf: localQuotas)
        }
        list.append(contentsOf: antigravityQuotas)
        return list
    }

    private func applyOrcaRateLimits(_ snap: OrcaBridge.RateLimitsSnapshot) {
        let now = Date()
        if !snap.claude.isEmpty {
            self.claudeQuotas = snap.claude
            self.claudeQuotaTokenExpired = false
            self.lastClaudeQuotaFetch = now
            ClaudeQuotaFetcher.saveExternalQuotas(snap.claude)
        }
        if !snap.antigravity.isEmpty {
            self.antigravityQuotas = snap.antigravity
            if !snap.antigravityRaw.isEmpty {
                AntigravityQuotaSyncer.saveExternalQuotas(snap.antigravityRaw)
            }
        }
        if !snap.codex.isEmpty {
            self.codexLiveQuotas = snap.codex
            self.lastCodexQuotaFetch = now
            CodexQuotaFetcher.saveExternalQuotas(snap.codex)
        }
        self.lastOrcaQuotaFetch = now
    }

    func syncClaudeQuotaNow() {
        guard !isSyncingClaudeQuota else { return }
        isSyncingClaudeQuota = true
        if OrcaBridge.isOrcaRunning() {
            DispatchQueue.global(qos: .userInitiated).async {
                let snap = OrcaBridge.fetchAllRateLimits()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let snap, !snap.claude.isEmpty {
                        self.applyOrcaRateLimits(snap)
                        self.isSyncingClaudeQuota = false
                        self.showToast("已通过 Orca 实时同步三家额度 ✓", duration: 2.2)
                        return
                    }
                    // Orca 未返回 Claude 额度时回退原 Claude Desktop 通道
                    self.refreshAccessibilityTrust()
                    let returnApp = self.settings.returnToPreviousAppAfterSend ? self.lastExternalApp : nil
                    ClaudeDesktopQuotaSyncer.syncNowInteractive(returnToApp: returnApp) { [weak self] ok, msg, items in
                        guard let self else { return }
                        self.isSyncingClaudeQuota = false
                        if !items.isEmpty { self.claudeQuotas = items }
                        if ok {
                            self.claudeQuotaTokenExpired = false
                            self.lastClaudeQuotaFetch = Date()
                        }
                        self.showToast(msg, isWarning: !ok, duration: ok ? 2.6 : 5.5)
                    }
                }
            }
            return
        }
        refreshAccessibilityTrust()
        let returnApp = settings.returnToPreviousAppAfterSend ? lastExternalApp : nil
        ClaudeDesktopQuotaSyncer.syncNowInteractive(returnToApp: returnApp) { [weak self] ok, msg, items in
            guard let self else { return }
            self.isSyncingClaudeQuota = false
            if !items.isEmpty {
                self.claudeQuotas = items
            }
            if ok {
                self.claudeQuotaTokenExpired = false
                self.lastClaudeQuotaFetch = Date()
            }
            self.showToast(msg, isWarning: !ok, duration: ok ? 2.6 : 5.5)
        }
    }

    func syncCodexQuotaNow() {
        guard !isSyncingCodexQuota else { return }
        isSyncingCodexQuota = true
        Task.detached(priority: .userInitiated) {
            if OrcaBridge.isOrcaRunning(), let snap = OrcaBridge.fetchAllRateLimits(), !snap.codex.isEmpty {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.applyOrcaRateLimits(snap)
                    self.isSyncingCodexQuota = false
                    self.showToast("已通过 Orca 实时同步三家额度 ✓", duration: 2.2)
                }
                return
            }
            let fetched = await CodexQuotaFetcher.fetchQuotas()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isSyncingCodexQuota = false
                if !fetched.isEmpty {
                    self.codexLiveQuotas = fetched
                    self.lastCodexQuotaFetch = Date()
                    self.showToast("已实时同步 Codex 额度 ✓", duration: 2.2)
                } else {
                    self.showToast("未能连接 Codex 额度接口（请检查代理/登录态）", isWarning: true, duration: 4.5)
                }
            }
        }
    }

    func syncAntigravityQuotaNow() {
        guard !isSyncingAntigravityQuota else { return }
        isSyncingAntigravityQuota = true
        if OrcaBridge.isOrcaRunning() {
            DispatchQueue.global(qos: .userInitiated).async {
                let snap = OrcaBridge.fetchAllRateLimits()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let snap, !snap.antigravity.isEmpty {
                        self.applyOrcaRateLimits(snap)
                        self.isSyncingAntigravityQuota = false
                        self.showToast("已通过 Orca 实时同步三家额度 ✓", duration: 2.2)
                        return
                    }
                    // 回退原 Antigravity 客户端通道
                    self.refreshAccessibilityTrust()
                    let returnApp = self.settings.returnToPreviousAppAfterSend ? self.lastExternalApp : nil
                    AntigravityQuotaSyncer.syncNowInteractive(returnToApp: returnApp) { [weak self] ok, msg, items in
                        guard let self else { return }
                        self.isSyncingAntigravityQuota = false
                        if !items.isEmpty { self.antigravityQuotas = items }
                        self.showToast(msg, isWarning: !ok, duration: ok ? 2.6 : 5.5)
                    }
                }
            }
            return
        }
        refreshAccessibilityTrust()
        let returnApp = settings.returnToPreviousAppAfterSend ? lastExternalApp : nil
        AntigravityQuotaSyncer.syncNowInteractive(returnToApp: returnApp) { [weak self] ok, msg, items in
            guard let self else { return }
            self.isSyncingAntigravityQuota = false
            if !items.isEmpty {
                self.antigravityQuotas = items
            }
            self.showToast(msg, isWarning: !ok, duration: ok ? 2.6 : 5.5)
        }
    }

    func isEffectivelyRunning(_ session: AgentSessionItem) -> Bool {
        session.state == .running || optimisticRunningSessionIds.contains(session.id)
    }

    var runningCount: Int {
        sessions.filter { isEffectivelyRunning($0) }.count
    }

    /// 当前同时处于运行中的各家 AI 厂商（按活跃顺序去重），用于折叠态左耳多色微光波形
    var runningVendors: [AgentVendor] {
        if demoAnimationsActive {
            return [.claude, .codex, .antigravity]
        }
        var seen = Set<AgentVendor>()
        var result: [AgentVendor] = []
        for s in sessions where isEffectivelyRunning(s) {
            if seen.insert(s.vendor).inserted {
                result.append(s.vendor)
            }
        }
        return result
    }

    func markOptimisticRunning(sessionId: String?, duration: TimeInterval = 4.5) {
        guard let sid = sessionId, !sid.isEmpty else { return }
        optimisticRunningWorkItems[sid]?.cancel()
        optimisticRunningSessionIds.insert(sid)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.optimisticRunningSessionIds.remove(sid)
                self?.optimisticRunningWorkItems.removeValue(forKey: sid)
            }
        }
        optimisticRunningWorkItems[sid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// 唯一真源：当前真正卡住待拍板/审批的非子工人、非运行中会话（orcaNeedsYouCount、openUrgentBanner、isSessionPendingReview 与 detectNewReplies 四处口径 100% 统一，杜绝点开 🔔 2 后 2 秒原地蒸发 #1）
    var actionableUrgentSessions: [AgentSessionItem] {
        sessions
            .filter { !$0.orcaIsBotWorker && $0.state != .running && ($0.orcaNeedsYouTitle != nil || $0.state == .waitingApproval) }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    var orcaNeedsYouCount: Int {
        actionableUrgentSessions.filter { $0.orcaNeedsYouTitle != nil }.count
    }

    /// 持久化队列留存唯一真源：凡仍处于有效待拍板 / 等待审批 / 手动钉住 / 活跃报错的非子工人、非运行中会话，
    /// 永久豁免常规 24h/30m TTL、临时无终稿核销与 10 条上限裁剪，彻底杜绝打开「需你拍板」数秒后最右侧旧任务被后台刷新蒸发
    func isPersistentPendingSession(_ session: AgentSessionItem, now: Date = Date()) -> Bool {
        if isSessionPinned(session.id) { return true }
        guard !session.orcaIsBotWorker, session.state != .running else { return false }
        if isSessionReviewConfirmed(session) { return false }
        if session.orcaNeedsYouTitle != nil || session.state == .waitingApproval { return true }
        if session.lastErrorText != nil && (session.orcaUnread || now.timeIntervalSince(session.lastActivity) < 12 * 3600) {
            return true
        }
        return false
    }

    func isSessionPinned(_ sessionId: String) -> Bool {
        pinnedSessionIds.contains(sessionId)
    }

    func togglePinSession(_ session: AgentSessionItem) {
        if pinnedSessionIds.contains(session.id) {
            pinnedSessionIds.remove(session.id)
            persistReviewState()
            showToast("已取消钉住「\(shortToastTitle(session.title))」", duration: 1.6)
        } else {
            pinnedSessionIds.insert(session.id)
            // 手动钉住时，清掉该轮旧的已确认标记，确保立刻进「待处理」
            confirmedReviewFingerprints.removeValue(forKey: session.id)
            persistReviewState()
            showToast("已钉入「待处理」：「\(shortToastTitle(session.title))」", duration: 1.8)
        }
    }

    private func shortToastTitle(_ title: String) -> String {
        let clean = title
            .replacingOccurrences(of: "「", with: "[")
            .replacingOccurrences(of: "」", with: "]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count <= 14 ? clean : String(clean.prefix(13)) + "…"
    }

    func replyFingerprint(for session: AgentSessionItem) -> String {
        let body = (session.finalTurnReply ?? session.latestReply ?? session.lastSummaryParagraph ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String = {
            if !body.isEmpty {
                return "len:\(body.count):p:\(body.prefix(48)):s:\(body.suffix(32))"
            }
            return "ts:\(Int(session.lastActivity.timeIntervalSince1970))"
        }()
        if let nyFp = session.orcaNeedsYouFingerprint, !nyFp.isEmpty {
            return "ny:\(nyFp)|\(base)"
        }
        return base
    }

    /// 判断某会话本轮回复是否属于真正卡住等用户的「真决策/真提问」（排除 Bot 子工人与纯汇报；Bot 主聊天在 24h 内提出明确 A/B/C 或回复指令时，看过一眼未确认前同样保留在待处理）
    func isDecisionTurn(_ session: AgentSessionItem) -> Bool {
        if session.orcaIsBotWorker { return false }
        if session.orcaNeedsYouTitle != nil || session.state == .waitingApproval { return true }
        guard let reply = session.finalTurnReply ?? session.latestReply, !reply.isEmpty else { return false }
        return AgentCollectors.needsUserReplyDecision(reply)
    }

    /// 判断某未读纯汇报是否具备实质内容（排除 22 字「收到，随时告诉我」类纯礼貌句）
    func isSubstantiveFyiReply(_ session: AgentSessionItem) -> Bool {
        if session.orcaIsBotWorker { return false }
        let body = (session.finalTurnReply ?? session.latestReply ?? session.conciseSummaryLine ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty { return true } // 尚未拉取正文时先按 Orca 官方未读保守保留
        if body.count < 32 {
            let trivialStarts = ["收到", "好的", "明白", "已收到", "了解", "ok"]
            if trivialStarts.contains(where: { body.lowercased().hasPrefix($0) }) { return false }
        }
        return true
    }

    func isSessionReviewConfirmed(_ session: AgentSessionItem) -> Bool {
        guard let confirmed = confirmedReviewFingerprints[session.id] else { return false }
        return confirmed == replyFingerprint(for: session)
    }

    func isEffectiveUnread(_ session: AgentSessionItem) -> Bool {
        guard session.orcaUnread, !session.orcaIsBotWorker else { return false }
        return !isSessionReviewConfirmed(session)
    }

    /// Tier 1（待处理 · 强锁留）：仅包含「手动📌钉住」「Bot 需拍板」「待交互」与「明确等你回复/放行的非子工人会话」
    func isSessionPendingReview(_ session: AgentSessionItem) -> Bool {
        if isSessionPinned(session.id) { return true }
        guard !session.orcaIsBotWorker, session.state != .running else { return false }
        if session.orcaNeedsYouTitle != nil || session.state == .waitingApproval { return true }
        if isSessionReviewConfirmed(session) { return false }
        if settings.requireManualReviewConfirm, pendingReviewFingerprints[session.id] != nil {
            return true
        }
        return isEffectiveUnread(session) && isDecisionTurn(session)
    }

    /// 是否属于「待处理」筛选（Tier 1 唯一真源）
    func needsUserReview(_ session: AgentSessionItem) -> Bool {
        isSessionPendingReview(session)
    }

    /// 执行报错异常的活跃会话（非子工人、非运行中、未手动确认，且未读或 12h 内报错，独立告警绝不静默失踪）
    var errorSessions: [AgentSessionItem] {
        let now = Date()
        return sessions.filter { s in
            !s.orcaIsBotWorker
                && s.state != .running
                && s.lastErrorText != nil
                && !isSessionReviewConfirmed(s)
                && (s.orcaUnread || now.timeIntervalSince(s.lastActivity) < 12 * 3600)
        }.sorted { $0.lastActivity > $1.lastActivity }
    }

    var errorSessionCount: Int { errorSessions.count }

    /// Tier 2（纯汇报新完成知会）：未读或后台刚完成、非子工人、非运行中、非报错、非真卡点且有实质交付内容 → 右耳轻入口 + 单行折叠知会条，看过 Orca 或点「知道了」自动消掉
    var fyiCompletedSessions: [AgentSessionItem] {
        let now = Date()
        return sessions.filter { s in
            guard !s.orcaIsBotWorker,
                  s.state != .running,
                  s.lastErrorText == nil,
                  !isSessionPendingReview(s),
                  !isSessionReviewConfirmed(s),
                  isSubstantiveFyiReply(s) else { return false }
            if isEffectiveUnread(s) { return true }
            if let rec = recentFyiFingerprints[s.id],
               rec.fp == replyFingerprint(for: s),
               now.timeIntervalSince(rec.at) < 1800 {
                return true
            }
            return false
        }.sorted { $0.lastActivity > $1.lastActivity }
    }

    var fyiCompletedCount: Int { fyiCompletedSessions.count }

    /// 松鼠庆功用：当前所有「完成事件」的唯一标识（会话 ID + 回复指纹 / 回合令牌）。
    /// 按事件而非数量判断新完成，「一条读完、一条新完成」及「同一会话再次完成新一轮回复」都能精准识别；只在内存中比较，不外发
    var completionEventKeys: Set<String> {
        var keys = Set(recentCompletionTokens)
        let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let bellIds = Set(sessions.filter { $0.orcaNeedsYouTitle != nil || $0.state == .waitingApproval }.map(\.id))
        let errorIds = Set(errorSessions.map(\.id))
        func add(_ id: String, suffix: String? = nil) {
            guard !bellIds.contains(id), !errorIds.contains(id) else { return }
            if let suffix, !suffix.isEmpty {
                keys.insert("\(id)#\(suffix)")
            }
            if let s = byId[id] {
                keys.insert("\(id)#\(replyFingerprint(for: s))")
            } else if suffix == nil {
                keys.insert("\(id)#pending")
            }
        }
        for b in pendingReplies where !b.isErrorAlert { add(b.sessionItemId, suffix: "reply:\(b.id)") }
        for s in sessions where isSessionPendingReview(s) { add(s.id) }
        for s in fyiCompletedSessions { add(s.id) }
        return keys
    }

    private func recordCompletionToken(_ token: String) {
        recentCompletionTokens.append(token)
        if recentCompletionTokens.count > 64 {
            recentCompletionTokens.removeFirst(recentCompletionTokens.count - 64)
        }
        completionEventRevision &+= 1
    }

    func dismissFyiSession(_ session: AgentSessionItem) {
        recentFyiFingerprints.removeValue(forKey: session.id)
        confirmedReviewFingerprints[session.id] = replyFingerprint(for: session)
        persistReviewState()
    }

    func dismissAllFyiSessions() {
        let list = fyiCompletedSessions
        guard !list.isEmpty else { return }
        for s in list {
            recentFyiFingerprints.removeValue(forKey: s.id)
            confirmedReviewFingerprints[s.id] = replyFingerprint(for: s)
        }
        persistReviewState()
        isFyiStripExpanded = false
        showToast("已清空 \(list.count) 条纯汇报知会", duration: 1.8)
    }

    private func persistReviewState() {
        let defaults = PineNotchPaths.defaults
        if confirmedReviewFingerprints.count > 120 {
            let keepKeys = Set(sessions.map(\.id)).union(pendingReviewFingerprints.keys).union(pinnedSessionIds)
            confirmedReviewFingerprints = confirmedReviewFingerprints.filter { keepKeys.contains($0.key) }
        }
        defaults.set(pendingReviewFingerprints, forKey: "pinenotch.pendingReview.v1")
        defaults.set(confirmedReviewFingerprints, forKey: "pinenotch.confirmedReview.v1")
        defaults.set(Array(pinnedSessionIds), forKey: "pinenotch.pinnedSessions.v1")
    }

    /// 同步 Tier 1「待处理」持久化队列：
    /// - 自动清除已关闭/消失的幽灵会话、超过 24h 的旧待办、以及全部 Bot 后台子工人与纯汇报
    /// - 仅将真正卡在用户手里的决策/提问锁入队列，看过标签页不丢，直到回复或点「✓ 确认」
    private func syncPendingReviews(in latestSessions: [AgentSessionItem]) {
        guard settings.requireManualReviewConfirm else {
            if !pendingReviewFingerprints.isEmpty {
                pendingReviewFingerprints.removeAll()
                persistReviewState()
            }
            return
        }

        let now = Date()
        var changed = false
        didBootstrapReviews = true
        let liveMap = Dictionary(latestSessions.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.lastActivity >= b.lastActivity ? a : b })

        // 1) 自动清理已在 Orca 关闭/归档的幽灵会话 ID（绝不无限堆历史死条目）
        for staleId in Array(pendingReviewFingerprints.keys) where liveMap[staleId] == nil {
            pendingReviewFingerprints.removeValue(forKey: staleId)
            changed = true
        }

        // 2) 仅同步存活会话中的 Tier 1 真决策/提问
        for s in latestSessions {
            if s.state == .running {
                if pendingReviewFingerprints.removeValue(forKey: s.id) != nil { changed = true }
                if confirmedReviewFingerprints.removeValue(forKey: s.id) != nil { changed = true }
                continue
            }

            // Bot 后台子工人彻底静音，不进用户待处理收件箱
            if s.orcaIsBotWorker {
                if pendingReviewFingerprints.removeValue(forKey: s.id) != nil { changed = true }
                continue
            }

            let fp = replyFingerprint(for: s)
            if confirmedReviewFingerprints[s.id] == fp {
                if pendingReviewFingerprints.removeValue(forKey: s.id) != nil { changed = true }
                continue
            }

            let age = now.timeIntervalSince(s.lastActivity)
            let decisionNeeded = isDecisionTurn(s)
            if decisionNeeded && (s.orcaNeedsYouTitle != nil || s.state == .waitingApproval || age < 24 * 3600) {
                if pendingReviewFingerprints[s.id] != fp {
                    pendingReviewFingerprints[s.id] = fp
                    changed = true
                }
            } else {
                // 纯汇报 / 超过 24h 自动退出强锁队列（若用户想留，可用「📌 钉住」独立常驻）
                if pendingReviewFingerprints.removeValue(forKey: s.id) != nil {
                    changed = true
                }
            }
        }

        if changed {
            persistReviewState()
        }
    }

    func confirmSessionReview(for session: AgentSessionItem, silent: Bool = false) {
        confirmSessionReview(
            sessionId: session.id,
            fingerprint: replyFingerprint(for: session),
            title: session.title,
            silent: silent
        )
    }

    func confirmSessionReview(sessionId: String, fingerprint: String? = nil, title: String? = nil, silent: Bool = false) {
        let rawLive = rawSessions.first(where: { $0.id == sessionId })
        let wasNeedsYou = (rawLive?.orcaNeedsYouTitle != nil)
        let resolvedFp: String = {
            if let fp = fingerprint, !fp.isEmpty { return fp }
            if let live = rawLive ?? sessions.first(where: { $0.id == sessionId }) {
                return replyFingerprint(for: live)
            }
            if let existing = pendingReviewFingerprints[sessionId] { return existing }
            return "confirmed:\(Int(Date().timeIntervalSince1970))"
        }()

        confirmedReviewFingerprints[sessionId] = resolvedFp
        pendingReviewFingerprints.removeValue(forKey: sessionId)
        pinnedSessionIds.remove(sessionId)
        persistReviewState()

        let hadBanner = pendingReplies.contains { $0.sessionItemId == sessionId }
        if hadBanner {
            pendingReplies.removeAll { $0.sessionItemId == sessionId }
            reconcileBannerAfterQueueMutation()
        }

        if !silent {
            if wasNeedsYou {
                showToast("已暂缓提醒「\(shortToastTitle(title ?? "该拍板"))」（Orca 有新进展自动复现）", duration: 2.2)
            } else {
                showToast("已确认完成「\(shortToastTitle(title ?? "该会话"))」", duration: 1.8)
            }
        }
    }

    func confirmAllPendingReviews() {
        var count = 0
        for s in sessions where isSessionPendingReview(s) && s.orcaNeedsYouTitle == nil && s.state != .waitingApproval {
            confirmedReviewFingerprints[s.id] = replyFingerprint(for: s)
            pendingReviewFingerprints.removeValue(forKey: s.id)
            pinnedSessionIds.remove(s.id)
            count += 1
        }
        for b in pendingReplies {
            let fp = pendingReviewFingerprints[b.sessionItemId]
                ?? "len:\(b.fullReply.count):p:\(b.fullReply.prefix(48)):s:\(b.fullReply.suffix(32))"
            confirmedReviewFingerprints[b.sessionItemId] = fp
            pendingReviewFingerprints.removeValue(forKey: b.sessionItemId)
            pinnedSessionIds.remove(b.sessionItemId)
            count += 1
        }
        pendingReviewFingerprints.removeAll()
        persistReviewState()
        dismissAllReplyBanners()
        if count > 0 {
            showToast("已全部确认完成", duration: 2.0)
        }
    }

    var orcaUnreadSessionCount: Int {
        sessions.filter { isEffectiveUnread($0) }.count
    }

    /// 折叠态右耳绿色气泡计数：仅统计 Tier 1「待处理（排除 🔔 拍板与 ⚠️ 报错，严格去重不重复计数）」+ 手动钉住，绝不被纯汇报和子工人刷爆
    var totalUnreadCount: Int {
        var ids = Set<String>()
        let bellSessionIds = Set(sessions.filter { $0.orcaNeedsYouTitle != nil || $0.state == .waitingApproval }.map(\.id))
        let errorIds = Set(errorSessions.map(\.id))
        for b in pendingReplies where !b.isErrorAlert && !bellSessionIds.contains(b.sessionItemId) && !errorIds.contains(b.sessionItemId) {
            ids.insert(b.sessionItemId)
        }
        for s in sessions where isSessionPendingReview(s) && !bellSessionIds.contains(s.id) && !errorIds.contains(s.id) {
            ids.insert(s.id)
        }
        return ids.count
    }

    /// 当前前台是否停留在非 Orca 的独立客户端（独立 Antigravity / Claude / ChatGPT·Codex），用于折叠态清晰区分宿主归属
    var isFocusedOnStandaloneClient: Bool {
        guard !isFocusedOnEmptyOrca else { return false }
        if isFrontmostAppStandaloneClient { return true }
        if let f = focusedSession { return !f.isOrcaSession }
        return focusedVendor != nil
    }

    /// 当前主上下文是否属于 Orca 宿主（用于折叠态左耳展示 Orca 宿主徽标）
    var isPrimaryOrcaHost: Bool {
        guard OrcaBridge.isOrcaRunning() else { return false }
        if isFocusedOnStandaloneClient { return false }
        if isFocusedOnEmptyOrca { return true }
        if let f = focusedSession { return f.isOrcaSession }
        return sessions.contains(where: { $0.isOrcaSession })
    }

    /// 当前前台聚焦会话自身是否正在运行（用于收起态右耳，防止把后台 Orca 波形串台到 90h 前独立静态会话上）
    var isFocusedSessionRunning: Bool {
        focusedSession?.state == .running
    }

    var activeApproval: PendingApprovalRequest? { pendingApprovals.first }
    var activeQuestion: PendingQuestionRequest? { pendingQuestions.first }
    /// 真实待处理阻塞提醒（仅审批/提问，不包含打字态，避免打字时在「会话」Tab 上亮假橙点）
    var hasBlockingAlert: Bool { activeApproval != nil || activeQuestion != nil }
    var hasBlockingInteraction: Bool { hasBlockingAlert || isTypingReply }

    /// 是否存在需要 macOS 辅助功能权限才能自动发送的非 Orca 原生会话
    var hasNonOrcaSessions: Bool {
        sessions.contains { !$0.isOrcaSession }
    }

    /// 是否存在包含多标签页的非 Bot Orca 工作区（完全读取内存状态与后台采集快照，主线程零 SQLite I/O）
    var hasMultiTabOrcaWorktrees: Bool {
        if hasMultiTabNonBotWorktreeFromDB { return true }
        var counts: [String: Int] = [:]
        for s in sessions where s.isOrcaSession && !s.orcaIsBot {
            if let wt = s.orcaWorktreeId, !wt.isEmpty, !wt.hasPrefix("folder:") {
                let next = counts[wt, default: 0] + 1
                if next >= 2 { return true }
                counts[wt] = next
            }
        }
        return false
    }

    /// 当前是否存在任一需要辅助功能权限的真实场景（独立客户端自动发送 / Orca 多标签精准切页）
    var needsAccessibilityPermissionPrompt: Bool {
        hasNonOrcaSessions || hasMultiTabOrcaWorktrees
    }

    /// 当前前台焦点会话对象（支持超出前 8 条的会话实时快照）
    var focusedSession: AgentSessionItem? {
        if let fid = focusedSessionId, let hit = sessions.first(where: { $0.id == fid }) {
            return hit
        }
        if let snap = focusedSessionSnapshot {
            return projectSession(snap)
        }
        if let fv = focusedVendor {
            return sessions.first(where: { $0.vendor == fv })
        }
        return nil
    }

    /// 收起态右耳高水位目标：优先当前前台焦点会话；若明确停在 Orca 空白工作区/空 Chat Tab 则返回 nil（绝不回退报老客户端红档）
    var highestContextSession: AgentSessionItem? {
        if isFocusedOnEmptyOrca { return nil }
        if let focused = focusedSession, focused.contextWindowTokens > 0 {
            return focused
        }
        let w = settings.contextWarnPercent
        let c = settings.contextCriticalPercent
        if let danger = sessions.first(where: { $0.effectiveSentinelLevel(warn: w, critical: c) == "danger" }) { return danger }
        if let warn = sessions.first(where: {
            let l = $0.effectiveSentinelLevel(warn: w, critical: c)
            return l == "warn" || l == "drift"
        }) { return warn }
        return sessions.max { $0.contextRatio < $1.contextRatio }
    }

    var primaryActiveVendor: AgentVendor {
        if let a = activeApproval { return a.vendor }
        if let q = activeQuestion { return q.vendor }
        if let running = sessions.first(where: { isEffectivelyRunning($0) }) { return running.vendor }
        if let focused = focusedSession { return focused.vendor }
        if let reply = newReplyBanner { return reply.vendor }
        if let ctx = contextBanner { return ctx.session.vendor }
        if let done = completionNotice { return done.vendor }
        return sessions.first?.vendor ?? .antigravity
    }

    var primaryActiveState: AgentRunState {
        if activeApproval != nil || activeQuestion != nil { return .waitingApproval }
        if runningCount > 0 { return .running }
        if hasUnseenCompletion || newReplyBanner != nil || completionNotice != nil { return .completed }
        if let focused = focusedSession { return focused.state }
        return sessions.first?.state ?? .idle
    }

    func start() {
        HookBridgeInstaller.installHooks()
        hookServer.onActivity = { [weak self] activity in
            Task { @MainActor in self?.handleLiveActivity(activity) }
        }
        hookServer.onApprovalRequest = { [weak self] req in
            Task { @MainActor in self?.handleApprovalRequest(req) }
        }
        hookServer.onQuestionRequest = { [weak self] qReq in
            Task { @MainActor in self?.handleQuestionRequest(qReq) }
        }
        hookServer.onPendingCancelled = { [weak self] reqId in
            Task { @MainActor in
                guard let self else { return }
                self.pendingApprovals.removeAll { $0.id == reqId }
                self.pendingQuestions.removeAll { $0.id == reqId }
                if self.pendingApprovals.isEmpty && self.pendingQuestions.isEmpty && self.presentationMode.isBanner {
                    self.onRequestCollapse?()
                }
            }
        }
        hookServer.start()
        orcaWatcher.onSignalChange = { [weak self] signal in
            Task { @MainActor in
                self?.handleOrcaRealtimeSignal(signal)
            }
        }
        orcaWatcher.start()
        clipboard.start()

        refreshNow(forceQuota: true, forceOrcaFresh: true)
        rescheduleTimer(force: true)
        startFocusTracking()
        updateChecker.scheduleStartupAutoCheck()
    }

    func stop() {
        updateChecker.cancelScheduledCheck()
        orcaWatcher.stop()
        timer?.invalidate()
        timer = nil
        currentTimerInterval = 0
        focusTimer?.invalidate()
        focusTimer = nil
        if let obs = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivateObserver = nil
        }
        clipboard.stop()
        for req in pendingApprovals { req.respond(.deny) }
        pendingApprovals.removeAll()
        for q in pendingQuestions { q.skip() }
        pendingQuestions.removeAll()
        hookServer.stop()
    }

    func setPresentationMode(_ mode: NotchPresentationMode) {
        guard presentationMode != mode else { return }
        presentationMode = mode
        switch mode {
        case .expanded:
            let hadUnseen = hasUnseenCompletion
            isPrehover = false
            hasUnseenCompletion = false
            bannerReplyScope = .all
            whisperBorderOpacity = 0.0
            preferContextBanner = false
            preferCompletionBanner = false
            completionNotice = nil
            if hadUnseen && !showSettingsOverlay && selectedTab != .sessions {
                selectedTab = .sessions
            }
            refreshAccessibilityTrust()
            // 避开 120Hz 展开弹簧动画前 300ms 黄金渲染期，动画落定后再补刷数据，彻底消除首帧掉帧卡顿
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                guard let self, self.presentationMode == .expanded else { return }
                self.pollFrontmostFocus(triggerPopup: false, forceOrcaRefresh: true)
                self.refreshNow(forceOrcaFresh: true)
            }
        case .banner:
            isPrehover = false
            whisperBorderOpacity = 0.0
        case .whisper:
            isPrehover = false
        case .collapsed:
            // 收起时只清瞬时提示，绝不清空待回复队列 pendingReplies，防止用户没来得及回复就丢失
            whisperNotice = nil
            whisperBorderOpacity = 0.0
            bannerReplyScope = .all
            if leftEarQuickFilterActive {
                leftEarQuickFilterActive = false
                sessionFilter = .all
            }
            completionNotice = nil
            contextBanner = nil
            preferContextBanner = false
            preferCompletionBanner = false
            showSettingsOverlay = false
            isViewingFullReply = false
            isTypingReply = false
            expandedReplyComposerIds.removeAll()
        }
        rescheduleTimer()
    }

    func toggleSessionDetail(_ id: String) {
        expandedSessionId = (expandedSessionId == id) ? nil : id
    }

    /// 展开态首帧智能预估高度（精准按实际渲染的可见条数/折叠态估算，杜绝首帧虚高留下大块黑底）
    func estimatedExpandedHeight(minHeight: CGFloat, maxHeight: CGFloat, headerHeight: CGFloat) -> CGFloat {
        let filterBarH: CGFloat = (!showSettingsOverlay && selectedTab == .sessions && !sessions.isEmpty) ? 34 : 0
        let chromeBase = headerHeight + 1 + filterBarH + ((!isAccessibilityTrusted && needsAccessibilityPermissionPrompt && !showSettingsOverlay && selectedTab == .sessions) ? 36 : 0)
        let paddingVertical: CGFloat = 18
        let estimatedContent: CGFloat = {
            if showSettingsOverlay { return 460 }
            switch selectedTab {
            case .sessions:
                var h: CGFloat = 0
                if activeApproval != nil { h += 165 }
                else if activeQuestion != nil { h += 240 }
                if sessionFilter == .all && activeReplyBanner != nil {
                    h += isReplyBannerCollapsed ? 48 : 206
                }
                if sessionFilter == .all && !fyiCompletedSessions.isEmpty {
                    h += isFyiStripExpanded ? CGFloat(36 + fyiCompletedSessions.count * 40) : 36
                }
                let visibleList: [AgentSessionItem] = {
                    switch sessionFilter {
                    case .all:
                        if isQuietSessionsExpanded { return sessions }
                        let spotlight = sessions.filter { s in
                            s.id == focusedSession?.id || s.id == expandedSessionId
                                || isEffectivelyRunning(s) || s.state == .waitingApproval
                                || s.orcaNeedsYouTitle != nil || isSessionPendingReview(s) || isSessionPinned(s.id)
                                || s.contextPercent >= settings.contextWarnPercent
                        }
                        return spotlight.isEmpty ? Array(sessions.prefix(3)) : spotlight
                    case .pendingReview: return sessions.filter { needsUserReview($0) }
                    case .running: return sessions.filter { isEffectivelyRunning($0) }
                    case .bots: return sessions.filter { $0.orcaIsBot }
                    }
                }()
                if visibleList.isEmpty && (sessionFilter != .all || (activeReplyBanner == nil && fyiCompletedSessions.isEmpty)) {
                    h += 96
                } else {
                    h += CGFloat(visibleList.count) * 46 + CGFloat(max(0, visibleList.count - 1)) * 8
                    if sessionFilter == .all && !isQuietSessionsExpanded && sessions.count > visibleList.count {
                        h += 38
                    }
                    if expandedSessionId != nil { h += 156 }
                }
                return h
            case .quotas:
                return 520
            case .shelf:
                return shelf.items.isEmpty ? 148 : (72 + CGFloat(shelf.items.count) * 56)
            }
        }()
        return max(minHeight, min(maxHeight, ceil(chromeBase + paddingVertical + estimatedContent)))
    }

    func dismissIdleSessions() {
        let idleList = sessions.filter { $0.state == .idle }
        guard !idleList.isEmpty else { return }
        for item in idleList {
            dismissedSessions[item.id] = item.lastActivity
            if expandedSessionId == item.id { expandedSessionId = nil }
        }
        showToast("已清理 \(idleList.count) 条静默会话")
    }

    // MARK: - 通用上下文管理动作（交接摘要 / 压缩 / 新会话接续，支持「直接发送」与「仅复制」）

    func performSentinelHandoff(for item: AgentSessionItem, sendDirectly: Bool) {
        let prompt = ContextSummaryEngine.handoffPrompt()
        deliverPrompt(
            vendor: item.vendor,
            cwd: item.cwd,
            text: prompt,
            sendDirectly: sendDirectly,
            copyToast: "已复制交接摘要指令 ✓",
            targetTitle: item.title,
            targetSessionId: item.id,
            targetRawSessionId: item.rawSessionId
        )
    }

    func performSentinelCompact(for item: AgentSessionItem, sendDirectly: Bool) {
        // 仅对非 Orca 的原生 Codex 桌面端（ChatGPT.app）拦截 /compact；Orca 托管 Codex 会话放行
        if !item.isOrcaSession && item.vendor == .codex && sendDirectly && DirectReplyExecutor.isCodexDesktopRunning() {
            showToast("Codex 桌面端无 /compact 命令（系统自动压缩），长对话请直接点「摘要」或「新会话」", isWarning: true, duration: 5.5)
            return
        }
        let prompt = ContextSummaryEngine.compactPrompt(vendor: item.vendor)
        deliverPrompt(
            vendor: item.vendor,
            cwd: item.cwd,
            text: prompt,
            sendDirectly: sendDirectly,
            copyToast: "已复制 /compact 压缩指令 ✓",
            targetTitle: item.title,
            targetSessionId: item.id,
            targetRawSessionId: item.rawSessionId
        )
    }

    func performStartNewSession(for item: AgentSessionItem, sendDirectly: Bool) {
        if sendDirectly && isDeliveringReply {
            showToast("正在发送上一条指令，请稍候…", duration: 1.8)
            return
        }
        let prompt = ContextSummaryEngine.continueSessionPrompt(
            title: item.title,
            summary: item.lastSummaryParagraph ?? item.conciseSummaryLine
        )
        if sendDirectly {
            // Orca 托管会话：直接走 `orca agent launch` 在 Orca 内新开干净会话并自动发送接续词
            if item.isOrcaSession {
                isTypingReply = false
                isDeliveringReply = true
                onRequestCollapseWithoutRestore?()
                OrcaBridge.launchNewSession(
                    vendor: item.vendor,
                    worktreeId: item.orcaWorktreeId,
                    cwd: item.cwd,
                    prompt: prompt
                ) { [weak self] ok, msg in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.isDeliveringReply = false
                        self.showToast(msg, isWarning: !ok, duration: ok ? 3.0 : 6.0)
                        if !ok { self.onRequestExpandFull?() }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                            self?.refreshNow()
                        }
                    }
                }
                return
            }

            guard isAccessibilityTrusted else {
                DirectReplyExecutor.copyOnly(prompt)
                showToast("未授辅助功能权限，接续词已复制，请新建会话后 ⌘V", isWarning: true, duration: 5.5)
                return
            }
            isTypingReply = false
            isDeliveringReply = true
            onRequestCollapseWithoutRestore?()
            let appToReturn = settings.returnToPreviousAppAfterSend ? lastExternalApp : nil
            DirectReplyExecutor.startNewSessionAndSend(
                vendor: item.vendor,
                cwd: item.cwd,
                text: prompt,
                returnToApp: appToReturn
            ) { [weak self] ok, msg in
                guard let self else { return }
                self.isDeliveringReply = false
                self.showToast(msg, isWarning: !ok, duration: ok ? 2.8 : 6.5)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.refreshNow()
                }
            }
        } else {
            DirectReplyExecutor.copyOnly(prompt)
            showToast("已复制新会话接续词 ✓")
        }
    }

    /// 一键复制已完成回复文本
    func copyReplyText(_ text: String) {
        DirectReplyExecutor.copyOnly(text)
        showToast("已复制回复文本 ✓")
    }

    /// 一键复制回复中的图片到系统剪贴板
    func copyReplyImage(atPath path: String) {
        if DirectReplyExecutor.copyImage(atPath: path) {
            showToast("已复制图片到剪贴板 ✓")
        } else {
            showToast("图片读取失败")
        }
    }

    /// 从目标会话标识中解析 Orca Session ID（命中时走官方确定性 `orca agent send`，0 切窗后台直发）
    private func resolveOrcaSession(targetSessionId: String?, targetRawSessionId: String?) -> (orcaSessionId: String, worktreeId: String?)? {
        if let sid = targetSessionId {
            if let matched = sessions.first(where: { $0.id == sid }), let osid = matched.orcaSessionId {
                return (osid, matched.orcaWorktreeId)
            }
            if sid.hasPrefix("orca:") {
                let raw = String(sid.dropFirst(5))
                if !raw.isEmpty { return (raw, nil) }
            }
        }
        if let raw = targetRawSessionId, !raw.isEmpty,
           let matched = sessions.first(where: { $0.orcaSessionId == raw }) {
            return (raw, matched.orcaWorktreeId)
        }
        return nil
    }

    /// 灵动岛内直接回复 / 发送指令执行（Orca 会话走官方 CLI 0 切窗直发；其他客户端严格校验目标会话，未确认切到目标会话绝不错发）
    func sendDirectReply(
        vendor: AgentVendor,
        cwd: String?,
        text: String,
        imageAttachments: [DraftImageAttachment] = [],
        sendDirectly: Bool,
        targetTitle: String? = nil,
        targetSessionId: String? = nil,
        targetRawSessionId: String? = nil,
        dismissBannerId: String? = nil,
        interruptNow: Bool = false
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgPaths = imageAttachments.map(\.filePath)
        guard !trimmed.isEmpty || !imgPaths.isEmpty else { return }

        guard sendDirectly else {
            if !trimmed.isEmpty {
                DirectReplyExecutor.copyOnly(trimmed)
                showToast("已复制到剪贴板 ✓")
            } else if let firstImg = imgPaths.first, DirectReplyExecutor.copyImage(atPath: firstImg) {
                showToast("已复制截图到剪贴板 ✓")
            }
            return
        }

        if isDeliveringReply {
            showToast("正在发送上一条指令，请稍候…", duration: 1.8)
            return
        }

        let wasExpandedAtStart = (presentationMode == .expanded)
        let wasBannerAtStart = presentationMode.isBanner

        // Orca 托管会话：纯文字（含带图文字备注）直接走 `orca agent send` 确定性零切窗后台送达！
        if let orca = resolveOrcaSession(targetSessionId: targetSessionId, targetRawSessionId: targetRawSessionId) {
            let isTargetWorking = sessions.first(where: { $0.orcaSessionId == orca.orcaSessionId }).map { isEffectivelyRunning($0) } ?? false
            isTypingReply = false
            isDeliveringReply = true
            onPrepareDeliveryFocus?(false)
            let payload: String = {
                if imgPaths.isEmpty { return trimmed }
                let imgHints = imgPaths.map { "[附件图片: \($0)]" }.joined(separator: "\n")
                return trimmed.isEmpty ? "请查看本地图片：\n\(imgHints)" : "\(trimmed)\n\n\(imgHints)"
            }()
            OrcaBridge.sendMessage(
                orcaSessionId: orca.orcaSessionId,
                text: payload,
                interruptNow: interruptNow
            ) { [weak self] ok, msg in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isDeliveringReply = false
                    self.onFinishDeliveryFocus?()
                    if ok {
                        let finalMsg: String = {
                            if !imgPaths.isEmpty { return "已带图片路径直发至 Orca ✓" }
                            return (isTargetWorking && !interruptNow) ? "正在执行中，已排队将在本轮结束后执行 ✓" : msg
                        }()
                        self.completeReplyDeliverySuccess(
                            targetSessionId: targetSessionId,
                            dismissBannerId: dismissBannerId,
                            successToast: finalMsg,
                            wasExpandedAtStart: wasExpandedAtStart,
                            wasBannerAtStart: wasBannerAtStart,
                            refreshDelay: 0.9
                        )
                    } else {
                        self.showToast(msg, isWarning: true, duration: 6.0)
                        self.onRequestExpandFull?()
                    }
                }
            }
            return
        }

        refreshAccessibilityTrust()
        if !isAccessibilityTrusted {
            if !trimmed.isEmpty {
                DirectReplyExecutor.copyOnly(trimmed)
            } else if let firstImg = imgPaths.first {
                _ = DirectReplyExecutor.copyImage(atPath: firstImg)
            }
            isTypingReply = false
            showToast("未授辅助功能权限：内容已保留并复制到剪贴板，点顶部「去授权」开启后即可自动发送", isWarning: true, duration: 7.5)
            onRequestExpandFull?()
            return
        }

        let resolvedRawId: String? = {
            if let raw = targetRawSessionId, !raw.isEmpty { return raw }
            if let sid = targetSessionId, let idx = sid.firstIndex(of: ":") {
                return String(sid[sid.index(after: idx)...])
            }
            return nil
        }()

        isTypingReply = false
        isDeliveringReply = true
        // 全展开态原地停留 + 临时穿透鼠标事件确保不拦截后台/GUI 投递；单卡轻弹态保持原有流畅反馈
        onPrepareDeliveryFocus?(true)
        let appToReturn = settings.returnToPreviousAppAfterSend ? lastExternalApp : nil
        let preferSilent = settings.preferSilentBackgroundSend
        DirectReplyExecutor.sendCompositeToAgentWindow(
            vendor: vendor,
            cwd: cwd,
            text: trimmed,
            imagePaths: imgPaths,
            targetTitle: targetTitle,
            targetRawSessionId: resolvedRawId,
            returnToApp: appToReturn,
            preferSilentBackground: preferSilent
        ) { [weak self] ok, msg in
            guard let self else { return }
            self.isDeliveringReply = false
            self.onFinishDeliveryFocus?()
            if ok {
                self.completeReplyDeliverySuccess(
                    targetSessionId: targetSessionId,
                    dismissBannerId: dismissBannerId,
                    successToast: msg,
                    wasExpandedAtStart: wasExpandedAtStart,
                    wasBannerAtStart: wasBannerAtStart,
                    refreshDelay: 1.2
                )
            } else {
                // 拦截错发时完整保留卡片与已输入草稿，展开提示用户原因
                self.showToast(msg, isWarning: true, duration: 7.0)
                self.onRequestExpandFull?()
            }
        }
    }

    /// 统一全端（Orca / Codex / Claude / Antigravity / GPT）直回发送成功闭环：
    /// 干脆「已发送 ✓」脉冲反馈 → 待回复条顺滑收起 → 乐观激活运行中活体与波形（全展开态不强行关窗，轻弹态确认后吸回刘海）
    private func completeReplyDeliverySuccess(
        targetSessionId: String?,
        dismissBannerId: String?,
        successToast: String,
        wasExpandedAtStart: Bool,
        wasBannerAtStart: Bool,
        refreshDelay: TimeInterval
    ) {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        if let sid = targetSessionId {
            setDraftText("", for: sid)
            clearDraftImages(for: sid)
            confirmSessionReview(sessionId: sid, silent: true)
            markOptimisticRunning(sessionId: sid, duration: 4.5)
        }
        justSentSessionId = targetSessionId
        justSentBannerId = dismissBannerId
        showToast(successToast, isWarning: false, duration: 2.5)

        let holdDelay: TimeInterval = (wasBannerAtStart && !wasExpandedAtStart) ? 0.56 : 0.36
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay) { [weak self] in
            guard let self else { return }
            if let bid = dismissBannerId {
                self.pendingReplies.removeAll { $0.id == bid }
                self.expandedReplyComposerIds.remove(bid)
            }
            if self.justSentBannerId == dismissBannerId {
                self.justSentBannerId = nil
            }
            if self.justSentSessionId == targetSessionId {
                self.justSentSessionId = nil
            }
            // 单卡轻弹态发完后：若当前作用域已空则温柔吸回折叠刘海（绝不越权跳到其他作用域的 🔔 卡片）；若当前作用域仍有下一条则平滑对齐并重算高度
            if wasBannerAtStart && !wasExpandedAtStart {
                self.reconcileBannerAfterQueueMutation(restoreFocusOnCollapse: false)
            } else {
                self.clampActiveReplyIndex()
                if self.pendingReplies.isEmpty { self.hasUnseenCompletion = false }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + refreshDelay) { [weak self] in
            self?.refreshNow(forceOrcaFresh: true)
        }
    }

    func deliverPrompt(
        vendor: AgentVendor,
        cwd: String?,
        text: String,
        sendDirectly: Bool,
        copyToast: String,
        targetTitle: String? = nil,
        targetSessionId: String? = nil,
        targetRawSessionId: String? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if sendDirectly {
            if isDeliveringReply {
                showToast("正在发送上一条指令，请稍候…", duration: 1.8)
                return
            }
            // Orca 托管会话（摘要/压缩/新会话等快捷指令）直接走 `orca agent send` 0 切窗直发，且绝不清空用户的回复草稿与截图
            let wasExpandedAtStart = (presentationMode == .expanded)
            if let orca = resolveOrcaSession(targetSessionId: targetSessionId, targetRawSessionId: targetRawSessionId) {
                let isTargetWorking = sessions.first(where: { $0.orcaSessionId == orca.orcaSessionId }).map { isEffectivelyRunning($0) } ?? false
                isTypingReply = false
                isDeliveringReply = true
                onPrepareDeliveryFocus?(false)
                OrcaBridge.sendMessage(
                    orcaSessionId: orca.orcaSessionId,
                    text: trimmed,
                    interruptNow: false
                ) { [weak self] ok, msg in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.isDeliveringReply = false
                        self.onFinishDeliveryFocus?()
                        if ok {
                            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                            self.markOptimisticRunning(sessionId: targetSessionId, duration: 4.5)
                        }
                        let finalMsg = (ok && isTargetWorking) ? "正在执行中，已排队将在本轮结束后执行 ✓" : msg
                        self.showToast(finalMsg, isWarning: !ok, duration: ok ? 2.6 : 6.0)
                        if !ok { self.onRequestExpandFull?() }
                        else if !wasExpandedAtStart && self.presentationMode.isBanner {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                                guard let self, self.presentationMode.isBanner else { return }
                                self.onRequestCollapseWithoutRestore?()
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            self?.refreshNow()
                        }
                    }
                }
                return
            }

            refreshAccessibilityTrust()
            if !isAccessibilityTrusted {
                DirectReplyExecutor.copyOnly(trimmed)
                isTypingReply = false
                showToast("未授辅助功能权限：指令已复制，点「去授权」开启后即可自动发送（或切回窗口按 ⌘V）", isWarning: true, duration: 7.5)
                onRequestExpandFull?()
                return
            }

            let resolvedRawId: String? = {
                if let raw = targetRawSessionId, !raw.isEmpty { return raw }
                if let sid = targetSessionId, let idx = sid.firstIndex(of: ":") {
                    return String(sid[sid.index(after: idx)...])
                }
                return nil
            }()

            isTypingReply = false
            isDeliveringReply = true
            onPrepareDeliveryFocus?(true)
            let appToReturn = settings.returnToPreviousAppAfterSend ? lastExternalApp : nil
            let preferSilent = settings.preferSilentBackgroundSend
            DirectReplyExecutor.sendToAgentWindow(
                vendor: vendor,
                cwd: cwd,
                text: trimmed,
                targetTitle: targetTitle,
                targetRawSessionId: resolvedRawId,
                returnToApp: appToReturn,
                preferSilentBackground: preferSilent
            ) { [weak self] ok, msg in
                guard let self else { return }
                self.isDeliveringReply = false
                self.onFinishDeliveryFocus?()
                if ok {
                    NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                    self.markOptimisticRunning(sessionId: targetSessionId, duration: 4.5)
                }
                self.showToast(msg, isWarning: !ok, duration: ok ? 2.6 : 7.0)
                if !ok {
                    self.onRequestExpandFull?()
                } else if !wasExpandedAtStart && self.presentationMode.isBanner {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                        guard let self, self.presentationMode.isBanner else { return }
                        self.onRequestCollapseWithoutRestore?()
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.refreshNow()
                }
            }
        } else {
            DirectReplyExecutor.copyOnly(trimmed)
            showToast(copyToast)
        }
    }

    func toggleDemoPrivacyMode() {
        settings.demoPrivacyMode.toggle()
        showToast(
            settings.demoPrivacyMode
                ? "已开启「演示模式」：界面已自动脱敏，所有交互保持真实可用 ✓"
                : "已关闭「演示模式」，恢复显示真实数据",
            duration: 2.6
        )
    }

    func showWhisperNotice(
        vendor: AgentVendor,
        leftText: String? = nil,
        rightText: String,
        tone: NotchWhisperNotice.Tone = .completed,
        sessionId: String? = nil,
        duration: TimeInterval = 2.4
    ) {
        guard presentationMode.isCompactCapsule, !isTypingReply, !hasBlockingAlert else { return }
        whisperNotice = NotchWhisperNotice(
            id: UUID().uuidString,
            vendor: vendor,
            leftText: leftText ?? vendor.rawValue,
            rightText: rightText,
            tone: tone,
            sessionId: sessionId
        )
        onRequestWhisper?(duration)
    }

    func triggerWhisperDemo() {
        let targetSession = sessions.first(where: { $0.id == activeReplyBanner?.sessionItemId })
            ?? focusedSession
            ?? sessions.first
        let vendor = targetSession?.vendor ?? primaryActiveVendor
        showWhisperNotice(
            vendor: vendor,
            leftText: vendor.rawValue,
            rightText: "已完成 ✓",
            tone: .completed,
            sessionId: targetSession?.id,
            duration: 2.6
        )
    }

    /// 仅限隔离开发验收（PINENOTCH_HOME + PINENOTCH_DEV_CELEBRATE_FLOW=1）：
    /// 注入一条「待你回复」新完成事件 + 触发 Whisper「待你回复 ✓」，验证 Whisper 缩回露出 💬 后在常驻 🔔 下自动摘果庆功
    func triggerDevCelebrateFlowDemo() {
        didBootstrapReplies = true
        let sid = "dev-celebrate:\(UUID().uuidString.prefix(8))"
        let banner = NewReplyBanner(
            id: UUID().uuidString,
            sessionItemId: sid,
            rawSessionId: sid,
            vendor: .antigravity,
            title: "Demo Task",
            cwd: nil,
            summaryParagraph: "任务已完成，请确认下一步。",
            fullReply: "任务已完成，请确认下一步？",
            imagePaths: [],
            recommendation: .none,
            contextLabel: nil,
            orcaSessionId: nil,
            orcaWorktreeId: nil,
            orcaBadgeText: nil,
            needsUserReply: true,
            timestamp: Date()
        )
        pendingReplies.insert(banner, at: 0)
        recordCompletionToken("reply:\(banner.id)")
        showWhisperNotice(
            vendor: .antigravity,
            leftText: "Antigravity",
            rightText: "待你回复 ✓",
            tone: .completed,
            sessionId: sid,
            duration: 2.0
        )
    }

    /// 全局快捷键盲操呼出准备：自动定位到最新待回复条或焦点/活跃会话并触发输入框自动聚焦
    func prepareBlindQuickReply() -> Bool {
        showSettingsOverlay = false
        selectedTab = .sessions
        sessionFilter = .all

        if let reply = activeReplyBanner {
            isReplyBannerCollapsed = false
            expandedReplyComposerIds.insert(reply.id)
            activeDraftSessionKey = reply.sessionItemId
            replyFocusTargetSessionKey = reply.sessionItemId
            replyFocusRequestId = UUID()
            return true
        }
        if let target = focusedSession ?? sessions.first {
            expandedSessionId = target.id
            activeDraftSessionKey = target.id
            replyFocusTargetSessionKey = target.id
            replyFocusRequestId = UUID()
            return true
        }
        return false
    }

    /// 解析指定 sessionId 对应的拖拽直贴目标元数据（供顶部动态提示与精准落卡共用）
    func dropReplyTargetInfo(for sessionId: String) -> (sessionId: String, title: String, vendor: AgentVendor, isBot: Bool, isBotHome: Bool)? {
        if let s = sessions.first(where: { $0.id == sessionId }) ?? (focusedSession?.id == sessionId ? focusedSession : nil) {
            return (s.id, s.title, s.vendor, s.orcaIsBot, s.orcaIsBotHome)
        }
        if let reply = pendingReplies.first(where: { $0.sessionItemId == sessionId }) {
            return (reply.sessionItemId, reply.title, reply.vendor, false, false)
        }
        return nil
    }

    /// 拖文件/截图进入刘海时，「直贴给 AI」右半区默认目标会话解析（当前在填/展开 > 最新待回复 > 焦点会话 > 首位会话）
    var preferredDropReplyTarget: (sessionId: String, title: String, vendor: AgentVendor)? {
        if let activeKey = activeDraftSessionKey,
           let s = sessions.first(where: { $0.id == activeKey }) ?? (focusedSession?.id == activeKey ? focusedSession : nil) {
            return (s.id, s.title, s.vendor)
        }
        if let expId = expandedSessionId,
           let s = sessions.first(where: { $0.id == expId }) ?? (focusedSession?.id == expId ? focusedSession : nil) {
            return (s.id, s.title, s.vendor)
        }
        if let reply = activeReplyBanner {
            return (reply.sessionItemId, reply.title, reply.vendor)
        }
        if let f = focusedSession {
            return (f.id, f.title, f.vendor)
        }
        if let first = sessions.first {
            return (first.id, first.title, first.vendor)
        }
        return nil
    }

    func handleDroppedFiles(_ urls: [URL], memoryImagePaths: [String] = [], zone: NotchDropZone = .shelf) {
        let allURLs = urls + memoryImagePaths.map { URL(fileURLWithPath: $0) }
        guard !allURLs.isEmpty else { return }

        // 优先使用用户光标精准悬停选中的会话卡片；若落在顶部右栏则回退到默认推荐会话
        let resolvedTarget: (sessionId: String, title: String, vendor: AgentVendor)? = {
            switch zone {
            case .shelf:
                return nil
            case .session(let explicitId):
                if let info = dropReplyTargetInfo(for: explicitId) {
                    return (info.sessionId, info.title, info.vendor)
                }
                return preferredDropReplyTarget
            case .replyDefault:
                return preferredDropReplyTarget
            }
        }()

        if zone.isAI, let target = resolvedTarget {
            let imageExts = Set(["png", "jpg", "jpeg", "webp", "gif", "heic"])
            var attachedImgCount = 0
            var attachedFilePaths: [String] = []
            var nonImageURLs: [URL] = []

            var list = draftImages[target.sessionId] ?? []
            for url in allURLs {
                let ext = url.pathExtension.lowercased()
                if imageExts.contains(ext) {
                    if list.count < 4 {
                        list.append(DraftImageAttachment(id: UUID().uuidString, filePath: url.path))
                        attachedImgCount += 1
                    }
                } else {
                    attachedFilePaths.append(url.path)
                    nonImageURLs.append(url)
                }
            }
            if attachedImgCount > 0 {
                draftImages[target.sessionId] = list
            }
            if !attachedFilePaths.isEmpty {
                let fileHints = attachedFilePaths.map { "[附件文件: \($0)]" }.joined(separator: "\n")
                let existing = draftText(for: target.sessionId)
                let merged = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? fileHints
                    : "\(existing)\n\(fileHints)"
                setDraftText(merged, for: target.sessionId)
                shelf.add(urls: nonImageURLs)
            }

            showSettingsOverlay = false
            selectedTab = .sessions
            if let reply = pendingReplies.first(where: { $0.sessionItemId == target.sessionId }),
               let idx = pendingReplies.firstIndex(where: { $0.id == reply.id }),
               sessionFilter == .all {
                activeReplyIndex = idx
                isReplyBannerCollapsed = false
                expandedReplyComposerIds.insert(reply.id)
            } else {
                expandedSessionId = target.sessionId
            }
            activeDraftSessionKey = target.sessionId
            replyFocusTargetSessionKey = target.sessionId
            replyFocusRequestId = UUID()
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            let summary: String = {
                if attachedImgCount > 0 && !attachedFilePaths.isEmpty {
                    return "已附带 \(attachedImgCount) 张图 + \(attachedFilePaths.count) 个文件给「\(shortToastTitle(target.title))」✓"
                }
                if attachedImgCount > 0 {
                    return "已将 \(attachedImgCount) 张贴图喂给「\(shortToastTitle(target.title))」，回车发送 ✓"
                }
                return "已将 \(attachedFilePaths.count) 个文件引用填入「\(shortToastTitle(target.title))」✓"
            }()
            showToast(summary, duration: 2.8)
            onRequestExpandFull?()
            onActivateForKeyboardInput?()
            return
        }

        // 默认/左侧落点：存入刘海文件暂存架
        shelf.add(urls: allURLs)
        selectedTab = .shelf
        showSettingsOverlay = false
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        showToast("已投入刘海暂存架（\(allURLs.count) 项），可直接拖给任意应用 ✓")
        onRequestExpandFull?()
    }

    var hasAnyBannerContent: Bool {
        activeApproval != nil
            || activeQuestion != nil
            || newReplyBanner != nil
            || contextBanner != nil
            || completionNotice != nil
            || toastMessage != nil
    }

    func checkForUpdates(manual: Bool = true) {
        Task { [weak self] in
            guard let self else { return }
            let result = await self.updateChecker.checkForUpdates(manual: manual)
            if manual, case .failed(let err) = result, self.updateChecker.hasUnacknowledgedUpdate {
                self.showToast(err.userFriendlyMessage, isWarning: true, duration: 3.5)
            }
        }
    }

    func handleSystemWakeForUpdates() {
        updateChecker.scheduleWakeAutoCheck()
    }

    func openUpdateDownloadPage() {
        switch updateChecker.openDownloadPage() {
        case .opened:
            break
        case .noAvailableUpdate:
            showToast("当前暂无可下载的新版本", isWarning: true)
        case .untrustedURL:
            showToast("下载链接未通过安全校验，请前往 GitHub Releases 查看", isWarning: true)
        case .openFailed:
            showToast("无法打开系统浏览器，请手动前往 GitHub Releases 下载", isWarning: true)
        }
    }

    func copyUpdateInstallCommand() {
        updateChecker.copyInstallCommand()
        showToast("已复制一键升级命令，在终端粘贴执行即可 ✓", duration: 2.6)
    }

    func skipAvailableUpdate() {
        updateChecker.skipCurrentAvailableUpdate()
        showToast("已忽略此版本提醒（出现更新版本时会再次提醒）", duration: 2.2)
    }

    func showToast(_ message: String, isWarning: Bool = false, duration: TimeInterval = 2.4) {
        toastDismissWorkItem?.cancel()
        toastDismissWorkItem = nil
        toastMessage = message
        toastIsWarning = isWarning
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.toastDismissWorkItem = nil
            self.toastMessage = nil
            self.toastIsWarning = false
            if self.presentationMode.isBanner && !self.hasAnyBannerContent {
                self.onRequestCollapseWithoutRestore?()
            }
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismissToast() {
        toastDismissWorkItem?.cancel()
        toastDismissWorkItem = nil
        toastMessage = nil
        toastIsWarning = false
        if presentationMode.isBanner && !hasAnyBannerContent {
            onRequestCollapseWithoutRestore?()
        }
    }

    func resolveApproval(_ req: PendingApprovalRequest, decision: ApprovalDecision) {
        // 录屏脱敏时拦截盲批：只允许拒绝，批准必须回原客户端看清后操作
        if decision != .deny && !PrivacyMasker.allowsInlineApproval(privacyEnabled: settings.demoPrivacyMode) {
            showToast(PrivacyMasker.blindApprovalBlockedNotice, isWarning: true)
            return
        }
        req.respond(decision)
        pendingApprovals.removeAll { $0.id == req.id }
        if pendingApprovals.isEmpty && pendingQuestions.isEmpty && presentationMode.isBanner {
            onRequestCollapse?()
        }
        refreshNow()
    }

    func answerQuestion(_ q: PendingQuestionRequest, answers: [String: String]) {
        // 录屏脱敏时拦截盲答：与 resolveApproval 同构的状态层守卫，只能「回原客户端作答」
        guard PrivacyMasker.allowsInlineAnswer(privacyEnabled: settings.demoPrivacyMode) else {
            showToast(PrivacyMasker.blindAnswerBlockedNotice, isWarning: true)
            return
        }
        let isLogDriven = q.id.hasPrefix("agy-ask:")
        if isLogDriven {
            dismissedQuestionIds.insert(q.id)
        }
        pendingQuestions.removeAll { $0.id == q.id }
        if isLogDriven {
            isTypingReply = false
            onRequestCollapseWithoutRestore?()
            q.answer(answers)
        } else {
            q.answer(answers)
            if pendingApprovals.isEmpty && pendingQuestions.isEmpty && presentationMode.isBanner {
                onRequestCollapse?()
            }
            refreshNow()
        }
    }

    func skipQuestion(_ q: PendingQuestionRequest) {
        let isLogDriven = q.id.hasPrefix("agy-ask:")
        if isLogDriven {
            dismissedQuestionIds.insert(q.id)
        }
        pendingQuestions.removeAll { $0.id == q.id }
        if isLogDriven {
            isTypingReply = false
            onRequestCollapseWithoutRestore?()
            q.skip()
        } else {
            q.skip()
            if pendingApprovals.isEmpty && pendingQuestions.isEmpty && presentationMode.isBanner {
                onRequestCollapse?()
            }
            refreshNow()
        }
    }

    /// 点击会话卡上的橙色「等你回答」标签时，重新唤出该会话的交互提问卡（若此前曾点过「回窗口答」）
    func reopenSessionQuestion(_ session: AgentSessionItem) {
        guard let qId = session.pendingQuestionId, !session.pendingQuestions.isEmpty else { return }
        dismissedQuestionIds.remove(qId)
        if !pendingQuestions.contains(where: { $0.id == qId }) {
            let req = makeAntigravityQuestionRequest(for: session, questionId: qId)
            pendingQuestions.insert(req, at: 0)
        }
        if presentationMode != .expanded {
            let optCount = min(6, session.pendingQuestions.first?.options.count ?? 0)
            let multiStepExtra: CGFloat = session.pendingQuestions.count > 1 ? 30 : 0
            let estimatedH = min(360, max(188, 126 + CGFloat(optCount) * 44 + multiStepExtra))
            onRequestBannerPop?(estimatedH, nil)
        }
    }

    private func makeAntigravityQuestionRequest(for session: AgentSessionItem, questionId: String) -> PendingQuestionRequest {
        let rawId = session.rawSessionId
        let title = session.title
        let questions = session.pendingQuestions
        let sessionSnapshot = session
        return PendingQuestionRequest(
            id: questionId,
            vendor: .antigravity,
            sessionKey: session.id,
            sessionTitle: title,
            cwd: session.cwd,
            questions: questions,
            createdAt: session.lastActivity,
            answer: { [weak self] answers in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isDeliveringReply = true
                    let appToReturn = self.settings.returnToPreviousAppAfterSend ? self.lastExternalApp : nil
                    DirectReplyExecutor.submitAntigravityQuestionAnswers(
                        rawSessionId: rawId,
                        targetTitle: title,
                        questions: questions,
                        answers: answers,
                        returnToApp: appToReturn
                    ) { [weak self] ok, msg in
                        guard let self else { return }
                        self.isDeliveringReply = false
                        self.showToast(msg, isWarning: !ok, duration: ok ? 2.6 : 6.0)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                            self?.refreshNow()
                        }
                    }
                }
            },
            skip: {
                Task { @MainActor in
                    WindowActivator.activate(for: sessionSnapshot) { [weak self] hint in
                        Task { @MainActor in
                            self?.showToast(hint, isWarning: true, duration: 3.6)
                        }
                    }
                }
            }
        )
    }

    /// 实时同步 Antigravity 日志驱动的 `ask_question` 交互提问：
    /// - 用户在 Antigravity 窗口内回答/跳过后，transcript 追加新记录 → 立刻自动核销灵动岛问答卡
    /// - 出现新的未回答 `ask_question` → 立刻弹出交互问答卡（首次启动基线扫描静默挂载不响铃）
    private func syncAntigravityLogQuestions(in latestSessions: [AgentSessionItem], notifyNew: Bool) {
        let activeAgyIds = Set(latestSessions.compactMap { $0.pendingQuestionId })

        // 1. 清理已在 Antigravity 原窗口回答完或离开列表的提问卡
        let hadAgy = pendingQuestions.contains { $0.id.hasPrefix("agy-ask:") }
        pendingQuestions.removeAll { q in
            q.id.hasPrefix("agy-ask:") && !activeAgyIds.contains(q.id)
        }
        dismissedQuestionIds = dismissedQuestionIds.filter { activeAgyIds.contains($0) }

        if hadAgy && pendingQuestions.isEmpty && pendingApprovals.isEmpty {
            isTypingReply = false
            if presentationMode.isBanner && newReplyBanner == nil && !preferContextBanner {
                onRequestCollapse?()
            }
        }

        // 2. 挂载新出现的 Antigravity ask_question
        for s in latestSessions {
            guard let qId = s.pendingQuestionId, !s.pendingQuestions.isEmpty else { continue }
            guard !pendingQuestions.contains(where: { $0.id == qId }),
                  !dismissedQuestionIds.contains(qId) else { continue }
            let req = makeAntigravityQuestionRequest(for: s, questionId: qId)
            if notifyNew {
                handleQuestionRequest(req)
            } else {
                pendingQuestions.append(req)
            }
        }
    }

    func dismissCompletionNotice(markAsRead: Bool = true) {
        let currentSid = completionNotice?.sessionItemId
        if markAsRead, let sid = currentSid,
           let matched = sessions.first(where: { $0.id == sid }) {
            dismissFyiSession(matched)
        }
        // 若点「知道了」且仍有其余未读纯完成项，顺手切下一条让用户一口气瞄完；全部看完则干净收起
        if markAsRead, presentationMode.isBanner, preferCompletionBanner,
           let next = fyiCompletedSessions.first, next.id != currentSid {
            presentFyiCompletionBanner(for: next)
            return
        }
        completionNotice = nil
        preferCompletionBanner = false
        if presentationMode.isBanner { onRequestCollapse?() }
    }

    func dismissNewReplyBanner(id: String? = nil) {
        let target: NewReplyBanner? = {
            if let id { return pendingReplies.first(where: { $0.id == id }) }
            return presentationMode.isBanner ? activeScopedReplyBanner : activeReplyBanner
        }()
        var snoozedNeedsYouTitle: String? = nil
        if let target {
            let rawLive = rawSessions.first(where: { $0.id == target.sessionItemId })
            if rawLive?.orcaNeedsYouTitle != nil {
                snoozedNeedsYouTitle = target.title
            }
            let fp = (rawLive ?? sessions.first(where: { $0.id == target.sessionItemId })).map { replyFingerprint(for: $0) }
                ?? pendingReviewFingerprints[target.sessionItemId]
                ?? "len:\(target.fullReply.count):p:\(target.fullReply.prefix(48)):s:\(target.fullReply.suffix(32))"
            confirmedReviewFingerprints[target.sessionItemId] = fp
            pendingReviewFingerprints.removeValue(forKey: target.sessionItemId)
            pinnedSessionIds.remove(target.sessionItemId)
            persistReviewState()
            pendingReplies.removeAll { $0.id == target.id }
        }
        isTypingReply = false
        reconcileBannerAfterQueueMutation()
        if let t = snoozedNeedsYouTitle {
            showToast("已暂缓提醒「\(shortToastTitle(t))」（有新进展自动复现）", duration: 2.2)
        }
    }

    /// 独立单卡内点击「全部确认 / 全部暂缓」时，仅清空当前作用域内的条目（例如只清 💬 普通待回复或只暂缓 🔔 拍板，绝不误删跨作用域条目）
    func dismissScopedReplyBanners() {
        let wasUrgentScope = (bannerReplyScope == .urgentBellOnly)
        let targets = scopedPendingReplies
        guard !targets.isEmpty else {
            reconcileBannerAfterQueueMutation()
            return
        }
        let targetIds = Set(targets.map(\.id))
        for b in targets {
            let rawLive = rawSessions.first(where: { $0.id == b.sessionItemId })
            let fp = (rawLive ?? sessions.first(where: { $0.id == b.sessionItemId })).map { replyFingerprint(for: $0) }
                ?? pendingReviewFingerprints[b.sessionItemId]
                ?? "len:\(b.fullReply.count):p:\(b.fullReply.prefix(48)):s:\(b.fullReply.suffix(32))"
            confirmedReviewFingerprints[b.sessionItemId] = fp
            pendingReviewFingerprints.removeValue(forKey: b.sessionItemId)
            pinnedSessionIds.remove(b.sessionItemId)
        }
        persistReviewState()
        pendingReplies.removeAll { targetIds.contains($0.id) }
        isTypingReply = false
        reconcileBannerAfterQueueMutation()
        if wasUrgentScope {
            showToast("已暂缓全部 \(targets.count) 条拍板提醒（有新进展自动复现）", duration: 2.2)
        }
    }

    /// 队列发生移除后的统一收口护栏（5 处删卡入口共用）：
    /// - 独立单卡模式下严格按当前作用域 `scopedPendingReplies` 判空：当前作用域清空立刻收起，绝不越权跳去其他作用域的 🔔 / 💬 卡片；
    /// - 当前作用域仍有剩余时，自动将 `activeReplyIndex` 对齐到当前作用域内条目并同步单卡高度。
    private func reconcileBannerAfterQueueMutation(restoreFocusOnCollapse: Bool = true) {
        if pendingReplies.isEmpty {
            activeReplyIndex = 0
            hasUnseenCompletion = false
            isReplyBannerCollapsed = true
        } else if presentationMode.isBanner {
            let scoped = scopedPendingReplies
            if let cur = activeReplyBanner, scoped.contains(where: { $0.id == cur.id }) {
                clampActiveReplyIndex()
            } else if let firstScoped = scoped.first,
                      let realIdx = pendingReplies.firstIndex(where: { $0.id == firstScoped.id }) {
                activeReplyIndex = realIdx
            } else {
                clampActiveReplyIndex()
            }
        } else {
            clampActiveReplyIndex()
        }

        guard presentationMode.isBanner,
              !preferContextBanner,
              !preferCompletionBanner,
              activeApproval == nil,
              activeQuestion == nil else { return }

        if scopedPendingReplies.isEmpty {
            isTypingReply = false
            if restoreFocusOnCollapse {
                onRequestCollapse?()
            } else {
                onRequestCollapseWithoutRestore?()
            }
        } else {
            syncStandaloneBannerHeightIfNeeded()
        }
    }

    func dismissAllReplyBanners() {
        for b in pendingReplies {
            let fp = sessions.first(where: { $0.id == b.sessionItemId }).map { replyFingerprint(for: $0) }
                ?? pendingReviewFingerprints[b.sessionItemId]
                ?? "len:\(b.fullReply.count):p:\(b.fullReply.prefix(48)):s:\(b.fullReply.suffix(32))"
            confirmedReviewFingerprints[b.sessionItemId] = fp
            pendingReviewFingerprints.removeValue(forKey: b.sessionItemId)
        }
        persistReviewState()
        pendingReplies.removeAll()
        activeReplyIndex = 0
        isTypingReply = false
        hasUnseenCompletion = false
        if presentationMode.isBanner { onRequestCollapse?() }
    }

    func selectReplyIndex(_ index: Int) {
        guard !pendingReplies.isEmpty else { return }
        if let prev = activeReplyBanner,
           draftText(for: prev.sessionItemId).isEmpty,
           imagesForDraft(forKey: prev.sessionItemId).isEmpty {
            expandedReplyComposerIds.remove(prev.id)
        }
        isViewingFullReply = false
        activeReplyIndex = max(0, min(index, pendingReplies.count - 1))
        preferContextBanner = false
        syncStandaloneBannerHeightIfNeeded()
    }

    /// 独立单卡模式下切换「看全文 / 看摘要」或切换多条待回复队列时，平滑同步调整单卡窗口高度防底栏按钮裁切
    func syncStandaloneBannerHeightIfNeeded() {
        guard presentationMode.isBanner,
              !preferContextBanner,
              !preferCompletionBanner,
              activeApproval == nil,
              activeQuestion == nil,
              let current = activeScopedReplyBanner else { return }
        onRequestBannerPop?(estimatedReplyBannerHeight(for: current, viewingFull: isViewingFullReply), nil)
    }

    private func imagesForDraft(forKey key: String) -> [DraftImageAttachment] {
        draftImages[key] ?? []
    }

    private func estimatedReplyBannerHeight(for reply: NewReplyBanner, viewingFull: Bool = false) -> CGFloat {
        let isCondensed = !viewingFull
            && reply.fullReply.trimmingCharacters(in: .whitespacesAndNewlines).count
            > reply.summaryParagraph.trimmingCharacters(in: .whitespacesAndNewlines).count + 24
        let textBoxHeight: CGFloat
        if viewingFull {
            textBoxHeight = 196.0
        } else {
            let newlineCount = max(1, reply.summaryParagraph.components(separatedBy: .newlines).count)
            let wrappedLines = max(newlineCount, Int(ceil(Double(reply.summaryParagraph.count) / 31.0)))
            let visibleLines = max(1, min(7, wrappedLines))
            textBoxHeight = CGFloat(visibleLines) * 16.5 + 14.0 + (isCondensed ? 22.0 : 0.0)
        }
        let needsYouBar: CGFloat = (sessions.first(where: { $0.id == reply.sessionItemId })?.orcaNeedsYouTitle != nil) ? 32 : 0
        let queueBar: CGFloat = scopedPendingReplies.count >= 2 ? 28 : 0
        let imageBar: CGFloat = reply.imagePaths.isEmpty ? 0 : 48
        let showComposer = shouldShowComposer(for: reply)
        // 完整交互态（含输入框 26 + 芯片栏 24 + 间距 14）≈ 154；纯汇报精简态省去输入区 ≈ 92
        let chromeHeight: CGFloat = showComposer ? 154.0 : 92.0
        let raw = chromeHeight + textBoxHeight + needsYouBar + queueBar + imageBar
        return min(432, max(showComposer ? 186 : 128, ceil(raw)))
    }

    /// 从任意会话即时构造直回/拍板单卡（确保 App 重启或持久化恢复后，点 🔔 / 💬 / 窄条均能稳定直出单卡而非退回大列表）
    private func makeReplyBanner(from s: AgentSessionItem) -> NewReplyBanner {
        let isError = (s.lastErrorText != nil)
        let rawBody: String = {
            if let err = s.lastErrorText?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
                return "⚠️ 执行报错：\(err)"
            }
            if let f = s.finalTurnReply?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty { return f }
            if let l = s.latestReply?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty { return l }
            if let ny = s.orcaNeedsYouTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !ny.isEmpty {
                return "待你拍板：\(ny)"
            }
            return s.conciseSummaryLine ?? s.lastSummaryParagraph ?? "该会话正在等待你的确认或回复。"
        }()
        let summary = ContextSummaryEngine.extractLastParagraphSummary(rawBody)
        let liveRec = s.effectiveRecommendation(warn: settings.contextWarnPercent, critical: settings.contextCriticalPercent)
        return NewReplyBanner(
            id: UUID().uuidString,
            sessionItemId: s.id,
            rawSessionId: s.rawSessionId,
            vendor: s.vendor,
            title: s.title,
            cwd: s.cwd,
            summaryParagraph: summary,
            fullReply: s.latestReply ?? rawBody,
            imagePaths: s.replyImagePaths,
            recommendation: liveRec,
            contextLabel: s.contextUsedTokens > 0 ? s.formattedTokens : nil,
            orcaSessionId: s.orcaSessionId,
            orcaWorktreeId: s.orcaWorktreeId,
            orcaBadgeText: s.orcaBadgeText,
            orcaIsBot: s.orcaIsBot,
            orcaBotName: s.orcaIsBot ? (s.orcaBotName ?? s.orcaWorkspace) : nil,
            orcaIsBotHome: s.orcaIsBotHome,
            orcaTabLabel: s.orcaTabLabel,
            needsUserReply: !isError,
            isErrorAlert: isError,
            timestamp: s.lastActivity
        )
    }

    /// 按持久化真源裁剪 `pendingReplies`：所有待拍板 / 等待审批 / 报错 / 钉住项及当前锁定阅读项永不被上限裁掉，
    /// 仅对超出上限的普通待回复条目从尾部裁剪，避免普通消息刷屏把最右侧拍板任务挤丢
    func trimPendingRepliesIfNeeded(
        protectingSessionId: String? = nil,
        using referenceSessions: [AgentSessionItem]? = nil,
        maxRegularCount: Int = 10,
        now: Date = Date()
    ) {
        guard pendingReplies.count > maxRegularCount else { return }
        let sourceSessions = referenceSessions ?? sessions
        let sessionMap = Dictionary(
            sourceSessions.map { ($0.id, $0) },
            uniquingKeysWith: { a, b in a.lastActivity >= b.lastActivity ? a : b }
        )
        var kept: [NewReplyBanner] = []
        var regularCount = 0
        for banner in pendingReplies {
            let isProtected: Bool = {
                if let lockId = protectingSessionId, banner.sessionItemId == lockId { return true }
                if banner.isErrorAlert { return true }
                if let live = sessionMap[banner.sessionItemId], isPersistentPendingSession(live, now: now) {
                    return true
                }
                return false
            }()
            if isProtected {
                kept.append(banner)
            } else if regularCount < maxRegularCount {
                kept.append(banner)
                regularCount += 1
            }
        }
        pendingReplies = kept
    }

    @discardableResult
    private func ensureBannerInPendingReplies(for session: AgentSessionItem, moveToFront: Bool = false) -> Int {
        if let existingIdx = pendingReplies.firstIndex(where: { $0.sessionItemId == session.id }) {
            if moveToFront && existingIdx != 0 {
                let item = pendingReplies.remove(at: existingIdx)
                pendingReplies.insert(item, at: 0)
                return 0
            }
            return existingIdx
        }
        let banner = makeReplyBanner(from: session)
        if moveToFront {
            pendingReplies.insert(banner, at: 0)
        } else {
            pendingReplies.append(banner)
        }
        trimPendingRepliesIfNeeded(protectingSessionId: session.id)
        return pendingReplies.firstIndex(where: { $0.sessionItemId == session.id }) ?? 0
    }

    func selectScopedReplyIndex(_ scopedIndex: Int) {
        let list = scopedPendingReplies
        guard !list.isEmpty else { return }
        let clamped = max(0, min(scopedIndex, list.count - 1))
        let targetId = list[clamped].id
        if let realIdx = pendingReplies.firstIndex(where: { $0.id == targetId }) {
            selectReplyIndex(realIdx)
        }
    }

    /// 点击折叠态左耳（运行中 N / Orca 徽标）：有运行中会话直切「运行中」筛选（收起后自动复原），否则展开「全部」会话
    func openFromLeftEar() {
        whisperNotice = nil
        showSettingsOverlay = false
        selectedTab = .sessions
        if runningCount > 0 {
            sessionFilter = .running
            leftEarQuickFilterActive = true
        } else {
            sessionFilter = .all
            leftEarQuickFilterActive = false
        }
        onRequestExpandFull?()
    }

    /// 点击右耳琥珀色 🔔：优先弹阻塞审批/提问卡；否则严格以 `.urgentBellOnly` 隔离作用域弹出 Orca `Needs You` 拍板单卡（绝不混入 💬 队列）
    func openUrgentBanner() {
        whisperNotice = nil
        isTypingReply = false
        isViewingFullReply = false
        bannerReplyScope = .urgentBellOnly
        preferContextBanner = false
        preferCompletionBanner = false
        contextBanner = nil

        if activeApproval != nil {
            onRequestBannerPop?(224, nil)
            return
        }
        if let q = activeQuestion {
            let optCount = min(6, q.options.count)
            let multiStepExtra: CGFloat = q.questions.count > 1 ? 30 : 0
            let estimatedH = min(360, max(188, 126 + CGFloat(optCount) * 44 + multiStepExtra))
            onRequestBannerPop?(estimatedH, nil)
            return
        }

        let urgentSessions = actionableUrgentSessions

        if !urgentSessions.isEmpty {
            for s in urgentSessions.reversed() {
                _ = ensureBannerInPendingReplies(for: s, moveToFront: true)
            }
            if let firstUrgent = urgentSessions.first,
               let realIdx = pendingReplies.firstIndex(where: { $0.sessionItemId == firstUrgent.id }) {
                activeReplyIndex = realIdx
            }
            if let current = activeScopedReplyBanner {
                expandedReplyComposerIds.insert(current.id)
                // 用户主动点击打开的聚焦单卡：duration = nil 钉住阅读态，鼠标移开阅读绝不 0.32s 闪关（点外部/按 Esc/点按钮才收起）
                onRequestBannerPop?(estimatedReplyBannerHeight(for: current), nil)
                return
            }
        }

        bannerReplyScope = .all
        selectedTab = .sessions
        sessionFilter = .pendingReview
        showSettingsOverlay = false
        onRequestExpandFull?()
    }

    /// 点击右耳珊瑚红 ⚠️：严格以 `.errorAlertOnly` 隔离作用域直出执行报错单卡（方便一键跳转 Orca 切模型或重试）
    func openErrorBanner(focusSessionId: String? = nil) {
        whisperNotice = nil
        isTypingReply = false
        isViewingFullReply = false
        bannerReplyScope = .errorAlertOnly
        preferContextBanner = false
        preferCompletionBanner = false
        contextBanner = nil

        let errs = errorSessions
        if !errs.isEmpty {
            for s in errs.reversed() {
                _ = ensureBannerInPendingReplies(for: s, moveToFront: true)
            }
            let targetId = focusSessionId ?? errs.first?.id
            if let tid = targetId,
               let idx = pendingReplies.firstIndex(where: { $0.sessionItemId == tid }) {
                activeReplyIndex = idx
            }
            if let current = activeScopedReplyBanner {
                onRequestBannerPop?(estimatedReplyBannerHeight(for: current), nil)
                return
            }
        }

        bannerReplyScope = .all
        selectedTab = .sessions
        showSettingsOverlay = false
        onRequestExpandFull?()
    }

    /// 点击右耳青绿 ✓：原地弹出最新一条未读/刚完成的纯汇报聚焦单卡（显示完整本轮总结，支持跳转/钉住/知道了），绝不让纯完成在 2.3s 后消失无踪
    func openFyiCompletionBanner() {
        whisperNotice = nil
        isTypingReply = false
        isViewingFullReply = false
        if let topFyi = fyiCompletedSessions.first {
            presentFyiCompletionBanner(for: topFyi)
            return
        }
        selectedTab = .sessions
        sessionFilter = .all
        showSettingsOverlay = false
        onRequestExpandFull?()
    }

    private func presentFyiCompletionBanner(for session: AgentSessionItem) {
        let raw = session.finalTurnReply ?? session.latestReply ?? ""
        let summaryText: String = {
            if !raw.isEmpty {
                return ContextSummaryEngine.extractLastParagraphSummary(raw, maxChars: 240)
            }
            return session.lastSummaryParagraph ?? session.conciseSummaryLine ?? "任务已完成，可点击跳转查看详情。"
        }()
        completionNotice = CompletionNotice(
            id: UUID().uuidString,
            sessionItemId: session.id,
            vendor: session.vendor,
            title: session.title,
            summary: summaryText.isEmpty ? "任务已完成，可点击跳转查看详情。" : summaryText,
            orcaSessionId: session.orcaSessionId,
            orcaWorktreeId: session.orcaWorktreeId,
            orcaIsBot: session.orcaIsBot,
            orcaBotName: session.orcaIsBot ? (session.orcaBotName ?? session.orcaWorkspace) : nil,
            orcaIsBotHome: session.orcaIsBotHome,
            orcaTabLabel: session.orcaTabLabel,
            cwd: session.cwd,
            timestamp: session.lastActivity
        )
        preferCompletionBanner = true
        preferContextBanner = false
        contextBanner = nil
        let estimatedLines = max(1, min(4, Int(ceil(Double(summaryText.count) / 34.0))))
        let popH = min(196, max(138, CGFloat(106 + estimatedLines * 17)))
        onRequestBannerPop?(popH, nil)
    }

    /// 点击右耳翡翠绿 💬：严格以 `.regularChatOnly` 隔离作用域弹出普通待回复单卡（绝不混入 🔔 拍板项与 ⚠️ 报错项）
    func openPendingRepliesBanner(focusSessionId: String? = nil) {
        whisperNotice = nil
        isTypingReply = false
        isViewingFullReply = false
        bannerReplyScope = .regularChatOnly
        preferContextBanner = false
        preferCompletionBanner = false
        contextBanner = nil

        let bellIds = Set(sessions.filter { $0.orcaNeedsYouTitle != nil || $0.state == .waitingApproval }.map(\.id))
        let errorIds = Set(errorSessions.map(\.id))
        let reviewSessions = sessions
            .filter { !$0.orcaIsBotWorker && isSessionPendingReview($0) && !bellIds.contains($0.id) && !errorIds.contains($0.id) }
            .sorted { $0.lastActivity > $1.lastActivity }
        for s in reviewSessions {
            _ = ensureBannerInPendingReplies(for: s, moveToFront: false)
        }

        if let focusId = focusSessionId {
            if errorIds.contains(focusId) {
                openErrorBanner(focusSessionId: focusId)
                return
            }
            if bellIds.contains(focusId) {
                bannerReplyScope = .urgentBellOnly
            }
            if let idx = pendingReplies.firstIndex(where: { $0.sessionItemId == focusId }) {
                activeReplyIndex = idx
            } else if let s = sessions.first(where: { $0.id == focusId }) {
                activeReplyIndex = ensureBannerInPendingReplies(for: s, moveToFront: true)
            }
        } else if let nonBellIdx = pendingReplies.firstIndex(where: { !$0.isErrorAlert && !bellIds.contains($0.sessionItemId) && !errorIds.contains($0.sessionItemId) }) {
            activeReplyIndex = nonBellIdx
        }

        // 严格只弹出 `.regularChatOnly`（或显式 focusId 对应的作用域）；若当前无普通待回复，绝不偷偷借尸还魂弹 🔔 卡片
        if let current = activeScopedReplyBanner {
            expandedReplyComposerIds.insert(current.id)
            onRequestBannerPop?(estimatedReplyBannerHeight(for: current), nil)
            return
        }

        bannerReplyScope = .all
        selectedTab = .sessions
        showSettingsOverlay = false
        onRequestExpandFull?()
    }

    /// 点击正在显示的 Whisper 横向窄胶囊：按 `whisperNotice.sessionId` 精准原地弹出该条任务的聚焦单卡（绝不展开无关大列表）
    func openWhisperTargetBanner() {
        let notice = whisperNotice
        whisperNotice = nil
        isTypingReply = false
        isViewingFullReply = false

        if activeApproval != nil || activeQuestion != nil {
            openUrgentBanner()
            return
        }

        if let sid = notice?.sessionId, !sid.isEmpty {
            if notice?.tone == .error {
                openErrorBanner(focusSessionId: sid)
                return
            }
            if let s = sessions.first(where: { $0.id == sid }) {
                if s.lastErrorText != nil {
                    openErrorBanner(focusSessionId: sid)
                    return
                }
                let isBell = (notice?.tone == .needsYou) || s.orcaNeedsYouTitle != nil || s.state == .waitingApproval
                let isUrgentOrReply = isBell
                    || pendingReplies.contains(where: { $0.sessionItemId == sid && !$0.isErrorAlert })
                    || isSessionPendingReview(s)
                if isUrgentOrReply {
                    bannerReplyScope = isBell ? .urgentBellOnly : .regularChatOnly
                    preferContextBanner = false
                    preferCompletionBanner = false
                    contextBanner = nil
                    activeReplyIndex = ensureBannerInPendingReplies(for: s, moveToFront: true)
                    if let current = activeScopedReplyBanner {
                        expandedReplyComposerIds.insert(current.id)
                        onRequestBannerPop?(estimatedReplyBannerHeight(for: current), nil)
                        return
                    }
                }
                // 纯交付完成：直接下拉该条完成结论单卡（含完整本轮总结 + 跳去窗口 + 钉住 + 知道了）
                presentFyiCompletionBanner(for: s)
                return
            }
            if let idx = pendingReplies.firstIndex(where: { $0.sessionItemId == sid }) {
                bannerReplyScope = isUrgentBellSessionId(sid) ? .urgentBellOnly : .regularChatOnly
                preferContextBanner = false
                preferCompletionBanner = false
                contextBanner = nil
                activeReplyIndex = idx
                if let current = activeScopedReplyBanner {
                    expandedReplyComposerIds.insert(current.id)
                    onRequestBannerPop?(estimatedReplyBannerHeight(for: current), nil)
                    return
                }
            }
        }

        if completionNotice != nil {
            preferCompletionBanner = true
            preferContextBanner = false
            contextBanner = nil
            onRequestBannerPop?(144, nil)
            return
        }
        if activeReplyBanner != nil {
            openPendingRepliesBanner()
            return
        }
        bannerReplyScope = .all
        selectedTab = .sessions
        showSettingsOverlay = false
        onRequestExpandFull?()
    }

    private func clampActiveReplyIndex() {
        if pendingReplies.isEmpty {
            activeReplyIndex = 0
        } else {
            activeReplyIndex = max(0, min(activeReplyIndex, pendingReplies.count - 1))
        }
    }

    func triggerAnimationDemo(seconds: TimeInterval = 12.0) {
        demoAnimationsActive = true
        selectedTab = .sessions
        showSettingsOverlay = false
        onRequestExpandFull?()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.demoAnimationsActive = false
        }
    }

    private func playSound(_ name: String) {
        guard settings.soundEnabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    private func triggerAwayPush(event: AwayPushEvent, vendor: String, detailTitle: String, detailBody: String) {
        let content = AwayPushNotifier.composeContent(
            event: event,
            vendor: vendor,
            detailTitle: detailTitle,
            detailBody: detailBody,
            includeDetails: settings.pushIncludeDetails && !settings.demoPrivacyMode
        )
        guard settings.pushChannel != .off else { return }
        settings.ensureCredentialsLoaded()
        AwayPushNotifier.notifyIfNeeded(
            title: content.title,
            body: content.body,
            channel: settings.pushChannel,
            endpoint: settings.pushEndpoint,
            telegramChatId: settings.pushTelegramChatId,
            idleThresholdSeconds: TimeInterval(settings.pushAwayIdleSeconds)
        )
    }

    func sendTestPush() {
        settings.ensureCredentialsLoaded()
        AwayPushNotifier.notifyIfNeeded(
            title: "测试推送连通性",
            body: "如果你在手机上看到这条消息，说明松果灵动岛 (PineNotch) 离桌推送已就绪。",
            channel: settings.pushChannel,
            endpoint: settings.pushEndpoint,
            telegramChatId: settings.pushTelegramChatId,
            idleThresholdSeconds: 0,
            force: true
        ) { [weak self] _, msg in
            Task { @MainActor in self?.showToast(msg) }
        }
    }

    /// Orca 存储层（agent-session-domain.db / bot-items.sqlite / profile-state.db）实时变更事件回调
    private func handleOrcaRealtimeSignal(_ signal: OrcaRealtimeWatcher.SignalChange) {
        if signal.focusChanged {
            OrcaBridge.invalidateActiveWorktreeCache()
            pollFrontmostFocus(triggerPopup: true, forceOrcaRefresh: true)
        }
        if signal.domainTransition || signal.botTransition {
            OrcaBridge.invalidateAgentListCache()
            refreshNow(forceOrcaFresh: true)
            // 极少数场景下 Orca 进程在写完 DB 后 ~180ms 才完全同步内存状态到 CLI，可取消防抖补一拍核验
            orcaFollowUpWorkItem?.cancel()
            let followUp = DispatchWorkItem { [weak self] in
                guard let self, !self.isTypingReply else { return }
                OrcaBridge.invalidateAgentListCache()
                self.refreshNow(forceOrcaFresh: true)
            }
            orcaFollowUpWorkItem = followUp
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: followUp)
            return
        }
        if signal.focusChanged || signal.softProgressOnly {
            OrcaBridge.invalidateAgentListCache()
            refreshNow(forceOrcaFresh: true)
        }
    }

    private func handleLiveActivity(_ activity: LiveHookActivity) {
        liveActivities[activity.sessionKey] = activity
        rescheduleTimer()

        // 1. 若用户在原客户端（Claude Desktop / 终端）直接回答了选择题或批准了工具，
        //    客户端会立刻发出 PostToolUse / PreToolUse / UserPromptSubmit / PreInvocation / Stop —— 0ms 实时核销对应的阻塞问答/审批卡！
        let resolvesBlocking = (activity.eventName == "PostToolUse"
            || activity.eventName == "PreToolUse"
            || activity.eventName == "UserPromptSubmit"
            || activity.eventName == "PreInvocation"
            || activity.eventName == "Stop")
        if resolvesBlocking {
            let hadBlocking = !pendingQuestions.isEmpty || !pendingApprovals.isEmpty
            let staleQuestions = pendingQuestions.filter { q in
                q.sessionKey == activity.sessionKey && activity.timestamp >= q.createdAt.addingTimeInterval(-0.2)
            }
            for q in staleQuestions { q.skip() }
            pendingQuestions.removeAll { q in
                staleQuestions.contains(where: { $0.id == q.id })
            }

            let staleApprovals = pendingApprovals.filter { a in
                a.sessionKey == activity.sessionKey && activity.timestamp >= a.createdAt.addingTimeInterval(-0.2)
            }
            pendingApprovals.removeAll { a in
                staleApprovals.contains(where: { $0.id == a.id })
            }

            if hadBlocking && pendingQuestions.isEmpty && pendingApprovals.isEmpty {
                isTypingReply = false
                if presentationMode.isBanner && newReplyBanner == nil && !preferContextBanner {
                    onRequestCollapse?()
                }
            }
        }

        // 2. 若用户在原客户端继续操作触发了新工具调用或提交了新指令，自动移除对应待回复；
        //    但如果用户此刻正在灵动岛单卡里阅读/打字回复这张卡片（如后台子任务唤醒当前会话），绝不从眼前强行抢走！
        if activity.eventName == "PreToolUse"
            || activity.eventName == "PostToolUse"
            || activity.eventName == "UserPromptSubmit"
            || activity.eventName == "PreInvocation" {
            let lockedReadingId: String? = (presentationMode.isBanner || isTypingReply)
                ? (presentationMode.isBanner ? activeScopedReplyBanner?.sessionItemId : activeReplyBanner?.sessionItemId)
                : nil
            let before = pendingReplies.count
            pendingReplies.removeAll { banner in
                if let locked = lockedReadingId, banner.sessionItemId == locked {
                    return false
                }
                return banner.sessionItemId == activity.sessionKey
                    || "\(banner.vendor.rawValue.lowercased()):\(banner.rawSessionId)" == activity.sessionKey
            }
            if pendingReplies.count != before {
                reconcileBannerAfterQueueMutation()
            }
        }
        if activity.eventName == "Stop" || activity.eventName == "Notification" {
            if activity.eventName == "Stop" {
                let title = activity.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? activity.vendor.rawValue
                let summary = activity.toolSummary ?? "本轮执行已完成"
                triggerAwayPush(event: .completed, vendor: activity.vendor.rawValue, detailTitle: title, detailBody: summary)
            }
            // 立即失效 Orca 旧缓存并绕过 TTL 强制刷新（同时刷新原生通道以覆盖独立非 Orca 客户端）
            OrcaBridge.invalidateAgentListCache()
            refreshNow(forceOrcaFresh: true, forceNativeFresh: true)
            stopFollowUpWorkItem?.cancel()
            let stopFollow = DispatchWorkItem { [weak self] in
                guard let self else { return }
                OrcaBridge.invalidateAgentListCache()
                self.refreshNow(forceOrcaFresh: true, forceNativeFresh: true)
            }
            stopFollowUpWorkItem = stopFollow
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: stopFollow)
            return
        }
        if activity.eventName == "UserPromptSubmit" || activity.eventName == "PreInvocation" {
            OrcaBridge.invalidateAgentListCache()
            refreshNow(forceOrcaFresh: true, forceNativeFresh: isFrontmostAppStandaloneClient)
            return
        }
        // 高频 PreToolUse / PostToolUse / MidTurnInvocation：尚未进入 running 时立刻亮灯，已在 running 中时 4.0s 节流防 CPU 风暴
        let now = Date()
        let alreadyRunning = rawSessions.contains { $0.state == .running }
        if !alreadyRunning || now.timeIntervalSince(lastHookToolRefreshAt) >= 4.0 {
            lastHookToolRefreshAt = now
            OrcaBridge.invalidateAgentListCache()
            refreshNow(forceOrcaFresh: true, forceNativeFresh: isFrontmostAppStandaloneClient)
        }
    }

    private func handleApprovalRequest(_ req: PendingApprovalRequest) {
        pendingApprovals.append(req)
        showSettingsOverlay = false
        playSound("Tink")
        triggerAwayPush(event: .approval, vendor: req.vendor.rawValue, detailTitle: req.toolName, detailBody: req.commandOrInput)
        onRequestBannerPop?(224, nil)
        OrcaBridge.invalidateAgentListCache()
        refreshNow(forceOrcaFresh: true, forceNativeFresh: true)
    }

    private func handleQuestionRequest(_ qReq: PendingQuestionRequest) {
        pendingQuestions.append(qReq)
        showSettingsOverlay = false
        playSound("Tink")
        triggerAwayPush(event: .question, vendor: qReq.vendor.rawValue, detailTitle: "", detailBody: qReq.questionText)
        // 按首题选项数与是否多题精准预估初始弹高，避免短题先撑高再回缩的视觉多余留空
        let optCount = min(6, qReq.options.count)
        let multiStepExtra: CGFloat = qReq.questions.count > 1 ? 30 : 0
        let estimatedH = min(360, max(188, 126 + CGFloat(optCount) * 44 + multiStepExtra))
        onRequestBannerPop?(estimatedH, nil)
        OrcaBridge.invalidateAgentListCache()
        refreshNow(forceOrcaFresh: true, forceNativeFresh: true)
    }

    private func refreshedPendingReplyBanner(_ banner: NewReplyBanner, from liveSession: AgentSessionItem) -> NewReplyBanner {
        let liveCtxLabel = liveSession.contextUsedTokens > 0 ? liveSession.formattedTokens : nil
        let liveRec = liveSession.effectiveRecommendation(warn: settings.contextWarnPercent, critical: settings.contextCriticalPercent)
        let liveIsError = banner.isErrorAlert || (liveSession.lastErrorText != nil)
        let liveBotName = liveSession.orcaIsBot ? (liveSession.orcaBotName ?? liveSession.orcaWorkspace) : nil
        guard liveSession.title != banner.title
            || liveRec != banner.recommendation
            || liveCtxLabel != banner.contextLabel
            || liveIsError != banner.isErrorAlert
            || liveSession.orcaTabLabel != banner.orcaTabLabel
            || liveBotName != banner.orcaBotName
            || liveSession.orcaIsBot != banner.orcaIsBot
            || liveSession.orcaIsBotHome != banner.orcaIsBotHome else {
            return banner
        }
        return NewReplyBanner(
            id: banner.id,
            sessionItemId: banner.sessionItemId,
            rawSessionId: banner.rawSessionId,
            vendor: banner.vendor,
            title: liveSession.title,
            cwd: liveSession.cwd,
            summaryParagraph: banner.summaryParagraph,
            fullReply: banner.fullReply,
            imagePaths: banner.imagePaths,
            recommendation: liveRec,
            contextLabel: liveCtxLabel,
            orcaSessionId: liveSession.orcaSessionId ?? banner.orcaSessionId,
            orcaWorktreeId: liveSession.orcaWorktreeId ?? banner.orcaWorktreeId,
            orcaBadgeText: liveSession.orcaBadgeText ?? banner.orcaBadgeText,
            orcaIsBot: liveSession.orcaIsBot,
            orcaBotName: liveBotName ?? (liveSession.orcaIsBot ? banner.orcaBotName : nil),
            orcaIsBotHome: liveSession.orcaIsBotHome,
            orcaTabLabel: liveSession.orcaTabLabel ?? banner.orcaTabLabel,
            needsUserReply: banner.needsUserReply,
            isErrorAlert: liveIsError,
            timestamp: banner.timestamp
        )
    }

    /// 队列后台核销与作用域对齐（单一真源）：
    /// - 持久化真卡点（待拍板 / 等待审批 / 手动钉住 / 活跃报错）永久豁免 24h/30m 常规 TTL 与无终稿核销，绝不蒸发最右侧旧任务；
    /// - 用户停留在「需你拍板 / 执行报错」独立单卡时，自动补齐该作用域内最新活跃但尚未入队的条目，计数与列表 100% 对齐。
    func pruneAndSyncPendingReplies(with latestSessions: [AgentSessionItem], now: Date = Date()) {
        let sessionMap = Dictionary(
            latestSessions.map { ($0.id, $0) },
            uniquingKeysWith: { first, second in first.lastActivity >= second.lastActivity ? first : second }
        )
        let lockedSessionId = presentationMode.isBanner
            ? activeScopedReplyBanner?.sessionItemId
            : activeReplyBanner?.sessionItemId

        var updatedQueue: [NewReplyBanner] = []
        if !pendingReplies.isEmpty {
            for banner in pendingReplies {
                // 用户正在岛内阅读单卡或打字回复的当前卡片，绝对不被后台轮询/后台任务唤醒原地闪关抢走！
                if (isTypingReply || presentationMode.isBanner) && banner.sessionItemId == lockedSessionId {
                    if let liveSession = sessionMap[banner.sessionItemId] {
                        updatedQueue.append(refreshedPendingReplyBanner(banner, from: liveSession))
                    } else {
                        updatedQueue.append(banner)
                    }
                    continue
                }
                guard let liveSession = sessionMap[banner.sessionItemId] else {
                    // 已从 Orca 消失/关闭的会话立即清出顶部直回卡，不残留死条目
                    continue
                }
                // 持久化待办项（needs_you / waitingApproval / pinned / 活跃报错）：永久豁免 TTL、临时无终稿与已读核销
                if isPersistentPendingSession(liveSession, now: now) {
                    updatedQueue.append(refreshedPendingReplyBanner(banner, from: liveSession))
                    continue
                }
                let age = now.timeIntervalSince(banner.timestamp)
                let ttl: TimeInterval = settings.requireManualReviewConfirm ? 86400 : 1800
                if age > ttl {
                    continue
                }
                // 关闭「手动确认完成」时，保持旧自动已读逻辑；开启时仅在用户实际回复或点「确认完成」后才核销
                if !settings.requireManualReviewConfirm,
                   presentationMode == .collapsed,
                   !isTypingReply,
                   banner.sessionItemId == focusedSessionId,
                   age > 8 {
                    continue
                }
                // 只要该会话重新进入执行中、属于 Bot 子工人，或最新日志已不是等待回复的终稿 → 立刻核销
                if liveSession.state == .running || liveSession.orcaIsBotWorker || liveSession.finalTurnReply == nil {
                    continue
                }
                // 若该轮回复已被用户手动确认完成，同步核销
                if isSessionReviewConfirmed(liveSession) {
                    continue
                }
                // 若降级为纯汇报且未被手动钉住、且不是报错异常 → 不再占用顶部直回/报错卡
                if !isDecisionTurn(liveSession) && !isSessionPinned(liveSession.id) && liveSession.lastErrorText == nil {
                    continue
                }
                // 关闭手动确认模式时，才按 Orca 原生已读自动核销
                if !settings.requireManualReviewConfirm && liveSession.isOrcaSession && !liveSession.orcaUnread {
                    if liveSession.id == focusedSessionId || (presentationMode == .collapsed && age > 12) {
                        continue
                    }
                }
                updatedQueue.append(refreshedPendingReplyBanner(banner, from: liveSession))
            }
        }

        // 用户停留在独立「需你拍板 / 执行报错」单卡时，确保该作用域所有活跃真源项都在队列中（不打断当前阅读焦点）
        if presentationMode.isBanner {
            let scopedBackfill: [AgentSessionItem] = {
                switch bannerReplyScope {
                case .urgentBellOnly:
                    return latestSessions
                        .filter { !$0.orcaIsBotWorker && $0.state != .running && ($0.orcaNeedsYouTitle != nil || $0.state == .waitingApproval) && !isSessionReviewConfirmed($0) }
                        .sorted { $0.lastActivity > $1.lastActivity }
                case .errorAlertOnly:
                    return latestSessions
                        .filter { !$0.orcaIsBotWorker && $0.state != .running && $0.lastErrorText != nil && !isSessionReviewConfirmed($0) && ($0.orcaUnread || now.timeIntervalSince($0.lastActivity) < 12 * 3600) }
                        .sorted { $0.lastActivity > $1.lastActivity }
                case .all, .regularChatOnly:
                    return []
                }
            }()
            if !scopedBackfill.isEmpty {
                let existingIds = Set(updatedQueue.map(\.sessionItemId))
                for s in scopedBackfill where !existingIds.contains(s.id) {
                    updatedQueue.append(makeReplyBanner(from: s))
                }
            }
        }

        if updatedQueue != pendingReplies {
            pendingReplies = updatedQueue
            if let locked = lockedSessionId,
               let keptIdx = pendingReplies.firstIndex(where: { $0.sessionItemId == locked }) {
                activeReplyIndex = keptIdx
            }
            reconcileBannerAfterQueueMutation()
        }
    }

    /// 检测整轮真正完成的 AI 回复 + 实时反向同步“已在客户端处理”的会话：
    /// - 若待回复队列中的某会话已在原客户端发了新指令或重新进入运行态（state == .running 或 finalTurnReply == nil），自动实时消卡
    /// - 同步刷新队列卡片上的推荐策略与图片附件，避免状态陈旧
    private func detectNewReplies(in latestSessions: [AgentSessionItem]) {
        if !didBootstrapReplies {
            for s in latestSessions {
                if let r = s.finalTurnReply, !r.isEmpty {
                    let turnKey = s.orcaNeedsYouFingerprint.map { "\($0)|\(r)" } ?? r
                    seenReplyFingerprints[s.id] = turnKey
                }
            }
            didBootstrapReplies = true
            // 首次启动时若 Antigravity 已有正在等待回答的 ask_question，静默挂载到提问队列（不误响铃，但展开即见）
            syncAntigravityLogQuestions(in: latestSessions, notifyNew: false)
            return
        }

        // 0a. 实时同步 Antigravity ask_question（新提问秒弹，窗口内已答则毫秒级核销）
        syncAntigravityLogQuestions(in: latestSessions, notifyNew: true)

        // 0b. 反向核销“已在原应用窗口作答/批准”或已超时的 Hook 阻塞问答/审批卡（防僵尸卡残留顶部）：
        //    - 超过 300s（已超 hook 客户端 295s 超时上限）必为死连接 → 立刻清理
        //    - 对应会话日志在提问之后已推进（进入运行中执行后续工具，或已产出终稿完成回复）→ 说明用户已在应用内处理完，立刻核销！
        if !pendingQuestions.isEmpty || !pendingApprovals.isEmpty {
            let now = Date()
            let sessionMap = Dictionary(
                latestSessions.map { ($0.id, $0) },
                uniquingKeysWith: { first, second in first.lastActivity >= second.lastActivity ? first : second }
            )
            let hadBlocking = true

            var staleQIds = Set<String>()
            for q in pendingQuestions {
                // Antigravity 日志驱动提问由 syncAntigravityLogQuestions 精确托管，无 295s Socket 超时限制
                if q.id.hasPrefix("agy-ask:") { continue }
                let age = now.timeIntervalSince(q.createdAt)
                if age > 300 {
                    staleQIds.insert(q.id)
                    q.skip()
                    continue
                }
                if let live = sessionMap[q.sessionKey],
                   live.lastActivity > q.createdAt.addingTimeInterval(1.5),
                   live.state != .waitingApproval {
                    // 若日志时间已晚于提问且最新工具不是 AskUserQuestion（已继续执行或已收尾），说明用户已在应用内作答
                    if live.currentTool != "AskUserQuestion" {
                        staleQIds.insert(q.id)
                        q.skip()
                    }
                }
            }
            if !staleQIds.isEmpty {
                pendingQuestions.removeAll { staleQIds.contains($0.id) }
            }

            var staleAIds = Set<String>()
            for a in pendingApprovals {
                let age = now.timeIntervalSince(a.createdAt)
                if age > 300 {
                    staleAIds.insert(a.id)
                    continue
                }
                if let live = sessionMap[a.sessionKey],
                   live.lastActivity > a.createdAt.addingTimeInterval(2.0),
                   live.state == .completed || live.finalTurnReply != nil {
                    staleAIds.insert(a.id)
                }
            }
            if !staleAIds.isEmpty {
                pendingApprovals.removeAll { staleAIds.contains($0.id) }
            }

            if hadBlocking && pendingQuestions.isEmpty && pendingApprovals.isEmpty {
                isTypingReply = false
                if presentationMode.isBanner && newReplyBanner == nil && !preferContextBanner {
                    onRequestCollapse?()
                }
            }
        }

        // 1. 反向实时核销与作用域对齐
        pruneAndSyncPendingReplies(with: latestSessions)

        // 2. 入队本轮新真正完成的会话（只要某会话重新进入执行中/未终稿，立刻清掉旧指纹，确保下一轮即使回复相同短句也能正常弹出）
        var newlyFinished: [AgentSessionItem] = []
        for s in latestSessions {
            if s.state == .running || s.finalTurnReply == nil {
                seenReplyFingerprints.removeValue(forKey: s.id)
                if s.state == .running {
                    recentFyiFingerprints.removeValue(forKey: s.id)
                }
                continue
            }
            guard let finalReply = s.finalTurnReply, !finalReply.isEmpty else { continue }
            let turnKey = s.orcaNeedsYouFingerprint.map { "\($0)|\(finalReply)" } ?? finalReply
            let previous = seenReplyFingerprints[s.id]
            if previous != turnKey {
                seenReplyFingerprints[s.id] = turnKey
                if Date().timeIntervalSince(s.lastActivity) < 300 || s.orcaNeedsYouTitle != nil {
                    newlyFinished.append(s)
                }
            }
        }

        guard !newlyFinished.isEmpty else { return }
        // 记录用户当前正在查看/回复的会话 ID（优先取当前单卡作用域真实展示的会话），阅读或打字期间绝不强行切走当前卡片
        let lockedSessionId = (isTypingReply || presentationMode.isOpen)
            ? (presentationMode.isBanner ? activeScopedReplyBanner?.sessionItemId : activeReplyBanner?.sessionItemId)
            : nil

        // 按完成时间升序依次头插，让最新完成的排在 index 0，同时保留所有已完成会话
        newlyFinished.sort { $0.lastActivity < $1.lastActivity }

        var addedBannerCount = 0
        var latestErrorSession: AgentSessionItem? = nil
        var latestFyiCompletion: AgentSessionItem? = nil
        var latestFyiIsFocusedPage = false
        for s in newlyFinished {
            // Bot 后台子工人彻底静音，不弹卡、不响提示音
            if s.orcaIsBotWorker { continue }
            if isSessionReviewConfirmed(s) { continue }
            guard let finalReply = s.finalTurnReply else { continue }

            // 报错中断：无论当前是否聚焦，立即触发显式异常告警，绝不静默失踪
            if s.lastErrorText != nil {
                latestErrorSession = s
                continue
            }

            let isViewingThisReadPage = (s.id == focusedSessionId && s.isOrcaSession && !s.orcaUnread)
            let needsReply = AgentCollectors.needsUserReplyDecision(finalReply)
            if needsReply || s.orcaNeedsYouTitle != nil {
                if !settings.requireManualReviewConfirm && isViewingThisReadPage && s.orcaNeedsYouTitle == nil {
                    // 关闭手动确认模式且正停在本页：不入待回复队列，但仍给响音 + 2.3s 无遮挡横向轻通知
                    latestFyiCompletion = s
                    latestFyiIsFocusedPage = true
                    continue
                }
                let summary = ContextSummaryEngine.extractLastParagraphSummary(finalReply)
                let liveRec = s.effectiveRecommendation(warn: settings.contextWarnPercent, critical: settings.contextCriticalPercent)
                let banner = NewReplyBanner(
                    id: UUID().uuidString,
                    sessionItemId: s.id,
                    rawSessionId: s.rawSessionId,
                    vendor: s.vendor,
                    title: s.title,
                    cwd: s.cwd,
                    summaryParagraph: summary,
                    fullReply: s.latestReply ?? finalReply,
                    imagePaths: s.replyImagePaths,
                    recommendation: liveRec,
                    contextLabel: s.contextUsedTokens > 0 ? s.formattedTokens : nil,
                    orcaSessionId: s.orcaSessionId,
                    orcaWorktreeId: s.orcaWorktreeId,
                    orcaBadgeText: s.orcaBadgeText,
                    orcaIsBot: s.orcaIsBot,
                    orcaBotName: s.orcaIsBot ? (s.orcaBotName ?? s.orcaWorkspace) : nil,
                    orcaIsBotHome: s.orcaIsBotHome,
                    orcaTabLabel: s.orcaTabLabel,
                    needsUserReply: true,
                    timestamp: Date()
                )
                pendingReplies.removeAll { $0.sessionItemId == s.id }
                pendingReplies.insert(banner, at: 0)
                if s.orcaNeedsYouTitle == nil && s.state != .waitingApproval {
                    recordCompletionToken("reply:\(banner.id)")
                }
                addedBannerCount += 1
            } else if isSubstantiveFyiReply(s) {
                // Tier 2 纯交付完成：
                // - 后台/切换其他标签页或应用时：登记 recentFyiFingerprints（右耳留驻青绿 ✓ 轻入口）并响音 + 轻提示；
                // - 正停在本页时：不攒右耳未读角标，但照常响 Glass 音 + 轻拉 2.3s 无遮挡横向窄条，防看手机/看副屏错过完成！
                if !isViewingThisReadPage {
                    recentFyiFingerprints[s.id] = (replyFingerprint(for: s), Date())
                }
                latestFyiCompletion = s
                latestFyiIsFocusedPage = isViewingThisReadPage
            }
        }

        if let errSession = latestErrorSession {
            hasUnseenCompletion = true
            playSound("Tink")
            if presentationMode != .expanded && !isTypingReply {
                if settings.whisperNotificationsEnabled && presentationMode.isCompactCapsule {
                    showWhisperNotice(
                        vendor: errSession.vendor,
                        leftText: errSession.vendor.rawValue,
                        rightText: "执行报错 !",
                        tone: .error,
                        sessionId: errSession.id,
                        duration: 3.2
                    )
                } else {
                    openErrorBanner(focusSessionId: errSession.id)
                }
            }
        }

        if addedBannerCount > 0 {
            trimPendingRepliesIfNeeded(protectingSessionId: lockedSessionId, using: latestSessions)
            // 仅在收起胶囊态才默认把顶部直回条设为紧凑折叠态；用户在主面板展开阅读时绝不把正在看的直回框原地折起来！
            if !isTypingReply && presentationMode.isCompactCapsule {
                isReplyBannerCollapsed = true
            }
            if let locked = lockedSessionId,
               let keptIdx = pendingReplies.firstIndex(where: { $0.sessionItemId == locked }) {
                activeReplyIndex = keptIdx
            } else {
                activeReplyIndex = 0
            }

            // 若用户此刻正停留在独立单卡中阅读/回复，绝不强制切走或用其他作用域卡片覆盖当前视野，仅同步队列计数与音画轻反馈
            if !presentationMode.isBanner {
                preferContextBanner = false
                preferCompletionBanner = false
                contextBanner = nil
                completionNotice = nil
            }
            hasUnseenCompletion = true
            playSound("Glass")

            if presentationMode.isCompactCapsule && !isTypingReply && latestErrorSession == nil, let top = activeReplyBanner {
                if settings.whisperNotificationsEnabled {
                    let isNeedsYou = sessions.first(where: { $0.id == top.sessionItemId })?.orcaNeedsYouTitle != nil
                    showWhisperNotice(
                        vendor: top.vendor,
                        leftText: top.vendor.rawValue,
                        rightText: isNeedsYou ? "等你拍板" : "待你回复 ✓",
                        tone: isNeedsYou ? .needsYou : .completed,
                        sessionId: top.sessionItemId,
                        duration: 2.6
                    )
                } else {
                    let isNeedsYou = sessions.first(where: { $0.id == top.sessionItemId })?.orcaNeedsYouTitle != nil
                    bannerReplyScope = isNeedsYou ? .urgentBellOnly : .regularChatOnly
                    let popDuration: TimeInterval = top.needsUserReply ? 15.0 : 10.0
                    onRequestBannerPop?(estimatedReplyBannerHeight(for: top), popDuration)
                }
            }
        } else if let fyi = latestFyiCompletion, latestErrorSession == nil {
            let summaryText = ContextSummaryEngine.extractLastParagraphSummary(fyi.finalTurnReply ?? fyi.latestReply ?? "", maxChars: 240)
            // 若用户此刻正在单卡阅读另一条汇报/拍板，绝不覆盖眼前内容或重设倒计时，仅静默响一声并留驻右耳 ✓ 入口
            if presentationMode.isBanner {
                if !latestFyiIsFocusedPage {
                    hasUnseenCompletion = true
                }
                playSound("Glass")
                return
            }
            completionNotice = CompletionNotice(
                id: UUID().uuidString,
                sessionItemId: fyi.id,
                vendor: fyi.vendor,
                title: fyi.title,
                summary: summaryText.isEmpty ? (fyi.conciseSummaryLine ?? "任务已完成") : summaryText,
                orcaSessionId: fyi.orcaSessionId,
                orcaWorktreeId: fyi.orcaWorktreeId,
                orcaIsBot: fyi.orcaIsBot,
                orcaBotName: fyi.orcaIsBot ? (fyi.orcaBotName ?? fyi.orcaWorkspace) : nil,
                orcaIsBotHome: fyi.orcaIsBotHome,
                orcaTabLabel: fyi.orcaTabLabel,
                cwd: fyi.cwd,
                timestamp: Date()
            )
            if let noticeId = completionNotice?.id {
                recordCompletionToken("fyi:\(noticeId)")
            }
            if !latestFyiIsFocusedPage {
                preferCompletionBanner = true
                preferContextBanner = false
                contextBanner = nil
                hasUnseenCompletion = true
            }
            playSound("Glass")

            if presentationMode != .expanded && !isTypingReply {
                if presentationMode.isCompactCapsule && (settings.whisperNotificationsEnabled || latestFyiIsFocusedPage) {
                    // 本页纯完成始终只走 33px 无遮挡横向轻拉提示（2.3s 自动缩回），绝不向下弹大黑框遮住正在阅读的正文
                    showWhisperNotice(
                        vendor: fyi.vendor,
                        leftText: fyi.vendor.rawValue,
                        rightText: "已完成 ✓",
                        tone: .completed,
                        sessionId: fyi.id,
                        duration: 2.3
                    )
                } else if !latestFyiIsFocusedPage {
                    onRequestBannerPop?(144, 6.5)
                }
            }
        }
    }

    func dismissContextBanner() {
        contextBanner = nil
        preferContextBanner = false
        if presentationMode.isBanner && pendingReplies.isEmpty { onRequestCollapse?() }
    }

    /// 外部窗口点击（如在 Orca / Antigravity / Claude / Codex 侧边栏点击打开另一个会话）后快速触发焦点探测
    func notifyExternalClick() {
        let target = FrontmostSessionTracker.frontmostTarget()
        guard !target.isSelf, (target.vendor != nil || target.isOrca) else { return }
        if target.isOrca {
            OrcaBridge.invalidateActiveWorktreeCache()
        }
        clickProbeWorkItem?.cancel()
        clickSecondProbeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.pollFrontmostFocus(triggerPopup: true, forceOrcaRefresh: true)
            }
        }
        clickProbeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        // Antigravity 的 .pbtxt 或 Orca 的活跃 Tab 有时在点击后 ~0.7s 落盘，再补一次可取消防抖检查并顺手刷新会话状态
        let second = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.pollFrontmostFocus(triggerPopup: true, forceOrcaRefresh: true)
                self?.refreshNow(forceOrcaFresh: true)
            }
        }
        clickSecondProbeWorkItem = second
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: second)
    }

    private func startFocusTracking() {
        let myPid = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPid {
            lastExternalApp = front
        }
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self else { return }
                if let app = activated, app.processIdentifier != myPid {
                    self.lastExternalApp = app
                }
                self.pollFrontmostFocus(triggerPopup: true)
            }
        }
        focusTimer?.invalidate()
        // App 切换由 NSWorkspace 通知即时触发，Orca 内点击由 notifyExternalClick 0.28s 触发；6.0s 兜底进一步压低后台唤醒
        focusTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollFrontmostFocus(triggerPopup: true)
            }
        }
    }

    /// 后台线程异步焦点探测（主线程零磁盘 I/O）：打开或切换到任意 Orca / Antigravity / Claude / Codex 会话时秒弹上下文单卡
    func pollFrontmostFocus(triggerPopup: Bool, forceOrcaRefresh: Bool = false) {
        if isTypingReply || isPollingFocus { return }
        let target = FrontmostSessionTracker.frontmostTarget()
        if target.isSelf { return }

        guard target.isOrca || target.vendor != nil else {
            focusedVendor = nil
            focusedSessionId = nil
            focusedSessionSnapshot = nil
            lastAnnouncedFocusKey = nil
            isFocusedOnEmptyOrca = false
            isFrontmostAppStandaloneClient = false
            return
        }

        isFrontmostAppStandaloneClient = (!target.isOrca && target.vendor != nil)
        isPollingFocus = true
        let currentList = sessions
        let isOrca = target.isOrca
        let targetVendor = target.vendor
        DispatchQueue.global(qos: .utility).async {
            let resolved: AgentSessionItem?
            let emptyOrca: Bool
            if isOrca {
                let detail = FrontmostSessionTracker.resolveFocusedOrcaSessionDetailed(
                    sessions: currentList,
                    forceRefresh: forceOrcaRefresh
                )
                resolved = detail.session
                emptyOrca = detail.isExplicitEmptyOrca
            } else {
                resolved = targetVendor.flatMap { FrontmostSessionTracker.resolveFocusedSession(vendor: $0, sessions: currentList) }
                emptyOrca = false
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isPollingFocus = false
                if self.isTypingReply { return }

                self.isFocusedOnEmptyOrca = emptyOrca
                guard let hit = resolved else {
                    self.focusedVendor = targetVendor
                    self.focusedSessionId = nil
                    self.focusedSessionSnapshot = nil
                    self.lastAnnouncedFocusKey = nil
                    if self.contextBanner?.reason == .focusSwitch {
                        self.dismissContextBanner()
                    }
                    return
                }
                let resolvedVendor = hit.vendor
                let focusKey = "\(isOrca ? "orca" : resolvedVendor.rawValue):\(hit.id)"
                let changed = (self.lastAnnouncedFocusKey != focusKey)
                self.focusedVendor = resolvedVendor
                self.focusedSessionId = hit.id
                self.focusedSessionSnapshot = hit
                if !hit.orcaUnread {
                    self.recentFyiFingerprints.removeValue(forKey: hit.id)
                }

                if changed {
                    self.lastAnnouncedFocusKey = focusKey
                    let now = Date()
                    let showingAnyBanner = self.presentationMode.isBanner && !self.preferContextBanner
                    let hitIsUrgent = hit.isUrgent(warn: self.settings.contextWarnPercent, critical: self.settings.contextCriticalPercent)
                    // 仅当会话达到预警/红档（或用户主动开启「健康低水位也弹伴随卡」）时才轻弹伴随浮条，彻底杜绝 9% 健康态频繁挡住 Orca 顶栏 Tab！
                    let shouldPopForFocus = hitIsUrgent || self.settings.contextPopupOnHealthySwitch
                    if triggerPopup,
                       self.settings.contextCompanionPopupEnabled,
                       shouldPopForFocus,
                       self.activeApproval == nil,
                       self.activeQuestion == nil,
                       !showingAnyBanner,
                       !self.isTypingReply,
                       now.timeIntervalSince(self.lastFocusPopupAt) > 0.8 {
                        self.lastFocusPopupAt = now
                        self.preferContextBanner = true
                        self.contextBanner = ContextSentinelBanner(
                            id: UUID().uuidString,
                            reason: .focusSwitch,
                            session: hit,
                            timestamp: now
                        )
                        if self.presentationMode != .expanded {
                            self.showSettingsOverlay = false
                            self.onRequestBannerPop?(132, hitIsUrgent ? 6.5 : 4.5)
                        }
                    }
                } else if let existing = self.contextBanner, existing.session.id == hit.id, existing.session != hit {
                    self.contextBanner = ContextSentinelBanner(
                        id: existing.id,
                        reason: existing.reason,
                        session: hit,
                        timestamp: existing.timestamp
                    )
                }
            }
        }
    }

    private static func levelRank(_ level: String) -> Int {
        switch level {
        case "danger", "drift": return 2
        case "warn": return 1
        default: return 0
        }
    }

    /// 水位升档监测：任意活跃会话按用户设置阈值从 normal 跨入 warn / danger 时立刻轻弹单个上下文预警单卡
    private func checkContextEscalation(in latestSessions: [AgentSessionItem]) {
        let w = settings.contextWarnPercent
        let c = settings.contextCriticalPercent
        if !didBootstrapLevels {
            for s in latestSessions {
                lastContextLevelRanks[s.id] = Self.levelRank(s.effectiveSentinelLevel(warn: w, critical: c))
            }
            didBootstrapLevels = true
            return
        }

        for s in latestSessions {
            let rank = Self.levelRank(s.effectiveSentinelLevel(warn: w, critical: c))
            let prev = lastContextLevelRanks[s.id] ?? 0
            lastContextLevelRanks[s.id] = rank
            guard rank > prev, rank >= 1 else { continue }
            guard settings.contextCompanionPopupEnabled else { continue }
            let isRelevant = (s.id == focusedSessionId) || (Date().timeIntervalSince(s.lastActivity) < 300)
            guard isRelevant, !hasBlockingInteraction else { continue }

            preferContextBanner = true
            contextBanner = ContextSentinelBanner(
                id: UUID().uuidString,
                reason: .levelEscalated,
                session: s,
                timestamp: Date()
            )
            playSound("Tink")
            if presentationMode != .expanded {
                showSettingsOverlay = false
                onRequestBannerPop?(132, 6.8)
            }
            break
        }
    }

    private func rescheduleTimer(force: Bool = false) {
        let hasActiveWork = !liveActivities.isEmpty
            || !optimisticRunningSessionIds.isEmpty
            || rawSessions.contains { $0.state == .running || $0.state == .waitingApproval }
        // 主通路由 FSEvents + 三端 Hook 毫秒级事件驱动；Timer 仅作兜底保险丝（展开 3.0s / 活跃 5.0s / 纯空闲 15.0s）
        let interval: TimeInterval = isExpanded ? 3.0 : (hasActiveWork ? 5.0 : 15.0)
        if !force, timer != nil, abs(currentTimerInterval - interval) < 0.01 {
            return
        }
        timer?.invalidate()
        currentTimerInterval = interval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshNow() }
        }
    }

    func refreshNow(
        forceQuota: Bool = false,
        userInitiated: Bool = false,
        forceOrcaFresh: Bool = false,
        forceNativeFresh: Bool = false
    ) {
        refreshAccessibilityTrust()
        let effectiveForceFresh = forceOrcaFresh || userInitiated || forceQuota
        let effectiveForceNative = forceNativeFresh || userInitiated || forceQuota
        // 用户正在打字或正拖着图片瞄准卡片时暂停列表重排：杜绝打断中文输入法、杜绝拖拽期间卡片跳动与重绘卡顿！
        if (isTypingReply || isDropTargeted) && !forceQuota {
            pendingRefresh = true
            pendingForceOrcaFresh = pendingForceOrcaFresh || effectiveForceFresh
            pendingForceNativeFresh = pendingForceNativeFresh || effectiveForceNative
            return
        }
        // 单飞锁不再静默丢弃并发事件（如常规采集进行到一半时恰好抵达 Stop Hook / WAL 完工事件）：合并记账，本轮一结束立刻无缝补跑！
        if isRefreshing {
            pendingRefresh = true
            pendingForceOrcaFresh = pendingForceOrcaFresh || effectiveForceFresh
            pendingForceNativeFresh = pendingForceNativeFresh || effectiveForceNative
            return
        }
        isRefreshing = true
        pendingRefresh = false
        pendingForceOrcaFresh = false
        pendingForceNativeFresh = false
        // 清理超过 90 秒的过期实时 Hook，避免历史会话残留“运行中”状态
        let cutoff = Date().addingTimeInterval(-90)
        liveActivities = liveActivities.filter { $0.value.timestamp >= cutoff }
        let liveCopy = liveActivities
        let expandedNow = isExpanded

        DispatchQueue.global(qos: effectiveForceFresh ? .userInitiated : .utility).async {
            let snap = AgentCollectors.collectAll(
                liveActivities: liveCopy,
                isExpanded: expandedNow,
                forceOrcaFresh: effectiveForceFresh,
                forceNativeFresh: effectiveForceNative
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                defer {
                    self.isRefreshing = false
                    self.rescheduleTimer()
                    if self.pendingRefresh && !self.isTypingReply {
                        let nextForce = self.pendingForceOrcaFresh
                        let nextNative = self.pendingForceNativeFresh
                        self.pendingRefresh = false
                        self.pendingForceOrcaFresh = false
                        self.pendingForceNativeFresh = false
                        DispatchQueue.main.async { [weak self] in
                            self?.refreshNow(forceOrcaFresh: nextForce, forceNativeFresh: nextNative)
                        }
                    }
                }
                // 若后台采集期间用户开始打字或开始拖图瞄准，放弃本帧 UI 列表覆写，等结束后立刻补刷
                if self.isTypingReply || self.isDropTargeted {
                    self.pendingRefresh = true
                    self.pendingForceOrcaFresh = self.pendingForceOrcaFresh || effectiveForceFresh
                    self.pendingForceNativeFresh = self.pendingForceNativeFresh || effectiveForceNative
                    return
                }
                if self.rawSessions != snap.sessions {
                    self.rawSessions = snap.sessions
                    self.completionEventRevision &+= 1
                }
                if self.localQuotas != snap.quotas { self.localQuotas = snap.quotas }
                if self.todayTotalTokens != snap.todayTotalTokens { self.todayTotalTokens = snap.todayTotalTokens }
                if self.hasMultiTabNonBotWorktreeFromDB != snap.hasMultiTabNonBotWorktree {
                    self.hasMultiTabNonBotWorktreeFromDB = snap.hasMultiTabNonBotWorktree
                }
                let projectedSessions = self.sessions
                self.syncPendingReviews(in: projectedSessions)
                self.checkContextEscalation(in: projectedSessions)
                self.detectNewReplies(in: projectedSessions)
                self.completionEventRevision &+= 1
                if userInitiated {
                    self.showToast("已刷新 Orca 会话与三家额度", duration: 2.0)
                }
                // 仅在尚未通过 Orca 同步到实时 Antigravity 额度时，才用本地缓存兜底，避免每 3 秒覆写 Orca 实时数据触发无谓重绘
                if self.antigravityQuotas.isEmpty {
                    let (cachedAgy, _) = AntigravityQuotaSyncer.loadCachedQuotas()
                    if !cachedAgy.isEmpty {
                        self.antigravityQuotas = cachedAgy
                    }
                }
                // Orca 运行时已由 `orca account list` 统一同步三家额度，跳过无谓的前台 AX 被动扫描以降低后台 CPU
                let passiveInterval: TimeInterval = self.isExpanded ? 20 : 60
                if !OrcaBridge.isOrcaRunning() && self.isAccessibilityTrusted && Date().timeIntervalSince(self.lastAgyQuotaPassiveScan) > passiveInterval {
                    self.lastAgyQuotaPassiveScan = Date()
                    DispatchQueue.global(qos: .utility).async {
                        if let fresh = AntigravityQuotaSyncer.tryPassiveSyncFromFrontmostAntigravity(), !fresh.isEmpty {
                            DispatchQueue.main.async { [weak self] in
                                guard let self else { return }
                                if self.antigravityQuotas != fresh { self.antigravityQuotas = fresh }
                            }
                        }
                    }
                }
                if !OrcaBridge.isOrcaRunning() && self.isAccessibilityTrusted && Date().timeIntervalSince(self.lastClaudePassiveScan) > passiveInterval {
                    self.lastClaudePassiveScan = Date()
                    DispatchQueue.global(qos: .utility).async {
                        if let fresh = ClaudeDesktopQuotaSyncer.tryPassiveSyncFromFrontmostClaude(), !fresh.isEmpty {
                            DispatchQueue.main.async { [weak self] in
                                guard let self else { return }
                                self.claudeQuotaTokenExpired = false
                                if self.claudeQuotas != fresh { self.claudeQuotas = fresh }
                            }
                        }
                    }
                }
            }
        }

        // Orca 聚合三家实时额度：当 Orca 运行时，每 2 分钟（或点刷新 / 切到额度页）一次性 0 切窗拉取 Claude / Antigravity / Codex 实时额度！
        let orcaActive = OrcaBridge.isOrcaRunning()
        if orcaActive && (forceQuota || Date().timeIntervalSince(lastOrcaQuotaFetch) > 120) {
            lastOrcaQuotaFetch = Date()
            DispatchQueue.global(qos: .utility).async {
                if let snap = OrcaBridge.fetchAllRateLimits() {
                    DispatchQueue.main.async { [weak self] in
                        self?.applyOrcaRateLimits(snap)
                    }
                }
            }
        }

        // Codex 实时额度：未通过 Orca 刷新时，每 2 分钟 0 切窗后台静默拉取官方 wham/usage
        if !orcaActive && (forceQuota || Date().timeIntervalSince(lastCodexQuotaFetch) > 120) {
            lastCodexQuotaFetch = Date()
            Task.detached(priority: .utility) {
                let fetched = await CodexQuotaFetcher.fetchQuotas()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if !fetched.isEmpty && self.codexLiveQuotas != fetched {
                        self.codexLiveQuotas = fetched
                    }
                }
            }
        }

        if !orcaActive && (forceQuota || Date().timeIntervalSince(lastClaudeQuotaFetch) > 120) {
            lastClaudeQuotaFetch = Date()
            Task.detached(priority: .utility) {
                let state = await ClaudeQuotaFetcher.fetchQuotaState()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ok(let fetched):
                        self.claudeQuotaTokenExpired = false
                        if self.claudeQuotas != fetched { self.claudeQuotas = fetched }
                    case .tokenExpired(let cached, _):
                        self.claudeQuotaTokenExpired = true
                        if !cached.isEmpty && self.claudeQuotas != cached {
                            self.claudeQuotas = cached
                        }
                    case .unavailable(let cached, _):
                        self.claudeQuotaTokenExpired = false
                        if !cached.isEmpty && self.claudeQuotas != cached {
                            self.claudeQuotas = cached
                        }
                    }
                }
            }
        }

        if !isFetchingMonthlyUsage && (forceQuota || monthlyUsage.isEmpty || Date().timeIntervalSince(lastMonthlyUsageFetch) > 180) {
            isFetchingMonthlyUsage = true
            lastMonthlyUsageFetch = Date()
            let shouldForce = forceQuota
            DispatchQueue.global(qos: .background).async {
                let stats = MonthlyUsageAggregator.collectLast30Days(force: shouldForce)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isFetchingMonthlyUsage = false
                    if !stats.isEmpty && self.monthlyUsage != stats {
                        self.monthlyUsage = stats
                    }
                }
            }
        }
    }
}
