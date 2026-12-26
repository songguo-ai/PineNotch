import Foundation
import Testing
@testable import PineNotch

@Suite("PineNotch Core Tests")
struct PineNotchCoreTests {

    @Test("Structured closing block is deterministically extracted and trailing footnote is stripped")
    func extractStructuredClosingSummary() {
        let raw = """
        # 本轮排查与重构详情

        这里有很长的排查过程说明。\(String(repeating: "详细过程记录与日志核对信息。", count: 40))

        **本轮总结**：已完成三端灵动岛命名空间隔离与 Release 打包脚本改造，静默 CPU 低于 1%。

        **待你选择**：
        1. 直接打包并执行本地隔离启动验收（推荐）
        2. 先调整 README 顶部安装文案再打包

        *(详见 docs/release-notes.md)*
        """

        let summary = ContextSummaryEngine.extractLastParagraphSummary(raw, maxChars: 560)
        #expect(summary.contains("本轮总结：已完成三端灵动岛命名空间隔离"))
        #expect(summary.contains("待你选择"))
        #expect(summary.contains("1. 直接打包并执行本地隔离启动验收（推荐）"))
        #expect(!summary.contains("docs/release-notes.md"))

        let oneLine = ContextSummaryEngine.extractConciseOneLineSummary(raw, maxChars: 46)
        #expect(oneLine != nil)
        #expect(oneLine!.contains("已完成三端灵动岛命名空间隔离"))
    }

    @Test("Long pure report fills summary budget and strips trailing orphan heading")
    func extractLongReportStripsOrphanHeading() {
        let raw = """
        已完成本地编译与脱敏改造，所有模块均可独立编译通过。

        一、核心改动清单：
        - 迁移全部缓存与 Socket 路径至 ~/.pinenotch
        - 移除所有私有目录硬编码与专属面板
        - 保留多 Agent 自动发现、实时状态监测与原地直回功能

        二、接下来的详细补充说明：
        \(String(repeating: "这是一段较长的实现说明文本用于触发预算截断。", count: 30))
        """

        let summary = ContextSummaryEngine.extractLastParagraphSummary(raw, maxChars: 140)
        #expect(!summary.isEmpty)
        #expect(!summary.hasSuffix("："))
        #expect(!summary.hasSuffix(":"))
    }

    @Test("Context window inference matches model families accurately")
    func inferContextWindows() {
        #expect(ContextSummaryEngine.inferContextWindow(vendor: .antigravity, model: "Gemini 3 Pro", usedTokens: 100_000) == 1_000_000)
        #expect(ContextSummaryEngine.inferContextWindow(vendor: .claude, model: "claude-sonnet-4-5", usedTokens: 80_000) == 200_000)
        #expect(ContextSummaryEngine.inferContextWindow(vendor: .claude, model: "claude-opus-4-6", usedTokens: 250_000) == 1_000_000)
        #expect(ContextSummaryEngine.inferContextWindow(vendor: .codex, model: "gpt-5.4", usedTokens: 120_000) == 400_000)
        #expect(ContextSummaryEngine.inferContextWindow(vendor: .codex, model: "gpt-5.4-1m", usedTokens: 120_000) == 1_000_000)
    }

    @Test("Universal context prompts contain zero private workspace terms")
    func universalPromptsAreClean() {
        let handoff = ContextSummaryEngine.handoffPrompt()
        let compactClaude = ContextSummaryEngine.compactPrompt(vendor: .claude)
        let compactCodex = ContextSummaryEngine.compactPrompt(vendor: .codex)
        let cont = ContextSummaryEngine.continueSessionPrompt(title: "PineNotch UI", summary: "Built release DMG")

        for text in [handoff, compactClaude, compactCodex, cont] {
            #expect(!text.contains("/Users/"))
            #expect(!text.isEmpty)
        }
        #expect(handoff.contains("handoff summary"))
        #expect(compactClaude.hasPrefix("/compact "))
        #expect(compactCodex == "/compact")
        #expect(cont.contains("PineNotch UI"))
        #expect(cont.contains("Built release DMG"))
    }

    @Test("PrivacyMasker masks emails, paths, and titles deterministically")
    func privacyMaskerDeterminismAndRedaction() {
        let rawTitle = "Internal Secret Project"
        let masked1 = PrivacyMasker.maskSessionTitle(rawTitle, seed: "s1", isBot: false, isBotHome: false, enabled: true)
        let masked2 = PrivacyMasker.maskSessionTitle(rawTitle, seed: "s1", isBot: false, isBotHome: false, enabled: true)
        #expect(masked1 == masked2)
        #expect(masked1 != rawTitle)
        #expect(PrivacyMasker.maskSessionTitle(rawTitle, seed: "s1", isBot: false, isBotHome: false, enabled: false) == rawTitle)

        let maskedFootnote = PrivacyMasker.maskQuotaFootnote("alice@example.com · 实时同步", enabled: true)
        #expect(!maskedFootnote.contains("alice@example.com"))
        #expect(maskedFootnote.contains("实时同步"))

        let maskedToast = PrivacyMasker.maskToast("已读取 /Users/alice/secret/file.md 发送给「机密客户」", enabled: true)
        #expect(!maskedToast.contains("/Users/alice"))
        #expect(!maskedToast.contains("机密客户"))
    }

    @Test("NotchTab exposes only the three open-source universal tabs")
    func notchTabCount() {
        #expect(NotchTab.allCases == [.sessions, .quotas, .shelf])
    }

    @Test("Token formatting and sentinel recommendation thresholds behave accurately")
    func sessionMetricsAndThresholds() {
        #expect(AgentSessionItem.shortCount(850) == "850")
        #expect(AgentSessionItem.shortCount(125_000) == "125K")
        #expect(AgentSessionItem.shortCount(1_000_000) == "1M")
        #expect(AgentSessionItem.shortCount(1_500_000) == "1.5M")

        let item = AgentSessionItem(
            id: "claude:test-1",
            rawSessionId: "test-1",
            vendor: .claude,
            title: "Demo",
            cwd: "/tmp/demo",
            gitBranch: "main",
            sentinelLevel: "normal",
            sentinelRecommendation: nil,
            compactCount: 0,
            model: "Claude",
            state: .completed,
            currentTool: nil,
            contextUsedTokens: 140_000,
            contextWindowTokens: 200_000,
            contextIsEstimated: false,
            taskProgress: nil,
            recentTools: [],
            latestReply: nil,
            lastSummaryParagraph: nil,
            lastActivity: Date(),
            statusDetail: "Ready"
        )

        #expect(item.contextPercent == 70)
        #expect(item.effectiveSentinelLevel(warn: 65, critical: 82) == "warn")
        #expect(item.effectiveRecommendation(warn: 65, critical: 82) == .compact)
        #expect(item.effectiveSentinelLevel(warn: 60, critical: 70) == "danger")
        #expect(item.effectiveRecommendation(warn: 60, critical: 70) == .switchSession)
    }

    @Test("PineNotch default support directory is isolated under ~/.pinenotch")
    @MainActor
    func isolatedNamespacePaths() {
        let dir = PineNotchPaths.supportDir.path
        if ProcessInfo.processInfo.environment["PINENOTCH_HOME"] == nil {
            #expect(dir.hasSuffix("/.pinenotch"))
        }
        #expect(AppSettings.launchAgentLabel == "ai.songguo.pinenotch")
        #expect(AppSettings.installedAppPath == "/Applications/PineNotch.app")
    }
}

@Suite("Notch Shell & Whisper Mutual Exclusion Tests")
struct NotchShellMutualExclusionTests {
    private static let notchedGeometry = NotchGeometry(
        hasNotch: true,
        physicalNotchWidth: 185,
        physicalNotchHeight: 32,
        collapsedBodyWidth: 337,
        collapsedHeight: 33,
        expandedBodyWidth: 588,
        expandedMinHeight: 128,
        expandedMaxHeight: 560,
        notchClearance: 207
    )

    private static let plainGeometry = NotchGeometry(
        hasNotch: false,
        physicalNotchWidth: 0,
        physicalNotchHeight: 28,
        collapsedBodyWidth: 212,
        collapsedHeight: 26,
        expandedBodyWidth: 588,
        expandedMinHeight: 128,
        expandedMaxHeight: 560,
        notchClearance: 0
    )

    @Test("Collapsed and whisper slots are strictly mutually exclusive with a single rim and width")
    func whisperAndCollapsedAreMutuallyExclusive() {
        let notice = NotchWhisperNotice(
            id: "w-1",
            vendor: .antigravity,
            leftText: "Antigravity",
            rightText: "已完成 ✓",
            tone: .completed,
            sessionId: "sess-1"
        )

        // 收起态：即使 Whisper 通知暂存未清，仍严格只激活 collapsed 槽位、无耳语发丝边
        let collapsed = NotchShellPolicy.resolve(
            mode: .collapsed,
            whisperNotice: notice,
            isDropTargeted: false,
            activeDropZoneIsAI: false,
            whisperBorderOpacity: 1.0
        )
        #expect(collapsed.slot == .collapsed)
        #expect(collapsed.rim == .none)
        #expect(!collapsed.slot.isWhisper)
        #expect(collapsed.slot.windowWidth(in: Self.notchedGeometry) == Self.notchedGeometry.collapsedWindowWidth)

        // 耳语态：严格只激活 whisper 槽位与单一发丝描边，宽度同源切换到 whisperWindowWidth
        let whisper = NotchShellPolicy.resolve(
            mode: .whisper,
            whisperNotice: notice,
            isDropTargeted: false,
            activeDropZoneIsAI: false,
            whisperBorderOpacity: 0.85
        )
        #expect(whisper.slot == .whisper(notice))
        #expect(whisper.rim == .whisper(tone: .completed, opacity: 0.85))
        #expect(whisper.slot.isWhisper)
        #expect(whisper.slot.compactKey != collapsed.slot.compactKey)
        #expect(whisper.slot.windowWidth(in: Self.notchedGeometry) == Self.notchedGeometry.whisperWindowWidth)

        // 防御降级：若 mode 为 .whisper 但 notice 已清空（如退场竞态），自动退回单一 collapsed 槽位，绝不画幽灵「已完成 ✓」或孤立描边
        let degraded = NotchShellPolicy.resolve(
            mode: .whisper,
            whisperNotice: nil,
            isDropTargeted: false,
            activeDropZoneIsAI: false,
            whisperBorderOpacity: 1.0
        )
        #expect(degraded.slot == .collapsed)
        #expect(degraded.rim == .none)
        #expect(degraded.slot.windowWidth(in: Self.notchedGeometry) == Self.notchedGeometry.collapsedWindowWidth)

        // 拖拽高亮优先级唯一，不与耳语描边叠画两层；且不透明度钳制在 [0, 1]
        let dropOverWhisper = NotchShellPolicy.resolve(
            mode: .whisper,
            whisperNotice: notice,
            isDropTargeted: true,
            activeDropZoneIsAI: true,
            whisperBorderOpacity: 2.5
        )
        #expect(dropOverWhisper.rim == .drop(isAI: true))

        let clampedOpacity = NotchShellPolicy.resolve(
            mode: .whisper,
            whisperNotice: notice,
            isDropTargeted: false,
            activeDropZoneIsAI: false,
            whisperBorderOpacity: -0.4
        )
        #expect(clampedOpacity.rim == .whisper(tone: .completed, opacity: 0.0))
    }

    @Test("Notched and non-notched geometries keep collapsed and whisper ear widths strictly within bodyWidth")
    func earWidthsNeverOverflowBodyWidth() {
        for g in [Self.notchedGeometry, Self.plainGeometry] {
            let collapsedGap: CGFloat = g.hasNotch ? g.physicalNotchWidth : 8
            let whisperGap: CGFloat = g.hasNotch ? g.physicalNotchWidth : 10
            #expect(g.collapsedEarWidth * 2 + collapsedGap <= g.collapsedBodyWidth + 0.01)
            #expect(g.whisperEarWidth * 2 + whisperGap <= g.whisperBodyWidth + 0.01)
            #expect(g.whisperWindowWidth > g.collapsedWindowWidth)
        }
    }

    @Test("PinePet anchor kinds strictly isolate whisper dots from collapsed bell/bubble anchors")
    func pinePetAnchorIsolationAcrossWhisperTransitions() {
        let collapsedKinds = PinePetAnchorMath.anchorKinds(isWhisper: false)
        #expect(collapsedKinds.bell == [.demoBell, .bell])
        #expect(collapsedKinds.bubble == [.demoBubble, .bubble, .check])
        #expect(!collapsedKinds.bell.contains(.whisperBell))
        #expect(!collapsedKinds.bubble.contains(.whisperBubble))

        let whisperKinds = PinePetAnchorMath.anchorKinds(isWhisper: true)
        #expect(whisperKinds.bell == [.demoBell, .whisperBell])
        #expect(whisperKinds.bubble == [.demoBubble, .whisperBubble])
        #expect(!whisperKinds.bell.contains(.bell))
        #expect(!whisperKinds.bubble.contains(.bubble))
        #expect(!whisperKinds.bubble.contains(.check))
    }

    @Test("Whisper widen and retract keeps PinePet squirrel clamped and pinecone attached to black edge")
    @MainActor
    func whisperExpandAndRetractKeepsPinePetGrounded() {
        let e = PinePetEngine(seed: 42)
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let cx: CGFloat = 756
        let px: CGFloat = 2
        let edgeArt = 16, belowArt = 44

        func applyWidth(_ bodyW: CGFloat, radius: CGFloat, bellScreenX: CGFloat) {
            let bottom = screen.maxY - 33
            let layout = PinePetOverlayLayout.compute(
                centerX: cx, bottom: bottom, maxWindowWidth: 608,
                screen: screen, px: px, backingScale: 2,
                edgeArt: edgeArt, belowArt: belowArt, sideMarginPt: 40
            )
            let bell = CGPoint(x: bellScreenX, y: screen.maxY - 16.5)
            e.G = PinePetAnchorMath.engineGeometry(
                base: e.G, centerX: cx, bodyWidth: bodyW, bottomRadius: radius,
                frame: layout.frame, px: px, bw: layout.bw, bh: layout.bh, edgeArt: edgeArt,
                bell: bell, bubble: nil, fallback: bell
            )
            e.clampIntoRange()
        }

        // 先在耳语拉长态（449pt）下让松鼠移到右耳外沿
        applyWidth(449, radius: 14, bellScreenX: cx + 190)
        e.step(0.016)
        e.sq.x = e.range().1
        let wideMaxX = e.sqWX()
        #expect(wideMaxX <= e.G.right)

        // 随后耳语平滑收回至收起态（337pt），逐帧缩窄不应出现松鼠悬空出界或松果脱落
        for stepIdx in 1...12 {
            let t = CGFloat(stepIdx) / 12.0
            let w = 449 - (449 - 337) * t
            applyWidth(w, radius: 12, bellScreenX: cx + 130)
            e.step(0.02)
            #expect(e.sqWX() >= e.G.left && e.sqWX() <= e.G.right)
            #expect(e.cone.mode == .hung)
            #expect(e.coneHomeX() >= e.G.left && e.coneHomeX() <= e.G.right)
            #expect(abs(e.cone.ang) <= PinePetEngine.swayMax + 0.05)
        }
    }
}
