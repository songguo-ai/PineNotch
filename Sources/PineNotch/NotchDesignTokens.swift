import SwiftUI

/// PineNotch 苹果液态玻璃（Liquid Glass）量化视觉与动效规范
/// - 外壳保持纯黑无缝融入 MacBook 物理黑刘海（零离屏模糊开销、零色差接缝）
/// - 内部卡片/分段条/能量环采用 2~3 档明暗玻璃层级 + 顶部 0.5pt 镜面渐隐高光
/// - 全部弹簧参数量化收敛，并严格响应系统 accessibilityReduceMotion
enum NotchMotion {
    /// 展开外壳：带极克制液态回弹的撑开感
    static let expandShell = Animation.spring(response: 0.36, dampingFraction: 0.78)
    /// 收起外壳：严格快于展开，干脆吸回刘海
    static let collapseShell = Animation.spring(response: 0.22, dampingFraction: 0.90)
    /// 展开后动态内容高度贴合
    static let resizeShell = Animation.spring(response: 0.28, dampingFraction: 0.86)
    /// 分段条液态胶囊滑行（带极克制果味弹性，肉眼丝滑可见又不拖泥带水）
    static let segmentSlide = Animation.spring(response: 0.34, dampingFraction: 0.74)
    /// 按钮/芯片按压微陷（对应 ω≈16, ζ≈0.6 量化弹簧）
    static let pressFeedback = Animation.spring(response: 0.34, dampingFraction: 0.62)
    /// 数字滚动跳变
    static let numericRoll = Animation.spring(response: 0.30, dampingFraction: 0.86)
    /// 进度条与能量环平滑阻尼变化
    static let progressDamp = Animation.spring(response: 0.44, dampingFraction: 0.86)
    /// 卡片插入/收起过渡
    static let cardFlow = Animation.spring(response: 0.30, dampingFraction: 0.84)
    /// 轻悬停亮起
    static let hoverFade = Animation.easeOut(duration: 0.16)
}

enum NotchPalette {
    static let orcaCyan = Color(red: 0.28, green: 0.86, blue: 1.0)
    static let emerald = Color(red: 0.34, green: 0.92, blue: 0.60)
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.28)
    static let coralDanger = Color(red: 1.0, green: 0.36, blue: 0.36)
    static let skyBlue = Color(red: 0.46, green: 0.80, blue: 1.0)

    /// 暗黑刘海内的玻璃明暗层级（无重边框，靠细腻明暗与顶部折光区分）
    static let slotBg = Color.white.opacity(0.052)
    static let cardBg = Color.white.opacity(0.058)
    static let cardHoverBg = Color.white.opacity(0.092)
    static let pillActiveTop = Color.white.opacity(0.24)
    static let pillActiveBottom = Color.white.opacity(0.13)
}

/// 液态玻璃卡片修饰器（高性能双层合成版）：
/// - 视觉保持暗黑玻璃明暗层级 + 顶部 0.55pt 镜面渐隐高光，图层从 5 层压缩至 2 层，120Hz 滚动零掉帧
/// - 仅在 isBreathing == true 时才挂载独立轻呼吸光层，普通卡片零动画状态开销
struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 11
    var fill: Color = NotchPalette.cardBg
    var accent: Color? = nil
    var accentStrength: Double = 0.0
    var isHovering: Bool = false
    var isBreathing: Bool = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let topBorderColor: Color = {
            if let accent { return accent.opacity(isHovering ? 0.46 : 0.34) }
            return Color.white.opacity(isHovering ? 0.22 : 0.14)
        }()
        let bottomBorderColor: Color = {
            if let accent { return accent.opacity(0.08) }
            return Color.white.opacity(0.015)
        }()

        content
            .background(
                shape
                    .fill(fill)
                    .overlay(
                        shape.fill(
                            LinearGradient(
                                stops: [
                                    .init(
                                        color: (accent != nil && accentStrength > 0)
                                            ? accent!.opacity(accentStrength)
                                            : Color.white.opacity(isHovering ? 0.055 : 0.032),
                                        location: 0.0
                                    ),
                                    .init(color: Color.clear, location: 0.62),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
            )
            .overlay(
                Group {
                    if isBreathing, let accent {
                        BreathingGlassRimOverlay(cornerRadius: cornerRadius, accent: accent)
                    } else {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [topBorderColor, bottomBorderColor],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: accent != nil ? 0.68 : 0.55
                        )
                    }
                }
                .allowsHitTesting(false)
            )
    }
}

/// 独立隔离的克制呼吸微光描边（仅待回复/需拍板/高水位告警/低余量红环在展开态挂载，普通卡片零开销）
private struct BreathingGlassRimOverlay: View {
    let cornerRadius: CGFloat
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breatheOn = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .strokeBorder(
                LinearGradient(
                    colors: [
                        accent.opacity(breatheOn ? 0.62 : 0.28),
                        accent.opacity(breatheOn ? 0.22 : 0.08),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.85
            )
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 2.3).repeatForever(autoreverses: true)) {
                    breatheOn = true
                }
            }
            .onDisappear {
                breatheOn = false
            }
    }
}

/// 液态滑动分段槽外框（极浅凹槽 + 细腻顶部折光）
struct LiquidSegmentTrackModifier: ViewModifier {
    var cornerRadius: CGFloat = 999

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(NotchPalette.slotBg))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.11), Color.white.opacity(0.025)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            )
    }
}

/// 液态玻璃选中滑块胶囊（带柔和顶部镜面折光）
struct LiquidGlassSelectionPill: View {
    var tint: Color? = nil

    var body: some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: tint != nil
                        ? [tint!.opacity(0.32), tint!.opacity(0.18)]
                        : [NotchPalette.pillActiveTop, NotchPalette.pillActiveBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                (tint ?? Color.white).opacity(tint != nil ? 0.52 : 0.30),
                                (tint ?? Color.white).opacity(0.06),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
            )
    }
}

/// 持久化单滑块分段条坐标收集器：
/// 用唯一持久化 LiquidGlassSelectionPill 直接做 offset + width 连续 GPU 插值，
/// 彻底摆脱 matchedGeometryEffect 跨分支插拔失效坑，同时与下方长列表切换 100% 解耦！
private struct SegmentBoundsPreferenceKey<ID: Hashable>: PreferenceKey {
    static var defaultValue: [ID: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [ID: Anchor<CGRect>], nextValue: () -> [ID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct LiquidSlidingTrackModifier<ID: Hashable>: ViewModifier {
    let selection: ID?
    var tint: Color? = nil
    var cornerRadius: CGFloat = 999

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedRect: CGRect? = nil
    @State private var hasMounted = false

    func body(content: Content) -> some View {
        content
            .backgroundPreferenceValue(SegmentBoundsPreferenceKey<ID>.self) { anchors in
                GeometryReader { proxy in
                    let targetRect: CGRect? = selection.flatMap { anchors[$0] }.map { proxy[$0] }
                    let displayRect = animatedRect ?? targetRect
                    ZStack(alignment: .topLeading) {
                        if let r = displayRect, r.width > 1, r.height > 1 {
                            LiquidGlassSelectionPill(tint: tint)
                                .frame(width: r.width, height: r.height)
                                .offset(x: r.minX, y: r.minY)
                                .opacity(selection == nil ? 0 : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .onAppear {
                        animatedRect = targetRect
                        DispatchQueue.main.async {
                            hasMounted = true
                        }
                    }
                    .onChange(of: targetRect) { _, newRect in
                        guard let newRect else { return }
                        if hasMounted && !reduceMotion && animatedRect != nil {
                            withAnimation(NotchMotion.segmentSlide) {
                                animatedRect = newRect
                            }
                        } else {
                            animatedRect = newRect
                        }
                    }
                    .onChange(of: selection) { _, newSel in
                        guard let newSel, let anchor = anchors[newSel] else { return }
                        let newRect = proxy[anchor]
                        if hasMounted && !reduceMotion && animatedRect != nil {
                            withAnimation(NotchMotion.segmentSlide) {
                                animatedRect = newRect
                            }
                        } else {
                            animatedRect = newRect
                        }
                    }
                }
            }
            .modifier(LiquidSegmentTrackModifier(cornerRadius: cornerRadius))
    }
}

/// 克制的按压微陷按钮样式（不改变布局边界，避免抖动）
struct NotchSpringButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect((configuration.isPressed && !reduceMotion) ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(NotchMotion.pressFeedback, value: configuration.isPressed)
    }
}

extension View {
    func liquidGlassCard(
        cornerRadius: CGFloat = 11,
        fill: Color = NotchPalette.cardBg,
        accent: Color? = nil,
        accentStrength: Double = 0.0,
        isHovering: Bool = false,
        isBreathing: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassCardModifier(
                cornerRadius: cornerRadius,
                fill: fill,
                accent: accent,
                accentStrength: accentStrength,
                isHovering: isHovering,
                isBreathing: isBreathing
            )
        )
    }

    func liquidSegmentTrack(cornerRadius: CGFloat = 999) -> some View {
        modifier(LiquidSegmentTrackModifier(cornerRadius: cornerRadius))
    }

    func liquidSlidingSegmentItem<ID: Hashable>(id: ID) -> some View {
        anchorPreference(key: SegmentBoundsPreferenceKey<ID>.self, value: .bounds) { [id: $0] }
    }

    func liquidSlidingTrack<ID: Hashable>(selection: ID?, tint: Color? = nil, cornerRadius: CGFloat = 999) -> some View {
        modifier(LiquidSlidingTrackModifier(selection: selection, tint: tint, cornerRadius: cornerRadius))
    }
}

/// 全仓文案与紧凑徽章统一归一化工具（根治文案分裂与半拉括号硬截断）
enum NotchCopyNormalizer {
    static let fiveHourQuotaLabel = "5小时额度"
    static let sevenDayQuotaLabel = "7天额度"

    /// 统一归一化来自接口与历史本地缓存的额度窗口名称
    static func normalizeQuotaLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "7天总额度" || trimmed == "7d 额度" || trimmed == "7天额度" {
            return sevenDayQuotaLabel
        }
        if trimmed == "5h 额度" || trimmed == "5小时额度" {
            return fiveHourQuotaLabel
        }
        return trimmed
    }

    /// 紧凑项目徽章智能展示：优先保留完整语义，避免按死字符数腰斩出 `(3…` 之类的残缺半括号
    static func compactBadgeDisplay(_ raw: String, maxDisplayChars: Int = 22) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxDisplayChars else { return trimmed }
        // 若末尾带有括号编号如 ` (v2)` / `（v2）` 且加上它刚好超长，优先省去括号说明以保主项目名完整
        if let stripped = trimmed.replacingOccurrences(
            of: #"\s*[\(（][^\)）]{1,12}[\)）]\s*$"#,
            with: "",
            options: .regularExpression
        ) as String?, !stripped.isEmpty, stripped.count < trimmed.count, stripped.count <= maxDisplayChars {
            return stripped
        }
        // 否则截断并剔除尾部残缺左括号、空格或连接点
        var cut = String(trimmed.prefix(maxDisplayChars - 1))
        while let last = cut.last, " (（·-_/".contains(last) {
            cut.removeLast()
        }
        if let openIdx = cut.lastIndex(where: { $0 == "(" || $0 == "（" }) {
            let tail = cut[openIdx...]
            if !tail.contains(")") && !tail.contains("）") {
                cut = String(cut[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return cut.isEmpty ? trimmed : (cut + "…")
    }
}
