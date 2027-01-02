import Foundation
import SwiftUI

enum NotchTab: String, CaseIterable, Identifiable {
    case sessions = "会话"
    case quotas = "额度"
    case shelf = "暂存"

    var id: String { rawValue }
}

enum SessionListFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case pendingReview = "待处理"
    case running = "运行中"
    case bots = "Bots"

    var id: String { rawValue }
}

/// 灵动岛四态展示模式：收起胶囊 / 横向轻通知（2s 液态拉长提示） / 单卡轻弹 / 全展开主面板
enum NotchPresentationMode: Equatable {
    case collapsed
    case whisper
    case banner(CGFloat)
    case expanded

    var isOpen: Bool {
        switch self {
        case .banner, .expanded: return true
        case .collapsed, .whisper: return false
        }
    }
    var isWhisper: Bool { self == .whisper }
    var isCompactCapsule: Bool { self == .collapsed || self == .whisper }
    var isBanner: Bool {
        if case .banner = self { return true }
        return false
    }
}

/// 刘海横向轻通知数据模型（后台 AI 跑完 / 等你拍板时在折叠刘海左右拉长 ~2.3s 轻提示后温柔缩回）
struct NotchWhisperNotice: Equatable, Identifiable {
    enum Tone: Equatable {
        case completed
        case needsYou
        case error
        case vendor
    }
    let id: String
    let vendor: AgentVendor
    let leftText: String
    let rightText: String
    let tone: Tone
    let sessionId: String?

    var accentColor: Color {
        switch tone {
        case .completed: return Color(red: 0.36, green: 0.94, blue: 0.60)
        case .needsYou: return Color(red: 1.0, green: 0.72, blue: 0.28)
        case .error: return Color(red: 1.0, green: 0.44, blue: 0.44)
        case .vendor: return vendor.accentColor
        }
    }
}

/// 拖拽文件/截图进入刘海时的精准落点：暂存架 / 默认推荐会话 / 任意指定会话卡片
enum NotchDropZone: Hashable {
    case shelf
    case replyDefault
    case session(String)

    var isAI: Bool {
        switch self {
        case .shelf: return false
        case .replyDefault, .session: return true
        }
    }

    var targetSessionId: String? {
        if case .session(let id) = self { return id }
        return nil
    }
}

enum AgentVendor: String, CaseIterable, Identifiable {
    case claude = "Claude"
    case codex = "Codex"
    case antigravity = "Antigravity"

    var id: String { rawValue }

    var badgeText: String {
        switch self {
        case .claude: return "CLD"
        case .codex: return "CDX"
        case .antigravity: return "AGY"
        }
    }

    var accentColor: Color {
        switch self {
        case .claude: return Color(red: 0.92, green: 0.55, blue: 0.42)
        case .codex: return Color(red: 0.49, green: 0.55, blue: 1.0)
        case .antigravity: return Color(red: 0.30, green: 0.62, blue: 1.0)
        }
    }

    static func fromHookSource(_ raw: String) -> AgentVendor {
        let lower = raw.lowercased()
        if lower.contains("codex") { return .codex }
        if lower.contains("antigravity") || lower.contains("gemini") { return .antigravity }
        return .claude
    }
}

enum AgentRunState: String {
    case waitingApproval = "待交互"
    case running = "执行中"
    case completed = "已完成"
    case recent = "活跃"
    case idle = "静默"

    var color: Color {
        switch self {
        case .waitingApproval: return Color(red: 1.0, green: 0.68, blue: 0.24)
        case .running: return Color(red: 0.32, green: 0.92, blue: 0.55)
        case .completed: return Color(red: 0.40, green: 0.88, blue: 0.96)
        case .recent: return Color(red: 0.96, green: 0.80, blue: 0.34)
        case .idle: return Color.white.opacity(0.42)
        }
    }
}

enum ApprovalDecision: Sendable {
    case allowOnce
    case allowAlways
    case deny
}

struct AgentTaskStep: Identifiable, Equatable {
    let id: String
    let title: String
    let status: StepStatus

    enum StepStatus: String, Equatable {
        case pending
        case inProgress
        case completed
    }
}

struct AgentTaskProgress: Equatable {
    let items: [AgentTaskStep]

    var total: Int { items.count }
    var completedCount: Int { items.filter { $0.status == .completed }.count }
    var activeTitle: String? {
        items.first(where: { $0.status == .inProgress })?.title
            ?? items.first(where: { $0.status == .pending })?.title
    }
    var ratio: Double {
        guard total > 0 else { return 0 }
        return Double(completedCount) / Double(total)
    }
}

struct LiveHookActivity: Equatable {
    let sessionKey: String
    let vendor: AgentVendor
    let cwd: String?
    let eventName: String
    let toolName: String?
    let toolSummary: String?
    let timestamp: Date
}

struct PendingApprovalRequest: Identifiable {
    let id: String
    let vendor: AgentVendor
    let sessionKey: String
    let cwd: String?
    let toolName: String
    let commandOrInput: String
    let createdAt: Date
    let respond: @Sendable (ApprovalDecision) -> Void
}

struct QuestionOptionItem: Identifiable, Equatable {
    let id: String
    let label: String
    let description: String?
}

struct QuestionPromptItem: Identifiable, Equatable {
    let id: String
    let header: String
    let questionText: String
    let options: [QuestionOptionItem]
    let multiSelect: Bool
}

struct PendingQuestionRequest: Identifiable {
    let id: String
    let vendor: AgentVendor
    let sessionKey: String
    var sessionTitle: String? = nil
    let cwd: String?
    /// 完整题目列表（1~4 题，与 Claude Code AskUserQuestion / Antigravity ask_question 1:1 对齐）
    let questions: [QuestionPromptItem]
    let createdAt: Date
    /// key 必须为每道题精确的 question 原文（而非 header），value 为字符串（多选以 ", " 拼接）
    let answer: @Sendable ([String: String]) -> Void
    /// 交回原客户端窗口作答（返回 {} 放行原生 UI，不粗暴 deny 杀掉提问）
    let skip: @Sendable () -> Void

    var questionText: String { questions.first?.questionText ?? "" }
    var options: [QuestionOptionItem] { questions.first?.options ?? [] }
    var multiSelect: Bool { questions.first?.multiSelect ?? false }
}

struct CompletionNotice: Identifiable, Equatable {
    let id: String
    var sessionItemId: String? = nil
    let vendor: AgentVendor
    let title: String
    let summary: String
    var orcaSessionId: String? = nil
    var orcaWorktreeId: String? = nil
    var orcaIsBot: Bool = false
    var orcaBotName: String? = nil
    var orcaIsBotHome: Bool = false
    var orcaTabLabel: String? = nil
    var cwd: String? = nil
    let timestamp: Date

    func makeFallbackJumpSession() -> AgentSessionItem? {
        guard let sid = orcaSessionId, !sid.isEmpty else { return nil }
        return AgentSessionItem(
            id: sessionItemId ?? "orca:\(sid)",
            rawSessionId: sid,
            vendor: vendor,
            title: title,
            cwd: cwd,
            gitBranch: nil,
            sentinelLevel: "normal",
            sentinelRecommendation: nil,
            compactCount: 0,
            model: vendor.rawValue,
            state: .completed,
            currentTool: nil,
            contextUsedTokens: 0,
            contextWindowTokens: 0,
            contextIsEstimated: false,
            taskProgress: nil,
            recentTools: [],
            latestReply: summary,
            lastSummaryParagraph: summary,
            orcaSessionId: sid,
            orcaWorkspace: orcaIsBot ? orcaBotName : nil,
            orcaWorktreeId: orcaWorktreeId,
            orcaIsBot: orcaIsBot,
            orcaBotName: orcaIsBot ? orcaBotName : nil,
            orcaIsBotHome: orcaIsBotHome,
            orcaTabLabel: orcaTabLabel,
            lastActivity: timestamp,
            statusDetail: ""
        )
    }
}

/// 灵动岛回复框内已附带的待发图片草稿（支持与文字共存预览、多图叠加、发送时图文一次性合并投递）
struct DraftImageAttachment: Identifiable, Equatable {
    let id: String
    let filePath: String
}

/// 新回复到达时展示的“最后一段总结 + 直接回复执行 + 文本/图片复制”卡片
struct NewReplyBanner: Identifiable, Equatable {
    let id: String
    let sessionItemId: String
    let rawSessionId: String
    let vendor: AgentVendor
    let title: String
    let cwd: String?
    let summaryParagraph: String
    let fullReply: String
    /// 回复中引用或附带的本机图片路径（支持预览与一键复制图片到剪贴板）
    var imagePaths: [String] = []
    let recommendation: SentinelRecommendation?
    /// 上下文占用精简标签（如 `177K / 1M`），让顶部已完成卡的「推荐压缩」有据可依
    var contextLabel: String? = nil
    /// 若该会话由 Orca 托管，携带 Orca Session ID / Worktree 与身份标签（零切窗直发 + 截断列表外仍可精准跳转）
    var orcaSessionId: String? = nil
    var orcaWorktreeId: String? = nil
    var orcaBadgeText: String? = nil
    var orcaIsBot: Bool = false
    var orcaBotName: String? = nil
    var orcaIsBotHome: Bool = false
    var orcaTabLabel: String? = nil
    /// 该终稿是否明确在向用户提问或等待拍板（false = 纯汇报/完成知会，默认折叠输入框）
    var needsUserReply: Bool = true
    /// 该单卡是否为 Agent 执行报错异常告警（如模型不可用 / CLI 错误中断）
    var isErrorAlert: Bool = false
    let timestamp: Date

    /// 当该会话滑出主列表前 20/24 条截断窗口时，仍可凭横幅自带的 Orca 路由元数据直接构造跳转目标
    func makeFallbackJumpSession() -> AgentSessionItem? {
        guard let sid = orcaSessionId, !sid.isEmpty else { return nil }
        return AgentSessionItem(
            id: sessionItemId,
            rawSessionId: rawSessionId,
            vendor: vendor,
            title: title,
            cwd: cwd,
            gitBranch: nil,
            sentinelLevel: "normal",
            sentinelRecommendation: recommendation,
            compactCount: 0,
            model: vendor.rawValue,
            state: .completed,
            currentTool: nil,
            contextUsedTokens: 0,
            contextWindowTokens: 0,
            contextIsEstimated: false,
            taskProgress: nil,
            recentTools: [],
            latestReply: fullReply,
            lastSummaryParagraph: summaryParagraph,
            orcaSessionId: sid,
            orcaWorkspace: orcaIsBot ? orcaBotName : nil,
            orcaWorktreeId: orcaWorktreeId,
            orcaIsBot: orcaIsBot,
            orcaBotName: orcaIsBot ? orcaBotName : nil,
            orcaIsBotHome: orcaIsBotHome,
            orcaTabLabel: orcaTabLabel,
            lastActivity: timestamp,
            statusDetail: ""
        )
    }
}

/// 上下文水位伴随弹窗卡（切应用/切会话轻弹 + 水位跨档自动弹窗）
struct ContextSentinelBanner: Identifiable, Equatable {
    enum Reason: String, Equatable {
        case focusSwitch = "当前焦点会话"
        case levelEscalated = "上下文水位预警"
    }

    let id: String
    let reason: Reason
    let session: AgentSessionItem
    let timestamp: Date
}

struct AgentSessionItem: Identifiable, Equatable {
    let id: String
    let rawSessionId: String
    let vendor: AgentVendor
    let title: String
    let cwd: String?
    let gitBranch: String?
    let sentinelLevel: String // normal / warn / danger / drift
    let sentinelRecommendation: SentinelRecommendation?
    let compactCount: Int
    let model: String
    var state: AgentRunState
    let currentTool: String?
    let contextUsedTokens: Int
    let contextWindowTokens: Int
    let contextIsEstimated: Bool
    let taskProgress: AgentTaskProgress?
    let recentTools: [String]
    let latestReply: String?
    /// 仅当整轮对话真正结束并交还给用户等待回复/拍板时才填充（中间步骤/工具调用期间必为 nil）
    var finalTurnReply: String? = nil
    /// 本轮回复附带或引用的真实本机图片路径
    var replyImagePaths: [String] = []
    let lastSummaryParagraph: String?
    /// 最近一条用户提问（以小字展示在主标题下方，绝不覆盖固定会话标题）
    var recentUserPrompt: String? = nil
    /// 若该会话当前正阻塞等待用户回答选择题（如 Antigravity ask_question），携带完整题目与唯一 step 指纹
    var pendingQuestions: [QuestionPromptItem] = []
    var pendingQuestionId: String? = nil
    /// 若该会话由 Orca 统一宿主托管，携带确定性 CLI 路由字段（Bots / 项目 Worktree）
    var orcaSessionId: String? = nil
    var orcaWorkspace: String? = nil
    var orcaRepo: String? = nil
    var orcaWorktreeId: String? = nil
    var orcaIsBot: Bool = false
    /// Orca 官方未读标记（来自 `orca worktree ps` 的 `activity.unread`）
    var orcaUnread: Bool = false
    /// Orca Bot 的 `needs_you` 待拍板事项标题（来自只读 `bot-items.sqlite`）
    var orcaNeedsYouTitle: String? = nil
    /// Orca Bot `needs_you` 事项精准指纹（`uid:e<last_event_id>:t<last_activity_at>`），用于「暂缓已阅」与新进展自动复现
    var orcaNeedsYouFingerprint: String? = nil
    /// 是否为真实阻塞式审批/提问（PermissionRequest / AskUserQuestion），与可暂缓的 Bot `needs_you` 事项解耦
    var isExplicitBlockingWait: Bool = false
    /// Bot 真实显示名（用于将 `Home` 美化为 `<Bot名> · 主聊天` 及精准侧栏跳转）
    var orcaBotName: String? = nil
    var orcaIsBotHome: Bool = false
    /// 是否属于 Bot 后台派发的子工人 Worktree / 协调器子任务（结果已汇总至对应 Bot 主聊天，默认不进入用户待处理收件箱）
    var orcaIsBotWorker: Bool = false
    /// Orca `unifiedTabs` 原始标签文案（用于跨多 Tab 精准点击定位）
    var orcaTabLabel: String? = nil
    /// 运行中的子 Agent 提示（如 `Black-box QA Tester B`）
    var activeSubagentHint: String? = nil
    /// AI 结论单行速览（当最后一句用户输入是“可以/好的”等短确认时优先展示结论）
    var conciseSummaryLine: String? = nil
    /// 最新一轮因错误中断且尚未恢复时的报错原文（如 Orca `kind == "error"` 模型不可用）
    var lastErrorText: String? = nil
    let lastActivity: Date
    let statusDetail: String

    var isOrcaSession: Bool {
        guard let sid = orcaSessionId else { return false }
        return !sid.isEmpty
    }

    var needsAttention: Bool {
        state == .running || state == .waitingApproval || orcaUnread || (orcaNeedsYouTitle != nil) || (lastErrorText != nil)
    }

    var displayStateText: String {
        if orcaNeedsYouTitle != nil { return "需拍板" }
        if state == .waitingApproval { return "待交互" }
        if state == .running { return "执行中" }
        if lastErrorText != nil { return "异常" }
        if orcaUnread { return "未读" }
        return state.rawValue
    }

    var displayStateColor: Color {
        if orcaNeedsYouTitle != nil { return Color(red: 1.0, green: 0.68, blue: 0.24) }
        if state == .waitingApproval || state == .running { return state.color }
        if lastErrorText != nil { return Color(red: 1.0, green: 0.44, blue: 0.44) }
        if orcaUnread { return Color(red: 0.36, green: 0.94, blue: 0.64) }
        return state.color
    }

    /// Orca 角色/工作区身份徽章（智能去重与瘦身：子工人标「子任务」与主 Bot 清晰区隔；同标题 Bot 仅显示 `Bot`）
    var orcaBadgeText: String? {
        guard isOrcaSession else { return nil }
        if orcaIsBotWorker {
            let owner = (orcaBotName?.isEmpty == false ? orcaBotName! : nil)
            if let owner { return "子任务 · \(owner)" }
            return "子任务"
        }
        if orcaIsBot {
            let name = (orcaBotName?.isEmpty == false ? orcaBotName! : (orcaWorkspace?.isEmpty == false ? orcaWorkspace! : title))
            if orcaIsBotHome || name == title || title.contains(name) {
                return "Bot"
            }
            return "Bot · \(name)"
        }
        let r = (orcaRepo ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let w = (orcaWorkspace ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !r.isEmpty && !w.isEmpty {
            if r.lowercased().contains(w.lowercased()) { return r }
            if (w == "main" || w == "master") && r.count > 10 { return r }
            return "\(r) · \(w)"
        }
        if !r.isEmpty { return r }
        if !w.isEmpty { return w }
        return "Orca"
    }

    var contextRatio: Double {
        guard contextWindowTokens > 0 else { return 0 }
        return min(1.0, max(0.0, Double(contextUsedTokens) / Double(contextWindowTokens)))
    }

    var contextPercent: Int {
        Int((contextRatio * 100.0).rounded())
    }

    /// 严格按用户设置页阈值实时计算当前健康档位（消除设置 65/82% 与卡片 30% 爆红脱节）
    func effectiveSentinelLevel(warn: Int = 65, critical: Int = 82) -> String {
        if sentinelLevel == "drift" { return "drift" }
        guard contextUsedTokens > 0, contextWindowTokens > 0 else { return "normal" }
        if contextPercent >= critical { return "danger" }
        if contextPercent >= warn { return "warn" }
        return "normal"
    }

    func effectiveRecommendation(warn: Int = 65, critical: Int = 82) -> SentinelRecommendation? {
        let lvl = effectiveSentinelLevel(warn: warn, critical: critical)
        guard lvl == "warn" || lvl == "danger" || lvl == "drift" else { return nil }
        if lvl == "danger" || lvl == "drift" || compactCount >= 2 {
            return .switchSession
        }
        return .compact
    }

    func contextAlertColor(warn: Int = 65, critical: Int = 82) -> Color {
        let lvl = effectiveSentinelLevel(warn: warn, critical: critical)
        if lvl == "danger" {
            return Color(red: 1.0, green: 0.36, blue: 0.36)
        }
        if lvl == "warn" || lvl == "drift" {
            return Color(red: 1.0, green: 0.72, blue: 0.25)
        }
        return Color(red: 0.34, green: 0.88, blue: 0.58)
    }

    func contextAlertHint(warn: Int = 65, critical: Int = 82) -> String? {
        let lvl = effectiveSentinelLevel(warn: warn, critical: critical)
        if lvl == "drift" { return "建议换新会话" }
        if let rec = effectiveRecommendation(warn: warn, critical: critical) { return rec.badgeText }
        return nil
    }

    func isUrgent(warn: Int = 65, critical: Int = 82) -> Bool {
        let lvl = effectiveSentinelLevel(warn: warn, critical: critical)
        return lvl == "danger" || lvl == "warn" || lvl == "drift"
    }

    var isUrgentLevel: Bool {
        let th = AppSettings.currentThresholds()
        return isUrgent(warn: th.warn, critical: th.critical)
    }

    var compactNonRecommendedTip: String {
        if sentinelLevel == "danger" { return "不推荐：已达临界，建议先生成交接摘要再换新会话（仍可强制压缩）" }
        if compactCount >= 2 { return "不推荐：已压缩 \(compactCount) 次，建议换新会话" }
        if sentinelLevel == "drift" { return "不推荐：已切线索，建议换新会话" }
        return "可随时复制/发送 /compact 压缩上下文"
    }

    var formattedTokens: String {
        guard contextUsedTokens > 0, contextWindowTokens > 0 else { return "待读取" }
        let prefix = contextIsEstimated ? "~" : ""
        return "\(prefix)\(Self.shortCount(contextUsedTokens)) / \(Self.shortCount(contextWindowTokens))"
    }

    static func shortCount(_ n: Int) -> String {
        if n >= 1_000_000_000 {
            let b = Double(n) / 1_000_000_000.0
            return b >= 100 ? "\(Int(b.rounded()))B" : String(format: "%.1fB", b)
        }
        if n >= 1_000_000 {
            let m = Double(n) / 1_000_000.0
            return m >= 100 ? "\(Int(m.rounded()))M" : (m == m.rounded() ? "\(Int(m))M" : String(format: "%.1fM", m))
        }
        if n >= 1_000 {
            return "\(n / 1_000)K"
        }
        return "\(n)"
    }
}

/// 近 30 天单平台 Token 消耗统计（支持精确日志统计与透明估算标注）
struct MonthlyVendorUsage: Identifiable, Equatable, Sendable {
    var id: String { vendor.rawValue }
    let vendor: AgentVendor
    /// 总吞吐 Token（含 prompt cache 读取）
    let totalTokens: Int
    /// 净新增 Token（不含缓存读；Antigravity 为本地全量对话正文估算）
    let netTokens: Int
    /// 模型输出 Token（若日志提供）
    let outputTokens: Int
    /// 近 30 天有效会话数
    let sessionCount: Int
    /// 是否为估算值（Claude/Codex 精确，Antigravity 为日志字节估算）
    let isEstimated: Bool
    /// 补充说明（如日志体积或缓存明细）
    let detailNote: String
}

struct QuotaPaceInfo: Equatable {
    enum Tone: Equatable {
        case fast
        case balanced
        case comfortable
    }
    let tone: Tone
    let text: String

    var color: Color {
        switch tone {
        case .fast: return Color(red: 1.0, green: 0.45, blue: 0.38)
        case .balanced: return Color(red: 0.55, green: 0.80, blue: 1.0)
        case .comfortable: return Color(red: 0.36, green: 0.90, blue: 0.58)
        }
    }
}

struct VendorQuotaItem: Identifiable, Equatable {
    let id: String
    let vendor: AgentVendor
    let label: String
    let usedPercent: Double
    let resetAt: Date?
    let windowSeconds: TimeInterval?
    /// 可选覆盖文案（如 Antigravity 无本地云端配额时，展示真实本地累计消耗与透明说明，绝不造假）
    var valueOverrideText: String? = nil
    var footnoteText: String? = nil
    var statusBadgeText: String? = nil
    /// 缓存数据对应的重置时间窗口已过期（如昨天缓存的 5h 98% 今早已重置），降为中性灰防误导
    var isStaleReset: Bool = false

    /// 统一归一化后的展示标签（自动兼容旧本地缓存里的 "7天总额度" / "5h 额度"）
    var normalizedLabel: String {
        NotchCopyNormalizer.normalizeQuotaLabel(label)
    }

    var remainingPercent: Double {
        max(0, min(100, 100.0 - usedPercent))
    }

    var barColor: Color {
        if isStaleReset { return Color.white.opacity(0.42) }
        if usedPercent >= 85 { return Color(red: 1.0, green: 0.36, blue: 0.36) }
        if usedPercent >= 65 { return Color(red: 1.0, green: 0.72, blue: 0.25) }
        return vendor.accentColor
    }

    var resetText: String {
        guard let resetAt else { return "" }
        let diff = Int(resetAt.timeIntervalSinceNow)
        if diff <= 0 { return "即将重置" }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let mins = (diff % 3600) / 60
        if days > 0 { return "\(days)天\(hours)h 后重置" }
        if hours > 0 { return "\(hours)h\(mins)m 后重置" }
        return "\(mins)m 后重置"
    }

    var paceInfo: QuotaPaceInfo? {
        guard let resetAt, let windowSeconds, windowSeconds > 0 else { return nil }
        let remaining = resetAt.timeIntervalSinceNow
        guard remaining > 0 else { return nil }
        let elapsed = 1.0 - remaining / windowSeconds
        guard elapsed >= 0.08 else { return nil }

        let used = usedPercent / 100.0
        let delta = used - elapsed
        if usedPercent >= 95 { return QuotaPaceInfo(tone: .fast, text: "已接近上限") }
        if delta > 0.12 {
            let ratePerSec = used / (elapsed * windowSeconds)
            if ratePerSec > 0 {
                let leftSecs = Int((1.0 - used) / ratePerSec)
                let h = leftSecs / 3600
                let d = h / 24
                let eta = d > 0 ? "约\(d)天\(h % 24)h耗尽" : (h > 0 ? "约\(h)h后耗尽" : "不足1h耗尽")
                return QuotaPaceInfo(tone: .fast, text: "消耗偏快 · \(eta)")
            }
            return QuotaPaceInfo(tone: .fast, text: "消耗偏快")
        }
        if delta < -0.15 { return QuotaPaceInfo(tone: .comfortable, text: "余量宽裕 · 放心用") }
        return QuotaPaceInfo(tone: .balanced, text: "节奏均衡")
    }
}
