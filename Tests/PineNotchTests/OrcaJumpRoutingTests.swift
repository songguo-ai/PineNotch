import CoreGraphics
import Foundation
import Testing
@testable import PineNotch

@Suite("Orca Bot 内与多标签跳转路由测试")
struct OrcaJumpRoutingTests {

    @Test("CLI 环境净化：彻底剥离所有 ORCA_*（含 ORCA_CLI_COMMAND）与 ANTIGRAVITY_* 会话变量")
    func sanitizedCLIEnvironmentStripsAllSessionLeaks() {
        let dirty: [String: String] = [
            "HOME": "/Users/demo",
            "PATH": "/usr/bin:/bin",
            "ORCA_AGENT_SESSION_ID": "stale-session-uuid",
            "ORCA_TERMINAL_HANDLE": "structworker_deadbeef",
            "ORCA_BOT_TOOLS_TOKEN": "secret-token",
            "ORCA_ENVIRONMENT": "remote-env",
            "ORCA_PAIRING_CODE": "orca://pair?x=1",
            "ORCA_APP_VERSION": "1.4.324",
            "ORCA_CLI_COMMAND": "/tmp/custom-session-orca",
            "ANTIGRAVITY_CONVERSATION_ID": "old-conv-id",
            "ANTIGRAVITY_AGENT": "1",
        ]
        let clean = OrcaBridge.sanitizedCLIEnvironment(base: dirty)
        #expect(clean["HOME"] == "/Users/demo")
        #expect(clean["ORCA_CLI_COMMAND"] == nil)
        #expect(clean["ORCA_AGENT_SESSION_ID"] == nil)
        #expect(clean["ORCA_TERMINAL_HANDLE"] == nil)
        #expect(clean["ORCA_BOT_TOOLS_TOKEN"] == nil)
        #expect(clean["ORCA_ENVIRONMENT"] == nil)
        #expect(clean["ORCA_PAIRING_CODE"] == nil)
        #expect(clean["ORCA_APP_VERSION"] == nil)
        #expect(clean["ANTIGRAVITY_CONVERSATION_ID"] == nil)
        #expect(clean["ANTIGRAVITY_AGENT"] == nil)
        #expect((clean["PATH"] ?? "").hasPrefix("/usr/local/bin:/opt/homebrew/bin:"))
    }

    @Test("兄弟标签防前缀串台：共享前 14 字的同工作区兄弟标签绝不误命中，溢出宽 0px 标签仍可命中目标")
    func topTabScoringPreventsSiblingPrefixCollisionAndAllowsOverflowTabs() {
        let siblings = [
            "前端视觉重塑与四视口实拍 Stage A：后端接口与清单",
            "任务数量显示错误修复",
        ]
        let target = "前端视觉重塑与四视口实拍 Stage B：界面重构与校验"

        let siblingScore = OrcaBridge.scoreTopTabMatch(
            rawLabel: "工作中 前端视觉重塑与四视口实拍 Stage A：后端接口与清单 关闭选项卡 前端视觉重塑与四视口实拍 Stage A",
            targetTitles: [target],
            exactTargetLabel: target,
            siblingLabels: siblings,
            role: "AXButton",
            width: 180,
            subrole: ""
        )
        #expect(siblingScore == 0)

        let overflowTargetScore = OrcaBridge.scoreTopTabMatch(
            rawLabel: "前端视觉重塑与四视口实拍 Stage B：界面重构与校验 关闭选项卡 前端视觉重塑",
            targetTitles: [target],
            exactTargetLabel: target,
            siblingLabels: siblings,
            role: "AXButton",
            width: 0,
            subrole: ""
        )
        #expect(overflowTargetScore >= 130)
    }

    @Test("危险控件拦截：封堵重命名选项卡/关闭选项卡/滚动按钮，绝不误杀用户真实聊天标题")
    func unsafeActionLabelBlocksRenameAndCloseWithoutKillingChatTitles() {
        #expect(OrcaBridge.isUnsafeOrcaActionLabel("重命名选项卡 卡片优化", role: "AXButton") == true)
        #expect(OrcaBridge.isUnsafeOrcaActionLabel("Rename tab Demo", role: "AXButton") == true)
        #expect(OrcaBridge.isUnsafeOrcaActionLabel("关闭选项卡 卡片优化", role: "AXButton") == true)
        #expect(OrcaBridge.isUnsafeOrcaActionLabel("向右滚动标签页", role: "AXButton") == true)
        #expect(OrcaBridge.isUnsafeOrcaActionLabel("向左滚动标签页", role: "AXButton") == true)
        #expect(OrcaBridge.isUnsafeOrcaActionLabel("关闭通知弹窗逻辑修复", role: "AXButton", frame: CGRect(x: 0, y: 0, width: 160, height: 26)) == false)
    }

    @Test("Bot 名称解析：支线聊天绝不把支线话题标题错当 --bot 参数，仅主聊天允许剥离后缀兜底")
    func botNameResolutionNeverUsesSideChatTitle() {
        #expect(OrcaBridge.resolveBotNameForActivation(
            explicitBotName: nil,
            metaBotName: nil,
            recordWorkspace: nil,
            trimmedTitle: "周报排版优化",
            isBotHome: false
        ) == nil)

        #expect(OrcaBridge.resolveBotNameForActivation(
            explicitBotName: nil,
            metaBotName: nil,
            recordWorkspace: "OpsBot",
            trimmedTitle: "周报排版优化",
            isBotHome: false
        ) == "OpsBot")

        #expect(OrcaBridge.resolveBotNameForActivation(
            explicitBotName: nil,
            metaBotName: nil,
            recordWorkspace: nil,
            trimmedTitle: "OpsBot · 主聊天",
            isBotHome: true
        ) == "OpsBot")
    }

    @Test("Orca 1.4.326 侧边栏 DOM 漂移兼容：无 group/bot-row 时仍精准识别 Bot 折叠按钮并排除支线工作者与主聊天折叠钮")
    func botHeaderToggleDetectionHandlesModernOrcaDOM() {
        let knownBots: Set<String> = [OrcaBridge.compactTabMatchKey("AppDevBot")]

        let botToggle = OrcaBridge.parseBotHeaderToggleButton(
            rawLabel: "折叠 AppDevBot",
            role: "AXButton",
            frameWidth: 14,
            parentClasses: ["relative", "flex", "min-w-0", "flex-1", "flex-col", "justify-center"],
            ancestorHasBotChat: false,
            knownBotCompactNames: knownBots,
            lastSeenBotChatCompact: nil
        )
        #expect(botToggle?.isCollapsed == false)
        #expect(botToggle?.sectionName == "AppDevBot")

        let sideWorkerToggle = OrcaBridge.parseBotHeaderToggleButton(
            rawLabel: "折叠 路由页面优化",
            role: "AXButton",
            frameWidth: 14,
            parentClasses: ["relative", "flex", "flex-col"],
            ancestorHasBotChat: false,
            knownBotCompactNames: knownBots,
            lastSeenBotChatCompact: OrcaBridge.compactTabMatchKey("路由页面优化 · 支线聊天 · 1分钟")
        )
        #expect(sideWorkerToggle == nil)

        let homeToggle = OrcaBridge.parseBotHeaderToggleButton(
            rawLabel: "折叠 主聊天",
            role: "AXButton",
            frameWidth: 14,
            parentClasses: ["relative", "flex", "flex-col"],
            ancestorHasBotChat: false,
            knownBotCompactNames: knownBots,
            lastSeenBotChatCompact: "主聊天"
        )
        #expect(homeToggle == nil)
    }

    @Test("P0-1 回归：Orca 真实激活标签自带 Tailwind [[data-unfocused-split-group]_&] 变体类，必须精确判为活跃，未激活标签的 hover:text-tab-active-foreground 不得误判")
    func visualActiveRecognizesRealOrcaActiveTabAndRejectsHoverOrUnfocusedSplit() {
        // 真实 Orca 1.4.326 激活顶栏标签的完整 AXDOMClassList
        let realOrcaActiveTabClasses = [
            "w-full", "group", "relative", "flex", "items-center", "h-pill",
            "bg-pill-active-bg",
            "text-tab-active-foreground",
            "[[data-unfocused-split-group]_&]:bg-pill-active-bg-unfocused-group",
            "[[data-unfocused-split-group]_&]:text-pill-active-fg-unfocused-group",
        ]
        #expect(OrcaBridge.isVisuallyActiveClasses(realOrcaActiveTabClasses, inUnfocusedSplitGroup: false) == true)
        #expect(OrcaBridge.isVisuallyActiveClasses(realOrcaActiveTabClasses, inUnfocusedSplitGroup: true) == false)

        // 真实 Orca 未激活标签（含 hover:text-tab-active-foreground）必须判为非活跃
        let realOrcaInactiveTabClasses = [
            "w-full", "group", "relative", "flex", "items-center", "h-pill",
            "bg-pill-bg",
            "text-tab-inactive-foreground",
            "hover:bg-pill-hover-bg",
            "hover:text-tab-active-foreground",
        ]
        #expect(OrcaBridge.isVisuallyActiveClasses(realOrcaInactiveTabClasses) == false)

        // 新版侧栏活跃类
        #expect(OrcaBridge.isVisuallyActiveClasses(["group/bot-chat", "bg-worktree-sidebar-foreground/10"]) == true)

        // 严格确认与同名标签强制 DB 确认
        #expect(OrcaBridge.isJumpConfirmationSatisfied(dbMatched: false, visuallyActive: false) == false)
        #expect(OrcaBridge.isJumpConfirmationSatisfied(dbMatched: false, visuallyActive: true, requireDBConfirmation: false) == true)
        #expect(OrcaBridge.isJumpConfirmationSatisfied(dbMatched: false, visuallyActive: true, requireDBConfirmation: true) == false)
        #expect(OrcaBridge.isJumpConfirmationSatisfied(dbMatched: true, visuallyActive: false, requireDBConfirmation: true) == true)
    }

    @Test("安全指针点击落点：约束在可见条带内、严格避开右侧关闭 × 按钮，过窄无关闭按钮定位时拒绝盲点")
    func safeTabClickPointRespectsStripAndAvoidsCloseButton() {
        let strip = CGRect(x: 321, y: 38, width: 745, height: 26)
        let tabFrame = CGRect(x: 327, y: 38, width: 180, height: 26)
        let closeFrame = CGRect(x: 482, y: 43, width: 16, height: 16)
        let pt = OrcaBridge.safeTabClickPoint(for: tabFrame, closeButtonFrame: closeFrame, stripBounds: strip)
        #expect(pt != nil)
        #expect(pt!.x >= tabFrame.minX + 4)
        #expect(pt!.x <= closeFrame.minX - 4)
        #expect(pt!.y == tabFrame.midY)

        // 窄标签（30px）且无法定位关闭按钮时拒绝盲点（防止误关标签）
        let narrowFrame = CGRect(x: 1037, y: 38, width: 30, height: 26)
        #expect(OrcaBridge.safeTabClickPoint(for: narrowFrame, closeButtonFrame: nil, stripBounds: strip) == nil)

        // 滚出 strip 左侧或右侧完全不可见的标签返回 nil
        let offscreenFrame = CGRect(x: 1120, y: 38, width: 88, height: 26)
        #expect(OrcaBridge.safeTabClickPoint(for: offscreenFrame, closeButtonFrame: nil, stripBounds: strip) == nil)
    }

    @Test("顶栏容器分类：固定区（@container/pinned-home）绝不误归滚动条带（terminal-tab-strip）")
    func classifyTabContainerSeparatesPinnedSlotFromScrollableStrip() {
        #expect(OrcaBridge.classifyTabContainer(domClasses: ["@container/pinned-home", "group/tab-strip", "flex"]) == .pinnedSlot)
        #expect(OrcaBridge.classifyTabContainer(domClasses: ["terminal-tab-strip", "flex", "overflow-x-auto"]) == .scrollableStrip)
        #expect(OrcaBridge.classifyTabContainer(domClasses: ["group/tab-strip", "relative", "flex"]) == .other)
    }

    @Test("分屏与重名标签消歧：高分精确命中绝不被错误分屏组的弱部分匹配覆盖，同档位重名按组号与序号精准挑中")
    func selectBestTopTabDisambiguatesSplitGroupsAndDuplicateLabels() {
        let candidates: [(score: Int, groupIndex: Int, orderInGroup: Int)] = [
            (score: 160, groupIndex: 0, orderInGroup: 0),
            (score: 150, groupIndex: 0, orderInGroup: 2),
            (score: 150, groupIndex: 1, orderInGroup: 1),
        ]
        // 同为 exactTargetLabel 精确档位（>=150）时，溢出窄标签（150）仍按组号与序号精准胜出
        #expect(OrcaBridge.selectBestTopTabIndex(candidates: candidates, preferredGroupIndex: 0, preferredOrderInGroup: 2) == 1)
        #expect(OrcaBridge.selectBestTopTabIndex(candidates: candidates, preferredGroupIndex: 1, preferredOrderInGroup: 1) == 2)

        // 真实分值回归：preferredGroupIndex 内可见弱包含+sortable 得分 127（base 82+30+10+5），另一分屏精确目标 135/150 必须胜出
        let crossTier: [(score: Int, groupIndex: Int, orderInGroup: Int)] = [
            (score: 127, groupIndex: 0, orderInGroup: 0),
            (score: 135, groupIndex: 1, orderInGroup: 0),
        ]
        #expect(OrcaBridge.selectBestTopTabIndex(candidates: crossTier, preferredGroupIndex: 0, preferredOrderInGroup: 0) == 1)

        // 同分屏内 exactTargetLabel（150，溢出）即使序号距 1 位，也必须压过弱包含可见标签（122，序号距 0 位）
        let sameGroupExactVsWeak: [(score: Int, groupIndex: Int, orderInGroup: Int)] = [
            (score: 122, groupIndex: 0, orderInGroup: 0),
            (score: 150, groupIndex: 0, orderInGroup: 1),
        ]
        #expect(OrcaBridge.selectBestTopTabIndex(candidates: sameGroupExactVsWeak, preferredGroupIndex: 0, preferredOrderInGroup: 0) == 1)
    }

    @Test("工作区标签快照：精确判断单标签直通、当前激活标签、分屏焦点、重名与已关闭标签")
    func worktreeTabSnapshotClassifiesSingleMultiSplitDuplicateAndClosedTabs() {
        let singleSnap = OrcaBridge.WorktreeTabSnapshot(
            worktreeId: "repo::/tmp/demo",
            activeGroupId: "g1",
            activeTabType: "agent-session",
            groups: [OrcaBridge.TabGroupInfo(id: "g1", activeTabId: "structured-agent-session-s1", tabOrder: ["structured-agent-session-s1"])],
            tabs: [OrcaBridge.UnifiedTabInfo(id: "structured-agent-session-s1", entityId: "s1", contentType: "agent-session", label: "主任务", groupId: "g1", isPinned: false)]
        )
        #expect(singleSnap.isSoleActiveAgentTab(sessionId: "s1") == true)
        #expect(singleSnap.isTargetActiveInActiveGroup(sessionId: "s1") == true)
        #expect(singleSnap.isTargetTabOpen(sessionId: "s-closed") == false)

        let splitDuplicateSnap = OrcaBridge.WorktreeTabSnapshot(
            worktreeId: "repo::/tmp/demo",
            activeGroupId: "g1",
            activeTabType: "agent-session",
            groups: [
                OrcaBridge.TabGroupInfo(id: "g1", activeTabId: "structured-agent-session-s1", tabOrder: ["structured-agent-session-s1", "structured-agent-session-s2"]),
                OrcaBridge.TabGroupInfo(id: "g2", activeTabId: "structured-agent-session-s3", tabOrder: ["structured-agent-session-s3"]),
            ],
            tabs: [
                OrcaBridge.UnifiedTabInfo(id: "structured-agent-session-s1", entityId: "s1", contentType: "agent-session", label: "同名话题", groupId: "g1", isPinned: false),
                OrcaBridge.UnifiedTabInfo(id: "structured-agent-session-s2", entityId: "s2", contentType: "agent-session", label: "同名话题", groupId: "g1", isPinned: false),
                OrcaBridge.UnifiedTabInfo(id: "structured-agent-session-s3", entityId: "s3", contentType: "agent-session", label: "右侧分屏", groupId: "g2", isPinned: false),
            ]
        )
        #expect(splitDuplicateSnap.isSoleActiveAgentTab(sessionId: "s1") == false)
        #expect(splitDuplicateSnap.isTargetActiveInActiveGroup(sessionId: "s1") == true)
        #expect(splitDuplicateSnap.isTargetActiveInActiveGroup(sessionId: "s2") == false)
        #expect(splitDuplicateSnap.isTargetInFocusedSplitGroup(sessionId: "s1") == true)
        #expect(splitDuplicateSnap.isTargetInFocusedSplitGroup(sessionId: "s3") == false)
        #expect(splitDuplicateSnap.hasDuplicateTabLabel(forSessionId: "s1") == true)
        #expect(splitDuplicateSnap.hasDuplicateTabLabel(forSessionId: "s3") == false)
        #expect(splitDuplicateSnap.groupIndex(forSessionId: "s3") == 1)
        #expect(splitDuplicateSnap.tabOrderIndex(forSessionId: "s2") == 1)
    }

    @Test("Bot CLI 实盘卡滞核验：支持多分屏活跃标题列表，未命中时触发 AX 兜底，命中目标或主聊天时不误触发")
    func botCLIStallCheckHandlesMultiPaneActiveTitles() {
        #expect(OrcaBridge.didBotCLISwitchStallOnDifferentTab(
            activeTopTabTitles: ["完全无关的旧标签, 支线聊天：与此 bot 讨论另一个话题"],
            targetTitles: ["新目标话题"],
            isBotHome: false,
            dbMatchedTarget: false
        ) == true)

        #expect(OrcaBridge.didBotCLISwitchStallOnDifferentTab(
            activeTopTabTitles: ["旧标签", "新目标话题, 支线聊天：与此 bot 讨论另一个话题"],
            targetTitles: ["新目标话题"],
            isBotHome: false,
            dbMatchedTarget: false
        ) == false)

        #expect(OrcaBridge.didBotCLISwitchStallOnDifferentTab(
            activeTopTabTitles: ["主聊天, 主聊天：bot 的主要对话"],
            targetTitles: ["OpsBot · 主聊天"],
            isBotHome: true,
            dbMatchedTarget: false
        ) == false)
    }

    @Test("横幅滑出主列表截断窗口后仍可凭自带 Orca 元数据构造可跳转目标，且非 Bot 不污染 orcaBotName")
    func bannerFallbackJumpSessionPreservesOrcaRoutingWithoutBotPollution() {
        let botBanner = NewReplyBanner(
            id: "b1",
            sessionItemId: "orca:sid-overflow",
            rawSessionId: "sid-overflow",
            vendor: .antigravity,
            title: "历史拍板支线",
            cwd: nil,
            summaryParagraph: "请确认是否合并？",
            fullReply: "请确认是否合并？",
            recommendation: nil,
            orcaSessionId: "sid-overflow",
            orcaWorktreeId: "folder:bot-1",
            orcaBadgeText: "Bot · DemoBot",
            orcaIsBot: true,
            orcaBotName: "DemoBot",
            orcaIsBotHome: false,
            orcaTabLabel: "历史拍板支线",
            timestamp: Date()
        )
        let botFallback = botBanner.makeFallbackJumpSession()
        #expect(botFallback?.orcaSessionId == "sid-overflow")
        #expect(botFallback?.orcaIsBot == true)
        #expect(botFallback?.orcaBotName == "DemoBot")

        let wtBanner = NewReplyBanner(
            id: "b2",
            sessionItemId: "orca:sid-wt",
            rawSessionId: "sid-wt",
            vendor: .antigravity,
            title: "多标签开发任务",
            cwd: "/tmp/repo",
            summaryParagraph: "已完成",
            fullReply: "已完成",
            recommendation: nil,
            orcaSessionId: "sid-wt",
            orcaWorktreeId: "repo::/tmp/repo",
            orcaBadgeText: "DemoRepo",
            orcaIsBot: false,
            orcaBotName: "ShouldBeIgnored",
            orcaIsBotHome: false,
            orcaTabLabel: "多标签开发任务",
            timestamp: Date()
        )
        let wtFallback = wtBanner.makeFallbackJumpSession()
        #expect(wtFallback?.orcaIsBot == false)
        #expect(wtFallback?.orcaBotName == nil)
        #expect(wtFallback?.orcaWorkspace == nil)
    }

    @Test("跨工作区防误跳守卫：目标工作区未确认一致时拒绝点击当前工作区顶栏同名标签")
    func topTabClickRequiresConfirmedTargetWorkspace() {
        // 非 Bot：当前工作区与目标工作区不一致，即使 CLI 返回 true 也坚决拦截
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: false,
            targetWorktreeId: "repo::/tmp/target",
            liveWorktreeId: "repo::/tmp/other",
            cliWorktreeActivated: true,
            enteredTargetBotInThisFlow: false
        ) == false)

        // 非 Bot：DB 暂不可读且 CLI 激活失败时，拒绝盲点当前顶栏标签
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: false,
            targetWorktreeId: "repo::/tmp/target",
            liveWorktreeId: nil,
            cliWorktreeActivated: false,
            enteredTargetBotInThisFlow: false
        ) == false)

        // 非 Bot：DB 确认已在目标工作区，或 DB 暂不可读但 CLI 已激活成功时放行
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: false,
            targetWorktreeId: "repo::/tmp/target",
            liveWorktreeId: "repo::/tmp/target",
            cliWorktreeActivated: false,
            enteredTargetBotInThisFlow: false
        ) == true)
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: false,
            targetWorktreeId: "repo::/tmp/target",
            liveWorktreeId: nil,
            cliWorktreeActivated: true,
            enteredTargetBotInThisFlow: false
        ) == true)

        // 非 Bot：缺失目标工作区 ID 时拒绝跨区盲点
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: false,
            targetWorktreeId: nil,
            liveWorktreeId: "repo::/tmp/other",
            cliWorktreeActivated: true,
            enteredTargetBotInThisFlow: false
        ) == false)

        // Bot：实时工作区明确冲突时，即使本轮曾尝试点击进入也必须坚决拦截
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: true,
            targetWorktreeId: "folder:bot-a",
            liveWorktreeId: "folder:bot-b",
            cliWorktreeActivated: false,
            enteredTargetBotInThisFlow: false
        ) == false)
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: true,
            targetWorktreeId: "folder:bot-a",
            liveWorktreeId: "folder:bot-b",
            cliWorktreeActivated: false,
            enteredTargetBotInThisFlow: true
        ) == false)
        // Bot：DB 确认一致，或 DB 暂不可读且本轮已点击进入时放行
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: true,
            targetWorktreeId: "folder:bot-a",
            liveWorktreeId: "folder:bot-a",
            cliWorktreeActivated: false,
            enteredTargetBotInThisFlow: false
        ) == true)
        #expect(OrcaBridge.canClickTopTabInCurrentWorkspace(
            isBot: true,
            targetWorktreeId: "folder:bot-a",
            liveWorktreeId: nil,
            cliWorktreeActivated: false,
            enteredTargetBotInThisFlow: true
        ) == true)

        // Bot 名称收紧为精确匹配，防止 ops 误中 ops-dev
        #expect(OrcaBridge.botCompactMatches("ops", "ops-dev") == false)
        #expect(OrcaBridge.botCompactMatches("ops", "ops") == true)
    }
}
