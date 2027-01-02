import Foundation

/// 一键「演示 / 隐私脱敏模式」纯展示层映射器：
/// - 严格只在 UI 渲染层生效，100% 保留底层 sessionId / orcaSessionId / filePath / url，
///   确保所有点击跳转、原地发送、波形动效、文件拖出全部真实可用且录屏零穿帮
/// - 基于稳定 FNV-1a 哈希做确定性映射：同一项目/会话/Bot 始终对应同一干净演示文案，绝不跳变闪烁
enum PrivacyMasker {
    private static let demoBotNames: [String] = [
        "架构总控助手",
        "产品增长顾问",
        "英语口语陪练",
        "全栈研发搭档",
        "内容策略编导",
        "系统效能哨兵",
        "视觉动效总监",
        "知识库管家",
    ]

    private static let demoProjectBadges: [String] = [
        "Design Studio · Web",
        "PineNotch · macOS",
        "CreatorKit · iOS",
        "FlowEngine · Core",
        "PulseMetrics · API",
        "StudioDocs · Docs",
        "AudioCraft · CLI",
        "MotionLab · UI",
    ]

    private static let demoSessionTitles: [String] = [
        "苹果液态玻璃动效调优",
        "支付回调幂等与监控重构",
        "多端配额仪表盘交互升级",
        "短视频脚本自动拆解流",
        "首页卡片信息架构降噪",
        "SwiftUI 120Hz 滚动性能压测",
        "跨端快捷键焦点闭环",
        "设计系统暗黑高光 Token 校准",
        "自然口语跟读节奏评测",
        "自动化发布脚本与签名校验",
        "离线缓存增量同步优化",
        "拖拽附件双通道投递联调",
    ]

    private static let demoBranches: [String] = [
        "feat/liquid-glass",
        "perf/lazy-scroll",
        "feat/quick-reply",
        "fix/focus-routing",
        "chore/release-v2",
        "feat/energy-rings",
    ]

    private static let demoSubtitles: [String] = [
        "已完成核心动画参数校准，等待实机录屏确认",
        "三端编译 0 错误 0 警告，静默 CPU 实测 0.5%",
        "已补齐边界用例与回退保护，是否直接合并主分支？",
        "正在执行增量构建与界面关键帧对比检查…",
        "已整理 3 套视觉降噪方案，建议先看顶部能量环预览",
        "已完成缓存归一化与列表懒加载，首屏响应缩短至 60ms",
    ]

    private static let demoClipboardSamples: [String] = [
        "swift build -c release && codesign --verify --deep --strict",
        "spring(response: 0.34, dampingFraction: 0.74)",
        "https://developer.apple.com/design/human-interface-guidelines/",
        "已确认方案 A，请直接按最小改动开始落地并验证功耗",
        "~/Workspace/studio-app/Sources/DesignTokens.swift",
        "git status --short && git log -n 5 --oneline",
    ]

    private static func stableIndex(_ key: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var hash: UInt64 = 14695981039346656037
        for b in key.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 1099511628211
        }
        return Int(hash % UInt64(count))
    }

    static func maskSessionTitle(_ raw: String, seed: String, isBot: Bool, isBotHome: Bool, enabled: Bool) -> String {
        guard enabled else { return raw }
        if isBot {
            let botName = demoBotNames[stableIndex(seed.isEmpty ? raw : seed, count: demoBotNames.count)]
            if isBotHome || raw.contains("主聊天") || raw.contains("Home") {
                return "\(botName) · 主聊天"
            }
            let topic = demoSessionTitles[stableIndex(raw, count: demoSessionTitles.count)]
            return topic
        }
        return demoSessionTitles[stableIndex(seed.isEmpty ? raw : seed, count: demoSessionTitles.count)]
    }

    static func maskBadge(_ raw: String, seed: String, isBot: Bool, isBotWorker: Bool, enabled: Bool) -> String {
        guard enabled else { return raw }
        if isBotWorker {
            let owner = demoBotNames[stableIndex(seed, count: demoBotNames.count)]
            return "子任务 · \(owner)"
        }
        if isBot {
            if raw == "Bot" { return "Bot" }
            let owner = demoBotNames[stableIndex(raw, count: demoBotNames.count)]
            return "Bot · \(owner)"
        }
        return demoProjectBadges[stableIndex(raw, count: demoProjectBadges.count)]
    }

    static func maskBranch(_ raw: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        return demoBranches[stableIndex(raw, count: demoBranches.count)]
    }

    static func maskSubtitle(_ raw: String, seed: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        let prefixes = ["需拍板：", "执行：", "结论：", "最近：", "上轮：", "协作助手："]
        let prefix = prefixes.first(where: { raw.hasPrefix($0) }) ?? ""
        // 工具名可能是自定义 MCP / 内部系统名：脱敏态只保留动作，不露工具名
        if raw.hasPrefix("正在调用 ") { return "正在调用工具…" }
        if raw.hasPrefix("正在处理") { return "正在处理本轮任务…" }
        let body = demoSubtitles[stableIndex(seed + ":" + raw, count: demoSubtitles.count)]
        return prefix + body
    }

    static func maskReplyBody(_ raw: String, seed: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        return "已完成本阶段核验：\n1. 核心液态玻璃层级与 120Hz 滑动分段条已落地，界面视觉更干净克制；\n2. 实机静默态 CPU 保持在 0.6% 左右，全端直发与精准跳转回归全部通过。\n\n如需继续下一阶段，可直接在此输入指令回车发射。"
    }

    /// 清洗额度页脚注中的真实邮箱 / 账号前缀（例如 `alice@example.com · Orca 实时同步` → `demo.studio · Orca 实时同步`）
    static func maskQuotaFootnote(_ raw: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        var out = raw
        out = out.replacingOccurrences(
            of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
            with: "demo@studio.dev",
            options: .regularExpression
        )
        let parts = out.components(separatedBy: " · ")
        let cleaned = parts.map { seg -> String in
            let s = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.contains("重置") || s.contains("Orca") || s.contains("实时") || s.contains("缓存") || s.contains("余额") || s.contains("同步") || s.contains("估算") || s.contains("会话") || s.contains("token") || s.contains("Token") || s.isEmpty {
                return s
            }
            return "demo.studio"
        }
        return cleaned.joined(separator: " · ")
    }

    static func maskFileName(_ raw: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        let url = URL(fileURLWithPath: raw)
        let ext = url.pathExtension
        let idx = stableIndex(raw, count: 99) + 1
        let stem: String = {
            switch ext.lowercased() {
            case "png", "jpg", "jpeg", "webp", "heic", "gif": return "demo-shot"
            case "md", "txt": return "project-brief"
            case "pdf": return "product-spec"
            case "mp4", "mov": return "demo-clip"
            case "zip": return "release-bundle"
            default: return "workspace-file"
            }
        }()
        let num = String(format: "%02d", idx)
        return ext.isEmpty ? "\(stem)-\(num)" : "\(stem)-\(num).\(ext)"
    }

    static func maskClipboardPreview(_ raw: String, id: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        return demoClipboardSamples[stableIndex(id.isEmpty ? raw : id, count: demoClipboardSamples.count)]
    }

    static func maskPath(_ raw: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        let file = maskFileName(URL(fileURLWithPath: raw).lastPathComponent, enabled: true)
        return "~/Workspace/studio-app/\(file)"
    }

    /// 脱敏 Toast 中可能带出的私密标题、人名或路径（保留清晰动词与状态）
    static func maskToast(_ raw: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        var out = raw
        out = out.replacingOccurrences(of: #"/Users/[^\s」”'"]+"#, with: "~/Workspace/studio-app", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, with: "demo@studio.dev", options: .regularExpression)
        let keepSystemTerms: Set<String> = [
            "待处理", "全部", "运行中", "去授权", "暂存", "额度", "演示模式",
            "辅助功能", "打开系统设置", "智能体会话历史",
        ]
        if let re = try? NSRegularExpression(pattern: #"「([^」]+)」"#) {
            let ns = out as NSString
            let matches = re.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() where m.numberOfRanges > 1 {
                let inner = ns.substring(with: m.range(at: 1))
                if keepSystemTerms.contains(inner) { continue }
                let safe = demoSessionTitles[stableIndex(inner, count: demoSessionTitles.count)]
                out = (out as NSString).replacingCharacters(in: m.range(at: 1), with: safe)
            }
        }
        return out
    }

    // MARK: - 统一录屏脱敏展示守卫（审批 / 提问 / 任务详情 / Whisper / 会话路径 / 选项描述）

    /// 敏感正文统一占位文案
    static let sensitivePlaceholder = "已开启录屏脱敏，敏感内容已隐藏"
    /// 审批卡在脱敏模式下的拦截引导
    static let blindApprovalBlockedNotice = "脱敏模式已拦截盲批，请回原客户端查看并确认"
    /// 提问卡在脱敏模式下的引导
    static let blindAnswerBlockedNotice = "脱敏模式已隐藏题目与选项，请回原客户端查看并作答"

    /// 任意敏感正文（命令、参数、题干、任务摘要、Whisper 正文）：开启脱敏即整体替换为占位文案，绝不做局部替换以免漏网
    static func guardSensitive(_ raw: String, enabled: Bool) -> String {
        guard enabled else { return raw }
        return sensitivePlaceholder
    }

    /// 选项标签：脱敏后只保留序号
    static func guardOptionLabel(_ raw: String, index: Int, enabled: Bool) -> String {
        guard enabled else { return raw }
        return "选项 \(index + 1)"
    }

    /// 选项描述：脱敏后整体不展示
    static func guardOptionDescription(_ raw: String?, enabled: Bool) -> String? {
        guard enabled else { return raw }
        return nil
    }

    /// 多题步进条的题目短标题
    static func guardQuestionHeader(_ raw: String, index: Int, enabled: Bool) -> String {
        guard enabled else { return raw }
        return "第 \(index + 1) 题"
    }

    /// 工作目录 / 会话路径
    static func guardPath(_ raw: String?, enabled: Bool) -> String? {
        guard let raw, !raw.isEmpty else { return raw }
        return maskPath(raw, enabled: enabled)
    }

    /// 审批单卡顶栏标题：脱敏态只露厂商，不拼接工具名
    static func approvalHeader(vendor: String, toolName: String, enabled: Bool) -> String {
        enabled ? "\(vendor) 请求批准" : "\(vendor) 请求批准 · \(toolName)"
    }

    /// 脱敏模式下禁止在灵动岛内直接批准（盲批）；拒绝始终允许
    static func allowsInlineApproval(privacyEnabled: Bool) -> Bool { !privacyEnabled }

    /// 脱敏模式下禁止在灵动岛内盲答提问，只保留「回原客户端作答」
    static func allowsInlineAnswer(privacyEnabled: Bool) -> Bool { !privacyEnabled }
}
