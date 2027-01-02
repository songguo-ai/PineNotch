import AppKit
import SwiftUI

struct NotchGeometry {
    let hasNotch: Bool
    let physicalNotchWidth: CGFloat
    let physicalNotchHeight: CGFloat
    let collapsedBodyWidth: CGFloat
    let collapsedHeight: CGFloat
    let expandedBodyWidth: CGFloat
    let expandedMinHeight: CGFloat
    let expandedMaxHeight: CGFloat
    let notchClearance: CGFloat

    let collapsedShoulder: CGFloat = 8
    let expandedShoulder: CGFloat = 10

    var collapsedWindowWidth: CGFloat { collapsedBodyWidth + collapsedShoulder * 2 }
    var whisperBodyWidth: CGFloat { hasNotch ? (physicalNotchWidth + 264) : 340 }
    var whisperWindowWidth: CGFloat { whisperBodyWidth + collapsedShoulder * 2 }
    var expandedWindowWidth: CGFloat { expandedBodyWidth + expandedShoulder * 2 }

    var expandedHeaderHeight: CGFloat {
        hasNotch ? max(36, physicalNotchHeight + 4) : 34
    }

    var collapsedEarWidth: CGFloat {
        hasNotch
            ? max(26, (collapsedBodyWidth - physicalNotchWidth) / 2)
            : max(26, (collapsedBodyWidth - 8) / 2)
    }

    var whisperEarWidth: CGFloat {
        hasNotch
            ? max(60, (whisperBodyWidth - physicalNotchWidth) / 2)
            : max(60, (whisperBodyWidth - 10) / 2)
    }

    var expandedSideWidth: CGFloat {
        max(108, (expandedBodyWidth - notchClearance) / 2)
    }
}

/// 灵动岛外壳内部唯一激活槽位（严格互斥，杜绝收起常规栏与 Whisper 轻通知双栏叠压）
enum NotchShellSlot: Equatable {
    case collapsed
    case whisper(NotchWhisperNotice)
    case banner(CGFloat)
    case expanded

    var isCompactCapsule: Bool {
        switch self {
        case .collapsed, .whisper: return true
        case .banner, .expanded: return false
        }
    }

    var isWhisper: Bool {
        if case .whisper = self { return true }
        return false
    }

    var compactKey: String {
        switch self {
        case .collapsed: return "collapsed"
        case .whisper(let notice): return "whisper:\(notice.id)"
        case .banner: return "banner"
        case .expanded: return "expanded"
        }
    }

    func windowWidth(in geometry: NotchGeometry) -> CGFloat {
        switch self {
        case .collapsed: return geometry.collapsedWindowWidth
        case .whisper: return geometry.whisperWindowWidth
        case .banner, .expanded: return geometry.expandedWindowWidth
        }
    }

    func height(in geometry: NotchGeometry, expandedDisplayHeight: CGFloat) -> CGFloat {
        switch self {
        case .collapsed, .whisper: return geometry.collapsedHeight
        case .banner(let h): return h
        case .expanded: return expandedDisplayHeight
        }
    }

    func shoulder(in geometry: NotchGeometry) -> CGFloat {
        isCompactCapsule ? geometry.collapsedShoulder : geometry.expandedShoulder
    }

    var bottomRadius: CGFloat {
        switch self {
        case .collapsed: return 12
        case .whisper: return 14
        case .banner, .expanded: return 22
        }
    }
}

/// 灵动岛外壳唯一开口描边状态（单一持久化 openArc 渲染，绝不并存两层描边轮廓）
enum NotchShellRim: Equatable {
    case none
    case drop(isAI: Bool)
    case whisper(tone: NotchWhisperNotice.Tone, opacity: Double)
}

/// 纯函数外壳状态解析：保证外壳轮廓、描边、内容槽位三者永远同源一致且严格互斥
enum NotchShellPolicy {
    static func resolve(
        mode: NotchPresentationMode,
        whisperNotice: NotchWhisperNotice?,
        isDropTargeted: Bool,
        activeDropZoneIsAI: Bool,
        whisperBorderOpacity: Double
    ) -> (slot: NotchShellSlot, rim: NotchShellRim) {
        let slot: NotchShellSlot = {
            switch mode {
            case .collapsed:
                return .collapsed
            case .whisper:
                if let notice = whisperNotice {
                    return .whisper(notice)
                }
                return .collapsed
            case .banner(let h):
                return .banner(h)
            case .expanded:
                return .expanded
            }
        }()

        let rim: NotchShellRim = {
            if isDropTargeted {
                return .drop(isAI: activeDropZoneIsAI)
            }
            if case .whisper(let notice) = slot {
                let clamped = max(0.0, min(1.0, whisperBorderOpacity))
                return .whisper(tone: notice.tone, opacity: clamped)
            }
            return .none
        }()

        return (slot, rim)
    }
}

/// 顶部向两侧柔和外扩的反圆角液态造型（Apple Squircle 曲线，支持 120Hz 连续弹簧形变插值）
struct LiquidNotchShape: Shape {
    var topShoulder: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topShoulder, bottomRadius) }
        set {
            topShoulder = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ext = min(topShoulder, rect.width / 6)
        let leftX = rect.minX + ext
        let rightX = rect.maxX - ext
        let maxY = rect.maxY
        let br = min(bottomRadius, (rightX - leftX) / 4, rect.height / 2)
        let k: CGFloat = 0.62

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addCurve(
            to: CGPoint(x: rightX, y: rect.minY + ext),
            control1: CGPoint(x: rightX + ext * 0.35, y: rect.minY),
            control2: CGPoint(x: rightX, y: rect.minY + ext * 0.35)
        )
        p.addLine(to: CGPoint(x: rightX, y: maxY - br))
        p.addCurve(
            to: CGPoint(x: rightX - br, y: maxY),
            control1: CGPoint(x: rightX, y: maxY - br * (1 - k)),
            control2: CGPoint(x: rightX - br * (1 - k), y: maxY)
        )
        p.addLine(to: CGPoint(x: leftX + br, y: maxY))
        p.addCurve(
            to: CGPoint(x: leftX, y: maxY - br),
            control1: CGPoint(x: leftX + br * (1 - k), y: maxY),
            control2: CGPoint(x: leftX, y: maxY - br * (1 - k))
        )
        p.addLine(to: CGPoint(x: leftX, y: rect.minY + ext))
        p.addCurve(
            to: CGPoint(x: rect.minX, y: rect.minY),
            control1: CGPoint(x: leftX, y: rect.minY + ext * 0.35),
            control2: CGPoint(x: leftX - ext * 0.35, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

/// 仅绘制左右竖边与底部圆角的开口弧线（彻底去除顶部 y=0 水平线与顶肩描边，杜绝任何高亮边框在物理刘海交界处“一刀截断”灵动岛）
struct LiquidNotchOpenArcShape: Shape {
    var topShoulder: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topShoulder, bottomRadius) }
        set {
            topShoulder = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ext = min(topShoulder, rect.width / 6)
        let leftX = rect.minX + ext
        let rightX = rect.maxX - ext
        let maxY = rect.maxY
        let br = min(bottomRadius, (rightX - leftX) / 4, rect.height / 2)
        let k: CGFloat = 0.62
        let sideTopY = rect.minY + ext

        var p = Path()
        p.move(to: CGPoint(x: rightX, y: sideTopY))
        p.addLine(to: CGPoint(x: rightX, y: maxY - br))
        p.addCurve(
            to: CGPoint(x: rightX - br, y: maxY),
            control1: CGPoint(x: rightX, y: maxY - br * (1 - k)),
            control2: CGPoint(x: rightX - br * (1 - k), y: maxY)
        )
        p.addLine(to: CGPoint(x: leftX + br, y: maxY))
        p.addCurve(
            to: CGPoint(x: leftX, y: maxY - br),
            control1: CGPoint(x: leftX + br * (1 - k), y: maxY),
            control2: CGPoint(x: leftX, y: maxY - br * (1 - k))
        )
        p.addLine(to: CGPoint(x: leftX, y: sideTopY))
        return p
    }
}

private struct DropTargetRectsKey: PreferenceKey {
    static let defaultValue: [NotchDropZone: CGRect] = [:]
    static func reduce(value: inout [NotchDropZone: CGRect], nextValue: () -> [NotchDropZone: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct DropScrollViewportKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 1 && next.height > 1 { value = next }
    }
}

private struct DropQuietFoldRectKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}

private struct BannerHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct ExpandedChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct ExpandedContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct ExpandedFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

struct NotchView: View {
    let store: NotchStore
    let geometry: NotchGeometry
    let onSelectSession: (AgentSessionItem) -> Void
    let onOpenFile: (String) -> Void
    let onExpandFull: () -> Void
    let onCollapse: () -> Void
    var onBannerHeightMeasured: (CGFloat) -> Void = { _ in }
    var onExpandedHeightMeasured: (CGFloat) -> Void = { _ in }
    var onHotKeyPresetChanged: () -> Void = {}
    let onQuit: () -> Void

    @State private var measuredExpandedChromeHeight: CGFloat = 0
    @State private var measuredExpandedContentHeight: CGFloat = 0
    @State private var measuredExpandedFooterHeight: CGFloat = 0
    @State private var lastMeasuredBannerHeight: CGFloat = 0
    @State private var confirmQuitArmed: Bool = false
    @State private var confirmClearShelfArmed: Bool = false
    @State private var confirmClearClipboardArmed: Bool = false
    @State private var contentRevealed: Bool = false
    @State private var compactRevealOpacity: Double = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var resolvedShell: (slot: NotchShellSlot, rim: NotchShellRim) {
        NotchShellPolicy.resolve(
            mode: store.presentationMode,
            whisperNotice: store.whisperNotice,
            isDropTargeted: store.isDropTargeted,
            activeDropZoneIsAI: store.activeDropZone.isAI,
            whisperBorderOpacity: store.whisperBorderOpacity
        )
    }

    private var morphWidth: CGFloat {
        resolvedShell.slot.windowWidth(in: geometry)
    }

    private var expandedDisplayHeight: CGFloat {
        max(geometry.expandedMinHeight, min(geometry.expandedMaxHeight, store.expandedHeight))
    }

    private var effectiveExpandedFooterHeight: CGFloat {
        guard store.toastMessage != nil else { return 0 }
        return measuredExpandedFooterHeight > 10 ? measuredExpandedFooterHeight : 40
    }

    private var needsExpandedScroll: Bool {
        let chrome = measuredExpandedChromeHeight > 20 ? measuredExpandedChromeHeight : (geometry.expandedHeaderHeight + 1)
        return (chrome + measuredExpandedContentHeight + effectiveExpandedFooterHeight) > (geometry.expandedMaxHeight + 2)
    }

    private var morphHeight: CGFloat {
        resolvedShell.slot.height(in: geometry, expandedDisplayHeight: expandedDisplayHeight)
    }

    private func reportExpandedHeightIfReady() {
        guard store.presentationMode == .expanded else { return }
        let chrome = measuredExpandedChromeHeight > 20 ? measuredExpandedChromeHeight : (geometry.expandedHeaderHeight + 1)
        guard measuredExpandedContentHeight > 20 else { return }
        onExpandedHeightMeasured(chrome + measuredExpandedContentHeight + effectiveExpandedFooterHeight)
    }

    private var morphShoulder: CGFloat {
        resolvedShell.slot.shoulder(in: geometry)
    }

    private var morphBottomRadius: CGFloat {
        resolvedShell.slot.bottomRadius
    }

    private var bannerHeaderVendor: AgentVendor {
        if let a = store.activeApproval { return a.vendor }
        if let q = store.activeQuestion { return q.vendor }
        if let r = store.newReplyBanner { return r.vendor }
        if let c = store.contextBanner { return c.session.vendor }
        if let d = store.completionNotice { return d.vendor }
        return store.primaryActiveVendor
    }

    private var bannerHeaderState: AgentRunState {
        if store.activeApproval != nil || store.activeQuestion != nil { return .waitingApproval }
        if store.newReplyBanner != nil || store.completionNotice != nil { return .completed }
        if let c = store.contextBanner { return c.session.state }
        return store.primaryActiveState
    }

    var body: some View {
        let resolved = resolvedShell
        let shape = LiquidNotchShape(topShoulder: morphShoulder, bottomRadius: morphBottomRadius)
        let openArc = LiquidNotchOpenArcShape(topShoulder: morphShoulder, bottomRadius: morphBottomRadius)
        let rimSpec: (gradient: LinearGradient, lineWidth: CGFloat, opacity: Double) = {
            switch resolved.rim {
            case .none:
                return (
                    LinearGradient(colors: [.clear, .clear], startPoint: .top, endPoint: .bottom),
                    0.8,
                    0.0
                )
            case .drop(let isAI):
                let dropAccent = isAI ? NotchPalette.emerald : Color(red: 0.45, green: 0.78, blue: 1.0)
                return (
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: 0.24),
                            .init(color: dropAccent.opacity(0.26), location: 0.68),
                            .init(color: dropAccent.opacity(0.56), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    1.1,
                    1.0
                )
            case .whisper(let tone, let opacity):
                let hairlineColor: Color = {
                    switch tone {
                    case .needsYou: return Color(red: 0.96, green: 0.78, blue: 0.48) // 暖香槟金金属发丝
                    case .error: return Color(red: 0.96, green: 0.50, blue: 0.50) // 低饱和珊瑚红告警发丝
                    case .completed, .vendor: return Color(red: 0.56, green: 0.88, blue: 0.76) // 低饱和冷玉青金属发丝
                    }
                }()
                return (
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: 0.28),
                            .init(color: hairlineColor.opacity(0.24), location: 0.68),
                            .init(color: hairlineColor.opacity(0.40), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    0.8,
                    opacity
                )
            }
        }()

        ZStack(alignment: .top) {
            // 单一持久化纯黑液态外壳 + 单一开口发丝描边层：顶部 y=0 永远 0 像素描边，0 外发光、绝不出现双层嵌套轮廓
            shape
                .fill(Color.black)
                .pinePetShell(
                    shoulder: morphShoulder,
                    bottomRadius: morphBottomRadius,
                    isOpen: !resolved.slot.isCompactCapsule,
                    isWhisper: resolved.slot.isWhisper
                )
                .overlay(
                    openArc
                        .stroke(
                            rimSpec.gradient,
                            style: StrokeStyle(lineWidth: rimSpec.lineWidth, lineCap: .round)
                        )
                        .opacity(rimSpec.opacity)
                        .allowsHitTesting(false)
                )

            // 严格单一激活槽位（全部使用 .transition(.identity)）：
            // 彻底禁止 collapsedPill 与 whisperPill 在任意动画帧并存叠压，改用单槽位卸旧后再柔和显新
            ZStack(alignment: .top) {
                switch resolved.slot {
                case .collapsed:
                    collapsedPill
                        .opacity(compactRevealOpacity)
                        .transition(.identity)
                case .whisper(let notice):
                    whisperPill(notice: notice)
                        .opacity(compactRevealOpacity)
                        .transition(.identity)
                case .banner(let bannerHeight):
                    bannerShell(height: bannerHeight)
                        // 不受外层 morphHeight 反向压扁，始终按真实内容高度测量并撑开，彻底杜绝底部圆角被裁切！
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(contentRevealed || reduceMotion ? 1.0 : 0.0)
                        .scaleEffect(contentRevealed || reduceMotion ? 1.0 : 0.975, anchor: .top)
                        .offset(y: contentRevealed || reduceMotion ? 0 : -4)
                        .transition(.identity)
                case .expanded:
                    expandedShell
                        .opacity(contentRevealed || reduceMotion ? 1.0 : 0.0)
                        .scaleEffect(contentRevealed || reduceMotion ? 1.0 : 0.976, anchor: .top)
                        .offset(y: contentRevealed || reduceMotion ? 0 : -5)
                        .transition(.identity)
                }
            }
            .frame(width: morphWidth, height: morphHeight, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: morphWidth, height: morphHeight, alignment: .top)
        .coordinateSpace(name: "petCapsule")
        .scaleEffect(
            x: (resolved.slot == .collapsed && store.isPrehover && !reduceMotion) ? 1.032 : 1.0,
            y: (resolved.slot == .collapsed && store.isPrehover && !reduceMotion) ? 1.045 : 1.0,
            anchor: .top
        )
        .animation(.spring(response: 0.20, dampingFraction: 0.72), value: store.isPrehover)
        .onChange(of: resolved.slot.compactKey) { _, _ in
            guard resolved.slot.isCompactCapsule else { return }
            if reduceMotion {
                compactRevealOpacity = 1.0
            } else {
                // 槽位切换瞬间旧视图已 100% 卸载，仅对当前唯一激活槽位做 0.11s 轻柔浮现，零叠影零鬼影
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    compactRevealOpacity = 0.0
                }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.11)) {
                        compactRevealOpacity = 1.0
                    }
                }
            }
        }
        .onChange(of: store.presentationMode.isOpen) { _, isOpen in
            if isOpen {
                if reduceMotion {
                    contentRevealed = true
                } else {
                    contentRevealed = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
                        guard store.presentationMode.isOpen else { return }
                        withAnimation(NotchMotion.expandShell) {
                            contentRevealed = true
                        }
                    }
                }
            } else {
                withAnimation(.easeOut(duration: 0.08)) {
                    contentRevealed = false
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: "notchRoot")
        .onPreferenceChange(DropTargetRectsKey.self) { rects in
            if store.isDropTargeted {
                store.dropTargetRects = rects
            }
        }
        .onPreferenceChange(DropScrollViewportKey.self) { rect in
            if store.isDropTargeted {
                store.dropScrollViewportRect = rect
            }
        }
        .onPreferenceChange(DropQuietFoldRectKey.self) { rect in
            if store.isDropTargeted {
                store.dropQuietFoldButtonRect = rect
            }
        }
    }

    // MARK: - 单卡轻弹态：仅弹出单个完成任务 / 单个焦点会话上下文 / 单个审批，绝不展开全量会话列表

    private var bannerHeaderTitle: String {
        let demo = store.settings.demoPrivacyMode
        if let approval = store.activeApproval {
            return PrivacyMasker.approvalHeader(vendor: approval.vendor.rawValue, toolName: approval.toolName, enabled: demo)
        }
        if let q = store.activeQuestion {
            let suffix = q.questions.count > 1 ? "（共\(q.questions.count)题）" : (q.multiSelect ? "（多选）" : "")
            if let title = q.sessionTitle, !title.isEmpty {
                let shown = PrivacyMasker.maskSessionTitle(title, seed: q.sessionKey, isBot: false, isBotHome: false, enabled: demo)
                return "等你选 · \(shown)\(suffix)"
            }
            if q.questions.count > 1 {
                return "\(q.vendor.rawValue) 正在等你选择（共 \(q.questions.count) 题）"
            }
            return q.multiSelect ? "\(q.vendor.rawValue) 正在等你选择（可多选）" : "\(q.vendor.rawValue) 正在等你选择"
        }
        if let reply = store.newReplyBanner {
            let matched = store.sessions.first(where: { $0.id == reply.sessionItemId })
            let isNeedsYou = (matched?.orcaNeedsYouTitle != nil || matched?.state == .waitingApproval)
            let scopedCount = store.scopedPendingReplies.count
            // 多条队列时下方紧挨着就是高亮选中的完整会话 Tab，顶栏左翼简洁展示类别+计数，彻底消除刘海窄位截成孤立中点 `·...`
            let isError = reply.isErrorAlert || (matched?.lastErrorText != nil)
            if scopedCount >= 2 {
                if isError { return "执行报错 (\(scopedCount))" }
                return isNeedsYou ? "需你拍板 (\(scopedCount))" : "待你回复 (\(scopedCount))"
            }
            let shown = PrivacyMasker.maskSessionTitle(
                matched?.orcaNeedsYouTitle ?? reply.title,
                seed: reply.sessionItemId,
                isBot: matched?.orcaIsBot ?? false,
                isBotHome: matched?.orcaIsBotHome ?? false,
                enabled: demo
            )
            if isError { return "执行报错 · \(shown)" }
            return isNeedsYou ? "需拍板 · \(shown)" : "待你回复 · \(shown)"
        }
        if let ctx = store.contextBanner {
            let prefix: String = {
                if ctx.reason == .levelEscalated { return "预警" }
                return ctx.session.isOrcaSession ? "Orca" : "当前"
            }()
            let shown = PrivacyMasker.maskSessionTitle(ctx.session.title, seed: ctx.session.id, isBot: ctx.session.orcaIsBot, isBotHome: ctx.session.orcaIsBotHome, enabled: demo)
            return "\(prefix) · \(shown)"
        }
        if let done = store.completionNotice {
            let shown = PrivacyMasker.maskSessionTitle(done.title, seed: done.sessionItemId ?? done.id, isBot: false, isBotHome: false, enabled: demo)
            return "已完成 · \(shown)"
        }
        if store.toastMessage != nil { return store.toastIsWarning ? "跳转提示" : "提示" }
        return "实时动态"
    }

    private func bannerShell(height: CGFloat) -> some View {
        let isReplyBanner = (store.activeApproval == nil && store.activeQuestion == nil && store.newReplyBanner != nil)
        let isNeedsYouReplyBanner: Bool = {
            guard isReplyBanner, let reply = store.newReplyBanner else { return false }
            let matched = store.sessions.first(where: { $0.id == reply.sessionItemId })
            return matched?.orcaNeedsYouTitle != nil || matched?.state == .waitingApproval
        }()
        let isErrorReplyBanner: Bool = {
            guard isReplyBanner, let reply = store.newReplyBanner else { return false }
            let matched = store.sessions.first(where: { $0.id == reply.sessionItemId })
            return reply.isErrorAlert || matched?.lastErrorText != nil
        }()
        let isQuestionBanner = (store.activeApproval == nil && store.activeQuestion != nil)
        let isApprovalBanner = (store.activeApproval != nil)
        let isContextBanner = (!isApprovalBanner && !isQuestionBanner && !isReplyBanner && store.contextBanner != nil)
        let isCompletionBanner = (!isApprovalBanner && !isQuestionBanner && !isReplyBanner && !isContextBanner && store.completionNotice != nil)
        let isStandaloneToastBanner = (!isApprovalBanner && !isQuestionBanner && !isReplyBanner && !isContextBanner && !isCompletionBanner && store.toastMessage != nil)
        let borderAccent: Color = {
            if isErrorReplyBanner { return Color(red: 1.0, green: 0.44, blue: 0.44).opacity(0.46) }
            if isApprovalBanner || isNeedsYouReplyBanner { return Color(red: 1.0, green: 0.68, blue: 0.24).opacity(0.42) }
            if isQuestionBanner { return Color(red: 0.45, green: 0.78, blue: 1.0).opacity(0.42) }
            if isReplyBanner || isCompletionBanner { return Color(red: 0.36, green: 0.92, blue: 0.65).opacity(0.32) }
            if isStandaloneToastBanner {
                return store.toastIsWarning
                    ? Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.38)
                    : Color(red: 0.36, green: 0.94, blue: 0.58).opacity(0.32)
            }
            if let ctx = store.contextBanner {
                let alert = ctx.session.contextAlertColor(warn: store.settings.contextWarnPercent, critical: store.settings.contextCriticalPercent)
                return (ctx.session.isUrgentLevel || ctx.reason == .levelEscalated)
                    ? alert.opacity(0.42)
                    : Color(red: 0.34, green: 0.82, blue: 0.90).opacity(0.32)
            }
            return Color.white.opacity(0.10)
        }()
        let headerTitleColor: Color = {
            if isErrorReplyBanner { return Color(red: 1.0, green: 0.52, blue: 0.50) }
            if isApprovalBanner || isNeedsYouReplyBanner { return Color(red: 1.0, green: 0.76, blue: 0.34) }
            if isReplyBanner || isCompletionBanner { return Color(red: 0.42, green: 0.94, blue: 0.68) }
            if isQuestionBanner { return Color(red: 0.56, green: 0.84, blue: 1.0) }
            if isStandaloneToastBanner {
                return store.toastIsWarning
                    ? Color(red: 1.0, green: 0.76, blue: 0.34)
                    : Color(red: 0.42, green: 0.94, blue: 0.68)
            }
            if let ctx = store.contextBanner {
                return (ctx.session.isUrgentLevel || ctx.reason == .levelEscalated)
                    ? ctx.session.contextAlertColor(warn: store.settings.contextWarnPercent, critical: store.settings.contextCriticalPercent)
                    : Color(red: 0.56, green: 0.88, blue: 0.96)
            }
            return .white.opacity(0.92)
        }()
        // 所有轻弹卡统一采用无缝纯黑液态画布（零内嵌方框、零双标题、由 BannerHeightKey 反向贴合 NSPanel）
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5.5) {
                    if isErrorReplyBanner {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color(red: 1.0, green: 0.46, blue: 0.46))
                    } else if isApprovalBanner || isNeedsYouReplyBanner {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(NotchPalette.amber)
                    } else if isReplyBanner {
                        Image(systemName: "bubble.left.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(NotchPalette.emerald)
                    } else {
                        AgentMascotView(vendor: bannerHeaderVendor, state: bannerHeaderState, size: 17)
                    }
                    Text(bannerHeaderTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(headerTitleColor)
                        .lineLimit(1)
                }
                .padding(.leading, 12)
                .frame(width: geometry.expandedSideWidth, height: geometry.expandedHeaderHeight, alignment: .leading)

                if geometry.hasNotch {
                    Color.clear
                        .frame(width: geometry.notchClearance, height: geometry.expandedHeaderHeight)
                } else {
                    Spacer(minLength: 0)
                }

                HStack(spacing: 5) {
                    // 单卡顶栏跨队列快捷切换胶囊（最多显示 2 枚）：无论停在 🔔 拍板 / 💬 待回复 / ⚠️ 报错 / 上下文 / 纯完成卡，都能一键切去另一队列，绝不困死在单一会话
                    let urgentTotal = store.pendingApprovals.count + store.pendingQuestions.count + store.orcaNeedsYouCount
                    let chatTotal = store.totalUnreadCount
                    let errTotal = store.errorSessionCount
                    let showErrSwitch = errTotal > 0 && !isErrorReplyBanner
                    let showBellSwitch = urgentTotal > 0 && !(isApprovalBanner || isQuestionBanner || isNeedsYouReplyBanner)
                    let showChatSwitch = chatTotal > 0 && !(isReplyBanner && !isNeedsYouReplyBanner && !isErrorReplyBanner)

                    if showErrSwitch {
                        Button {
                            store.openErrorBanner()
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 8, weight: .bold))
                                Text("\(errTotal)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            }
                            .foregroundStyle(Color(red: 1.0, green: 0.50, blue: 0.50))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(Color(red: 1.0, green: 0.42, blue: 0.42).opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("切换查看执行报错（\(errTotal) 条）")
                    }

                    if showBellSwitch && (!showErrSwitch || !showChatSwitch) {
                        Button {
                            store.openUrgentBanner()
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "bell.badge.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text("\(urgentTotal)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            }
                            .foregroundStyle(NotchPalette.amber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(NotchPalette.amber.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("切换查看需你拍板 / 审批（\(urgentTotal) 项）")
                    }

                    if showChatSwitch {
                        Button {
                            store.openPendingRepliesBanner()
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "bubble.left.fill")
                                    .font(.system(size: 8, weight: .bold))
                                Text("\(chatTotal)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3.5)
                            .background(Color(red: 0.36, green: 0.94, blue: 0.58), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("切换查看待你回复的对话（\(chatTotal) 条）")
                    }

                    Button(action: onExpandFull) {
                        HStack(spacing: 3) {
                            Image(systemName: "rectangle.grid.1x2")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("全部")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    HeaderIconButton(icon: "xmark", tint: .white.opacity(0.65), tooltip: "收起") {
                        onCollapse()
                    }
                }
                .padding(.trailing, 12)
                .frame(width: geometry.expandedSideWidth, height: geometry.expandedHeaderHeight, alignment: .trailing)
            }
            .frame(height: geometry.expandedHeaderHeight)

            Rectangle()
                .fill(borderAccent.opacity(0.65))
                .frame(height: 0.5)
                .padding(.horizontal, 14)

            let hasOtherBannerCard = (store.activeApproval != nil || store.activeQuestion != nil || store.newReplyBanner != nil || store.contextBanner != nil || store.completionNotice != nil)
            activeBannerCard(isStandalone: true)
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, (hasOtherBannerCard && store.toastMessage != nil) ? 7 : 13)

            if hasOtherBannerCard, let toast = store.toastMessage {
                toastStatusPill(message: toast, isWarning: store.toastIsWarning, compact: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 11)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
                    ))
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.88), value: store.toastMessage)
        .frame(width: geometry.expandedBodyWidth, alignment: .top)
        .padding(.horizontal, geometry.expandedShoulder)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: BannerHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(BannerHeightKey.self) { measured in
            if measured > 40 {
                lastMeasuredBannerHeight = measured
                onBannerHeightMeasured(measured)
            }
        }
        .onChange(of: store.presentationMode) { _, newMode in
            // 若 popBanner 将高度重设成了预估值，但 bannerShell 实测内容高度未变导致 onPreferenceChange 不重复触发，在此立刻校正贴合
            if case .banner(let h) = newMode, lastMeasuredBannerHeight > 40 {
                let target = max(112, min(468, ceil(lastMeasuredBannerHeight) + 4))
                if abs(h - target) >= 2 {
                    DispatchQueue.main.async {
                        onBannerHeightMeasured(lastMeasuredBannerHeight)
                    }
                }
            } else if !newMode.isBanner {
                lastMeasuredBannerHeight = 0
            }
        }
        .onChange(of: store.hasAnyBannerContent) { _, hasContent in
            // 兜底防线：任何轻弹内容（含跳转提示 Toast）消失后若已无剩余卡片，立刻收起灵动岛，彻底杜绝空黑框「实时动态」残留
            if store.presentationMode.isBanner && !hasContent {
                onCollapse()
            }
        }
        .frame(width: geometry.expandedWindowWidth, alignment: .top)
    }

    @ViewBuilder
    private func activeBannerCard(isStandalone: Bool) -> some View {
        if let approval = store.activeApproval {
            ApprovalBannerCard(
                request: approval,
                queueCount: store.pendingApprovals.count,
                isStandalone: isStandalone,
                privacyMasked: store.settings.demoPrivacyMode,
                onAllowOnce: { store.resolveApproval(approval, decision: .allowOnce) },
                onAllowAlways: { store.resolveApproval(approval, decision: .allowAlways) },
                onDeny: { store.resolveApproval(approval, decision: .deny) }
            )
        } else if let question = store.activeQuestion {
            QuestionBannerCard(
                request: question,
                isStandalone: isStandalone,
                onTypingChanged: { store.isTypingReply = $0 },
                privacyMasked: store.settings.demoPrivacyMode,
                onAnswer: { store.answerQuestion(question, answers: $0) },
                onSkip: { store.skipQuestion(question) }
            )
        } else if let newReply = store.newReplyBanner {
            makeReplySummaryCard(for: newReply, isStandalone: isStandalone)
        } else if let ctxBanner = store.contextBanner {
            ContextSentinelBannerCard(
                banner: ctxBanner,
                warnThreshold: store.settings.contextWarnPercent,
                criticalThreshold: store.settings.contextCriticalPercent,
                isStandalone: isStandalone,
                onJump: { onSelectSession(ctxBanner.session) },
                onHandoff: { sendDirectly in store.performSentinelHandoff(for: ctxBanner.session, sendDirectly: sendDirectly) },
                onCompact: { sendDirectly in store.performSentinelCompact(for: ctxBanner.session, sendDirectly: sendDirectly) },
                onStartNewSession: { sendDirectly in store.performStartNewSession(for: ctxBanner.session, sendDirectly: sendDirectly) },
                onDismiss: { store.dismissContextBanner() },
                privacyMasked: store.settings.demoPrivacyMode
            )
        } else if let done = store.completionNotice {
            let matched = done.sessionItemId.flatMap { sid in
                store.sessions.first(where: { $0.id == sid })
                    ?? (store.focusedSession?.id == sid ? store.focusedSession : nil)
            } ?? done.makeFallbackJumpSession()
            CompletionBannerCard(
                notice: done,
                remainingFyiCount: max(0, store.fyiCompletedCount - 1),
                isStandalone: isStandalone,
                onJump: matched.map { sess in { onSelectSession(sess) } },
                onPin: matched.map { sess in
                    {
                        store.togglePinSession(sess)
                        store.dismissCompletionNotice(markAsRead: false)
                    }
                },
                privacyMasked: store.settings.demoPrivacyMode,
                onDismiss: { store.dismissCompletionNotice(markAsRead: true) }
            )
        } else if let toast = store.toastMessage {
            let warnColor = Color(red: 1.0, green: 0.72, blue: 0.28)
            let okColor = Color(red: 0.36, green: 0.94, blue: 0.58)
            let tint = store.toastIsWarning ? warnColor : okColor
            HStack(spacing: 7) {
                Image(systemName: store.toastIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
                Text(PrivacyMasker.maskToast(toast, enabled: store.settings.demoPrivacyMode))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tint.opacity(0.38), lineWidth: 0.8))
            )
        }
    }

    // MARK: - 横向轻通知态（在物理刘海左右对称平滑拉长 ~2.3s 轻提示后温柔缩回，悬停/点击直接展开）

    private func whisperPill(notice: NotchWhisperNotice) -> some View {
        let vendor = notice.vendor
        let accent = notice.accentColor
        let privacy = store.settings.demoPrivacyMode
        let leftText = PrivacyMasker.maskToast(notice.leftText, enabled: privacy)
        let rightText = PrivacyMasker.maskToast(notice.rightText, enabled: privacy)

        return HStack(spacing: 0) {
            // 左耳：品牌活体图标 + 简短品牌名
            HStack(spacing: 5) {
                AgentMascotView(vendor: vendor, state: notice.tone == .needsYou ? .waitingApproval : .completed, size: 17, lowPower: true)
                Text(leftText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.92)
            }
            .padding(.leading, 10)
            .frame(width: geometry.whisperEarWidth, height: geometry.collapsedHeight, alignment: .leading)

            if geometry.hasNotch {
                Color.clear
                    .frame(width: geometry.physicalNotchWidth, height: geometry.collapsedHeight)
            } else {
                Spacer(minLength: 10)
            }

            // 右耳：清脆状态短语（如「已完成 ✓」或「等你拍板」）
            HStack(spacing: 4.5) {
                whisperAccentDot(accent: accent, needsYou: notice.tone == .needsYou)
                Text(rightText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.92)
            }
            .padding(.trailing, 10)
            .frame(width: geometry.whisperEarWidth, height: geometry.collapsedHeight, alignment: .trailing)
        }
        .padding(.horizontal, geometry.collapsedShoulder)
        .frame(width: geometry.whisperWindowWidth, height: geometry.collapsedHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            store.openWhisperTargetBanner()
        }
    }

    /// 耳语态右耳状态点：「等你拍板」时就是此刻真实的橙铃落点，「已完成」时就是绿气泡落点（松鼠据此对位）
    @ViewBuilder
    private func whisperAccentDot(accent: Color, needsYou: Bool) -> some View {
        let dot = Circle().fill(accent).frame(width: 5.5, height: 5.5)
        if needsYou {
            dot.pinePetBell(.whisperBell)
        } else {
            dot.pinePetBubble(.whisperBubble)
        }
    }

    // MARK: - 收起态：左耳清晰区分 Orca 宿主 vs 独立客户端 / 右耳并发提醒(🔔+💬)与焦点水位

    private var collapsedPill: some View {
        let topSession = store.highestContextSession
        let activeCount = store.runningCount
        let runningVendorList = store.runningVendors
        let runningWaveColors = runningVendorList.map(\.accentColor)
        let unreadCount = store.totalUnreadCount
        let needsYouCount = store.orcaNeedsYouCount
        let urgentTotal = store.pendingApprovals.count + store.pendingQuestions.count + needsYouCount
        let vendor = store.primaryActiveVendor
        let state = store.primaryActiveState
        let warn = store.settings.contextWarnPercent
        let crit = store.settings.contextCriticalPercent
        let isStandalone = store.isFocusedOnStandaloneClient
        let isOrca = store.isPrimaryOrcaHost

        return HStack(spacing: 0) {
            // 左耳：独立客户端显「独」且绝不混入 Orca 后台运行计数；Orca 宿主显高对比青蓝 Orca 徽标 + 多家 AI 品牌色微光波形
            HStack(spacing: 3.5) {
                if isStandalone {
                    let standaloneVendor = store.focusedVendor ?? store.focusedSession?.vendor ?? vendor
                    let focusedState: AgentRunState = {
                        guard let f = store.focusedSession else { return .idle }
                        return store.isEffectivelyRunning(f) ? .running : f.state
                    }()
                    AgentMascotView(vendor: standaloneVendor, state: focusedState, size: 18, lowPower: true)
                    if focusedState == .running {
                        LiveWaveformView(
                            color: standaloneVendor.accentColor,
                            active: true,
                            height: 10,
                            lowPower: true,
                            ambientGlow: true
                        )
                    } else {
                        Text("独")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.16), in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.5))
                            .fixedSize()
                    }
                } else {
                    ZStack(alignment: .bottomTrailing) {
                        AgentMascotView(vendor: vendor, state: state, size: 18, lowPower: true)
                        if isOrca {
                            OrcaBrandBadgeView(size: 10)
                                .offset(x: 2, y: 2)
                        }
                    }
                    if activeCount > 0 || store.demoAnimationsActive {
                        let shownCount = max(activeCount, store.demoAnimationsActive ? runningVendorList.count : 0)
                        HStack(spacing: 2.5) {
                            LiveWaveformView(
                                color: vendor.accentColor,
                                colors: runningWaveColors.isEmpty ? [vendor.accentColor] : runningWaveColors,
                                active: true,
                                height: 10,
                                lowPower: true,
                                ambientGlow: true
                            )
                            Text("\(shownCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(vendor.accentColor)
                                .contentTransition(.numericText(value: Double(shownCount)))
                                .animation(NotchMotion.numericRoll, value: shownCount)
                                .fixedSize()
                        }
                    } else if isOrca {
                        Text("Orca")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(NotchPalette.orcaCyan)
                            .fixedSize()
                    }
                }
            }
            .frame(width: geometry.collapsedEarWidth, height: geometry.collapsedHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                store.openFromLeftEar()
            }
            .help(activeCount > 0 ? "运行中 \(activeCount) 个任务：点击查看" : "点击展开工作台")

            if geometry.hasNotch {
                Color.clear
                    .frame(width: geometry.physicalNotchWidth, height: geometry.collapsedHeight)
            } else {
                Spacer(minLength: 8)
            }

            // 右耳：独立客户端优先显示自身焦点水位%；Orca 态按「⚠️ 报错 / 🔔 拍板 / 💬 待回复 / ✓ 未读纯完成」清晰分层，最多并排 2 枚不挤占刘海
            let errorCount = store.errorSessionCount
            let fyiCount = store.fyiCompletedCount
            Group {
                if isStandalone {
                    HStack(spacing: 4) {
                        if let focused = store.focusedSession, focused.contextWindowTokens > 0 {
                            Text("\(focused.contextPercent)%")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(focused.contextAlertColor(warn: warn, critical: crit))
                                .contentTransition(.numericText(value: Double(focused.contextPercent)))
                                .animation(NotchMotion.numericRoll, value: focused.contextPercent)
                                .fixedSize()
                        } else {
                            Circle()
                                .fill(Color.white.opacity(0.35))
                                .frame(width: 5, height: 5)
                        }
                        if store.hasBlockingAlert || urgentTotal > 0 {
                            Image(systemName: "bell.badge.fill")
                                .pinePetBell()
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(NotchPalette.amber)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    store.openUrgentBanner()
                                }
                                .help("需你拍板 / 审批（\(urgentTotal) 项）：点击直接处理")
                        }
                    }
                } else if store.isDeliveringReply {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(NotchPalette.emerald)
                } else if errorCount > 0 && (store.hasBlockingAlert || urgentTotal > 0 || unreadCount > 0) {
                    HStack(spacing: 4) {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("\(errorCount)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .contentTransition(.numericText(value: Double(errorCount)))
                                .animation(NotchMotion.numericRoll, value: errorCount)
                                .fixedSize()
                        }
                        .foregroundStyle(Color(red: 1.0, green: 0.46, blue: 0.46))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openErrorBanner()
                        }
                        .help("执行报错（\(errorCount) 条）：点击查看异常并跳转处理")

                        if store.hasBlockingAlert || urgentTotal > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "bell.badge.fill")
                                    .pinePetBell()
                                    .font(.system(size: 9, weight: .bold))
                                if urgentTotal > 0 {
                                    Text("\(urgentTotal)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .contentTransition(.numericText(value: Double(urgentTotal)))
                                        .animation(NotchMotion.numericRoll, value: urgentTotal)
                                        .fixedSize()
                                }
                            }
                            .foregroundStyle(NotchPalette.amber)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.openUrgentBanner()
                            }
                            .help("需你拍板 / 审批（\(urgentTotal) 项）：点击直接处理")
                        } else {
                            HStack(spacing: 2) {
                                Image(systemName: "bubble.left.fill")
                                    .pinePetBubble(.bubble)
                                    .font(.system(size: 8, weight: .bold))
                                Text("\(unreadCount)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .contentTransition(.numericText(value: Double(unreadCount)))
                                    .animation(NotchMotion.numericRoll, value: unreadCount)
                                    .fixedSize()
                            }
                            .foregroundStyle(NotchPalette.emerald)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.openPendingRepliesBanner()
                            }
                            .help("待你回复的对话（\(unreadCount) 条）：点击直接回复")
                        }
                    }
                } else if errorCount > 0 {
                    HStack(spacing: 4) {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text("\(errorCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .contentTransition(.numericText(value: Double(errorCount)))
                                .animation(NotchMotion.numericRoll, value: errorCount)
                                .fixedSize()
                        }
                        .foregroundStyle(Color(red: 1.0, green: 0.46, blue: 0.46))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openErrorBanner()
                        }
                        .help("执行报错（\(errorCount) 条）：点击查看异常并跳转处理")

                        if fyiCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "checkmark.circle.fill")
                                    .pinePetBubble(.check)
                                    .font(.system(size: 8.5, weight: .bold))
                                Text("\(fyiCount)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .contentTransition(.numericText(value: Double(fyiCount)))
                                    .animation(NotchMotion.numericRoll, value: fyiCount)
                                    .fixedSize()
                            }
                            .foregroundStyle(Color(red: 0.44, green: 0.86, blue: 0.94))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.openFyiCompletionBanner()
                            }
                            .help("未读纯汇报已完成（\(fyiCount) 条）：点击速览本轮总结")
                        }
                    }
                } else if (store.hasBlockingAlert || urgentTotal > 0) && unreadCount > 0 {
                    HStack(spacing: 4) {
                        HStack(spacing: 2) {
                            Image(systemName: "bell.badge.fill")
                                .pinePetBell()
                                .font(.system(size: 9, weight: .bold))
                            if urgentTotal > 0 {
                                Text("\(urgentTotal)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .contentTransition(.numericText(value: Double(urgentTotal)))
                                    .animation(NotchMotion.numericRoll, value: urgentTotal)
                                    .fixedSize()
                            }
                        }
                        .foregroundStyle(NotchPalette.amber)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openUrgentBanner()
                        }
                        .help("需你拍板 / 审批（\(urgentTotal) 项）：点击直接处理")

                        HStack(spacing: 2) {
                            Image(systemName: "bubble.left.fill")
                                .pinePetBubble(.bubble)
                                .font(.system(size: 8, weight: .bold))
                            Text("\(unreadCount)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .contentTransition(.numericText(value: Double(unreadCount)))
                                .animation(NotchMotion.numericRoll, value: unreadCount)
                                .fixedSize()
                        }
                        .foregroundStyle(NotchPalette.emerald)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openPendingRepliesBanner()
                        }
                        .help("待你回复的对话（\(unreadCount) 条）：点击直接回复")
                    }
                } else if store.hasBlockingAlert || urgentTotal > 0 {
                    HStack(spacing: 3.5) {
                        HStack(spacing: 2) {
                            Image(systemName: "bell.badge.fill")
                                .pinePetBell()
                                .font(.system(size: 9.5, weight: .bold))
                            if urgentTotal > 0 {
                                Text("\(urgentTotal)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .contentTransition(.numericText(value: Double(urgentTotal)))
                                    .animation(NotchMotion.numericRoll, value: urgentTotal)
                                    .fixedSize()
                            }
                        }
                        .foregroundStyle(NotchPalette.amber)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openUrgentBanner()
                        }
                        .help("需你拍板 / 审批（\(urgentTotal) 项）：点击直接处理")
                        if let focused = store.focusedSession, focused.contextWindowTokens > 0,
                           focused.isUrgent(warn: warn, critical: crit) {
                            Text("\(focused.contextPercent)%")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(focused.contextAlertColor(warn: warn, critical: crit))
                                .contentTransition(.numericText(value: Double(focused.contextPercent)))
                                .animation(NotchMotion.numericRoll, value: focused.contextPercent)
                                .fixedSize()
                        }
                    }
                } else if unreadCount > 0 {
                    HStack(spacing: 3.5) {
                        HStack(spacing: 2) {
                            Image(systemName: "bubble.left.fill")
                                .pinePetBubble(.bubble)
                                .font(.system(size: 8.5, weight: .bold))
                            Text("\(unreadCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .contentTransition(.numericText(value: Double(unreadCount)))
                                .animation(NotchMotion.numericRoll, value: unreadCount)
                                .fixedSize()
                        }
                        .foregroundStyle(NotchPalette.emerald)
                        .padding(.horizontal, fyiCount > 0 ? 4.5 : 6)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openPendingRepliesBanner()
                        }
                        .help("待你回复的对话（\(unreadCount) 条）：点击直接回复")

                        if fyiCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "checkmark.circle.fill")
                                    .pinePetBubble(.check)
                                    .font(.system(size: 8.5, weight: .bold))
                                Text("\(fyiCount)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .contentTransition(.numericText(value: Double(fyiCount)))
                                    .animation(NotchMotion.numericRoll, value: fyiCount)
                                    .fixedSize()
                            }
                            .foregroundStyle(Color(red: 0.44, green: 0.86, blue: 0.94))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.openFyiCompletionBanner()
                            }
                            .help("未读纯汇报已完成（\(fyiCount) 条）：点击速览本轮总结")
                        } else if let focused = store.focusedSession, focused.contextWindowTokens > 0,
                                  focused.isUrgent(warn: warn, critical: crit) {
                            // 若前台焦点会话已进入预警/危险档，右耳并排透出真实水位 %，绝不因未读漏看红警
                            Text("\(focused.contextPercent)%")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(focused.contextAlertColor(warn: warn, critical: crit))
                                .contentTransition(.numericText(value: Double(focused.contextPercent)))
                                .animation(NotchMotion.numericRoll, value: focused.contextPercent)
                                .fixedSize()
                        }
                    }
                } else if fyiCount > 0 {
                    HStack(spacing: 3.5) {
                        HStack(spacing: 2) {
                            Image(systemName: "checkmark.circle.fill")
                                .pinePetBubble(.check)
                                .font(.system(size: 9, weight: .bold))
                            Text("\(fyiCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .contentTransition(.numericText(value: Double(fyiCount)))
                                .animation(NotchMotion.numericRoll, value: fyiCount)
                                .fixedSize()
                        }
                        .foregroundStyle(Color(red: 0.44, green: 0.86, blue: 0.94))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openFyiCompletionBanner()
                        }
                        .help("未读纯汇报已完成（\(fyiCount) 条）：点击速览本轮总结")

                        if let focused = store.focusedSession, focused.contextWindowTokens > 0,
                           focused.isUrgent(warn: warn, critical: crit) {
                            Text("\(focused.contextPercent)%")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(focused.contextAlertColor(warn: warn, critical: crit))
                                .contentTransition(.numericText(value: Double(focused.contextPercent)))
                                .animation(NotchMotion.numericRoll, value: focused.contextPercent)
                                .fixedSize()
                        }
                    }
                } else if let focused = store.focusedSession, focused.contextWindowTokens > 0 {
                    Text("\(focused.contextPercent)%")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(focused.contextAlertColor(warn: warn, critical: crit))
                        .contentTransition(.numericText(value: Double(focused.contextPercent)))
                        .animation(NotchMotion.numericRoll, value: focused.contextPercent)
                        .fixedSize()
                } else if let top = topSession, top.contextWindowTokens > 0 {
                    Text("\(top.contextPercent)%")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(top.contextAlertColor(warn: warn, critical: crit))
                        .contentTransition(.numericText(value: Double(top.contextPercent)))
                        .animation(NotchMotion.numericRoll, value: top.contextPercent)
                        .fixedSize()
                } else if !store.shelf.items.isEmpty {
                    HStack(spacing: 2) {
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 8.5))
                        Text("\(store.shelf.items.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .contentTransition(.numericText(value: Double(store.shelf.items.count)))
                            .animation(NotchMotion.numericRoll, value: store.shelf.items.count)
                            .fixedSize()
                    }
                    .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1.0))
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 5, height: 5)
                }
            }
            .opacity(PinePetBridge.shared.demoIcon == nil ? 1 : 0)
            .overlay {
                // 松鼠试演：没有真实橙铃 / 绿气泡时临时点亮一枚演示图标，演完自动撤下
                if let demoIcon = PinePetBridge.shared.demoIcon {
                    switch demoIcon {
                    case .bell:
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(NotchPalette.amber)
                            .pinePetBell(.demoBell)
                            .allowsHitTesting(false)
                    case .bubble:
                        Image(systemName: "bubble.left.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(NotchPalette.emerald)
                            .pinePetBubble(.demoBubble)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: geometry.collapsedEarWidth, height: geometry.collapsedHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                store.openFromLeftEar()
            }
            .help(activeCount > 0 ? "运行中 \(activeCount) 个任务：点击查看" : "点击展开工作台")
        }
        .padding(.horizontal, geometry.collapsedShoulder)
        .frame(width: geometry.collapsedWindowWidth, height: geometry.collapsedHeight)
    }

    // MARK: - 展开态

    private var expandedShell: some View {
        let scrollable = needsExpandedScroll
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                // 顶栏：左翼苹果风液态滑动分段 Tab · 中央物理刘海隔离 · 右翼静默减重图标（hover 亮起）
                HStack(spacing: 0) {
                    HStack(spacing: 1) {
                        ForEach(NotchTab.allCases) { tab in
                            let tabBadge: Int = {
                                if tab == .shelf { return store.shelf.items.count }
                                if tab == .sessions && store.selectedTab != .sessions { return store.totalUnreadCount }
                                return 0
                            }()
                            TabPillButton(
                                title: tab.rawValue,
                                selected: !store.showSettingsOverlay && store.selectedTab == tab,
                                badgeCount: tabBadge,
                                badgeDot: tab == .sessions && (store.hasBlockingAlert || store.orcaNeedsYouCount > 0)
                            ) {
                                // 分段滑块动画由 LiquidSlidingTrackModifier 独立 GPU 驱动，下方长列表 0 拖拽瞬切
                                store.isTypingReply = false
                                store.showSettingsOverlay = false
                                store.selectedTab = tab
                                // 避开切换后前 380ms 黄金动画与滚动渲染期，先 0ms 瞬开内存数据，再后台静默补刷
                                if tab == .quotas {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
                                        guard store.presentationMode == .expanded, store.selectedTab == .quotas else { return }
                                        store.refreshNow(forceQuota: true)
                                    }
                                } else if tab == .shelf {
                                    store.shelf.pruneMissing()
                                }
                            }
                            .liquidSlidingSegmentItem(id: tab)
                        }
                    }
                    .padding(2)
                    .liquidSlidingTrack(selection: store.showSettingsOverlay ? nil : store.selectedTab)
                    .padding(.leading, 10)
                    .frame(width: geometry.expandedSideWidth, height: geometry.expandedHeaderHeight, alignment: .leading)

                    if geometry.hasNotch {
                        Color.clear
                            .frame(width: geometry.notchClearance, height: geometry.expandedHeaderHeight)
                    } else {
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 3) {
                        // 一键「演示 / 隐私脱敏模式」开关（开时亮起精致紫蓝微光胶囊，录屏零穿帮）
                        if store.settings.demoPrivacyMode {
                            Button {
                                store.toggleDemoPrivacyMode()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "eye.slash.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                    Text("演示")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                .foregroundStyle(Color(red: 0.78, green: 0.72, blue: 1.0))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color(red: 0.56, green: 0.48, blue: 1.0).opacity(0.20), in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color(red: 0.74, green: 0.66, blue: 1.0).opacity(0.36), lineWidth: 0.5)
                                )
                            }
                            .buttonStyle(NotchSpringButtonStyle())
                            .fixedSize()
                            .help("演示/隐私脱敏模式已开启（点击恢复真实数据）")
                        } else {
                            HeaderIconButton(icon: "eye", tint: .white, tooltip: "开启演示 / 隐私脱敏模式（录屏自动隐藏真实项目与邮箱）", quiet: true) {
                                store.toggleDemoPrivacyMode()
                            }
                        }
                        if store.idleDismissableCount > 0 && store.selectedTab == .sessions && !store.showSettingsOverlay {
                            HeaderIconButton(icon: "trash", tint: .white, tooltip: "清理 \(store.idleDismissableCount) 条静默会话", quiet: true) {
                                store.dismissIdleSessions()
                            }
                        }
                        HeaderIconButton(
                            icon: "gearshape",
                            tint: store.showSettingsOverlay ? NotchPalette.skyBlue : .white,
                            tooltip: store.updateChecker.availableRelease.map { "偏好设置 · 发现新版本 \($0.displayTag)" } ?? "偏好设置",
                            quiet: !store.showSettingsOverlay && !store.updateChecker.hasUnacknowledgedUpdate,
                            isActive: store.showSettingsOverlay,
                            badgeDot: store.updateChecker.hasUnacknowledgedUpdate
                        ) {
                            withAnimation(NotchMotion.cardFlow) {
                                store.isTypingReply = false
                                store.showSettingsOverlay.toggle()
                            }
                        }
                        HeaderIconButton(
                            icon: "arrow.clockwise",
                            tint: store.isRefreshing ? NotchPalette.orcaCyan : .white,
                            tooltip: "刷新 Orca 会话与三家额度",
                            isSpinning: store.isRefreshing,
                            quiet: !store.isRefreshing,
                            isActive: store.isRefreshing
                        ) {
                            OrcaBridge.invalidateAgentListCache()
                            store.pollFrontmostFocus(triggerPopup: false, forceOrcaRefresh: true)
                            store.refreshNow(forceQuota: true, userInitiated: true)
                        }
                        HeaderIconButton(icon: "chevron.up", tint: .white, tooltip: "收起灵动岛 (Esc)", quiet: true) {
                            onCollapse()
                        }
                        if confirmQuitArmed {
                            Button("确认退出") {
                                confirmQuitArmed = false
                                onQuit()
                            }
                            .buttonStyle(NotchSpringButtonStyle())
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.92, green: 0.28, blue: 0.28), in: Capsule())
                            .fixedSize()
                        } else {
                            HeaderIconButton(icon: "power", tint: Color(red: 1.0, green: 0.45, blue: 0.45), tooltip: "退出松果灵动岛（需二次确认）", quiet: true) {
                                confirmQuitArmed = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                                    confirmQuitArmed = false
                                }
                            }
                        }
                    }
                    .padding(.trailing, 10)
                    .frame(width: geometry.expandedSideWidth, height: geometry.expandedHeaderHeight, alignment: .trailing)
                }
                .frame(height: geometry.expandedHeaderHeight)

                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.09), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 0.5)
                    .padding(.horizontal, 14)

                // 拖文件/截图进入刘海时浮出的「液态双落点投放条」：左存入暂存架 / 右直接作为贴图喂给当前 AI
                if store.isDropTargeted {
                    dropZoneChooserBar
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }

                if !store.isAccessibilityTrusted && store.needsAccessibilityPermissionPrompt && !store.showSettingsOverlay && store.selectedTab == .sessions {
                    // 未授辅助功能权限时仅在顶部展示 1 条精简提示（不再与卡片内部重复叠加）
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.28))
                        Text(store.hasNonOrcaSessions ? "缺少辅助功能权限，开启后可切多标签页并从岛内直发" : "缺少辅助功能权限，开启后可在 Orca 多标签页间精准跳转")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(red: 1.0, green: 0.85, blue: 0.55))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("重启生效") {
                            store.relaunchApp()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .help("在系统设置删除旧条目并重新添加松果灵动岛后，点此重启即可立即生效")

                        Button("去授权") {
                            store.openAccessibilitySettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color(red: 1.0, green: 0.72, blue: 0.28), in: Capsule())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.38), lineWidth: 0.7)
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 7)
                }
                if !store.showSettingsOverlay && store.selectedTab == .sessions && !store.sessions.isEmpty {
                    sessionsStickyFilterBar
                        .padding(.horizontal, 12)
                        .padding(.top, 7)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ExpandedChromeHeightKey.self, value: geo.size.height)
                }
            )
            .onPreferenceChange(ExpandedChromeHeightKey.self) { h in
                if h > 20 && abs(h - measuredExpandedChromeHeight) >= 1 {
                    measuredExpandedChromeHeight = h
                    reportExpandedHeightIfReady()
                }
            }

            // 动态自适应高度区间 [expandedMinHeight, expandedMaxHeight]：复用单一 ScrollView 按内容自动贴合测高
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: scrollable) {
                    VStack(spacing: 8) {
                        Color.clear.frame(height: 0).id("notch-scroll-top")
                        if store.showSettingsOverlay {
                            InlineSettingsView(
                                settings: store.settings,
                                updateChecker: store.updateChecker,
                                isAccessibilityTrusted: store.isAccessibilityTrusted,
                                isOrcaRunning: OrcaBridge.isOrcaRunning(),
                                orcaSessionCount: store.sessions.filter { $0.isOrcaSession }.count,
                                orcaBotCount: store.sessions.filter { $0.orcaIsBot }.count,
                                onCloseSettings: { store.showSettingsOverlay = false },
                                onOpenAccessibilitySettings: { store.openAccessibilitySettings() },
                                onRelaunchApp: { store.relaunchApp() },
                                onRefreshTrust: { store.refreshAccessibilityTrust() },
                                onThresholdsChanged: { store.refreshNow() },
                                onHotKeyPresetChanged: onHotKeyPresetChanged,
                                onPreviewWhisper: {
                                    onCollapse()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                                        store.triggerWhisperDemo()
                                    }
                                },
                                onTestPush: { store.sendTestPush() },
                                onCheckUpdates: { store.checkForUpdates(manual: true) },
                                onOpenUpdateDownload: { store.openUpdateDownloadPage() },
                                onCopyUpdateCommand: { store.copyUpdateInstallCommand() },
                                onSkipUpdate: { store.skipAvailableUpdate() },
                                onJumpToUpdates: { store.pendingSettingsAnchor = "settings-updates" }
                            )
                        } else {
                            if store.activeApproval != nil || store.activeQuestion != nil {
                                activeBannerCard(isStandalone: false)
                            }
                            switch store.selectedTab {
                            case .sessions:
                                sessionsContent
                                    .animation(NotchMotion.cardFlow, value: store.pendingReplies.map(\.id))
                                    .animation(NotchMotion.cardFlow, value: store.isReplyBannerCollapsed)
                            case .quotas:
                                quotasContent
                            case .shelf:
                                shelfContent
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, store.toastMessage != nil ? 8 : 14)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ExpandedContentHeightKey.self, value: geo.size.height)
                        }
                    )
                }
                .onPreferenceChange(ExpandedContentHeightKey.self) { h in
                    if h > 20 {
                        let chrome = measuredExpandedChromeHeight > 20 ? measuredExpandedChromeHeight : (geometry.expandedHeaderHeight + 1)
                        let target = chrome + h + effectiveExpandedFooterHeight
                        if abs(h - measuredExpandedContentHeight) >= 1 || abs(target - store.expandedHeight) >= 2 {
                            measuredExpandedContentHeight = h
                            reportExpandedHeightIfReady()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: DropScrollViewportKey.self,
                            value: store.isDropTargeted ? geo.frame(in: .named("notchRoot")) : .zero
                        )
                    }
                )
                .onChange(of: store.presentationMode) { _, newMode in
                    if !newMode.isOpen {
                        measuredExpandedContentHeight = 0
                        measuredExpandedFooterHeight = 0
                    } else if newMode == .expanded && measuredExpandedContentHeight > 20 {
                        reportExpandedHeightIfReady()
                    }
                }
                .onChange(of: store.selectedTab) { _, _ in
                    measuredExpandedContentHeight = 0
                    scrollProxy.scrollTo("notch-scroll-top", anchor: .top)
                }
                .onChange(of: store.sessionFilter) { _, _ in
                    measuredExpandedContentHeight = 0
                    scrollProxy.scrollTo("notch-scroll-top", anchor: .top)
                }
                .onChange(of: store.isQuietSessionsExpanded) { _, _ in
                    measuredExpandedContentHeight = 0
                }
                .onChange(of: store.showSettingsOverlay) { _, _ in
                    measuredExpandedContentHeight = 0
                    scrollProxy.scrollTo("notch-scroll-top", anchor: .top)
                }
                .onChange(of: store.pendingSettingsAnchor, initial: true) { _, anchor in
                    guard let anchor else { return }
                    // 等面板展开、设置页布局完成后再滚动到目标分组
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        withAnimation(.easeOut(duration: 0.25)) {
                            scrollProxy.scrollTo(anchor, anchor: .top)
                        }
                        store.pendingSettingsAnchor = nil
                    }
                }
            }
            .overlay(alignment: .top) {
                if scrollable {
                    LinearGradient(
                        colors: [Color.black, Color.black.opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 10)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if scrollable {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0), location: 0.0),
                            .init(color: Color.black.opacity(0.72), location: 0.58),
                            .init(color: Color.black, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 22)
                    .allowsHitTesting(false)
                }
            }

            // 底部专属非遮挡状态唇：操作反馈（已确认/已钉住/已刷新/告警）贴合底部黑壳滑出，绝不遮挡首卡也绝不挤压上方卡片高度
            VStack(spacing: 0) {
                if let toast = store.toastMessage {
                    toastStatusPill(message: toast, isWarning: store.toastIsWarning, compact: false)
                        .padding(.horizontal, 12)
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: ExpandedFooterHeightKey.self, value: geo.size.height)
                            }
                        )
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
                        ))
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
            .animation(.spring(response: 0.26, dampingFraction: 0.88), value: store.toastMessage)
            .onPreferenceChange(ExpandedFooterHeightKey.self) { h in
                guard store.toastMessage != nil, h > 10 else { return }
                if abs(h - measuredExpandedFooterHeight) >= 1 {
                    measuredExpandedFooterHeight = h
                    reportExpandedHeightIfReady()
                }
            }
            .onChange(of: store.toastMessage) { _, newValue in
                if newValue == nil {
                    measuredExpandedFooterHeight = 0
                }
                reportExpandedHeightIfReady()
            }
        }
        .frame(width: geometry.expandedBodyWidth, height: expandedDisplayHeight, alignment: .top)
        .padding(.horizontal, geometry.expandedShoulder)
        .frame(width: geometry.expandedWindowWidth, height: expandedDisplayHeight, alignment: .top)
    }

    /// 拖文件/截图进入刘海时浮出的「液态双落点投放条」：左存入暂存架 / 右直贴默认会话（同时支持直接拖到下方任意会话卡片精准指定）
    private var dropZoneChooserBar: some View {
        let defaultTarget = store.preferredDropReplyTarget
        let hoveredSessionInfo: (sessionId: String, title: String, vendor: AgentVendor, isBot: Bool, isBotHome: Bool)? = {
            if case .session(let sid) = store.activeDropZone {
                return store.dropReplyTargetInfo(for: sid)
            }
            return nil
        }()
        let demo = store.settings.demoPrivacyMode
        let shelfActive = (store.activeDropZone == .shelf || (defaultTarget == nil && hoveredSessionInfo == nil))
        let defaultBarActive = (store.activeDropZone == .replyDefault && defaultTarget != nil)
        let cardTargeted = (hoveredSessionInfo != nil)

        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(shelfActive ? NotchPalette.skyBlue : .white.opacity(0.48))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("投入刘海暂存架")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(shelfActive ? .white : .white.opacity(0.65))
                    Text("松手挂起，随时拖给微信/浏览器")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .liquidGlassCard(
                cornerRadius: 10,
                fill: shelfActive ? NotchPalette.skyBlue.opacity(0.18) : Color.white.opacity(0.045),
                accent: shelfActive ? NotchPalette.skyBlue : nil,
                accentStrength: shelfActive ? 0.14 : 0.0,
                isHovering: shelfActive
            )
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: DropTargetRectsKey.self, value: [.shelf: geo.frame(in: .named("notchRoot"))])
                }
            )

            if let displayTarget = hoveredSessionInfo ?? defaultTarget.map({ ($0.sessionId, $0.title, $0.vendor, false, false) }) {
                let shownTitle = PrivacyMasker.maskSessionTitle(
                    displayTarget.title,
                    seed: displayTarget.sessionId,
                    isBot: displayTarget.isBot,
                    isBotHome: displayTarget.isBotHome,
                    enabled: demo
                )
                let rightActive = defaultBarActive || cardTargeted
                HStack(spacing: 7) {
                    AgentMascotView(vendor: displayTarget.vendor, state: .idle, size: 16)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(cardTargeted ? "已瞄准下方卡片" : "直贴默认 · 或拖到下方选卡")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(rightActive ? .white : .white.opacity(0.68))
                            .lineLimit(1)
                        Text("喂给「\(truncatedMenuLabel(shownTitle, maxChars: 13))」")
                            .font(.system(size: 8.5))
                            .foregroundStyle(rightActive ? NotchPalette.emerald.opacity(0.92) : .white.opacity(0.48))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .liquidGlassCard(
                    cornerRadius: 10,
                    fill: rightActive ? NotchPalette.emerald.opacity(cardTargeted ? 0.14 : 0.18) : Color.white.opacity(0.045),
                    accent: rightActive ? NotchPalette.emerald : nil,
                    accentStrength: rightActive ? (cardTargeted ? 0.11 : 0.14) : 0.0,
                    isHovering: rightActive
                )
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: DropTargetRectsKey.self, value: [.replyDefault: geo.frame(in: .named("notchRoot"))])
                    }
                )
            }
        }
        .animation(NotchMotion.segmentSlide, value: store.activeDropZone)
    }

    /// 给任意会话卡片附加精准拖拽靶心（坐标仅在拖入时上报，日常零额外布局开销；悬停命中即亮翡翠绿液态框 + 徽章）
    @ViewBuilder
    private func wrapSessionDropTarget<Content: View>(sessionId: String, cornerRadius: CGFloat = 12, @ViewBuilder content: () -> Content) -> some View {
        let isTargeted = store.isDropTargeted && store.activeDropZone == .session(sessionId)
        content()
            .overlay(
                Group {
                    if isTargeted {
                        ZStack(alignment: .topTrailing) {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(NotchPalette.emerald.opacity(0.11))
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(NotchPalette.emerald.opacity(0.88), lineWidth: 1.5)
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text("松手直贴此会话")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(.black.opacity(0.92))
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3)
                            .background(NotchPalette.emerald, in: Capsule())
                            .padding(6)
                        }
                        .allowsHitTesting(false)
                    }
                }
            )
            .background(
                Group {
                    if store.isDropTargeted {
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: DropTargetRectsKey.self,
                                value: [.session(sessionId): geo.frame(in: .named("notchRoot"))]
                            )
                        }
                    }
                }
            )
            .scaleEffect(isTargeted ? 1.01 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isTargeted)
    }

    /// 统一的非遮挡底部反馈条（与暗夜卡片圆角/描边视觉一致，不遮挡内容区，支持长告警手动点 × 关闭）
    @ViewBuilder
    private func toastStatusPill(message: String, isWarning: Bool, compact: Bool) -> some View {
        let displayMessage = PrivacyMasker.maskToast(message, enabled: store.settings.demoPrivacyMode)
        let warnColor = Color(red: 1.0, green: 0.72, blue: 0.28)
        let okColor = Color(red: 0.36, green: 0.94, blue: 0.58)
        let tint = isWarning ? warnColor : okColor
        HStack(spacing: 6) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: compact ? 9.5 : 10))
                .foregroundStyle(tint)
            Text(displayMessage)
                .font(.system(size: compact ? 10 : 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if isWarning && !store.isAccessibilityTrusted {
                Button("去授权") {
                    store.openAccessibilitySettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(warnColor, in: Capsule())
            }
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    store.dismissToast()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, compact ? 5 : 5.5)
        .liquidGlassCard(
            cornerRadius: 10,
            fill: tint.opacity(isWarning ? 0.14 : 0.11),
            accent: tint,
            accentStrength: 0.12
        )
    }

    // MARK: - 会话吸顶筛选条

    private var sessionsStickyFilterBar: some View {
        let allList = orderedSessionsForDisplay(applyFilter: false)
        let pendingCount = allList.filter { store.needsUserReview($0) }.count
        let runningCount = allList.filter { store.isEffectivelyRunning($0) }.count
        let botCount = allList.filter { $0.orcaIsBot }.count
        let confirmableCount = allList.filter { store.isSessionPendingReview($0) && $0.orcaNeedsYouTitle == nil && $0.state != .waitingApproval }.count

        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(SessionListFilter.allCases) { f in
                    let cnt: Int = {
                        switch f {
                        case .all: return allList.count
                        case .pendingReview: return pendingCount
                        case .running: return runningCount
                        case .bots: return botCount
                        }
                    }()
                    let sel = store.sessionFilter == f
                    let hasBellUrgent = (store.hasBlockingAlert || store.orcaNeedsYouCount > 0)
                    // 严格色码统一：待处理仅在存在 🔔 拍板/审批时亮琥珀，纯 💬 待回复时亮翡翠绿；运行中与左耳蓝波统一为天蓝
                    let highlightPendingAmber = (f == .pendingReview && cnt > 0 && hasBellUrgent && !sel)
                    let highlightPendingGreen = (f == .pendingReview && cnt > 0 && !hasBellUrgent && !sel)
                    let highlightRunningBlue = (f == .running && cnt > 0 && !sel)
                    Button {
                        // 仅分段槽绑定滑块弹簧，列表切换即时生效零掉帧
                        store.sessionFilter = f
                    } label: {
                        HStack(spacing: 3) {
                            if highlightPendingAmber {
                                Circle()
                                    .fill(NotchPalette.amber)
                                    .frame(width: 4.5, height: 4.5)
                            } else if highlightPendingGreen {
                                Circle()
                                    .fill(NotchPalette.emerald)
                                    .frame(width: 4.5, height: 4.5)
                            } else if highlightRunningBlue {
                                Circle()
                                    .fill(NotchPalette.skyBlue)
                                    .frame(width: 4.5, height: 4.5)
                            }
                            Text(f.rawValue)
                                .font(.system(size: 9.5, weight: sel ? .semibold : .medium))
                            Text("\(cnt)")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .contentTransition(.numericText(value: Double(cnt)))
                                .animation(NotchMotion.numericRoll, value: cnt)
                                .foregroundStyle(
                                    sel
                                        ? .white.opacity(0.92)
                                        : (highlightPendingAmber
                                            ? NotchPalette.amber
                                            : (highlightPendingGreen
                                                ? NotchPalette.emerald
                                                : (highlightRunningBlue ? NotchPalette.skyBlue : .white.opacity(0.42))))
                                )
                        }
                        .foregroundStyle(
                            sel
                                ? .white
                                : (highlightPendingAmber
                                    ? Color(red: 1.0, green: 0.86, blue: 0.50)
                                    : (highlightPendingGreen ? Color(red: 0.62, green: 0.96, blue: 0.78) : .white.opacity(0.62)))
                        )
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .contentShape(Capsule())
                        .animation(.easeOut(duration: 0.16), value: sel)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .liquidSlidingSegmentItem(id: f)
                }
            }
            .padding(2)
            .liquidSlidingTrack(selection: store.sessionFilter)

            Spacer(minLength: 4)
            if store.sessionFilter == .pendingReview && confirmableCount >= 2 {
                Button {
                    withAnimation(NotchMotion.cardFlow) {
                        store.confirmAllPendingReviews()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("全部确认")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.66))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.34, green: 0.90, blue: 0.58).opacity(0.14), in: Capsule())
                }
                .buttonStyle(NotchSpringButtonStyle())
                .fixedSize()
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .help("将当前全部待确认会话标记为已完成")
            } else if OrcaBridge.isOrcaRunning() {
                HStack(spacing: 4) {
                    OrcaBrandBadgeView(size: 10)
                    Text("Orca")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(NotchPalette.orcaCyan.opacity(0.92))
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(NotchPalette.orcaCyan.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(NotchPalette.orcaCyan.opacity(0.22), lineWidth: 0.5)
                )
                .fixedSize()
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .help("Orca 已连接")
            }
        }
        .animation(.easeOut(duration: 0.18), value: confirmableCount >= 2)
    }

    // MARK: - Tab 1: 会话（悬停展开时始终把「当前焦点会话」置顶高亮，与顶部「已完成」队列同屏呈现）

    private func orderedSessionsForDisplay(applyFilter: Bool = true) -> [AgentSessionItem] {
        var list: [AgentSessionItem] = []
        if let focused = store.focusedSession {
            list.append(focused)
        }
        for s in store.sessions where s.id != store.focusedSession?.id {
            list.append(s)
        }
        guard applyFilter else { return list }
        switch store.sessionFilter {
        case .all: return list
        case .pendingReview:
            return list
                .filter { store.needsUserReview($0) }
                .sorted { lhs, rhs in
                    let lNeeds = (lhs.orcaNeedsYouTitle != nil || lhs.state == .waitingApproval)
                    let rNeeds = (rhs.orcaNeedsYouTitle != nil || rhs.state == .waitingApproval)
                    if lNeeds != rNeeds { return lNeeds }
                    return lhs.lastActivity > rhs.lastActivity
                }
        case .running:
            return list
                .filter { store.isEffectivelyRunning($0) }
                .sorted { $0.lastActivity > $1.lastActivity }
        case .bots:
            return list
                .filter { $0.orcaIsBot }
                .sorted { $0.lastActivity > $1.lastActivity }
        }
    }

    private var orderedSessionsForDisplay: [AgentSessionItem] {
        orderedSessionsForDisplay(applyFilter: true)
    }

    private func makeReplySummaryCard(for newReply: NewReplyBanner, isStandalone: Bool) -> NewReplySummaryCard {
        let draftKey = newReply.sessionItemId
        let attachedImgs = store.imagesForDraft(draftKey)
        let matchedSession = store.sessions.first(where: { $0.id == draftKey })
            ?? (store.focusedSession?.id == draftKey ? store.focusedSession : nil)
        let jumpTarget = matchedSession ?? newReply.makeFallbackJumpSession()
        let isNeedsYou = (matchedSession?.orcaNeedsYouTitle != nil || matchedSession?.state == .waitingApproval)
        let activeQueue = isStandalone ? store.scopedPendingReplies : store.pendingReplies
        let activeIdx = isStandalone ? store.scopedActiveReplyIndex : store.activeReplyIndex
        return NewReplySummaryCard(
            banner: newReply,
            queue: activeQueue,
            activeIndex: activeIdx,
            isStandalone: isStandalone,
            isNeedsYouCard: isNeedsYou,
            needsYouTitle: matchedSession?.orcaNeedsYouTitle,
            isAccessibilityTrusted: store.isAccessibilityTrusted,
            showComposer: store.shouldShowComposer(for: newReply),
            canCollapseComposer: !newReply.needsUserReply && store.draftText(for: draftKey).isEmpty && attachedImgs.isEmpty,
            isJustSent: store.justSentBannerId == newReply.id,
            isSending: store.isDeliveringReply && store.activeDraftSessionKey == draftKey,
            demoPrivacyMode: store.settings.demoPrivacyMode,
            autoFocusTrigger: store.replyFocusTargetSessionKey == draftKey ? store.replyFocusRequestId : nil,
            attachedImages: attachedImgs,
            replyInput: Binding(
                get: { store.draftText(for: draftKey) },
                set: { store.setDraftText($0, for: draftKey) }
            ),
            showFullReply: Binding(
                get: { store.isViewingFullReply },
                set: { next in
                    store.isViewingFullReply = next
                    store.syncStandaloneBannerHeightIfNeeded()
                }
            ),
            onJump: jumpTarget.map { sess in { onSelectSession(sess) } },
            onCollapseCard: isStandalone ? nil : { store.isReplyBannerCollapsed = true },
            onExpandComposer: { store.expandComposerForReplyBanner(newReply) },
            onCollapseComposer: { store.collapseComposerForReplyBanner(newReply) },
            onOpenAccessibilitySettings: { store.openAccessibilitySettings() },
            onSelectIndex: { idx in
                if isStandalone {
                    store.selectScopedReplyIndex(idx)
                } else {
                    store.selectReplyIndex(idx)
                }
            },
            onTypingChanged: { typing in
                store.isTypingReply = typing
                if typing { store.activeDraftSessionKey = draftKey }
            },
            onCopyText: { store.copyReplyText($0) },
            onCopyImage: { store.copyReplyImage(atPath: $0) },
            onOpenImage: { onOpenFile($0) },
            onAttachClipboardImage: {
                store.activeDraftSessionKey = draftKey
                _ = store.attachClipboardImage(for: draftKey)
            },
            onRemoveAttachedImage: { imgId in
                store.removeDraftImage(id: imgId, for: draftKey)
            },
            onSendReply: { text, sendDirectly in
                store.sendDirectReply(
                    vendor: newReply.vendor,
                    cwd: newReply.cwd,
                    text: text,
                    imageAttachments: store.imagesForDraft(draftKey),
                    sendDirectly: sendDirectly,
                    targetTitle: newReply.title,
                    targetSessionId: draftKey,
                    targetRawSessionId: newReply.rawSessionId,
                    dismissBannerId: newReply.id
                )
            },
            onQuickSave: { sendDirectly in
                let prompt = ContextSummaryEngine.handoffPrompt()
                store.deliverPrompt(
                    vendor: newReply.vendor,
                    cwd: newReply.cwd,
                    text: prompt,
                    sendDirectly: sendDirectly,
                    copyToast: "已复制交接摘要指令 ✓",
                    targetTitle: newReply.title,
                    targetSessionId: draftKey,
                    targetRawSessionId: newReply.rawSessionId
                )
            },
            onQuickCompact: { sendDirectly in
                let isOrca = (newReply.orcaSessionId?.isEmpty == false)
                if !isOrca && newReply.vendor == .codex && sendDirectly && DirectReplyExecutor.isCodexDesktopRunning() {
                    store.showToast("Codex 桌面端无 /compact 命令（系统自动压缩），长对话请点「摘要」或展开点「新会话」", isWarning: true, duration: 5.5)
                    return
                }
                let prompt = ContextSummaryEngine.compactPrompt(vendor: newReply.vendor)
                store.deliverPrompt(
                    vendor: newReply.vendor,
                    cwd: newReply.cwd,
                    text: prompt,
                    sendDirectly: sendDirectly,
                    copyToast: "已复制 /compact 压缩指令 ✓",
                    targetTitle: newReply.title,
                    targetSessionId: draftKey,
                    targetRawSessionId: newReply.rawSessionId
                )
            },
            onDismiss: { store.dismissNewReplyBanner(id: newReply.id) },
            onDismissAll: {
                if isStandalone {
                    store.dismissScopedReplyBanners()
                } else {
                    store.dismissAllReplyBanners()
                }
            }
        )
    }

    @ViewBuilder
    private var sessionsContent: some View {
        // 第 1 位（Tier 1 速回台）：仅在「全部」视图顶部提供紧凑 2 行速览直回条（默认收起，点「展开直回」即刻回复）；切入「待处理 / 运行中 / Bots」专页时不叠放，确保计数与列表 1:1 对齐
        let topBannerIds: Set<String> = (store.sessionFilter == .all && store.activeReplyBanner != nil)
            ? Set(store.pendingReplies.map(\.sessionItemId))
            : []

        if store.sessionFilter == .all, let pendingReply = store.activeReplyBanner {
            wrapSessionDropTarget(sessionId: pendingReply.sessionItemId, cornerRadius: 12) {
                if store.isReplyBannerCollapsed {
                    collapsedReplyBannerBar(for: pendingReply)
                } else {
                    makeReplySummaryCard(for: pendingReply, isStandalone: false)
                }
            }
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .move(edge: .top)),
                removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
            ))
        }

        // 第 2 位（Tier 2 纯汇报知会条）：仅在「全部」首页以单行折叠条展示，绝不塞进「待处理 0」专页制造空黑框与歧义
        if store.sessionFilter == .all,
           !store.fyiCompletedSessions.isEmpty {
            fyiCompletedStrip
        }

        let rawList = orderedSessionsForDisplay
        // 「全部」页去重：已在顶部直回队列里的会话（且非运行中、未手动展开详情）不再于下方重复渲染第二张大卡
        let dedupedList: [AgentSessionItem] = store.sessionFilter == .all
            ? rawList.filter { item in
                !topBannerIds.contains(item.id)
                    || store.isEffectivelyRunning(item)
                    || store.expandedSessionId == item.id
            }
            : rawList

        let hasTopOnlyItems = (store.sessionFilter == .all && (store.activeReplyBanner != nil || !store.fyiCompletedSessions.isEmpty))
        if dedupedList.isEmpty && !hasTopOnlyItems {
            let emptyTitle = store.sessionFilter == .all
                ? "暂无活跃 Agent 会话"
                : (store.sessionFilter == .pendingReview ? "全部处理完毕，暂无卡点待办" : "当前筛选「\(store.sessionFilter.rawValue)」下暂无会话")
            let emptySub = store.sessionFilter == .all
                ? "支持 Orca · Claude Code · Codex · Antigravity"
                : "点上方「全部」查看所有 Orca 与本地会话"
            emptyPlaceholder(title: emptyTitle, subtitle: emptySub)
        } else if store.sessionFilter == .all {
            // 「全部」页分级降噪：主视线仅展开「当前焦点 / 运行中 / 待处理 / 需拍板 / 报错 / 告警 / 已展开」；
            // 其余静默会话严格按最近活跃时间倒序排列（最新在最前，绝不被 108h 前旧未读子任务插队！）
            let partitioned: ([AgentSessionItem], [AgentSessionItem]) = {
                let primaryRaw = dedupedList.filter { isPrimarySpotlightSession($0) }
                let quietRaw = dedupedList
                    .filter { !isPrimarySpotlightSession($0) }
                    .sorted { $0.lastActivity > $1.lastActivity }
                if primaryRaw.isEmpty && store.activeReplyBanner == nil && quietRaw.count > 3 {
                    return (Array(quietRaw.prefix(3)), Array(quietRaw.dropFirst(3)))
                } else if primaryRaw.isEmpty && store.activeReplyBanner == nil {
                    return (quietRaw, [])
                } else {
                    return (primaryRaw, quietRaw)
                }
            }()
            let primaryItems = partitioned.0
            let quietItems = partitioned.1

            ForEach(primaryItems) { item in
                sessionCard(for: item)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }

            if !quietItems.isEmpty {
                quietSessionsFoldSection(items: quietItems)
            }
        } else {
            ForEach(dedupedList) { item in
                sessionCard(for: item)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
    }

    private func isPrimarySpotlightSession(_ item: AgentSessionItem) -> Bool {
        if store.focusedSession?.id == item.id { return true }
        if store.expandedSessionId == item.id { return true }
        if store.isEffectivelyRunning(item) || item.state == .waitingApproval { return true }
        if item.orcaNeedsYouTitle != nil { return true }
        if item.lastErrorText != nil && !store.isSessionReviewConfirmed(item) { return true }
        if store.isSessionPendingReview(item) || store.isSessionPinned(item.id) { return true }
        if item.contextPercent >= store.settings.contextWarnPercent { return true }
        return false
    }

    private func sessionCard(for item: AgentSessionItem) -> some View {
        let isCurrent = (store.focusedSession?.id == item.id)
        let isPinned = store.isSessionPinned(item.id)
        let pendingReview = store.isSessionPendingReview(item)
        let effectiveUnread = store.isEffectiveUnread(item)
        let isExplicitBlocking = item.isExplicitBlockingWait || (item.state == .waitingApproval && item.orcaNeedsYouTitle == nil)
        let canConfirmCard = pendingReview && !isExplicitBlocking
        return wrapSessionDropTarget(sessionId: item.id, cornerRadius: 12) {
            SessionRowCard(
                item: item,
                warnThreshold: store.settings.contextWarnPercent,
                criticalThreshold: store.settings.contextCriticalPercent,
                isCurrentFocus: isCurrent,
                isPinned: isPinned,
                isPendingReview: pendingReview,
                isEffectiveUnread: effectiveUnread,
                isDetailExpanded: store.expandedSessionId == item.id,
                forceRunningPreview: store.demoAnimationsActive || store.optimisticRunningSessionIds.contains(item.id),
                isJustSent: store.justSentSessionId == item.id,
                demoPrivacyMode: store.settings.demoPrivacyMode,
                autoFocusTrigger: store.replyFocusTargetSessionKey == item.id ? store.replyFocusRequestId : nil,
                attachedImages: store.imagesForDraft(item.id),
                inlineReply: Binding(
                    get: { store.draftText(for: item.id) },
                    set: { store.setDraftText($0, for: item.id) }
                ),
                onJump: { onSelectSession(item) },
                onTogglePin: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        store.togglePinSession(item)
                    }
                },
                onConfirmReview: canConfirmCard ? {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        store.confirmSessionReview(for: item)
                    }
                } : nil,
                onOpenQuestion: { store.reopenSessionQuestion(item) },
                onToggleDetail: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        store.toggleSessionDetail(item.id)
                    }
                },
                onTypingChanged: { typing in
                    store.isTypingReply = typing
                    if typing { store.activeDraftSessionKey = item.id }
                },
                onAttachClipboardImage: {
                    store.activeDraftSessionKey = item.id
                    _ = store.attachClipboardImage(for: item.id)
                },
                onRemoveAttachedImage: { imgId in
                    store.removeDraftImage(id: imgId, for: item.id)
                },
                onOpenImage: { onOpenFile($0) },
                onHandoff: { sendDirectly in store.performSentinelHandoff(for: item, sendDirectly: sendDirectly) },
                onCompact: { sendDirectly in store.performSentinelCompact(for: item, sendDirectly: sendDirectly) },
                onStartNewSession: { sendDirectly in store.performStartNewSession(for: item, sendDirectly: sendDirectly) },
                onSendReply: { text, sendDirectly in
                    store.sendDirectReply(
                        vendor: item.vendor,
                        cwd: item.cwd,
                        text: text,
                        imageAttachments: store.imagesForDraft(item.id),
                        sendDirectly: sendDirectly,
                        targetTitle: item.title,
                        targetSessionId: item.id,
                        targetRawSessionId: item.rawSessionId
                    )
                },
                onInterruptReply: item.isOrcaSession ? { text in
                    store.sendDirectReply(
                        vendor: item.vendor,
                        cwd: item.cwd,
                        text: text,
                        imageAttachments: store.imagesForDraft(item.id),
                        sendDirectly: true,
                        targetTitle: item.title,
                        targetSessionId: item.id,
                        targetRawSessionId: item.rawSessionId,
                        interruptNow: true
                    )
                } : nil
            )
        }
    }

    private func quietSessionsFoldSection(items: [AgentSessionItem]) -> some View {
        let demo = store.settings.demoPrivacyMode
        let previewNames = items.prefix(2).map { item in
            let title = PrivacyMasker.maskSessionTitle(item.title, seed: item.id, isBot: item.orcaIsBot, isBotHome: item.orcaIsBotHome, enabled: demo)
            return truncatedMenuLabel(title, maxChars: 12)
        }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    store.isQuietSessionsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: store.isQuietSessionsExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 12)
                    Text("其余静默会话 (\(items.count))")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.68))
                        .fixedSize()
                    if !store.isQuietSessionsExpanded && !previewNames.isEmpty {
                        Text(previewNames)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.38))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Text(store.isQuietSessionsExpanded ? "收起" : (store.isDropTargeted ? "悬停展开选卡" : "展开"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(store.isDropTargeted && !store.isQuietSessionsExpanded ? NotchPalette.emerald.opacity(0.85) : .white.opacity(0.52))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .liquidGlassCard(cornerRadius: 10, fill: Color.white.opacity(0.042))
            }
            .buttonStyle(.plain)
            .background(
                Group {
                    if store.isDropTargeted && !store.isQuietSessionsExpanded {
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: DropQuietFoldRectKey.self,
                                value: geo.frame(in: .named("notchRoot"))
                            )
                        }
                    }
                }
            )

            if store.isQuietSessionsExpanded {
                LazyVStack(spacing: 8) {
                    ForEach(items) { item in
                        sessionCard(for: item)
                    }
                }
            }
        }
    }

    private func collapsedReplyBannerBar(for banner: NewReplyBanner) -> some View {
        let demo = store.settings.demoPrivacyMode
        let matched = store.sessions.first(where: { $0.id == banner.sessionItemId })
            ?? (store.focusedSession?.id == banner.sessionItemId ? store.focusedSession : nil)
        let jumpTarget = matched ?? banner.makeFallbackJumpSession()
        let isNeedsYou = (matched?.orcaNeedsYouTitle != nil || matched?.state == .waitingApproval)
        let toneColor = isNeedsYou ? NotchPalette.amber : NotchPalette.emerald
        let queueCount = store.pendingReplies.count
        let shownTitle = PrivacyMasker.maskSessionTitle(
            matched?.orcaNeedsYouTitle ?? banner.title,
            seed: banner.sessionItemId,
            isBot: matched?.orcaIsBot ?? false,
            isBotHome: matched?.orcaIsBotHome ?? false,
            enabled: demo
        )
        let rawPreview = banner.summaryParagraph
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let oneLinePreview = PrivacyMasker.maskSubtitle(rawPreview, seed: banner.sessionItemId, enabled: demo)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AgentMascotView(vendor: banner.vendor, state: isNeedsYou ? .waitingApproval : .completed, size: 15)
                if queueCount >= 2 {
                    Button {
                        let nextIdx = (store.activeReplyIndex + 1) % queueCount
                        store.selectReplyIndex(nextIdx)
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: isNeedsYou ? "bell.badge.fill" : "bubble.left.fill")
                                .font(.system(size: 7.5, weight: .bold))
                            Text("\(isNeedsYou ? "需拍板" : "待回复") \(min(store.activeReplyIndex + 1, queueCount))/\(queueCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 7.5, weight: .bold))
                        }
                        .foregroundStyle(toneColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(toneColor.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("点击切换下一条待处理会话")
                } else {
                    HStack(spacing: 2.5) {
                        Image(systemName: isNeedsYou ? "bell.badge.fill" : "bubble.left.fill")
                            .font(.system(size: 7.5, weight: .bold))
                        Text(isNeedsYou ? "需拍板" : "待回复")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(toneColor)
                    .fixedSize()
                }
                Text(shownTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let badge = banner.orcaBadgeText, !badge.isEmpty {
                    let maskedBadge = PrivacyMasker.maskBadge(badge, seed: banner.sessionItemId, isBot: matched?.orcaIsBot ?? false, isBotWorker: matched?.orcaIsBotWorker ?? false, enabled: demo)
                    Text(NotchCopyNormalizer.compactBadgeDisplay(maskedBadge, maxDisplayChars: 18))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.46, green: 0.88, blue: 0.98))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color(red: 0.28, green: 0.68, blue: 0.96).opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5))
                        .lineLimit(1)
                        .fixedSize()
                        .help(maskedBadge)
                }
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            store.isReplyBannerCollapsed = false
                        }
                    } label: {
                        HStack(spacing: 2.5) {
                            Text(isNeedsYou ? "展开拍板" : "展开直回")
                                .font(.system(size: 9, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7.5, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(toneColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()

                    if let jumpTarget {
                        Button {
                            onSelectSession(jumpTarget)
                        } label: {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color(red: 0.45, green: 0.88, blue: 1.0))
                                .frame(width: 20, height: 20)
                                .background(Color(red: 0.28, green: 0.72, blue: 0.96).opacity(0.18), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("一键跳转到该会话")
                    }

                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            store.dismissNewReplyBanner(id: banner.id)
                        }
                    } label: {
                        Image(systemName: isNeedsYou ? "bell.slash" : "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(isNeedsYou ? NotchPalette.amber : Color(red: 0.42, green: 0.94, blue: 0.66))
                            .frame(width: 20, height: 20)
                            .background(
                                (isNeedsYou ? NotchPalette.amber : Color(red: 0.34, green: 0.90, blue: 0.58)).opacity(0.16),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .help(isNeedsYou ? "从灵动岛暂缓提醒（不改 Orca 状态，有新进展自动复现）" : "确认完成，移出待回复")
                }
                .fixedSize()
            }

            if !oneLinePreview.isEmpty {
                Text(oneLinePreview)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 21)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.isReplyBannerCollapsed = false
                    }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .liquidGlassCard(
            cornerRadius: 11,
            fill: isNeedsYou
                ? Color(red: 0.85, green: 0.55, blue: 0.16).opacity(0.12)
                : Color(red: 0.20, green: 0.72, blue: 0.54).opacity(0.11),
            accent: toneColor,
            accentStrength: 0.12,
            isBreathing: true
        )
    }

    private var fyiCompletedStrip: some View {
        let demo = store.settings.demoPrivacyMode
        let items = store.fyiCompletedSessions
        let namesPreview = items.prefix(2).map { item in
            let title = PrivacyMasker.maskSessionTitle(item.title, seed: item.id, isBot: item.orcaIsBot, isBotHome: item.orcaIsBotHome, enabled: demo)
            return truncatedMenuLabel(title, maxChars: 12)
        }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(red: 0.38, green: 0.88, blue: 0.68).opacity(0.85))
                Text("\(items.count) 条纯汇报已完成")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize()
                Text(namesPreview)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            store.isFyiStripExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(store.isFyiStripExpanded ? "收起" : "瞄一眼")
                                .font(.system(size: 9, weight: .medium))
                            Image(systemName: store.isFyiStripExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7.5, weight: .bold))
                        }
                        .foregroundStyle(.white.opacity(0.76))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()

                    Button("一键清") {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                            store.dismissAllFyiSessions()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize()
                }
                .fixedSize()
            }

            if store.isFyiStripExpanded {
                VStack(spacing: 4) {
                    ForEach(items) { item in
                        HStack(spacing: 6) {
                            AgentMascotView(vendor: item.vendor, state: .completed, size: 13)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(PrivacyMasker.maskSessionTitle(item.title, seed: item.id, isBot: item.orcaIsBot, isBotHome: item.orcaIsBotHome, enabled: demo))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(1)
                                if let summary = item.conciseSummaryLine ?? item.lastSummaryParagraph, !summary.isEmpty {
                                    Text(PrivacyMasker.maskSubtitle(summary, seed: item.id, enabled: demo))
                                        .font(.system(size: 9))
                                        .foregroundStyle(.white.opacity(0.52))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            Spacer(minLength: 4)
                            HStack(spacing: 4) {
                                Button {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                                        store.togglePinSession(item)
                                    }
                                } label: {
                                    Image(systemName: "pin")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.32))
                                        .frame(width: 20, height: 20)
                                        .background(Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.14), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("钉入「待处理」，不会自动消失")

                                Button {
                                    onSelectSession(item)
                                } label: {
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(Color(red: 0.45, green: 0.88, blue: 1.0))
                                        .frame(width: 20, height: 20)
                                        .background(Color(red: 0.28, green: 0.72, blue: 0.96).opacity(0.16), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("跳转到该会话")

                                Button {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                                        store.dismissFyiSession(item)
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .frame(width: 18, height: 18)
                                        .background(Color.white.opacity(0.08), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("清除此条知会")
                            }
                            .fixedSize()
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .liquidGlassCard(
            cornerRadius: 10,
            fill: Color.white.opacity(0.048),
            accent: Color(red: 0.36, green: 0.86, blue: 0.68),
            accentStrength: 0.05
        )
    }

    // MARK: - Tab 2: 顶部三端能量环仪表盘 + 细节进度条倒计时 + 近 30 天 Token 消耗榜

    @ViewBuilder
    private var quotasContent: some View {
        let groupedByVendor: [(vendor: AgentVendor, items: [VendorQuotaItem])] = {
            let order: [AgentVendor] = [.claude, .antigravity, .codex]
            return order.compactMap { v in
                let matched = store.quotas.filter { $0.vendor == v }
                if v == .antigravity {
                    // Antigravity 始终保留分组卡片，内嵌「同步」按钮
                    return (v, matched)
                }
                return matched.isEmpty ? nil : (v, matched)
            }
        }()

        // 顶部一行 3 个紧凑苹果表盘风「能量环卡片」（Claude / Antigravity / Codex 一眼扫清剩余量，低余量红环轻呼吸预警）
        QuotaEnergyRingDeck(
            quotas: store.quotas,
            syncingClaude: store.isSyncingClaudeQuota,
            syncingAgy: store.isSyncingAntigravityQuota,
            syncingCodex: store.isSyncingCodexQuota,
            onSyncVendor: { vendor in
                switch vendor {
                case .claude: store.syncClaudeQuotaNow()
                case .antigravity: store.syncAntigravityQuotaNow()
                case .codex: store.syncCodexQuotaNow()
                }
            }
        )

        if groupedByVendor.isEmpty {
            emptyPlaceholder(title: "暂无可读取的套餐额度快照", subtitle: "点击右上角刷新按钮拉取三端额度")
        } else {
            ForEach(groupedByVendor, id: \.vendor) { group in
                let syncing: Bool = {
                    switch group.vendor {
                    case .claude: return store.isSyncingClaudeQuota
                    case .antigravity: return store.isSyncingAntigravityQuota
                    case .codex: return store.isSyncingCodexQuota
                    }
                }()
                let syncAction: () -> Void = {
                    switch group.vendor {
                    case .claude: store.syncClaudeQuotaNow()
                    case .antigravity: store.syncAntigravityQuotaNow()
                    case .codex: store.syncCodexQuotaNow()
                    }
                }
                VendorQuotaGroupCard(
                    vendor: group.vendor,
                    items: group.items,
                    isSyncing: syncing,
                    demoPrivacyMode: store.settings.demoPrivacyMode,
                    onSync: syncAction
                )
            }
        }

        // 近 30 天各平台 Token 消耗榜（支持「净消耗」与「含缓存」一键切换）
        MonthlyUsageSectionView(items: store.monthlyUsage)
    }

    // MARK: - Tab 3: 刘海文件暂存架（支持拖入 & 拖出到企业微信/微信/浏览器）

    @ViewBuilder
    private var shelfContent: some View {
        // 拖放提示区
        HStack(spacing: 8) {
            Image(systemName: store.isDropTargeted ? "arrow.down.circle.fill" : "tray.and.arrow.down")
                .font(.system(size: 13))
                .foregroundStyle(store.isDropTargeted ? Color(red: 0.45, green: 0.80, blue: 1.0) : .white.opacity(0.6))
            VStack(alignment: .leading, spacing: 2) {
                Text(store.isDropTargeted ? "松手即可放入刘海暂存架" : "把任意文件/截图直接拖到刘海")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                Text("切到 Orca、企业微信、微信或浏览器后，直接把下方条目拖出去即可发送")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer()
            if !store.shelf.items.isEmpty {
                if confirmClearShelfArmed {
                    Button("确认清空") {
                        confirmClearShelfArmed = false
                        store.shelf.clearAll()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.92, green: 0.30, blue: 0.30), in: Capsule())
                } else {
                    Button("清空") {
                        confirmClearShelfArmed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            confirmClearShelfArmed = false
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.52))
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(store.isDropTargeted ? Color(red: 0.35, green: 0.65, blue: 1.0).opacity(0.18) : Color.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            store.isDropTargeted ? Color(red: 0.45, green: 0.80, blue: 1.0) : Color.white.opacity(0.12),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                )
        )

        if store.shelf.items.isEmpty {
            Text("暂无暂存文件 — 把截图或文件拖到顶部刘海即可挂起")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            ForEach(store.shelf.items) { file in
                ShelfItemRow(
                    item: file,
                    demoPrivacyMode: store.settings.demoPrivacyMode,
                    onCopy: {
                        store.shelf.copyFileToPasteboard(file)
                        store.showToast("已复制文件，可直接 ⌘V 粘贴")
                    },
                    onReveal: { store.shelf.revealInFinder(file) },
                    onRemove: { store.shelf.remove(file) }
                )
            }
        }

        // 下半区：零功耗剪贴板最近 8 条文字记录（自动跳过密码管理器敏感内容）
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(red: 0.45, green: 0.80, blue: 1.0))
                Text("最近剪贴板（点按回贴）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.68))
                Spacer()
                if !store.clipboard.entries.isEmpty {
                    if confirmClearClipboardArmed {
                        Button("确认清空") {
                            confirmClearClipboardArmed = false
                            store.clipboard.clearAll()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.92, green: 0.30, blue: 0.30), in: Capsule())
                    } else {
                        Button("清空") {
                            confirmClearClipboardArmed = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                                confirmClearClipboardArmed = false
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.52))
                    }
                }
            }
            .padding(.top, 6)

            if store.clipboard.entries.isEmpty {
                Text("复制任意文字、报错日志或链接后自动记录在此（最多保留 8 条）")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.38))
                    .padding(.vertical, 8)
            } else {
                ForEach(store.clipboard.entries) { entry in
                    ClipboardEntryRow(
                        entry: entry,
                        demoPrivacyMode: store.settings.demoPrivacyMode,
                        onCopyBack: {
                            store.clipboard.copyBack(entry)
                            store.showToast("已回写剪贴板，可直接 ⌘V")
                        },
                        onRemove: { store.clipboard.remove(entry) }
                    )
                }
            }
        }
    }

    private func emptyPlaceholder(title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.38))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

// MARK: - 内置轻量设置面板

private struct InlineSettingsView: View {
    private static let checkedAtFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    @Bindable var settings: AppSettings
    let updateChecker: UpdateChecker
    let isAccessibilityTrusted: Bool
    let isOrcaRunning: Bool
    let orcaSessionCount: Int
    let orcaBotCount: Int
    let onCloseSettings: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onRelaunchApp: () -> Void
    let onRefreshTrust: () -> Void
    let onThresholdsChanged: () -> Void
    let onHotKeyPresetChanged: () -> Void
    let onPreviewWhisper: () -> Void
    let onTestPush: () -> Void
    let onCheckUpdates: () -> Void
    let onOpenUpdateDownload: () -> Void
    let onCopyUpdateCommand: () -> Void
    let onSkipUpdate: () -> Void
    let onJumpToUpdates: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onCloseSettings) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("返回")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)

                Text("松果灵动岛 (PineNotch) 偏好设置")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onJumpToUpdates) {
                    if let release = updateChecker.availableRelease {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(NotchPalette.emerald)
                                .frame(width: 5.5, height: 5.5)
                            Text("新版本 \(release.displayTag)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(NotchPalette.emerald)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 2.5)
                        .background(NotchPalette.emerald.opacity(0.16), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(NotchPalette.emerald.opacity(0.36), lineWidth: 0.6)
                        )
                    } else {
                        Text(updateChecker.currentVersionDisplay)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                }
                .buttonStyle(NotchSpringButtonStyle())
                .help("跳至版本与更新")
            }

            // Orca 主力通道实时诊断卡
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isOrcaRunning ? Color(red: 0.28, green: 0.88, blue: 1.0) : Color.white.opacity(0.35))
                        .frame(width: 7, height: 7)
                    Text("Orca 连接状态")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(isOrcaRunning ? "已联机 · \(orcaSessionCount) 会话 / \(orcaBotCount) Bot" : "未运行")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOrcaRunning ? Color(red: 0.45, green: 0.88, blue: 1.0) : .white.opacity(0.5))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (isOrcaRunning ? Color(red: 0.28, green: 0.78, blue: 1.0) : Color.white).opacity(0.14),
                            in: Capsule()
                        )
                }
                Text("Orca 会话在后台直接发送（可排队、可中途插话），自动跟随你正在看的标签页，不占剪贴板也不抢窗口。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.56))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(Color(red: 0.24, green: 0.68, blue: 0.96).opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(red: 0.36, green: 0.80, blue: 1.0).opacity(0.28), lineWidth: 0.7)
            )

            // 辅助功能权限状态卡（精准切 Orca 多 Tab + 非 Orca 独立桌面端直发所需）
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: isAccessibilityTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(isAccessibilityTrusted ? Color(red: 0.36, green: 0.94, blue: 0.58) : Color(red: 1.0, green: 0.72, blue: 0.28))
                    Text("辅助功能权限（切换标签页 / 给独立客户端发送）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if isAccessibilityTrusted {
                        Text("已授权 ✓")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color(red: 0.36, green: 0.94, blue: 0.58))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color(red: 0.36, green: 0.94, blue: 0.58).opacity(0.16), in: Capsule())
                    } else {
                        Button("重启生效") {
                            onRelaunchApp()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.14), in: Capsule())

                        Button("打开系统设置") {
                            onOpenAccessibilitySettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color(red: 1.0, green: 0.72, blue: 0.28), in: Capsule())
                    }
                }
                Text(
                    isAccessibilityTrusted
                        ? "已就绪：点灵动岛卡片可直接跳到 Orca 里对应的对话标签页或助手；独立的 Claude / Antigravity / ChatGPT 客户端也能自动提交。"
                        : "给 Orca 发消息不切窗口，不需要这个权限；开启后可以「点卡片直达 Orca 对应标签页」，并给独立客户端自动发送。"
                )
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(isAccessibilityTrusted ? 0.55 : 0.78))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(
                (isAccessibilityTrusted ? Color.white.opacity(0.06) : Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.13)),
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isAccessibilityTrusted ? Color.clear : Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.45), lineWidth: 0.9)
            )
            .onAppear { onRefreshTrust() }

            settingToggleRow("演示 / 隐私脱敏模式（录屏零穿帮）", subtitle: "展示层自动替换真实项目名、邮箱、路径与摘要，所有交互与动效 100% 真实运行", isOn: $settings.demoPrivacyMode)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("事件触发「刘海横向轻通知」")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    Text("后台跑完或等你拍板时先原地横向拉长 2 秒轻提示再缩回，不遮挡顶栏")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.48))
                }
                Spacer(minLength: 4)
                Button("试看") {
                    onPreviewWhisper()
                }
                .buttonStyle(NotchSpringButtonStyle())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(NotchPalette.emerald)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(NotchPalette.emerald.opacity(0.14), in: Capsule())

                Toggle("", isOn: $settings.whisperNotificationsEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            pinePetSettingsGroup
                .id("settings-pinepet")

            VStack(alignment: .leading, spacing: 5) {
                Text("全局快捷键快捷呼出（秒开并聚焦输入框 · Esc 收回）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                HStack(spacing: 5) {
                    ForEach(GlobalHotKeyManager.Preset.allCases) { preset in
                        let sel = settings.globalHotKeyPreset == preset.rawValue
                        Button(preset.displayLabel) {
                            settings.globalHotKeyPreset = preset.rawValue
                            onHotKeyPresetChanged()
                        }
                        .buttonStyle(NotchSpringButtonStyle())
                        .font(.system(size: 9.5, weight: sel ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(sel ? .black : .white.opacity(0.78))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(sel ? NotchPalette.skyBlue : Color.white.opacity(0.10), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            settingToggleRow("显示 Orca 助手（含需拍板）与跨天未读", subtitle: "保留全部未读对话与助手会话（不按 12 小时截断）", isOn: $settings.orcaShowBotsAndUnread)
            settingToggleRow("「待处理」仅锁真卡点且需手动确认", subtitle: "只锁住需拍板、问你问题或手动钉住的对话；看完标签页不会丢，后台子任务自动静音", isOn: $settings.requireManualReviewConfirm)
            settingToggleRow("开机登录自动启动", subtitle: "开机后静默常驻顶部刘海，不占底部程序坞图标", isOn: $settings.launchAtLogin)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("多屏显示位置")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("外接 5K 屏主力办公可切为「跟随主屏」（切换后点重启生效）")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.45))
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach([("notch", "刘海屏"), ("main", "跟随主屏")], id: \.0) { mode, label in
                        let sel = settings.displayScreenMode == mode
                        Button(label) {
                            settings.displayScreenMode = mode
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: sel ? .semibold : .regular))
                        .foregroundStyle(sel ? .black : .white.opacity(0.75))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(sel ? Color.white.opacity(0.92) : Color.white.opacity(0.08), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            settingToggleRow("上下文水位预警弹窗", subtitle: "对话快满（黄/红档）时自动轻弹提醒；正常低水位不弹大条挡视线", isOn: $settings.contextCompanionPopupEnabled)
            settingToggleRow("切会话低水位也弹伴随卡", subtitle: "关闭时仅快满才弹（推荐）；开启后每次切普通对话也会弹出顶条", isOn: $settings.contextPopupOnHealthySwitch)
            settingToggleRow("发送后自动切回原应用（仅旧独立客户端）", subtitle: "Orca 默认不切窗口，无需切回；仅作用于独立 Claude / Antigravity / ChatGPT", isOn: $settings.returnToPreviousAppAfterSend)
            settingToggleRow("优先后台发送（仅旧独立客户端 / 终端）", subtitle: "Orca 默认不切窗；仅作用于独立终端或命令行版 Codex", isOn: $settings.preferSilentBackgroundSend)
            settingToggleRow("全屏看视频 / PPT 时自动隐藏", subtitle: "切出全屏后自动恢复", isOn: $settings.hideInFullscreen)
            settingToggleRow("任务完成 / 审批提示音", subtitle: "清脆系统音效，静音时仅视觉提示", isOn: $settings.soundEnabled)

            // 离桌手机推送配置（飞书 / Bark / Telegram）
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("离桌手机推送（锁屏或空闲自动推）")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    if settings.pushChannel != .off {
                        Button("发送测试") {
                            onTestPush()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 1.0))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(red: 0.42, green: 0.72, blue: 1.0).opacity(0.18), in: Capsule())
                    }
                }

                HStack(spacing: 5) {
                    ForEach(PushChannelType.allCases) { ch in
                        let selected = settings.pushChannel == ch
                        Button(ch.rawValue) {
                            settings.pushChannel = ch
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .black : .white.opacity(0.78))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(selected ? Color(red: 0.36, green: 0.94, blue: 0.58) : Color.white.opacity(0.10), in: Capsule())
                    }
                }

                if settings.pushChannel != .off {
                    let placeholder: String = {
                        switch settings.pushChannel {
                        case .feishu: return "粘贴飞书群机器人 Webhook URL…"
                        case .bark: return "粘贴 Bark 推送地址 (https://api.day.app/你的Key)…"
                        case .telegram: return "粘贴 Telegram Bot Token…"
                        case .off: return ""
                        }
                    }()
                    SecureField(placeholder, text: $settings.pushEndpoint)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))

                    if settings.pushChannel == .telegram {
                        SecureField("输入 Telegram Chat ID…", text: $settings.pushTelegramChatId)
                            .textFieldStyle(.plain)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    }

                    Text(CredentialBackend.resolved == .keychain
                         ? "地址与密钥只保存在本机钥匙串"
                         : "地址与密钥只保存在本机 ~/.pinenotch/credentials.json（仅你本人可读写）")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.5))

                    settingToggleRow("推送附带任务详情", subtitle: "默认只推「任务完成 / 等待审批 / 等待回答」；开启后任务标题、命令与题目会发到你配置的第三方推送服务（录屏脱敏时始终不带）", isOn: $settings.pushIncludeDetails)

                    HStack(spacing: 5) {
                        Text("离桌判定空闲：")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.55))
                        awayPill("60秒", sec: 60)
                        awayPill("90秒", sec: 90)
                        awayPill("3分钟", sec: 180)
                    }
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 5) {
                Text("悬停展开响应速度")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                HStack(spacing: 6) {
                    speedPill("极快 0.08s", value: 0.08)
                    speedPill("推荐 0.11s", value: 0.11)
                    speedPill("稳重 0.22s", value: 0.22)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 5) {
                Text("上下文水位预警阈值（提示 / 临界）")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                HStack(spacing: 6) {
                    thresholdPill("保守 60/75%", warn: 60, crit: 75)
                    thresholdPill("标准 65/82%", warn: 65, crit: 82)
                    thresholdPill("宽松 70/88%", warn: 70, crit: 88)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            updateSettingsGroup
                .id("settings-updates")

            HStack {
                Text("悬停顶部刘海展开 · 点击外部或按 Esc 收起")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
            }
            .padding(.top, 2)
        }
        .onAppear {
            settings.syncLaunchAtLoginStatus()
        }
    }

    // MARK: 版本与更新（GitHub Releases）

    private var updateSettingsGroup: some View {
        let hasUpdate = updateChecker.hasUnacknowledgedUpdate
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("版本与更新")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                Text("当前版本 \(updateChecker.currentVersionDisplay)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.09), in: Capsule())
                Spacer(minLength: 4)
                Button {
                    onCheckUpdates()
                } label: {
                    HStack(spacing: 4) {
                        if updateChecker.isChecking {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.72)
                        }
                        Text(updateChecker.isChecking ? "正在检查…" : "检查更新")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(updateChecker.isChecking ? .white.opacity(0.6) : NotchPalette.skyBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(NotchPalette.skyBlue.opacity(updateChecker.isChecking ? 0.10 : 0.16), in: Capsule())
                }
                .buttonStyle(NotchSpringButtonStyle())
                .disabled(updateChecker.isChecking)
            }

            updateStatusContent

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动检查更新")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("启动后静默检查 GitHub Releases，24 小时冷却不打扰，绝不静默覆盖")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Toggle("", isOn: $settings.autoCheckUpdates)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(
            (hasUpdate ? NotchPalette.emerald.opacity(0.09) : Color.white.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(hasUpdate ? NotchPalette.emerald.opacity(0.36) : Color.clear, lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private var updateStatusContent: some View {
        switch updateChecker.status {
        case .available(let release):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(NotchPalette.emerald)
                        .frame(width: 6.5, height: 6.5)
                    Text("发现新版本 \(release.displayTag)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NotchPalette.emerald)
                    if let name = release.name, !name.isEmpty, name != release.tagName, name != release.displayTag {
                        Text(name)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                if let summary = release.notesSummary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button(action: onOpenUpdateDownload) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 9, weight: .bold))
                            Text("前往下载")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(NotchPalette.emerald, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(NotchSpringButtonStyle())

                    Button(action: onCopyUpdateCommand) {
                        HStack(spacing: 3.5) {
                            Image(systemName: updateChecker.copiedInstallCommand ? "checkmark" : "terminal")
                                .font(.system(size: 9, weight: .semibold))
                            Text(updateChecker.copiedInstallCommand ? "已复制命令 ✓" : "复制一键升级命令")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(updateChecker.copiedInstallCommand ? NotchPalette.emerald : .white.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            (updateChecker.copiedInstallCommand ? NotchPalette.emerald.opacity(0.18) : Color.white.opacity(0.12)),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(NotchSpringButtonStyle())

                    Button(action: onSkipUpdate) {
                        Text("忽略此版本")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.07), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(NotchSpringButtonStyle())

                    Spacer(minLength: 0)
                }
            }

        case .checking:
            Text("正在连接 GitHub Releases 检查最新版本…")
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.62))

        case .upToDate(let checkedAt):
            let timeSuffix: String = {
                guard let checkedAt else { return "" }
                if abs(checkedAt.timeIntervalSinceNow) < 90 {
                    return " · 刚刚检查"
                }
                return " · 上次检查 \(Self.checkedAtFormatter.string(from: checkedAt))"
            }()
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(NotchPalette.emerald.opacity(0.85))
                Text("已是最新版本\(timeSuffix)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.64))
            }

        case .skipped(let release):
            Text("已忽略 \(release.displayTag)（出现更新版本或手动点「检查更新」时会再次展示）")
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.56))
                .fixedSize(horizontal: false, vertical: true)

        case .failed(let message):
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(NotchPalette.amber)
                Text(message)
                    .font(.system(size: 9.5))
                    .foregroundStyle(NotchPalette.amber.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .idle:
            Text(
                settings.autoCheckUpdates
                    ? "已开启自动检查，也可随时点击右上角手动检查最新版本"
                    : "已关闭自动检查，可随时点击右上角手动检查最新版本"
            )
            .font(.system(size: 9.5))
            .foregroundStyle(.white.opacity(0.52))
        }
    }

    private func awayPill(_ label: String, sec: Int) -> some View {
        let selected = settings.pushAwayIdleSeconds == sec
        return Button(label) {
            settings.pushAwayIdleSeconds = sec
        }
        .buttonStyle(.plain)
        .font(.system(size: 9.5, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? .black : .white.opacity(0.78))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(selected ? Color(red: 0.45, green: 0.80, blue: 1.0) : Color.white.opacity(0.10), in: Capsule())
    }

    // MARK: 松鼠挂件（PinePet）设置组

    private var pinePetSettingsGroup: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("松鼠挂件 (PinePet)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    Text("倒挂在刘海下的像素松鼠：有事等你拍板会拍橙铃，任务完成会摘果庆功")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Toggle("", isOn: $settings.petEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            if settings.petEnabled {
                pinePetOptionRow(
                    title: "尺寸",
                    options: [("compact", "1:1 紧凑（默认，零挡标签）"), ("large", "1.5× 清晰（录屏出片）")],
                    selection: settings.petScale
                ) { settings.petScale = $0 }

                pinePetOptionRow(
                    title: "鼠标互动",
                    options: [("full", "完整互动（可拽松果、戳松鼠，空白处不挡点击）"), ("passthrough", "只看不点（鼠标直接点到下面）")],
                    selection: settings.petInteraction
                ) { settings.petInteraction = $0 }

                HStack(spacing: 5) {
                    Text("试看")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.55))
                    ForEach([(PinePetDemo.tug, "拔河"), (.slip, "脚滑"), (.hide, "缩树洞"), (.decide, "拍橙铃"), (.done, "摘果庆功")], id: \.0) { demo, label in
                        Button(label) {
                            PinePetBridge.shared.requestDemo(demo)
                        }
                        .buttonStyle(NotchSpringButtonStyle())
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func pinePetOptionRow(title: String, options: [(String, String)], selection: String, onSelect: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.55))
            HStack(spacing: 4) {
                ForEach(options, id: \.0) { value, label in
                    let sel = selection == value
                    Button(label) {
                        onSelect(value)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: sel ? .semibold : .regular))
                    .foregroundStyle(sel ? .black : .white.opacity(0.78))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(sel ? Color.white.opacity(0.92) : Color.white.opacity(0.08), in: Capsule())
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func settingToggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.48))
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func speedPill(_ label: String, value: Double) -> some View {
        let selected = abs(settings.hoverDelaySeconds - value) < 0.02
        return Button(label) {
            settings.hoverDelaySeconds = value
        }
        .buttonStyle(.plain)
        .font(.system(size: 10, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? .black : .white.opacity(0.8))
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(selected ? Color(red: 0.45, green: 0.80, blue: 1.0) : Color.white.opacity(0.10), in: Capsule())
    }

    private func thresholdPill(_ label: String, warn: Int, crit: Int) -> some View {
        let selected = (settings.contextWarnPercent == warn && settings.contextCriticalPercent == crit)
        return Button(label) {
            settings.contextWarnPercent = warn
            settings.contextCriticalPercent = crit
            onThresholdsChanged()
        }
        .buttonStyle(.plain)
        .font(.system(size: 10, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? .black : .white.opacity(0.8))
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(selected ? Color(red: 0.36, green: 0.94, blue: 0.58) : Color.white.opacity(0.10), in: Capsule())
    }
}

// MARK: - 暂存架条目（原生支持直接拖出到任意 App）

private struct ShelfItemRow: View {
    let item: ShelfFileItem
    var demoPrivacyMode: Bool = false
    let onCopy: () -> Void
    let onReveal: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(PrivacyMasker.maskFileName(item.name, enabled: demoPrivacyMode))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                Text(item.sizeText.isEmpty ? "可直接拖出到聊天窗口" : "\(item.sizeText) · 可直接拖出发送")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.45))
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                HeaderIconButton(icon: "doc.on.doc", tooltip: "复制文件 (⌘V 粘贴)", action: onCopy)
                HeaderIconButton(icon: "folder", tooltip: "在 Finder 中显示", action: onReveal)
                HeaderIconButton(icon: "xmark", tint: Color(red: 1.0, green: 0.5, blue: 0.5), tooltip: "移出暂存架", action: onRemove)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .liquidGlassCard(
            cornerRadius: 10,
            fill: hovering ? NotchPalette.cardHoverBg : NotchPalette.cardBg,
            isHovering: hovering
        )
        .onHover { hovering = $0 }
        // 支持把暂存架里的文件直接拖到微信/企业微信/浏览器/编辑器！
        .draggable(item.url)
    }
}

private struct ClipboardEntryRow: View {
    let entry: ClipboardEntry
    var demoPrivacyMode: Bool = false
    let onCopyBack: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onCopyBack) {
                HStack(spacing: 6) {
                    Text(PrivacyMasker.maskClipboardPreview(entry.preview, id: entry.id, enabled: demoPrivacyMode))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                }
            }
            .buttonStyle(.plain)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(hovering ? 0.65 : 0.25))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .liquidGlassCard(
            cornerRadius: 8,
            fill: hovering ? NotchPalette.cardHoverBg : Color.white.opacity(0.045),
            isHovering: hovering
        )
        .onHover { hovering = $0 }
    }
}

// MARK: - 基础组件

private struct TabPillButton: View {
    let title: String
    let selected: Bool
    var badgeCount: Int = 0
    var badgeDot: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2.5) {
                Text(title)
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .white : .white.opacity(0.56))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if badgeDot {
                    Circle()
                        .fill(NotchPalette.amber)
                        .frame(width: 4.5, height: 4.5)
                } else if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(NotchPalette.skyBlue)
                        .contentTransition(.numericText(value: Double(badgeCount)))
                        .animation(NotchMotion.numericRoll, value: badgeCount)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3.5)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct HeaderIconButton: View {
    let icon: String
    var tint: Color = .white.opacity(0.8)
    let tooltip: String
    var isSpinning: Bool = false
    var quiet: Bool = false
    var isActive: Bool = false
    var badgeDot: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let iconOpacity: Double = {
            if hovering || isActive || isSpinning { return 1.0 }
            return quiet ? 0.42 : 0.80
        }()
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle((hovering && !isActive) ? .white : tint.opacity(iconOpacity))
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
                .animation(isSpinning ? .linear(duration: 0.75).repeatForever(autoreverses: false) : .default, value: isSpinning)
                .frame(width: 22, height: 22)
                .background {
                    if hovering || isActive {
                        Circle()
                            .fill(Color.white.opacity(hovering ? 0.14 : 0.09))
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.22), Color.white.opacity(0.03)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ),
                                        lineWidth: 0.5
                                    )
                            )
                    } else if !quiet {
                        Circle()
                            .fill(Color.white.opacity(0.07))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if badgeDot {
                        Circle()
                            .fill(NotchPalette.emerald)
                            .frame(width: 5.5, height: 5.5)
                            .overlay(Circle().stroke(Color.black, lineWidth: 1))
                            .offset(x: -2, y: 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(NotchSpringButtonStyle(pressedScale: 0.92))
        .animation(NotchMotion.hoverFade, value: hovering)
        .help(tooltip)
        .onHover { hovering = $0 }
    }
}

private struct ApprovalBannerCard: View {
    let request: PendingApprovalRequest
    let queueCount: Int
    var isStandalone: Bool = false
    var privacyMasked: Bool = false
    let onAllowOnce: () -> Void
    let onAllowAlways: () -> Void
    let onDeny: () -> Void

    var body: some View {
        if PrivacyMasker.allowsInlineApproval(privacyEnabled: privacyMasked) {
            fullBody
        } else {
            maskedBody
        }
    }

    /// 录屏脱敏：隐藏全部参数，拦截盲批，只保留安全的「拒绝」
    private var maskedBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !isStandalone {
                HStack(spacing: 6) {
                    AgentMascotView(vendor: request.vendor, state: .waitingApproval, size: 18)
                    Text("\(request.vendor.rawValue) 请求批准")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if queueCount > 1 {
                        Text("1/\(queueCount)")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.30))
                    }
                }
            }
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.30))
                VStack(alignment: .leading, spacing: 3) {
                    Text(PrivacyMasker.blindApprovalBlockedNotice)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("关闭录屏脱敏后可在这里批准")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isStandalone ? Color.white.opacity(0.06) : Color.black.opacity(0.45))
            )
            Button(action: onDeny) {
                Text("拒绝")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.50, blue: 0.50))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(Color(red: 1.0, green: 0.35, blue: 0.35).opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
        }
        .padding(isStandalone ? 0 : 10)
        .background(
            Group {
                if !isStandalone {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 1.0, green: 0.65, blue: 0.20).opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(red: 1.0, green: 0.68, blue: 0.24).opacity(0.45), lineWidth: 1)
                        )
                }
            }
        )
    }

    private var fullBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !isStandalone {
                HStack(spacing: 6) {
                    AgentMascotView(vendor: request.vendor, state: .waitingApproval, size: 18)
                    Text("\(request.vendor.rawValue) 请求批准：\(request.toolName)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if queueCount > 1 {
                        Text("1/\(queueCount)")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.30))
                    }
                }
            }

            Text(request.commandOrInput)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.90))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isStandalone ? Color.white.opacity(0.06) : Color.black.opacity(0.45))
                )

            HStack(spacing: 7) {
                Button(action: onAllowOnce) {
                    Text("批准放行")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5.5)
                        .background(Color(red: 0.36, green: 0.94, blue: 0.58), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                Button(action: onAllowAlways) {
                    Text("始终允许")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.48, green: 0.84, blue: 1.0))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(Color(red: 0.42, green: 0.72, blue: 1.0).opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                Button(action: onDeny) {
                    Text("拒绝")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.50, blue: 0.50))
                        .frame(width: 58)
                        .padding(.vertical, 5.5)
                        .background(Color(red: 1.0, green: 0.35, blue: 0.35).opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(isStandalone ? 0 : 10)
        .background(
            Group {
                if !isStandalone {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 1.0, green: 0.65, blue: 0.20).opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(red: 1.0, green: 0.68, blue: 0.24).opacity(0.45), lineWidth: 1)
                        )
                }
            }
        )
    }
}

private struct QuestionBodyHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct QuestionBannerCard: View {
    let request: PendingQuestionRequest
    var isStandalone: Bool = false
    var onTypingChanged: (Bool) -> Void = { _ in }
    var privacyMasked: Bool = false
    let onAnswer: ([String: String]) -> Void
    let onSkip: () -> Void

    @State private var activeIndex: Int = 0
    @State private var selectedByIndex: [Int: [String]] = [:]
    @State private var customByIndex: [Int: String] = [:]
    @State private var hoveredOptionId: String? = nil
    @State private var measuredBodyHeight: CGFloat = 0
    @FocusState private var isInputFocused: Bool

    private var safeIndex: Int {
        guard !request.questions.isEmpty else { return 0 }
        return max(0, min(activeIndex, request.questions.count - 1))
    }

    private var currentQuestion: QuestionPromptItem {
        request.questions[safeIndex]
    }

    private var currentSelected: [String] {
        selectedByIndex[safeIndex] ?? []
    }

    private var currentCustomBinding: Binding<String> {
        Binding(
            get: { customByIndex[safeIndex] ?? "" },
            set: { customByIndex[safeIndex] = $0 }
        )
    }

    private func composedAnswer(for index: Int) -> String? {
        var parts = selectedByIndex[index] ?? []
        let custom = (customByIndex[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            parts.append(custom)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: ", ")
    }

    private var answeredCount: Int {
        request.questions.indices.filter { composedAnswer(for: $0) != nil }.count
    }

    private func nextUnansweredIndex(after index: Int) -> Int? {
        guard request.questions.count > 1 else { return nil }
        for offset in 1..<request.questions.count {
            let candidate = (index + offset) % request.questions.count
            if composedAnswer(for: candidate) == nil {
                return candidate
            }
        }
        return nil
    }

    private func toggleOrSelectOption(_ label: String) {
        let q = currentQuestion
        if q.multiSelect {
            var list = selectedByIndex[safeIndex] ?? []
            if let idx = list.firstIndex(of: label) {
                list.remove(at: idx)
            } else {
                list.append(label)
            }
            selectedByIndex[safeIndex] = list
        } else {
            selectedByIndex[safeIndex] = [label]
            if request.questions.count == 1 {
                submitAllAnswers()
            } else if let nextIdx = nextUnansweredIndex(after: safeIndex) {
                activeIndex = nextIdx
                measuredBodyHeight = 0
            }
        }
    }

    private func handlePrimaryAction() {
        if request.questions.count > 1,
           composedAnswer(for: safeIndex) != nil,
           let nextIdx = nextUnansweredIndex(after: safeIndex) {
            activeIndex = nextIdx
            measuredBodyHeight = 0
            return
        }
        submitAllAnswers()
    }

    private func submitAllAnswers() {
        var payload: [String: String] = [:]
        for (idx, q) in request.questions.enumerated() {
            if let ans = composedAnswer(for: idx) {
                payload[q.questionText] = ans
            }
        }
        guard !payload.isEmpty else { return }
        onTypingChanged(false)
        onAnswer(payload)
    }

    private func focusCustomInput() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey })?.makeKeyAndOrderFront(nil)
        isInputFocused = true
        onTypingChanged(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            isInputFocused = true
        }
    }

    private var optionsAndQuestionBody: some View {
        let q = currentQuestion
        let selected = currentSelected

        return VStack(alignment: .leading, spacing: 7) {
            // 完整展示当前题干正文 + 单选/多选角标，绝不截断
            HStack(alignment: .top, spacing: 6) {
                Text(q.questionText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(q.multiSelect ? "多选" : "单选")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(q.multiSelect ? Color(red: 0.48, green: 0.84, blue: 1.0) : .white.opacity(0.55))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(
                        (q.multiSelect ? Color(red: 0.42, green: 0.74, blue: 1.0).opacity(0.18) : Color.white.opacity(0.08)),
                        in: Capsule()
                    )
                    .padding(.top, 1)
            }

            // 垂直双层选项卡：支持单选（单题一键直传 / 多题自动跳转下一题）与多选（勾选多项后统一提交），零截断
            if !q.options.isEmpty {
                VStack(spacing: 5) {
                    ForEach(q.options.prefix(6)) { opt in
                        let isHover = hoveredOptionId == opt.id
                        let isChecked = selected.contains(opt.label)
                        Button {
                            toggleOrSelectOption(opt.label)
                        } label: {
                            HStack(alignment: .top, spacing: 7) {
                                if q.multiSelect {
                                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(
                                            isChecked
                                                ? Color(red: 0.45, green: 0.82, blue: 1.0)
                                                : (isHover ? Color(red: 0.48, green: 0.82, blue: 1.0) : Color.white.opacity(0.38))
                                        )
                                        .padding(.top, 1.5)
                                } else {
                                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(
                                            isChecked
                                                ? Color(red: 0.36, green: 0.94, blue: 0.58)
                                                : (isHover ? Color(red: 0.48, green: 0.82, blue: 1.0) : Color.white.opacity(0.38))
                                        )
                                        .padding(.top, 1.5)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(opt.label)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let desc = opt.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.white.opacity(0.68))
                                            .lineSpacing(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        isChecked
                                            ? Color(red: 0.38, green: 0.72, blue: 1.0).opacity(0.24)
                                            : (isHover ? Color(red: 0.42, green: 0.74, blue: 1.0).opacity(0.16) : Color.white.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(
                                                isChecked
                                                    ? Color(red: 0.48, green: 0.82, blue: 1.0).opacity(0.75)
                                                    : (isHover ? Color(red: 0.48, green: 0.80, blue: 1.0).opacity(0.55) : Color.white.opacity(0.08)),
                                                lineWidth: isChecked ? 1.0 : 0.7
                                            )
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredOptionId = hovering ? opt.id : (hoveredOptionId == opt.id ? nil : hoveredOptionId)
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        if PrivacyMasker.allowsInlineAnswer(privacyEnabled: privacyMasked) {
            fullBody
        } else {
            maskedBody
        }
    }

    /// 录屏脱敏：题干、选项、描述、会话名全部隐藏，只保留「回原客户端作答」
    private var maskedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isStandalone {
                HStack(spacing: 6) {
                    AgentMascotView(vendor: request.vendor, state: .waitingApproval, size: 18)
                    Text("\(request.vendor.rawValue) 正在等你回答")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.56, green: 0.84, blue: 1.0))
                        .lineLimit(1)
                    Spacer()
                }
            }
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.56, green: 0.84, blue: 1.0))
                Text(PrivacyMasker.blindAnswerBlockedNotice)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isStandalone ? Color.white.opacity(0.06) : Color.black.opacity(0.45))
            )
            Button {
                onTypingChanged(false)
                onSkip()
            } label: {
                Text("回原客户端作答")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(Color(red: 0.45, green: 0.78, blue: 1.0), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
        }
        .onDisappear { onTypingChanged(false) }
        .padding(isStandalone ? 0 : 10)
        .background(
            Group {
                if !isStandalone {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.35, green: 0.65, blue: 1.0).opacity(0.13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(red: 0.45, green: 0.75, blue: 1.0).opacity(0.42), lineWidth: 1)
                        )
                }
            }
        )
    }

    @ViewBuilder private var fullBody: some View {
        let q = currentQuestion
        let hasMoreUnanswered = (request.questions.count > 1) && (composedAnswer(for: safeIndex) != nil) && (nextUnansweredIndex(after: safeIndex) != nil)
        let canPrimaryAct = hasMoreUnanswered || (answeredCount > 0)
        let primaryTitle: String = {
            if hasMoreUnanswered {
                return "下一题 →"
            }
            if request.questions.count > 1 {
                return "提交全部 (\(answeredCount)/\(request.questions.count))"
            }
            if q.multiSelect && !currentSelected.isEmpty {
                return "提交 (\(currentSelected.count))"
            }
            return "发送"
        }()

        VStack(alignment: .leading, spacing: 8) {
            if !isStandalone {
                HStack(spacing: 6) {
                    AgentMascotView(vendor: request.vendor, state: .waitingApproval, size: 18)
                    let titlePart = request.sessionTitle.map { " · \($0)" } ?? ""
                    let countPart = request.questions.count > 1 ? "（共 \(request.questions.count) 题）" : ""
                    Text("\(request.vendor.rawValue) 正在等你回答\(titlePart)\(countPart)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.56, green: 0.84, blue: 1.0))
                        .lineLimit(1)
                    Spacer()
                    Button("回窗口答") {
                        onTypingChanged(false)
                        onSkip()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
            }

            // 多题步进切换条（1~4 题一次展示完，逐题勾选/填答后一次完整提交）
            if request.questions.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(request.questions.enumerated()), id: \.element.id) { idx, item in
                            let isActive = (idx == safeIndex)
                            let isDone = (composedAnswer(for: idx) != nil)
                            Button {
                                activeIndex = idx
                                measuredBodyHeight = 0
                            } label: {
                                HStack(spacing: 3.5) {
                                    if isDone {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(isActive ? .black : Color(red: 0.36, green: 0.94, blue: 0.58))
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    }
                                    Text(item.header)
                                        .font(.system(size: 9.5, weight: isActive ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(isActive ? .black : .white.opacity(isDone ? 0.92 : 0.68))
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 3.5)
                                .background(
                                    isActive
                                        ? Color(red: 0.45, green: 0.80, blue: 1.0)
                                        : (isDone ? Color(red: 0.36, green: 0.94, blue: 0.58).opacity(0.16) : Color.white.opacity(0.09)),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if isStandalone {
                // 短题目直接渲染（首帧即像素级贴合，彻底消除 250pt 贪婪黑空）；仅当题干+选项真实超过 250pt 时才包一层固定高度滚动区
                let measuredBody = optionsAndQuestionBody
                    .id(q.id)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: QuestionBodyHeightKey.self, value: geo.size.height)
                        }
                    )
                Group {
                    if measuredBodyHeight > 250 {
                        ScrollView(.vertical, showsIndicators: true) {
                            measuredBody
                        }
                        .frame(height: 250)
                    } else {
                        measuredBody
                    }
                }
                .onPreferenceChange(QuestionBodyHeightKey.self) { h in
                    if h > 0 && abs(h - measuredBodyHeight) >= 1 {
                        measuredBodyHeight = h
                    }
                }
            } else {
                optionsAndQuestionBody
            }

            HStack(alignment: .bottom, spacing: 6) {
                MultilineReplyInput(
                    placeholder: q.multiSelect ? "补充说明或自定义回复（⇧⏎ 换行）…" : "自定义回复（⇧⏎ 换行，⏎ 提交）…",
                    text: currentCustomBinding,
                    accentColor: Color(red: 0.45, green: 0.78, blue: 1.0),
                    backgroundOpacity: isStandalone ? 0.55 : 0.45,
                    minHeight: 25,
                    maxHeight: 78,
                    onFocusChanged: { focused in
                        onTypingChanged(focused)
                    },
                    onSubmit: {
                        handlePrimaryAction()
                    }
                )

                if isStandalone {
                    Button("回窗口答") {
                        onTypingChanged(false)
                        onSkip()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                    .help("交回 \(request.vendor.rawValue) 窗口内用原生面板作答（不会取消提问）")
                }

                Button {
                    handlePrimaryAction()
                } label: {
                    Text(primaryTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(canPrimaryAct ? .black : .black.opacity(0.55))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(
                            (hasMoreUnanswered ? Color(red: 0.36, green: 0.94, blue: 0.58) : Color(red: 0.45, green: 0.78, blue: 1.0))
                                .opacity(canPrimaryAct ? 1.0 : 0.55),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .onDisappear {
            onTypingChanged(false)
        }
        .onChange(of: request.id) { _, _ in
            activeIndex = 0
            selectedByIndex = [:]
            customByIndex = [:]
            measuredBodyHeight = 0
        }
        .padding(isStandalone ? 0 : 10)
        .background(
            Group {
                if !isStandalone {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.35, green: 0.65, blue: 1.0).opacity(0.13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color(red: 0.45, green: 0.75, blue: 1.0).opacity(0.42), lineWidth: 1)
                        )
                }
            }
        )
    }
}

/// 高亮标准化收尾标签（「本轮总结」「待你选择」等），让单卡首屏一眼区分结论与可选项
private func highlightStructuredSummary(_ raw: String, accent: Color) -> AttributedString {
    var attr = AttributedString(raw)
    let labels: [(String, Color)] = [
        ("本轮总结：", Color(red: 0.62, green: 0.88, blue: 1.0)),
        ("本轮总结:", Color(red: 0.62, green: 0.88, blue: 1.0)),
        ("本轮结论：", Color(red: 0.62, green: 0.88, blue: 1.0)),
        ("本轮结论:", Color(red: 0.62, green: 0.88, blue: 1.0)),
        ("核心结论：", Color(red: 0.62, green: 0.88, blue: 1.0)),
        ("待你选择：", accent),
        ("待你选择:", accent),
        ("待你确认：", accent),
        ("待你确认:", accent),
        ("待你拍板：", NotchPalette.amber),
        ("待你拍板:", NotchPalette.amber),
        ("当前唯一动作：", accent),
        ("背景：", Color.white.opacity(0.62))
    ]
    for (token, color) in labels {
        var searchStart = attr.startIndex
        while searchStart < attr.endIndex,
              let range = attr[searchStart..<attr.endIndex].range(of: token) {
            attr[range].foregroundColor = color
            attr[range].font = .system(size: 11, weight: .semibold)
            searchStart = range.upperBound
        }
    }
    return attr
}

/// 将 Markdown 原文渲染为干净易读的富文本（保留加粗、行内代码、链接与层级，彻底消除裸 `#` / `**`）
private func renderMarkdownDisplay(_ raw: String) -> AttributedString {
    let cleaned = raw
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: #"(?m)^#{1,6}\s+(.+)$"#, with: "**$1**", options: .regularExpression)
        .replacingOccurrences(of: #"(?m)^[-*_]{3,}$"#, with: "", options: .regularExpression)
    if let attr = try? AttributedString(
        markdown: cleaned,
        options: AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
    ) {
        return attr
    }
    return AttributedString(cleaned.replacingOccurrences(of: "**", with: ""))
}

private func truncatedMenuLabel(_ text: String, maxChars: Int = 26) -> String {
    guard text.count > maxChars else { return text }
    return String(text.prefix(maxChars - 1)) + "…"
}

private struct NewReplySummaryCard: View {
    let banner: NewReplyBanner
    let queue: [NewReplyBanner]
    let activeIndex: Int
    var isStandalone: Bool = false
    var isNeedsYouCard: Bool = false
    var needsYouTitle: String? = nil
    var isAccessibilityTrusted: Bool = true
    var showComposer: Bool = true
    var canCollapseComposer: Bool = false
    var isJustSent: Bool = false
    var isSending: Bool = false
    var demoPrivacyMode: Bool = false
    var autoFocusTrigger: UUID? = nil
    var attachedImages: [DraftImageAttachment] = []
    @Binding var replyInput: String
    @Binding var showFullReply: Bool
    var onJump: (() -> Void)? = nil
    var onCollapseCard: (() -> Void)? = nil
    var onExpandComposer: () -> Void = {}
    var onCollapseComposer: () -> Void = {}
    let onOpenAccessibilitySettings: () -> Void
    let onSelectIndex: (Int) -> Void
    let onTypingChanged: (Bool) -> Void
    let onCopyText: (String) -> Void
    let onCopyImage: (String) -> Void
    let onOpenImage: (String) -> Void
    let onAttachClipboardImage: () -> Void
    let onRemoveAttachedImage: (String) -> Void
    let onSendReply: (String, Bool) -> Void
    let onQuickSave: (Bool) -> Void
    let onQuickCompact: (Bool) -> Void
    let onDismiss: () -> Void
    let onDismissAll: () -> Void

    @State private var measuredSummaryHeight: CGFloat = 0
    @FocusState private var isFocused: Bool

    var body: some View {
        let shownBannerTitle = PrivacyMasker.maskSessionTitle(banner.title, seed: banner.sessionItemId, isBot: false, isBotHome: false, enabled: demoPrivacyMode)
        let rawDisplayText = showFullReply ? banner.fullReply : banner.summaryParagraph
        let displayText = PrivacyMasker.maskReplyBody(rawDisplayText, seed: banner.sessionItemId, enabled: demoPrivacyMode)
        let contentHeight: CGFloat = {
            if isStandalone {
                return showFullReply ? 192 : 136
            }
            return showFullReply ? 184 : 96
        }()

        let toneAccent = isNeedsYouCard ? NotchPalette.amber : Color(red: 0.36, green: 0.94, blue: 0.58)
        VStack(alignment: .leading, spacing: 6) {
            // 多会话同时完成时显示紧凑队列切换条，逐个查看与回复，自动滚至选中项绝不丢项
            if queue.count >= 2 {
                HStack(spacing: 5) {
                    Text("\(isNeedsYouCard ? "拍板" : "直回") \(min(activeIndex + 1, queue.count))/\(queue.count)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(toneAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(toneAccent.opacity(0.16), in: Capsule())
                        .fixedSize()
                        .layoutPriority(2)

                    let pillTextMaxWidth: CGFloat = {
                        if queue.count == 4 { return isStandalone ? 76 : 70 }
                        if queue.count > 4 { return 74 }
                        return 82
                    }()
                    ScrollViewReader { tabProxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Array(queue.enumerated()), id: \.element.id) { idx, item in
                                    let selected = (item.id == banner.id)
                                    Button {
                                        onSelectIndex(idx)
                                    } label: {
                                        HStack(spacing: 3) {
                                            AgentMascotView(vendor: item.vendor, state: isNeedsYouCard ? .waitingApproval : .completed, size: 11)
                                            Text(PrivacyMasker.maskSessionTitle(item.title, seed: item.sessionItemId, isBot: false, isBotHome: false, enabled: demoPrivacyMode))
                                                .font(.system(size: 9, weight: selected ? .semibold : .regular))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                                .frame(maxWidth: pillTextMaxWidth, alignment: .leading)
                                        }
                                        .foregroundStyle(selected ? .black : .white.opacity(0.76))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(
                                            selected ? toneAccent : Color.white.opacity(0.09),
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                        .overlay(alignment: .trailing) {
                            if queue.count > 4 {
                                LinearGradient(
                                    colors: [Color.clear, Color.black.opacity(0.72)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 14)
                                .allowsHitTesting(false)
                            }
                        }
                        .onAppear {
                            tabProxy.scrollTo(banner.id, anchor: .center)
                        }
                        .onChange(of: banner.id) { _, nextId in
                            withAnimation(.easeOut(duration: 0.16)) {
                                tabProxy.scrollTo(nextId, anchor: .center)
                            }
                        }
                    }

                    // 显式上一条 / 下一条翻页箭头，仅在多于 4 项时出现，避免 4 项同屏时挤裁最右侧标签
                    if queue.count > 4 {
                        HStack(spacing: 2) {
                            Button {
                                onSelectIndex((activeIndex - 1 + queue.count) % queue.count)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.62))
                                    .frame(width: 16, height: 18)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("上一条")

                            Button {
                                onSelectIndex((activeIndex + 1) % queue.count)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.62))
                                    .frame(width: 16, height: 18)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("下一条")
                        }
                        .fixedSize()
                        .layoutPriority(2)
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 0.7, height: 12)
                        .padding(.horizontal, 3)
                    Button(isNeedsYouCard ? "全部暂缓" : "全部确认", action: onDismissAll)
                        .buttonStyle(.plain)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(isNeedsYouCard ? NotchPalette.amber.opacity(0.88) : .white.opacity(0.62))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            isNeedsYouCard ? NotchPalette.amber.opacity(0.14) : Color.white.opacity(0.10),
                            in: Capsule()
                        )
                        .fixedSize()
                        .layoutPriority(2)
                        .help(isNeedsYouCard ? "暂缓全部待拍板提醒（不改 Orca 状态，有新进展自动复现）" : "全部标记已阅/完成")
                }
            }

            // 独立单卡轻弹态下，顶部刘海翼已显示「🔔 需拍板 / 💬 待你回复 · 标题」与关闭钮，此处去重只保留精简语义副标与操作栏
            HStack(spacing: 5) {
                if isStandalone {
                    let subtitleText: String = {
                        if showFullReply { return "完整回复内容" }
                        if banner.isErrorAlert { return "本轮执行报错中断 · 建议跳去 Orca 切模型或重试" }
                        if isNeedsYouCard { return "Bot 待你拍板 · 可直接输入批复或跳去 Orca" }
                        return banner.needsUserReply ? "本轮结论 · 等待回复" : "本轮完成 · 纯汇报"
                    }()
                    Text(subtitleText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(
                            banner.isErrorAlert
                                ? Color(red: 1.0, green: 0.56, blue: 0.54)
                                : (isNeedsYouCard
                                    ? NotchPalette.amber.opacity(0.92)
                                    : (banner.needsUserReply ? .white.opacity(0.62) : Color(red: 0.48, green: 0.88, blue: 0.96).opacity(0.85)))
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                    if let orcaBadge = banner.orcaBadgeText, !orcaBadge.isEmpty {
                        Text(NotchCopyNormalizer.compactBadgeDisplay(orcaBadge, maxDisplayChars: 18))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.86, blue: 1.0))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color(red: 0.30, green: 0.72, blue: 0.96).opacity(0.14), in: Capsule())
                            .lineLimit(1)
                            .fixedSize()
                            .layoutPriority(1)
                            .help(orcaBadge)
                    }
                    if let rec = banner.recommendation {
                        let recLabel = (banner.contextLabel?.isEmpty == false)
                            ? "\(banner.contextLabel!) · \(rec.badgeText)"
                            : rec.badgeText
                        Text(recLabel)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.32))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color(red: 1.0, green: 0.65, blue: 0.30).opacity(0.14), in: Capsule())
                            .fixedSize()
                            .layoutPriority(1)
                    }
                } else {
                    AgentMascotView(vendor: banner.vendor, state: .completed, size: 18)
                    Text("已完成 · \(shownBannerTitle)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.42, green: 0.94, blue: 0.68))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                    if let orcaBadge = banner.orcaBadgeText, !orcaBadge.isEmpty {
                        let maskedBadge = PrivacyMasker.maskBadge(orcaBadge, seed: banner.sessionItemId, isBot: orcaBadge.hasPrefix("Bot"), isBotWorker: orcaBadge.hasPrefix("子任务"), enabled: demoPrivacyMode)
                        Text(NotchCopyNormalizer.compactBadgeDisplay(maskedBadge, maxDisplayChars: 18))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.86, blue: 1.0))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color(red: 0.30, green: 0.72, blue: 0.96).opacity(0.14), in: Capsule())
                            .lineLimit(1)
                            .fixedSize()
                            .layoutPriority(1)
                            .help(maskedBadge)
                    }
                }
                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    if !showComposer {
                        Button {
                            onExpandComposer()
                        } label: {
                            HStack(spacing: 2.5) {
                                Image(systemName: "arrowshape.turn.up.left.fill")
                                    .font(.system(size: 8, weight: .bold))
                                Text("回复")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color(red: 0.36, green: 0.94, blue: 0.58), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("展开回复输入框与快捷操作")

                        if let onJump {
                            Button(action: onJump) {
                                HStack(spacing: 2.5) {
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 8, weight: .bold))
                                    Text("跳转")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .foregroundStyle(Color(red: 0.45, green: 0.88, blue: 1.0))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2.5)
                                .background(Color(red: 0.28, green: 0.72, blue: 0.96).opacity(0.18), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("一键跳转到该会话所在窗口/标签页")
                        }
                    } else if canCollapseComposer {
                        Button {
                            onCollapseComposer()
                        } label: {
                            Text("收起")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("收起回复框，释放下方会话列表视野")
                    }

                    Button {
                        onCopyText(displayText)
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("复制")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("一键复制当前回复文本（也支持划选后 ⌘C）")

                    Button(showFullReply ? "看摘要" : "看全文") {
                        measuredSummaryHeight = 0
                        showFullReply.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color(red: 0.55, green: 0.80, blue: 1.0))
                    .fixedSize()

                    if isStandalone {
                        Button(isNeedsYouCard ? "暂缓已阅" : "确认完成", action: onDismiss)
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isNeedsYouCard ? NotchPalette.amber : Color(red: 0.42, green: 0.94, blue: 0.66))
                            .fixedSize()
                            .help(isNeedsYouCard ? "从灵动岛暂缓提醒（不改 Orca 事项状态、0 额度；有新进展自动重新提醒）" : "确认已阅/完成，从待处理清单移除")
                    } else {
                        Button {
                            onDismiss()
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: isNeedsYouCard ? "bell.slash" : "checkmark")
                                    .font(.system(size: 8, weight: .bold))
                                Text(isNeedsYouCard ? "暂缓" : "确认")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(isNeedsYouCard ? NotchPalette.amber : Color(red: 0.42, green: 0.94, blue: 0.66))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                (isNeedsYouCard ? NotchPalette.amber : Color(red: 0.34, green: 0.90, blue: 0.58)).opacity(0.16),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help(isNeedsYouCard ? "从灵动岛暂缓该拍板提醒（有新进展自动复现）" : "确认已阅/完成，从待处理清单移除")

                        if let onCollapseCard {
                            Button(action: onCollapseCard) {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.60))
                                    .frame(width: 18, height: 18)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("折叠为单行精简条，释放下方会话列表视野")
                        }
                    }
                }
                .fixedSize()
                .layoutPriority(3)
            }

            // 拍板事项醒目抬头：用户一点 🔔 立刻看懂需要自己拍板的具体事项是什么
            if isNeedsYouCard, let ny = needsYouTitle, !ny.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(NotchPalette.amber)
                    Text("待拍板事项：\(PrivacyMasker.maskSessionTitle(ny, seed: banner.sessionItemId, isBot: true, isBotHome: false, enabled: demoPrivacyMode))")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.86, blue: 0.56))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(NotchPalette.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(NotchPalette.amber.opacity(0.32), lineWidth: 0.6)
                )
            }

            // 完整拍板总结区：短文案直接渲染（首帧即 0px 多余留空、绝不垂直居中漂浮），长文案或看全文才启用滚动条；
            // 若摘要是从更长回复中提炼出来的，在底缘展示轻量可点「展开全文」提示，彻底消除“断尾误判”
            let isCondensed = !showFullReply
                && banner.fullReply.trimmingCharacters(in: .whitespacesAndNewlines).count
                > banner.summaryParagraph.trimmingCharacters(in: .whitespacesAndNewlines).count + 24
            let lineCount = displayText.components(separatedBy: .newlines).count
            let estimatedLines = max(lineCount, Int(ceil(Double(displayText.count) / 34.0)))
            let needsScroll = showFullReply || estimatedLines > 6 || measuredSummaryHeight > contentHeight

            let summaryTextView = Group {
                if showFullReply {
                    Text(renderMarkdownDisplay(displayText))
                } else {
                    Text(highlightStructuredSummary(displayText, accent: toneAccent))
                }
            }
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.94))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .id("\(banner.id)-\(showFullReply)")
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { measuredSummaryHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, h in measuredSummaryHeight = h }
                    }
                )

            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if needsScroll {
                        ScrollView(.vertical, showsIndicators: measuredSummaryHeight > contentHeight) {
                            summaryTextView
                                .padding(.bottom, measuredSummaryHeight > contentHeight ? 10 : 0)
                        }
                        .frame(height: measuredSummaryHeight > 0 ? min(contentHeight, ceil(measuredSummaryHeight)) : contentHeight)
                        .overlay(alignment: .bottom) {
                            if measuredSummaryHeight > contentHeight {
                                LinearGradient(
                                    colors: [Color.clear, Color.black.opacity(0.55)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 14)
                                .allowsHitTesting(false)
                            }
                        }
                    } else {
                        summaryTextView
                    }
                }

                if isCondensed {
                    Button {
                        measuredSummaryHeight = 0
                        showFullReply = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "text.alignleft")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("已提炼核心摘要（全文 \(banner.fullReply.count) 字）· 点此展开全文")
                                .font(.system(size: 9.5, weight: .medium))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(Color(red: 0.56, green: 0.82, blue: 1.0).opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.035))
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(Color.white.opacity(0.07))
                                .frame(height: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("展开查看完整回复正文")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isStandalone ? Color.white.opacity(0.06) : Color.black.opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isStandalone ? Color.white.opacity(0.08) : Color.clear, lineWidth: 0.6)
                    )
            )
            .onChange(of: banner.id) { _, _ in
                showFullReply = false
                measuredSummaryHeight = 0
            }

            // 回复中引用或附带的本机图片缩略图条（点击打开预览 + 一键复制图片到剪贴板）
            if !banner.imagePaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(banner.imagePaths, id: \.self) { imgPath in
                            ReplyImageThumbnailChip(
                                path: imgPath,
                                onOpen: { onOpenImage(imgPath) },
                                onCopy: { onCopyImage(imgPath) }
                            )
                        }
                    }
                }
            }

            // 仅在需要回复（或用户手动点开「回复」）时展开输入区与快捷芯片；纯汇报完成卡默认保持轻薄速览形态
            if showComposer {
                // 仅在独立单卡轻弹态、非 Orca CLI 通道且未授权时展示行内提醒
                if isStandalone && !isAccessibilityTrusted && banner.orcaSessionId == nil {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.28))
                        Text("缺少辅助功能权限，发送前需先开启松果灵动岛")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.52))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Button("去授权") {
                            onOpenAccessibilitySettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color(red: 1.0, green: 0.72, blue: 0.28), in: Capsule())
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                }

                // 已附带的待发截图预览条（与下方文字输入框共存，发送时一次性图文联合投递）
                if !attachedImages.isEmpty {
                    DraftImageStrip(
                        attachments: attachedImages,
                        onOpen: onOpenImage,
                        onRemove: onRemoveAttachedImage
                    )
                }

                // 灵动岛内直接回复/执行输入框（支持 ⇧⏎ 换行、⏎ 直接发送、⌘V 贴图与文字共存）
                HStack(alignment: .bottom, spacing: 5) {
                    MultilineReplyInput(
                        placeholder: banner.orcaSessionId != nil
                            ? "发给 Orca「\(truncatedMenuLabel(shownBannerTitle, maxChars: 16))」· 不切窗 ⏎发送…"
                            : "回复 \(banner.vendor.rawValue)（⇧⏎ 换行 · ⌘V 贴图 · ⏎ 发送）…",
                        text: $replyInput,
                        accentColor: Color(red: 0.36, green: 0.94, blue: 0.58),
                        backgroundOpacity: 0.52,
                        minHeight: 24,
                        maxHeight: 82,
                        autoFocusTrigger: autoFocusTrigger,
                        onFocusChanged: { focused in
                            onTypingChanged(focused)
                        },
                        onPasteImage: {
                            if DirectReplyExecutor.clipboardHasImageWithoutPlainText() {
                                onAttachClipboardImage()
                                return true
                            }
                            return false
                        },
                        onSubmit: {
                            let t = replyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !t.isEmpty || !attachedImages.isEmpty {
                                onTypingChanged(false)
                                onSendReply(t, true)
                            }
                        }
                    )

                    let canSendBanner = !replyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachedImages.isEmpty
                    Button {
                        let t = replyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty || !attachedImages.isEmpty {
                            onTypingChanged(false)
                            onSendReply(t, true)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            if isJustSent {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            Text(
                                isJustSent
                                    ? "已发送"
                                    : (isSending ? "发送中…" : (attachedImages.isEmpty ? "发送执行" : "图文发送"))
                            )
                            .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle((canSendBanner || isJustSent) ? .black : .white.opacity(0.35))
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5)
                        .background(
                            (canSendBanner || isJustSent) ? NotchPalette.emerald : Color.white.opacity(0.09),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .scaleEffect(isJustSent ? 1.05 : 1.0)
                        .animation(NotchMotion.pressFeedback, value: isJustSent)
                    }
                    .buttonStyle(NotchSpringButtonStyle())
                    .disabled((!canSendBanner && !isJustSent) || isSending)
                }

                // 快捷执行芯片：跳转（与下方会话卡对齐）/ 继续 / + 贴图 / 摘要 / 压缩
                HStack(spacing: 5) {
                    if let onJump {
                        quickChip(icon: "arrow.up.right", title: "跳转", tint: Color(red: 0.44, green: 0.90, blue: 1.0)) {
                            onJump()
                        }
                    }
                    quickChip(icon: "play.fill", title: "继续", tint: Color(red: 0.36, green: 0.94, blue: 0.58)) {
                        onSendReply("继续下一步", true)
                    }
                    quickChip(
                        icon: "photo.badge.plus",
                        title: attachedImages.isEmpty ? "+ 贴图" : "+ 贴图(\(attachedImages.count))",
                        tint: Color(red: 0.72, green: 0.78, blue: 1.0)
                    ) {
                        onAttachClipboardImage()
                    }
                    quickChip(icon: "doc.text", title: "摘要", tint: Color(red: 1.0, green: 0.74, blue: 0.30)) {
                        onQuickSave(true)
                    }
                    quickChip(icon: "arrow.down.right.and.arrow.up.left", title: "压缩", tint: Color(red: 0.52, green: 0.80, blue: 1.0)) {
                        onQuickCompact(true)
                    }
                    Spacer()
                    if !isStandalone, let rec = banner.recommendation {
                        let recLabel = (banner.contextLabel?.isEmpty == false)
                            ? "\(banner.contextLabel!) · \(rec.badgeText)"
                            : rec.badgeText
                        Text(recLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.65, blue: 0.30))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(isStandalone ? 0 : 10)
        .background {
            if !isStandalone {
                Color.clear
                    .liquidGlassCard(
                        cornerRadius: 12,
                        fill: Color(red: 0.20, green: 0.72, blue: 0.54).opacity(isJustSent ? 0.18 : 0.11),
                        accent: NotchPalette.emerald,
                        accentStrength: isJustSent ? 0.18 : 0.10,
                        isBreathing: !isJustSent
                    )
            }
        }
    }

    private func quickChip(icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 8, weight: .bold))
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(tint.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 轻量缩略图缓存（下采样到 88×68，避免多张 4K 截图反复解码占内存）
private enum ReplyThumbnailCache {
    nonisolated(unsafe) static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 24
        return c
    }()

    static func thumbnail(for path: String) -> NSImage? {
        let key = path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let original = NSImage(contentsOfFile: path) else { return nil }
        let targetSize = NSSize(width: 88, height: 68)
        let scaled = NSImage(size: targetSize)
        scaled.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .medium
        original.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        scaled.unlockFocus()
        cache.setObject(scaled, forKey: key)
        return scaled
    }
}

/// 待发图片附件缩略图条（支持图文共存：贴完截图后继续打字，点发送时一次性图文联合投递）
private struct DraftImageStrip: View {
    let attachments: [DraftImageAttachment]
    let onOpen: (String) -> Void
    let onRemove: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(attachments) { att in
                        ZStack(alignment: .topTrailing) {
                            Button {
                                onOpen(att.filePath)
                            } label: {
                                Group {
                                    if let nsImg = ReplyThumbnailCache.thumbnail(for: att.filePath) {
                                        Image(nsImage: nsImg)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                    } else {
                                        Image(systemName: "photo")
                                            .foregroundStyle(.white.opacity(0.6))
                                    }
                                }
                                .frame(width: 44, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(Color.white.opacity(0.22), lineWidth: 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                            .help("点击预览原图")

                            Button {
                                onRemove(att.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white, Color.black.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 4, y: -4)
                            .help("移除此图片")
                        }
                        .padding(.top, 4)
                        .padding(.trailing, 4)
                    }
                }
            }

            Text("共\(attachments.count)张图 · 图文同发")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color(red: 0.72, green: 0.80, blue: 1.0))
                .fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// 完成回复卡片内的本机图片缩略图（点击放大查看 + 一键复制图片对象到系统剪贴板）
private struct ReplyImageThumbnailChip: View {
    let path: String
    let onOpen: () -> Void
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onOpen) {
                Group {
                    if let nsImg = ReplyThumbnailCache.thumbnail(for: path) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "photo")
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(width: 44, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("点击打开预览原图")

            VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .frame(maxWidth: 88, alignment: .leading)

                Button(action: onCopy) {
                    HStack(spacing: 2.5) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(.system(size: 7.5))
                        Text("复制图片")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(Color(red: 0.45, green: 0.88, blue: 1.0))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color(red: 0.40, green: 0.78, blue: 1.0).opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// 上下文水位伴随卡片：切应用/切会话或水位跨档时置顶轻弹（独立轻弹时完全融入无缝纯黑液态刘海，零内嵌方框）
private struct ContextSentinelBannerCard: View {
    let banner: ContextSentinelBanner
    let warnThreshold: Int
    let criticalThreshold: Int
    var isStandalone: Bool = false
    let onJump: () -> Void
    let onHandoff: (Bool) -> Void
    let onCompact: (Bool) -> Void
    let onStartNewSession: (Bool) -> Void
    let onDismiss: () -> Void
    var privacyMasked: Bool = false

    private var item: AgentSessionItem { banner.session }
    private var alertColor: Color { item.contextAlertColor(warn: warnThreshold, critical: criticalThreshold) }
    private var isUrgent: Bool { item.isUrgent(warn: warnThreshold, critical: criticalThreshold) || banner.reason == .levelEscalated }
    private var borderTint: Color { isUrgent ? alertColor : Color(red: 0.34, green: 0.82, blue: 0.90) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isStandalone {
                standaloneMetricsRow
            } else {
                headerRow
            }
            progressBar
            actionRow
        }
        .padding(.horizontal, isStandalone ? 0 : 10)
        .padding(.vertical, isStandalone ? 0 : 8)
        .background(
            Group {
                if !isStandalone {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(borderTint.opacity(isUrgent ? 0.14 : 0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(borderTint.opacity(isUrgent ? 0.48 : 0.30), lineWidth: 0.9)
                        )
                }
            }
        )
    }

    /// 独立轻弹态精简指标行：顶部刘海翼已呈现角色图标与会话标题，此处直接无缝展示 Token 水位与健康建议
    private var standaloneMetricsRow: some View {
        HStack(spacing: 6) {
            Button(action: onJump) {
                HStack(spacing: 5) {
                    Text(item.formattedTokens)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.84))
                    if item.compactCount > 0 {
                        Text("压×\(item.compactCount)")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 0.76, green: 0.72, blue: 1.0))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color(red: 0.70, green: 0.64, blue: 1.0).opacity(0.16), in: Capsule())
                    }
                    Text("· \(item.model)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("点击跳回 \(item.isOrcaSession ? "Orca" : item.vendor.rawValue) 窗口")

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Text("\(item.contextPercent)%")
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(alertColor)
                Text(item.contextAlertHint(warn: warnThreshold, critical: criticalThreshold) ?? "上下文健康")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(alertColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(alertColor.opacity(0.15), in: Capsule())
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            Button(action: onJump) {
                HStack(spacing: 7) {
                    AgentMascotView(vendor: item.vendor, state: item.state, size: 17)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(banner.reason.rawValue)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(borderTint)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(borderTint.opacity(0.18), in: Capsule())
                            Text(PrivacyMasker.maskSessionTitle(item.title, seed: item.id, isBot: item.orcaIsBot, isBotHome: item.orcaIsBotHome, enabled: privacyMasked))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        HStack(spacing: 5) {
                            Text(item.formattedTokens)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.70))
                            if item.compactCount > 0 {
                                Text("压×\(item.compactCount)")
                                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.76, green: 0.72, blue: 1.0))
                            }
                            Text("· \(item.model)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.46))
                                .lineLimit(1)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .help("点击跳回 \(item.isOrcaSession ? "Orca" : item.vendor.rawValue) 窗口")
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text("\(item.contextPercent)%")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(alertColor)
                Text(item.contextAlertHint(warn: warnThreshold, critical: criticalThreshold) ?? "上下文健康")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(alertColor.opacity(0.92))
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(3)
            }
            .buttonStyle(.plain)
        }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(alertColor)
                    .frame(width: max(4, geo.size.width * item.contextRatio))
            }
        }
        .frame(height: 3.5)
    }

    private var actionRow: some View {
        let rec = item.effectiveRecommendation(warn: warnThreshold, critical: criticalThreshold)
        let handoffRec = (rec == .handoff)
        let compactRec = (rec == .compact)
        let newSessionRec = (rec == .switchSession)

        return HStack(spacing: 5) {
            Menu {
                Button("⚡ 直接发送生成交接摘要") { onHandoff(true) }
                Button("📋 仅复制交接摘要指令") { onHandoff(false) }
            } label: {
                bannerActionPill(
                    icon: "doc.text",
                    title: "交接摘要",
                    tint: handoffRec ? Color(red: 1.0, green: 0.72, blue: 0.25) : .white.opacity(0.85),
                    emphasized: handoffRec
                )
            } primaryAction: {
                onHandoff(true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("左键直接发送指令让 AI 输出结构化交接摘要；长按可仅复制")

            Menu {
                Button("⚡ 直接发送压缩给 \(item.vendor.rawValue)") { onCompact(true) }
                Button("📋 仅复制 /compact 压缩指令") { onCompact(false) }
            } label: {
                bannerActionPill(
                    icon: "arrow.down.right.and.arrow.up.left",
                    title: "压缩",
                    tint: compactRec ? Color(red: 0.48, green: 0.86, blue: 1.0) : .white.opacity(0.82),
                    emphasized: compactRec
                )
            } primaryAction: {
                onCompact(true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("左键直接发送 /compact 自动压缩；长按可仅复制")

            Menu {
                Button("✨ 自动开新会话并携带摘要接续") { onStartNewSession(true) }
                Button("📋 仅复制新会话接续词") { onStartNewSession(false) }
            } label: {
                bannerActionPill(
                    icon: "bolt.fill",
                    title: "新会话",
                    tint: newSessionRec ? Color(red: 1.0, green: 0.48, blue: 0.44) : Color(red: 0.48, green: 0.88, blue: 1.0),
                    emphasized: newSessionRec
                )
            } primaryAction: {
                onStartNewSession(true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("左键自动新开干净会话并携带当前摘要继续；长按可仅复制")

            Spacer(minLength: 2)
        }
    }

    private func bannerActionPill(icon: String, title: String, tint: Color, emphasized: Bool) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 8.5, weight: .semibold))
            Text(title)
                .font(.system(size: 9.5, weight: emphasized ? .bold : .semibold))
        }
        .foregroundStyle(emphasized ? .black : tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            emphasized ? tint : Color.white.opacity(0.09),
            in: Capsule()
        )
    }
}

private struct CompletionBannerCard: View {
    let notice: CompletionNotice
    var remainingFyiCount: Int = 0
    var isStandalone: Bool = false
    var onJump: (() -> Void)? = nil
    var onPin: (() -> Void)? = nil
    var privacyMasked: Bool = false
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if !isStandalone {
                AgentMascotView(vendor: notice.vendor, state: .completed, size: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                if !isStandalone {
                    Text("已完成 · \(PrivacyMasker.maskSessionTitle(notice.title, seed: notice.sessionItemId ?? notice.id, isBot: false, isBotHome: false, enabled: privacyMasked))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.40, green: 0.94, blue: 0.68))
                        .lineLimit(1)
                }
                Text(highlightStructuredSummary(PrivacyMasker.guardSensitive(notice.summary, enabled: privacyMasked), accent: Color(red: 0.44, green: 0.86, blue: 0.94)))
                    .font(.system(size: isStandalone ? 11 : 10))
                    .foregroundStyle(.white.opacity(isStandalone ? 0.92 : 0.8))
                    .lineSpacing(2)
                    .lineLimit(isStandalone ? 4 : 1)
            }
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                if let onJump {
                    Button(action: onJump) {
                        HStack(spacing: 2.5) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8, weight: .bold))
                            Text("跳转")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.45, green: 0.88, blue: 1.0))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(Color(red: 0.28, green: 0.72, blue: 0.96).opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
                if let onPin {
                    Button(action: onPin) {
                        HStack(spacing: 2) {
                            Image(systemName: "pin")
                                .font(.system(size: 8, weight: .bold))
                            Text("钉住")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.30))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("钉入「待处理」，稍后再处理不会忘")
                }
                if isStandalone {
                    Button(action: onDismiss) {
                        Text(remainingFyiCount > 0 ? "下一条(\(remainingFyiCount))" : "知道了")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.44, green: 0.88, blue: 0.94))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(Color(red: 0.32, green: 0.82, blue: 0.92).opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                } else {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, isStandalone ? 0 : 10)
        .padding(.vertical, isStandalone ? 2 : 7)
        .background(
            Group {
                if !isStandalone {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(red: 0.32, green: 0.92, blue: 0.58).opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color(red: 0.36, green: 0.92, blue: 0.62).opacity(0.35), lineWidth: 0.8)
                        )
                }
            }
        )
    }
}

/// 额度页顶部 3 列紧凑「能量环仪表盘」（Claude / Antigravity / Codex 一眼扫清剩余量，快见底红环轻微呼吸预警）
private struct QuotaEnergyRingDeck: View {
    let quotas: [VendorQuotaItem]
    let syncingClaude: Bool
    let syncingAgy: Bool
    let syncingCodex: Bool
    let onSyncVendor: (AgentVendor) -> Void

    private let vendors: [AgentVendor] = [.claude, .antigravity, .codex]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(vendors) { vendor in
                let list = quotas.filter { $0.vendor == vendor }
                let isSyncing: Bool = {
                    switch vendor {
                    case .claude: return syncingClaude
                    case .antigravity: return syncingAgy
                    case .codex: return syncingCodex
                    }
                }()
                QuotaEnergyRingCard(
                    vendor: vendor,
                    items: list,
                    isSyncing: isSyncing,
                    onTap: { onSyncVendor(vendor) }
                )
            }
        }
    }
}

private struct QuotaEnergyRingCard: View {
    let vendor: AgentVendor
    let items: [VendorQuotaItem]
    let isSyncing: Bool
    let onTap: () -> Void
    @State private var hovering = false

    private var activeNumericItems: [VendorQuotaItem] {
        items.filter { !($0.usedPercent <= 0 && $0.valueOverrideText != nil && !($0.valueOverrideText?.contains("%") ?? false)) }
    }

    /// 优先突出最紧张（剩余最少）的有效窗口；若已全部过期则回退首项
    private var primaryItem: VendorQuotaItem? {
        let fresh = activeNumericItems.filter { !$0.isStaleReset }
        if let tightest = fresh.min(by: { $0.remainingPercent < $1.remainingPercent }) {
            return tightest
        }
        return activeNumericItems.first ?? items.first
    }

    private var secondaryItem: VendorQuotaItem? {
        guard let primary = primaryItem else { return nil }
        return activeNumericItems.first { $0.id != primary.id }
    }

    private func shortWindowTag(_ item: VendorQuotaItem) -> String {
        let norm = item.normalizedLabel
        if norm.contains("5小时") || norm.lowercased().contains("5h") { return "5h" }
        if norm.contains("7天") || norm.lowercased().contains("7d") { return "7d" }
        return norm
    }

    var body: some View {
        let primary = primaryItem
        let hasLiveValue = (primary != nil && !(primary?.isStaleReset ?? true))
        let remPct: Double = hasLiveValue ? (primary?.remainingPercent ?? 0) : 0
        let remInt = Int(remPct.rounded())
        let isCriticalLow = hasLiveValue && remPct <= 15
        let isWarnLow = hasLiveValue && remPct > 15 && remPct <= 35

        let ringColor: Color = {
            if !hasLiveValue { return Color.white.opacity(0.28) }
            if isCriticalLow { return NotchPalette.coralDanger }
            if isWarnLow { return NotchPalette.amber }
            return vendor.accentColor
        }()

        let subLineText: String = {
            guard let p = primary else { return "点击同步" }
            if p.isStaleReset { return "等待刷新" }
            let pTag = shortWindowTag(p)
            if let s = secondaryItem, !s.isStaleReset {
                return "\(pTag) · \(shortWindowTag(s))剩\(Int(s.remainingPercent.rounded()))%"
            }
            if !p.resetText.isEmpty {
                return "\(pTag) · \(p.resetText)"
            }
            return p.normalizedLabel
        }()

        Button(action: onTap) {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text(vendor.rawValue)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if isSyncing {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(NotchPalette.skyBlue)
                    } else if isCriticalLow {
                        Text("低余量")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(NotchPalette.coralDanger)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(NotchPalette.coralDanger.opacity(0.16), in: Capsule())
                    }
                }

                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.10), lineWidth: 4.5)

                    Circle()
                        .trim(from: 0, to: hasLiveValue ? max(0.03, remPct / 100.0) : 0)
                        .stroke(
                            AngularGradient(
                                gradient: Gradient(colors: [ringColor.opacity(0.75), ringColor]),
                                center: .center,
                                startAngle: .degrees(0),
                                endAngle: .degrees(360)
                            ),
                            style: StrokeStyle(lineWidth: 4.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(NotchMotion.progressDamp, value: remPct)

                    AgentMascotView(vendor: vendor, state: .idle, size: 17)
                }
                .frame(width: 46, height: 46)

                VStack(spacing: 1.5) {
                    HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                        if hasLiveValue {
                            Text("剩")
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                            Text("\(remInt)%")
                                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(isCriticalLow ? NotchPalette.coralDanger : (isWarnLow ? NotchPalette.amber : .white))
                                .contentTransition(.numericText(value: Double(remInt)))
                                .animation(NotchMotion.numericRoll, value: remInt)
                        } else {
                            Text("--%")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }

                    Text(subLineText)
                        .font(.system(size: 8.5))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity)
            .liquidGlassCard(
                cornerRadius: 12,
                fill: hovering ? NotchPalette.cardHoverBg : NotchPalette.cardBg,
                accent: isCriticalLow ? NotchPalette.coralDanger : (isWarnLow ? NotchPalette.amber : (hovering ? vendor.accentColor : nil)),
                accentStrength: isCriticalLow ? 0.13 : (isWarnLow ? 0.08 : 0.05),
                isHovering: hovering,
                isBreathing: isCriticalLow
            )
        }
        .buttonStyle(NotchSpringButtonStyle(pressedScale: 0.97))
        .onHover { hovering = $0 }
        .help("点击同步 \(vendor.rawValue) 实时额度")
    }
}

/// 按平台聚合展示的紧凑套餐配额卡（将同平台的 5h + 7天双窗口合并在一张卡内，首屏即可同时看到三端配额 + 近 30 天消耗榜）
private struct VendorQuotaGroupCard: View {
    let vendor: AgentVendor
    let items: [VendorQuotaItem]
    var isSyncing: Bool = false
    var demoPrivacyMode: Bool = false
    var onSync: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AgentMascotView(vendor: vendor, state: .idle, size: 15)
                Text(vendor.rawValue)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                if let onSync {
                    Button(action: onSync) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 8, weight: .bold))
                            Text(isSyncing ? "同步中…" : "同步")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.55, green: 0.82, blue: 1.0))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color(red: 0.42, green: 0.72, blue: 1.0).opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(NotchSpringButtonStyle())
                    .disabled(isSyncing)
                }
            }

            if items.isEmpty {
                Text("点击右上角「同步」自动从 Orca 或本机客户端拉取实时配额")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.50))
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, quota in
                    if idx > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.055))
                            .frame(height: 0.5)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(quota.normalizedLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            Text(quota.valueOverrideText ?? "\(Int(quota.usedPercent.rounded()))% 已用")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(quota.barColor)
                                .contentTransition(.numericText(value: quota.usedPercent))
                                .animation(NotchMotion.numericRoll, value: quota.usedPercent)
                        }

                        if quota.isStaleReset {
                            Capsule()
                                .fill(Color.white.opacity(0.10))
                                .frame(height: 4.5)
                        } else if !(quota.usedPercent <= 0 && quota.valueOverrideText != nil) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.10))
                                    Capsule()
                                        .fill(quota.barColor)
                                        .frame(width: max(4, geo.size.width * min(1.0, quota.usedPercent / 100.0)))
                                        .animation(NotchMotion.progressDamp, value: quota.usedPercent)
                                }
                            }
                            .frame(height: 4.5)
                        }

                        HStack(spacing: 6) {
                            let liveReset = quota.resetText
                            let foot = quota.footnoteText ?? ""
                            let combinedFoot: String = {
                                if !liveReset.isEmpty && !foot.isEmpty && !foot.contains("后重置") && !foot.contains("已过重置") {
                                    return "\(liveReset) · \(foot)"
                                }
                                if !foot.isEmpty { return foot }
                                return liveReset
                            }()
                            if !combinedFoot.isEmpty {
                                Text(PrivacyMasker.maskQuotaFootnote(combinedFoot, enabled: demoPrivacyMode))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.46))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let badge = quota.statusBadgeText, !badge.isEmpty {
                                let isLimitWarn = badge.contains("上限") || badge.contains("过期")
                                let badgeTint: Color = isLimitWarn
                                    ? NotchPalette.amber
                                    : (quota.isStaleReset ? Color.white.opacity(0.55) : quota.vendor.accentColor)
                                Text(badge)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(badgeTint)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(badgeTint.opacity(0.14), in: Capsule())
                                    .fixedSize()
                            }
                            if let pace = quota.paceInfo {
                                Text(pace.text)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(pace.color)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(pace.color.opacity(0.13), in: Capsule())
                                    .fixedSize()
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .liquidGlassCard(
            cornerRadius: 11,
            fill: hovering ? NotchPalette.cardHoverBg : NotchPalette.cardBg,
            isHovering: hovering
        )
        .onHover { hovering = $0 }
    }
}

private struct QuotaDetailCard: View {
    let quota: VendorQuotaItem

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                AgentMascotView(vendor: quota.vendor, state: .idle, size: 16)
                Text(quota.vendor.rawValue)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(quota.normalizedLabel)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer()
                Text(quota.valueOverrideText ?? "\(Int(quota.usedPercent.rounded()))% 已用")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(quota.barColor)
            }

            // 无云端百分比数据源时（如 Antigravity 无本地配额文件），不渲染容易引起误解的进度条
            if !(quota.usedPercent <= 0 && quota.valueOverrideText != nil) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(quota.barColor)
                            .frame(width: max(4, geo.size.width * min(1.0, quota.usedPercent / 100.0)))
                    }
                }
                .frame(height: 6)
            }

            HStack {
                if let note = quota.footnoteText, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                } else if !quota.resetText.isEmpty {
                    Text(quota.resetText)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                }
                Spacer()
                if let pace = quota.paceInfo {
                    Text(pace.text)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(pace.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(pace.color.opacity(0.14), in: Capsule())
                } else if let badge = quota.statusBadgeText, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(quota.vendor.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(quota.vendor.accentColor.opacity(0.14), in: Capsule())
                }
            }
        }
        .padding(11)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
    }
}

/// 近 30 天各平台 Token 消耗对比模块（支持「净消耗」与「总吞吐含缓存」滑动分段切换）
private struct MonthlyUsageSectionView: View {
    let items: [MonthlyVendorUsage]
    @State private var showTotalThroughput = false

    private func value(for item: MonthlyVendorUsage) -> Int {
        showTotalThroughput ? item.totalTokens : item.netTokens
    }

    var body: some View {
        let sorted = items.sorted { value(for: $0) > value(for: $1) }
        let sum = sorted.reduce(0) { $0 + value(for: $1) }
        let maxVal = max(1, sorted.map { value(for: $0) }.max() ?? 1)

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("近 30 天各平台 Token 消耗")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Text(sum > 0 ? "三端合计 \(AgentSessionItem.shortCount(sum)) tokens" : "正在统计近 30 天日志…")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.48))
                        .contentTransition(.numericText(value: Double(sum)))
                        .animation(NotchMotion.numericRoll, value: sum)
                }
                Spacer()
                HStack(spacing: 2) {
                    modePill("净消耗", active: !showTotalThroughput) {
                        showTotalThroughput = false
                    }
                    .liquidSlidingSegmentItem(id: false)
                    modePill("含缓存", active: showTotalThroughput) {
                        showTotalThroughput = true
                    }
                    .liquidSlidingSegmentItem(id: true)
                }
                .padding(2)
                .liquidSlidingTrack(selection: showTotalThroughput)
            }

            if sorted.isEmpty {
                Text("正在后台扫描近 30 天三端日志…")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.42))
                    .padding(.vertical, 8)
            } else {
                ForEach(sorted) { item in
                    let val = value(for: item)
                    let share = sum > 0 ? Int((Double(val) / Double(sum) * 100.0).rounded()) : 0
                    let barRatio = min(1.0, max(0.03, Double(val) / Double(maxVal)))
                    let prefix = item.isEstimated ? "~" : ""

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            AgentMascotView(vendor: item.vendor, state: .idle, size: 15)
                            Text(item.vendor.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(item.isEstimated ? "日志估算" : "精确")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(item.isEstimated ? Color(red: 0.55, green: 0.80, blue: 1.0) : Color(red: 0.36, green: 0.92, blue: 0.62))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    (item.isEstimated ? Color(red: 0.45, green: 0.72, blue: 1.0) : Color(red: 0.36, green: 0.92, blue: 0.62)).opacity(0.13),
                                    in: Capsule()
                                )
                            Spacer()
                            Text("\(prefix)\(AgentSessionItem.shortCount(val))")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(item.vendor.accentColor)
                                .contentTransition(.numericText(value: Double(val)))
                                .animation(NotchMotion.numericRoll, value: val)
                            Text("\(share)%")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .contentTransition(.numericText(value: Double(share)))
                                .animation(NotchMotion.numericRoll, value: share)
                                .frame(width: 28, alignment: .trailing)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.10))
                                Capsule()
                                    .fill(item.vendor.accentColor)
                                    .frame(width: max(5, geo.size.width * barRatio))
                                    .animation(NotchMotion.progressDamp, value: barRatio)
                            }
                        }
                        .frame(height: 5)

                        Text(item.detailNote)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.48))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .liquidGlassCard(cornerRadius: 10, fill: Color.white.opacity(0.048))
                }
            }
        }
        .padding(.top, 4)
    }

    private func modePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .white.opacity(0.60))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.16), value: active)
        }
        .buttonStyle(.plain)
    }
}

/// 上下文水位 + 原地最后一段总结 + 直接回复执行会话卡
private struct SessionRowCard: View {
    let item: AgentSessionItem
    let warnThreshold: Int
    let criticalThreshold: Int
    var isCurrentFocus: Bool = false
    var isPinned: Bool = false
    var isPendingReview: Bool = false
    var isEffectiveUnread: Bool = false
    let isDetailExpanded: Bool
    var forceRunningPreview: Bool = false
    var isJustSent: Bool = false
    var demoPrivacyMode: Bool = false
    var autoFocusTrigger: UUID? = nil
    var attachedImages: [DraftImageAttachment] = []
    @Binding var inlineReply: String
    let onJump: () -> Void
    var onTogglePin: (() -> Void)? = nil
    var onConfirmReview: (() -> Void)? = nil
    var onOpenQuestion: () -> Void = {}
    let onToggleDetail: () -> Void
    let onTypingChanged: (Bool) -> Void
    let onAttachClipboardImage: () -> Void
    let onRemoveAttachedImage: (String) -> Void
    let onOpenImage: (String) -> Void
    let onHandoff: (Bool) -> Void
    let onCompact: (Bool) -> Void
    let onStartNewSession: (Bool) -> Void
    let onSendReply: (String, Bool) -> Void
    var onInterruptReply: ((String) -> Void)? = nil

    @State private var hovering = false
    @State private var showFullReply = false
    @FocusState private var replyFocused: Bool

    private var resolvedStateText: String {
        if item.orcaNeedsYouTitle != nil { return "需拍板" }
        if effectiveState == .waitingApproval { return "待交互" }
        if effectiveState == .running { return "执行中" }
        if isPinned { return "已置顶" }
        if isPendingReview { return "待回复" }
        if isEffectiveUnread { return "已回报" }
        return item.state.rawValue
    }

    /// 运行中 / 需拍板 / 待交互卡片同时被手动钉住时，额外并排清晰标注「已置顶」，避免置顶态被高优运行状态字吞掉
    private var showPinnedOverlayTag: Bool {
        isPinned && (item.orcaNeedsYouTitle != nil || effectiveState == .waitingApproval || effectiveState == .running)
    }

    private var resolvedStateColor: Color {
        // 色码与折叠态右耳 1:1 严格对齐：🔔 需拍板/待交互 = 琥珀色；💬 待回复/待处理/已置顶 = 翡翠绿！
        if item.orcaNeedsYouTitle != nil { return NotchPalette.amber }
        if effectiveState == .waitingApproval || effectiveState == .running { return effectiveState.color }
        if isPinned || isPendingReview { return NotchPalette.emerald }
        if isEffectiveUnread { return Color(red: 0.36, green: 0.88, blue: 0.66).opacity(0.82) }
        return item.state.color
    }

    private var effectiveState: AgentRunState {
        forceRunningPreview ? .running : item.state
    }

    private var alertColor: Color {
        item.contextAlertColor(warn: warnThreshold, critical: criticalThreshold)
    }

    private var alertHint: String? {
        item.contextAlertHint(warn: warnThreshold, critical: criticalThreshold)
    }

    private var liveRecommendation: SentinelRecommendation? {
        item.effectiveRecommendation(warn: warnThreshold, critical: criticalThreshold)
    }

    private var liveSentinelLevel: String {
        item.effectiveSentinelLevel(warn: warnThreshold, critical: criticalThreshold)
    }

    /// 是否进入上下文高水位告警（≥65% 或 warn/danger 档位）
    private var isHighWaterAlert: Bool {
        item.contextPercent >= warnThreshold || liveSentinelLevel == "warn" || liveSentinelLevel == "danger"
    }

    /// 仅在当前焦点 / ≥50% 水位 / 告警 / 展开态展示通栏进度条；低水位压缩为右侧紧凑百分比
    private var showFullProgressBar: Bool {
        isCurrentFocus || isDetailExpanded || isHighWaterAlert || item.contextPercent >= 50
    }

    /// 仅在上下文告警或点开详情时展开底部完整快捷操作条与长模型名；平时收拢以减轻认知负担
    private var showSentinelActionBar: Bool {
        isDetailExpanded || isHighWaterAlert
    }

    private var isHandoffPrimary: Bool {
        liveRecommendation == .handoff
    }

    private var isCompactPrimary: Bool {
        liveRecommendation == .compact
    }

    private var isNewSessionPrimary: Bool {
        liveRecommendation == .switchSession
    }

    private func compactToolLabel(_ raw: String) -> String {
        switch raw {
        case "invoke_subagent": return "subagent"
        case "run_command": return "run_cmd"
        case "update_steps": return "steps"
        case "AskUserQuestion", "ask_question": return "等你选"
        default: return raw
        }
    }

    private func isTrivialUserPrompt(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trivial: Set<String> = [
            "可以", "好的", "好", "继续", "嗯", "行", "同意", "确认", "开始",
            "先认可", "认可", "收到", "明白", "没问题", "同意继续", "好的继续",
            "继续做", "执行", "开始吧", "ok继续", "ok", "yes", "go", "1", "2", "3", "继续下一步"
        ]
        return t.count <= 5 || trivial.contains(t)
    }

    private var cardSubtitle: (text: String, color: Color)? {
        if let ny = item.orcaNeedsYouTitle, !ny.isEmpty {
            return ("需拍板：\(ny)", Color(red: 1.0, green: 0.76, blue: 0.34))
        }
        if effectiveState == .running {
            if let sub = item.activeSubagentHint, !sub.isEmpty {
                return ("协作助手：\(sub)", Color(red: 0.45, green: 0.86, blue: 1.0))
            }
            if let recent = item.recentUserPrompt, !recent.isEmpty, !isTrivialUserPrompt(recent) {
                return ("执行：\(recent)", .white.opacity(0.56))
            }
            if let tool = item.currentTool, !tool.isEmpty {
                return ("正在调用 \(compactToolLabel(tool))…", Color(red: 0.45, green: 0.86, blue: 1.0))
            }
            if !item.statusDetail.isEmpty {
                return (item.statusDetail, .white.opacity(0.56))
            }
            if let summary = item.conciseSummaryLine, !summary.isEmpty {
                return ("上轮：\(summary)", .white.opacity(0.52))
            }
            return ("正在处理本轮任务…", .white.opacity(0.52))
        }
        if let summary = item.conciseSummaryLine, !summary.isEmpty {
            if item.recentUserPrompt == nil || isTrivialUserPrompt(item.recentUserPrompt ?? "") || item.orcaUnread || isPendingReview {
                return ("结论：\(summary)", .white.opacity(0.62))
            }
        }
        if let recent = item.recentUserPrompt, !recent.isEmpty, !isTrivialUserPrompt(recent) {
            return ("最近：\(recent)", .white.opacity(0.46))
        }
        if let summary = item.conciseSummaryLine, !summary.isEmpty {
            return ("结论：\(summary)", .white.opacity(0.56))
        }
        if let recent = item.recentUserPrompt, !recent.isEmpty {
            return ("最近：\(recent)", .white.opacity(0.46))
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 第一行：活体像素小人(带 Orca 青蓝宿主点) + 固定会话主标题 + 智能副标题 + 状态 + 展开箭头
            HStack(alignment: .center, spacing: 6) {
                Button(action: onJump) {
                    HStack(alignment: .center, spacing: 6) {
                        ZStack(alignment: .bottomTrailing) {
                            AgentMascotView(vendor: item.vendor, state: effectiveState, size: 22)
                            if item.isOrcaSession {
                                OrcaBrandBadgeView(size: 10)
                                    .offset(x: 2, y: 2)
                            }
                        }

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                if isCurrentFocus {
                                    Text("当前")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1.5)
                                        .background(NotchPalette.orcaCyan, in: RoundedRectangle(cornerRadius: 4))
                                        .fixedSize()
                                }

                                let displayTitle = PrivacyMasker.maskSessionTitle(item.title, seed: item.id, isBot: item.orcaIsBot, isBotHome: item.orcaIsBotHome, enabled: demoPrivacyMode)
                                Text(displayTitle)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .layoutPriority(1)

                                if let orcaBadge = item.orcaBadgeText, !orcaBadge.isEmpty {
                                    let maskedBadge = PrivacyMasker.maskBadge(orcaBadge, seed: item.id, isBot: item.orcaIsBot, isBotWorker: item.orcaIsBotWorker, enabled: demoPrivacyMode)
                                    Text(NotchCopyNormalizer.compactBadgeDisplay(maskedBadge, maxDisplayChars: 20))
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(
                                            item.orcaIsBotWorker
                                                ? .white.opacity(0.55)
                                                : (item.orcaIsBot ? Color(red: 0.44, green: 0.90, blue: 0.98) : Color(red: 0.62, green: 0.84, blue: 1.0))
                                        )
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            (item.orcaIsBotWorker ? Color.white.opacity(0.08) : Color(red: 0.28, green: 0.68, blue: 0.96).opacity(0.14)),
                                            in: RoundedRectangle(cornerRadius: 4.5)
                                        )
                                        .lineLimit(1)
                                        .fixedSize()
                                        .layoutPriority(2)
                                        .help(maskedBadge)
                                } else if let branch = item.gitBranch, !branch.isEmpty {
                                    let maskedBranch = PrivacyMasker.maskBranch(branch, enabled: demoPrivacyMode)
                                    Text(NotchCopyNormalizer.compactBadgeDisplay(maskedBranch, maxDisplayChars: 18))
                                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.65, green: 0.78, blue: 1.0))
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1.5)
                                        .background(Color(red: 0.45, green: 0.65, blue: 1.0).opacity(0.13), in: RoundedRectangle(cornerRadius: 4.5))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .layoutPriority(2)
                                        .help(maskedBranch)
                                }

                                if item.compactCount > 0 {
                                    Text("压×\(item.compactCount)")
                                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(item.compactCount >= 2 ? Color(red: 1.0, green: 0.62, blue: 0.32) : .white.opacity(0.55))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                        .fixedSize()
                                }
                            }

                            if let sub = cardSubtitle {
                                Text(PrivacyMasker.maskSubtitle(sub.text, seed: item.id, enabled: demoPrivacyMode))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(sub.color)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击直接跳转到此会话（也可点下方「↗ 跳转」按钮）")

                if effectiveState == .running {
                    LiveWaveformView(color: item.vendor.accentColor, active: true, height: 10, ambientGlow: true)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }

                if let tool = item.currentTool, !tool.isEmpty {
                    let isWaiting = (effectiveState == .waitingApproval)
                    let pillTint = isWaiting ? Color(red: 1.0, green: 0.72, blue: 0.28) : Color(red: 0.42, green: 0.94, blue: 0.62)
                    let pillBg = isWaiting ? Color(red: 1.0, green: 0.68, blue: 0.24).opacity(0.18) : Color(red: 0.32, green: 0.92, blue: 0.55).opacity(0.14)
                    if isWaiting && !item.pendingQuestions.isEmpty {
                        Button(action: onOpenQuestion) {
                            Text(compactToolLabel(tool))
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(pillTint)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(pillBg, in: RoundedRectangle(cornerRadius: 4))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("点击打开交互问答卡直接选择")
                    } else {
                        Text(compactToolLabel(tool))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(pillTint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(pillBg, in: RoundedRectangle(cornerRadius: 4))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 96)
                    }
                }

                HStack(spacing: 3.5) {
                    if item.orcaNeedsYouTitle != nil || effectiveState == .waitingApproval {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(NotchPalette.amber)
                    } else if isPendingReview && effectiveState != .running {
                        Image(systemName: "bubble.left.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(NotchPalette.emerald)
                    }
                    Text(resolvedStateText)
                        .font(.system(size: 9.5, weight: (item.orcaNeedsYouTitle != nil || isEffectiveUnread || isPendingReview || isPinned) ? .semibold : .medium))
                        .foregroundStyle(resolvedStateColor)
                        .fixedSize()
                    if showPinnedOverlayTag {
                        Text("已置顶")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(NotchPalette.amber)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(NotchPalette.amber.opacity(0.16), in: Capsule())
                            .fixedSize()
                    }
                }

                if !showFullProgressBar {
                    HStack(spacing: 3) {
                        Text("\(item.contextPercent)%")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(alertColor.opacity(0.82))
                            .contentTransition(.numericText(value: Double(item.contextPercent)))
                            .animation(NotchMotion.numericRoll, value: item.contextPercent)
                        if !showSentinelActionBar {
                            Text("·")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.white.opacity(0.24))
                            Text(relativeTime(item.lastActivity))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.38))
                        }
                    }
                    .fixedSize()
                }

                if let onConfirmReview, effectiveState != .running {
                    let isNeedsYouRow = (item.orcaNeedsYouTitle != nil)
                    let btnColor = isNeedsYouRow ? NotchPalette.amber : Color(red: 0.42, green: 0.94, blue: 0.66)
                    Button(action: onConfirmReview) {
                        HStack(spacing: 2.5) {
                            Image(systemName: isNeedsYouRow ? "bell.slash" : "checkmark")
                                .font(.system(size: 8, weight: .bold))
                            Text(isNeedsYouRow ? "暂缓" : "确认")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(btnColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(btnColor.opacity(0.14), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [btnColor.opacity(0.32), btnColor.opacity(0.06)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.55
                                )
                        )
                    }
                    .buttonStyle(NotchSpringButtonStyle())
                    .fixedSize()
                    .layoutPriority(3)
                    .help(isNeedsYouRow ? "从灵动岛暂缓该拍板提醒（不改 Orca 状态，有新进展自动复现）" : "确认已阅/完成，从「待处理」清单移除（AI 再次发问会自动重新出现）")
                }

                if let onTogglePin {
                    Button(action: onTogglePin) {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(
                                isPinned
                                    ? Color(red: 1.0, green: 0.78, blue: 0.30)
                                    : .white.opacity(hovering || isDetailExpanded ? 0.68 : 0.24)
                            )
                            .frame(width: 20, height: 20)
                            .background(
                                isPinned
                                    ? Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.18)
                                    : Color.white.opacity(hovering || isDetailExpanded ? 0.08 : 0.03),
                                in: Circle()
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(isPinned ? "已钉入「待处理」，点击取消钉住" : "手动钉入「待处理」，不会自动消失")
                }

                if !showSentinelActionBar {
                    Button(action: onJump) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color(red: 0.45, green: 0.88, blue: 1.0))
                            .frame(width: 20, height: 20)
                            .background(Color(red: 0.28, green: 0.72, blue: 0.96).opacity(hovering ? 0.24 : 0.14), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(item.isOrcaSession ? "一键跳转到 Orca 对应标签页/Bot" : "一键切回该 \(item.vendor.rawValue) 窗口")
                }

                Button(action: onToggleDetail) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .rotationEffect(.degrees(isDetailExpanded ? 180 : 0))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(isDetailExpanded ? "收起详情" : "展开最后一段总结、直接回复与摘要/压缩/新会话")
            }

            // 第二行：Agent 任务清单进度条
            if let progress = item.taskProgress {
                HStack(spacing: 7) {
                    Text("\(progress.completedCount)/\(progress.total)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.46, green: 0.78, blue: 1.0))

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.10))
                            Capsule()
                                .fill(Color(red: 0.46, green: 0.78, blue: 1.0))
                                .frame(width: max(3, geo.size.width * progress.ratio))
                        }
                    }
                    .frame(width: 56, height: 4)

                    if let active = progress.activeTitle {
                        Text(active)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }

            // 第三行：校准后的上下文水位条（仅焦点 / ≥50% / 告警 / 展开态展示，平滑阻尼 + 数字滚跳）
            if showFullProgressBar {
                HStack(spacing: 7) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.10))
                            Capsule()
                                .fill(alertColor)
                                .frame(width: max(3, geo.size.width * item.contextRatio))
                                .animation(NotchMotion.progressDamp, value: item.contextRatio)
                        }
                    }
                    .frame(height: 4.5)

                    Text("\(item.contextPercent)%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(alertColor)
                        .contentTransition(.numericText(value: Double(item.contextPercent)))
                        .animation(NotchMotion.numericRoll, value: item.contextPercent)
                        .frame(width: 32, alignment: .trailing)
                        .fixedSize()

                    Text(item.formattedTokens)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.46))
                        .fixedSize()

                    if !showSentinelActionBar {
                        Text("· \(relativeTime(item.lastActivity))")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.36))
                            .fixedSize()
                    }

                    if let hint = alertHint {
                        Text(hint)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(alertColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(alertColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                            .fixedSize()
                    }
                }
            }

            // 第四行：按需露齿——仅在上下文告警（≥65%）或点开详情（⌄）时展示完整快捷操作条与模型名
            if showSentinelActionBar {
                sentinelActionBar
            }

            // 原地展开详情区：工具轨迹 + 最后一段总结/全文 + 灵动岛直接回复框
            if isDetailExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)

                    // 工具调用轨迹（时间正序：旧 → 新）
                    if !item.recentTools.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Array(item.recentTools.enumerated()), id: \.offset) { idx, tool in
                                    if idx > 0 {
                                        Text("→")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.30))
                                    }
                                    Text(compactToolLabel(tool))
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(idx == item.recentTools.count - 1 ? Color(red: 0.56, green: 0.88, blue: 1.0) : .white.opacity(0.72))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.white.opacity(idx == item.recentTools.count - 1 ? 0.12 : 0.07), in: RoundedRectangle(cornerRadius: 4))
                                }
                            }
                        }
                    }

                    // 最后一段核心总结（可一键切换完整回复）
                    if let summary = item.lastSummaryParagraph, !summary.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(showFullReply ? "最新完整回复" : "最新回复 · 智能摘要")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.5))
                                Spacer()
                                if let full = item.latestReply, full.count > summary.count + 20 {
                                    Button(showFullReply ? "只看总结" : "展开全文") {
                                        showFullReply.toggle()
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Color(red: 0.52, green: 0.80, blue: 1.0))
                                }
                            }

                            Group {
                                if showFullReply {
                                    Text(renderMarkdownDisplay(PrivacyMasker.maskReplyBody(item.latestReply ?? summary, seed: item.id, enabled: demoPrivacyMode)))
                                } else {
                                    Text(PrivacyMasker.maskReplyBody(summary, seed: item.id, enabled: demoPrivacyMode))
                                }
                            }
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }

                    // 已附带截图预览条（与下方文字输入共存）
                    if !attachedImages.isEmpty {
                        DraftImageStrip(
                            attachments: attachedImages,
                            onOpen: onOpenImage,
                            onRemove: onRemoveAttachedImage
                        )
                    }

                    // 灵动岛内直接回复 / 执行输入条（支持 ⇧⏎ 换行、⏎ 发送、⌘V 贴图与文字共存）
                    HStack(alignment: .bottom, spacing: 5) {
                        Button {
                            onAttachClipboardImage()
                        } label: {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(attachedImages.isEmpty ? .white.opacity(0.75) : Color(red: 0.72, green: 0.80, blue: 1.0))
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(attachedImages.isEmpty ? 0.10 : 0.18), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("附带剪贴板截图（也可直接在输入框按 ⌘V 贴图，与文字一起发送）")

                        let shownInlineTitle = PrivacyMasker.maskSessionTitle(item.title, seed: item.id, isBot: item.orcaIsBot, isBotHome: item.orcaIsBotHome, enabled: demoPrivacyMode)
                        MultilineReplyInput(
                            placeholder: item.isOrcaSession
                                ? "发给 Orca「\(truncatedMenuLabel(shownInlineTitle, maxChars: 16))」· 不切窗 ⏎发送…"
                                : "回复 \(item.vendor.rawValue)（⇧⏎ 换行 · ⌘V 贴图 · ⏎ 发送）…",
                            text: $inlineReply,
                            accentColor: Color(red: 0.36, green: 0.94, blue: 0.58),
                            backgroundOpacity: 0.50,
                            minHeight: 24,
                            maxHeight: 82,
                            autoFocusTrigger: autoFocusTrigger,
                            onFocusChanged: { focused in
                                onTypingChanged(focused)
                            },
                            onPasteImage: {
                                if DirectReplyExecutor.clipboardHasImageWithoutPlainText() {
                                    onAttachClipboardImage()
                                    return true
                                }
                                return false
                            },
                            onSubmit: {
                                let t = inlineReply.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !t.isEmpty || !attachedImages.isEmpty {
                                    onTypingChanged(false)
                                    onSendReply(t, true)
                                }
                            }
                        )

                        let canSendInline = !inlineReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachedImages.isEmpty
                        Button {
                            let t = inlineReply.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !t.isEmpty || !attachedImages.isEmpty {
                                onTypingChanged(false)
                                onSendReply(t, true)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                if isJustSent {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                Text(
                                    isJustSent
                                        ? "已发送"
                                        : (attachedImages.isEmpty ? (item.isOrcaSession && effectiveState == .running ? "排队发" : "发送执行") : "图文发送")
                                )
                                .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle((canSendInline || isJustSent) ? .black : .white.opacity(0.45))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                (canSendInline || isJustSent) ? NotchPalette.emerald : Color.white.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .scaleEffect(isJustSent ? 1.05 : 1.0)
                            .animation(NotchMotion.pressFeedback, value: isJustSent)
                        }
                        .buttonStyle(NotchSpringButtonStyle())
                        .disabled(!canSendInline && !isJustSent)

                        if let onInterruptReply, effectiveState == .running {
                            let canInterrupt = !inlineReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            Button {
                                let t = inlineReply.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !t.isEmpty {
                                    onTypingChanged(false)
                                    onInterruptReply(t)
                                }
                            } label: {
                                Text("插话")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(canInterrupt ? .black : .white.opacity(0.45))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(
                                        canInterrupt ? Color(red: 1.0, green: 0.72, blue: 0.28) : Color.white.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canInterrupt)
                            .help("使用 orca agent send --now 立即中途纠偏")
                        } else {
                            Button {
                                onSendReply("继续下一步", true)
                            } label: {
                                Text("继续")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .clipped()
        .padding(.horizontal, 11)
        .padding(.vertical, showSentinelActionBar ? 8.5 : 7)
        .liquidGlassCard(
            cornerRadius: 11,
            fill: isCurrentFocus
                ? Color(red: 0.24, green: 0.72, blue: 0.92).opacity(hovering || isDetailExpanded ? 0.13 : 0.085)
                : (hovering || isDetailExpanded ? NotchPalette.cardHoverBg : NotchPalette.cardBg),
            accent: isCurrentFocus
                ? NotchPalette.orcaCyan
                : (item.orcaNeedsYouTitle != nil || effectiveState == .waitingApproval
                    ? NotchPalette.amber
                    : (liveSentinelLevel == "danger"
                        ? NotchPalette.coralDanger
                        : (isPendingReview || isPinned
                            ? NotchPalette.emerald
                            : nil))),
            accentStrength: isCurrentFocus
                ? 0.10
                : ((item.orcaNeedsYouTitle != nil || liveSentinelLevel == "danger" || isPendingReview) ? 0.09 : 0.0),
            isHovering: hovering || isDetailExpanded,
            isBreathing: item.orcaNeedsYouTitle != nil
                || effectiveState == .waitingApproval
                || liveSentinelLevel == "danger"
                || (isPendingReview && isEffectiveUnread)
        )
        .onHover { hovering = $0 }
        .animation(NotchMotion.cardFlow, value: effectiveState)
        .animation(NotchMotion.cardFlow, value: isPinned)
    }

    /// 顶部一键跳转 + 通用上下文快捷操作条（摘要 / 压缩 / 新会话）+ 右侧精简元信息（模型 · 活跃时间）
    private var sentinelActionBar: some View {
        HStack(spacing: 5) {
            Button(action: onJump) {
                sentinelPill(
                    icon: "arrow.up.right",
                    title: isCurrentFocus ? "定位" : "跳转",
                    fg: isCurrentFocus ? Color(red: 0.56, green: 0.88, blue: 1.0) : Color(red: 0.44, green: 0.90, blue: 1.0),
                    bg: isCurrentFocus ? Color(red: 0.28, green: 0.72, blue: 0.96).opacity(0.14) : Color(red: 0.28, green: 0.72, blue: 0.96).opacity(0.20),
                    bold: !isCurrentFocus
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(item.isOrcaSession ? "一键跳转到 Orca 对应工作区与具体标签页/Bot" : "一键切回该 \(item.vendor.rawValue) 窗口")

            Menu {
                Button(item.isOrcaSession ? "⚡ 直接发给 Orca 生成摘要" : "⚡ 直接发给 \(item.vendor.rawValue) 生成摘要") { onHandoff(true) }
                Button("📋 仅复制交接摘要指令") { onHandoff(false) }
            } label: {
                sentinelPill(
                    icon: "doc.text",
                    title: "摘要",
                    fg: isHandoffPrimary ? .black : .white.opacity(0.88),
                    bg: isHandoffPrimary ? alertColor : Color.white.opacity(0.10),
                    bold: isHandoffPrimary
                )
            } primaryAction: {
                onHandoff(true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("左键直接发送指令生成结构化交接摘要；长按可仅复制")

            Menu {
                Button(item.isOrcaSession ? "⚡ 直接发给 Orca 压缩" : "⚡ 直接发给 \(item.vendor.rawValue) 窗口压缩") { onCompact(true) }
                Button("📋 仅复制压缩指令") { onCompact(false) }
            } label: {
                sentinelPill(
                    icon: "arrow.down.right.and.arrow.up.left",
                    title: "压缩",
                    fg: isCompactPrimary ? .black : .white.opacity(0.78),
                    bg: isCompactPrimary ? Color(red: 0.45, green: 0.80, blue: 1.0) : Color.white.opacity(0.09),
                    bold: isCompactPrimary
                )
            } primaryAction: {
                onCompact(true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("左键直接发送 /compact 自动压缩；长按可仅复制（\(item.compactNonRecommendedTip)）")

            Menu {
                Button("✨ 自动开新会话并携带摘要接续") { onStartNewSession(true) }
                Button("📋 仅复制新会话接续词") { onStartNewSession(false) }
            } label: {
                sentinelPill(
                    icon: "bolt.fill",
                    title: "新会话",
                    fg: isNewSessionPrimary ? .black : Color(red: 0.42, green: 0.92, blue: 0.65),
                    bg: isNewSessionPrimary ? Color(red: 0.36, green: 0.94, blue: 0.58) : Color(red: 0.36, green: 0.94, blue: 0.58).opacity(0.14),
                    bold: isNewSessionPrimary
                )
            } primaryAction: {
                onStartNewSession(true)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("左键自动在 \(item.isOrcaSession ? "Orca" : item.vendor.rawValue) 新开干净会话并携带当前摘要接续；长按可仅复制")

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Text(item.model)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(.white.opacity(0.22))
                Text(relativeTime(item.lastActivity))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.36))
                    .lineLimit(1)
            }
        }
        .padding(.top, 1)
    }

    private func sentinelPill(icon: String, title: String, fg: Color, bg: Color, bold: Bool) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 8.5, weight: .semibold))
            Text(title)
                .font(.system(size: 9.5, weight: bold ? .bold : .medium))
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func relativeTime(_ date: Date) -> String {
        let secs = max(0, Int(Date().timeIntervalSince(date)))
        if secs < 60 { return "\(secs)s前" }
        if secs < 3600 { return "\(secs / 60)m前" }
        return "\(secs / 3600)h前"
    }
}
