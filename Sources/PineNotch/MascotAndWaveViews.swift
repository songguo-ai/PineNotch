import SwiftUI

/// 拟人化微动效数学原语（纯函数，零状态分配，打破机械正弦感）
private enum MascotMotion {
    static func hash01(_ n: Int, seed: UInt64 = 0) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &+ 0x9E3779B97F4A7C15 &+ seed &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        x = x ^ (x >> 31)
        return Double(x % 1_000_000) / 1_000_000
    }

    /// 自然眨眼信号：1=睁眼，0=闭眼，含随机间隔与约 20% 概率的“连眨两下”
    static func blink(_ t: Double, seed: UInt64 = 0) -> CGFloat {
        let slotLength = 3.8
        let slot = Int(floor(t / slotLength))
        let start = slotLength * (0.15 + 0.6 * hash01(slot, seed: seed))
        let local = t - Double(slot) * slotLength

        func lid(_ dt: Double) -> CGFloat {
            guard dt >= 0, dt < 0.14 else { return 1 }
            let p = dt / 0.14
            return CGFloat(p < 0.4 ? 1 - (p / 0.4) : (p - 0.4) / 0.6)
        }

        var open = lid(local - start)
        if hash01(slot, seed: seed ^ 0xB11) < 0.20 {
            open = min(open, lid(local - start - 0.22))
        }
        return open
    }

    /// 偶发行为包络（如思考停顿、歪头扫描、灵感火花），返回 0→1→0 平滑包络
    static func quirk(_ t: Double, cycle: Double, duration: Double, seed: UInt64) -> CGFloat {
        let slot = Int(floor(t / cycle))
        guard hash01(slot, seed: seed ^ 0x9D2C) > 0.22 else { return 0 }
        let start = cycle * (0.18 + 0.52 * hash01(slot, seed: seed))
        let local = t - Double(slot) * cycle - start
        guard local >= 0, local < duration else { return 0 }
        return CGFloat(sin((local / duration) * .pi))
    }

    /// 拟人化敲击节拍：按时间槽带随机停顿（爆发连击 + 短暂换气）
    static func typingStroke(_ t: Double, cadence: Double, seed: UInt64) -> (active: Bool, slot: Int) {
        let slot = Int(floor(t / cadence))
        let burst = hash01(slot / 5, seed: seed ^ 0x42) > 0.18
        let hit = burst && hash01(slot, seed: seed) > 0.22
        return (hit, slot)
    }

    /// 水母推进式非线性曲线：慢蓄力(0..0.38) → 爆发推进(0.38..0.60) → 轻盈滑翔(0.60..1.0)
    static func jellyfishPulse(_ t: Double, period: Double = 1.65) -> (thrust: CGFloat, lift: CGFloat) {
        let p = (t / period).truncatingRemainder(dividingBy: 1.0)
        if p < 0.38 {
            // 蓄力收缩
            let u = p / 0.38
            let ease = CGFloat(0.5 - 0.5 * cos(u * .pi))
            return (-ease * 0.75, ease * 0.55)
        } else if p < 0.60 {
            // 瞬间向外蹬开推进，身体上跃
            let u = (p - 0.38) / 0.22
            let ease = CGFloat(sin(u * .pi * 0.5))
            return (-0.75 + ease * 1.85, 0.55 - ease * 1.85)
        } else {
            // 滑翔回落，触角自然舒展
            let u = (p - 0.60) / 0.40
            let ease = CGFloat(0.5 - 0.5 * cos(u * .pi))
            return (1.10 * (1.0 - ease), -1.30 * (1.0 - ease))
        }
    }
}

/// 独立隔离的三端高辨识度活体吉祥物视图：
/// - 仅在 running / waitingApproval 时局部启用 12fps Canvas 渲染，绝不触发外层重排
/// - 每个角色拥有 3 套交替拟人剧本，避免单一机械循环
struct AgentMascotView: View {
    let vendor: AgentVendor
    let state: AgentRunState
    var size: CGFloat = 20
    var lowPower: Bool = false

    private var isAnimated: Bool {
        state == .running || state == .waitingApproval
    }

    var body: some View {
        Group {
            if isAnimated {
                TimelineView(.periodic(from: .now, by: lowPower ? 0.85 : 0.32)) { ctx in
                    drawFrame(time: ctx.date.timeIntervalSinceReferenceDate)
                }
            } else {
                drawFrame(time: 0)
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func drawFrame(time t: Double) -> some View {
        Canvas { ctx, sz in
            switch vendor {
            case .claude:
                drawClawd(ctx, size: sz, state: state, t: t)
            case .codex:
                drawCodex(ctx, size: sz, state: state, t: t)
            case .antigravity:
                drawAntigravity(ctx, size: sz, state: state, t: t)
            }
        }
    }

    private struct Grid {
        let ox: CGFloat
        let oy: CGFloat
        let s: CGFloat

        init(_ sz: CGSize) {
            s = min(sz.width, sz.height) / 16.0
            ox = (sz.width - 16.0 * s) / 2.0
            oy = (sz.height - 16.0 * s) / 2.0
        }

        func pt(_ x: CGFloat, _ y: CGFloat, dy: CGFloat = 0) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + (y + dy) * s)
        }

        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, dy: CGFloat = 0) -> CGRect {
            CGRect(x: ox + x * s, y: oy + (y + dy) * s, width: w * s, height: h * s)
        }

        func rotatedRect(
            x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
            pivotX: CGFloat, pivotY: CGFloat, angleDeg: CGFloat, dy: CGFloat
        ) -> Path {
            let a = angleDeg * .pi / 180
            let ca = cos(a), sa = sin(a)
            let corners: [(CGFloat, CGFloat)] = [
                (x - pivotX, y - pivotY),
                (x + w - pivotX, y - pivotY),
                (x + w - pivotX, y + h - pivotY),
                (x - pivotX, y + h - pivotY),
            ]
            var path = Path()
            for (i, (cx, cy)) in corners.enumerated() {
                let rx = cx * ca - cy * sa + pivotX
                let ry = cx * sa + cy * ca + pivotY
                let p = pt(rx, ry, dy: dy)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.closeSubpath()
            return path
        }
    }

    // MARK: - Claude (Clawd：旋转关节敲码 + 思考抬手扫屏 + 连眨眼)

    private func drawClawd(_ ctx: GraphicsContext, size sz: CGSize, state: AgentRunState, t: Double) {
        let g = Grid(sz)
        let bodyC = Color(red: 0.871, green: 0.533, blue: 0.427)
        let eyeC = Color.black
        let alertC = Color(red: 1.0, green: 0.28, blue: 0.08)

        if state == .waitingApproval {
            let phase = Int((t * 8.0).rounded(.down))
            let bounce: CGFloat = (phase % 2 == 0) ? -1.4 : 0.4
            ctx.fill(g.rotatedRect(x: 0.6, y: 6.4, w: 2.0, h: 2.2, pivotX: 2.6, pivotY: 7.4, angleDeg: 42, dy: bounce), with: .color(bodyC))
            ctx.fill(g.rotatedRect(x: 13.4, y: 6.4, w: 2.0, h: 2.2, pivotX: 13.4, pivotY: 7.4, angleDeg: -42, dy: bounce), with: .color(bodyC))
            ctx.fill(Path(g.rect(2.6, 5.4, 10.8, 6.4, dy: bounce)), with: .color(bodyC))
            for lx in [3.5, 5.8, 9.0, 11.3] as [CGFloat] {
                ctx.fill(Path(g.rect(lx, 11.8, 1.2, 2.0, dy: bounce * 0.4)), with: .color(bodyC))
            }
            ctx.fill(Path(g.rect(4.6, 7.3, 1.6, 2.0, dy: bounce)), with: .color(eyeC))
            ctx.fill(Path(g.rect(9.8, 7.3, 1.6, 2.0, dy: bounce)), with: .color(eyeC))
            if phase % 2 == 0 {
                ctx.fill(Path(g.rect(7.3, 0.8, 1.4, 2.6)), with: .color(alertC))
                ctx.fill(Path(g.rect(7.3, 3.9, 1.4, 1.0)), with: .color(alertC))
            }
            return
        }

        if state == .running {
            // 每 ~6.5 秒进入 1.3 秒「思考停顿」：停手抬臂、睁大眼抬头扫屏幕
            let pause = MascotMotion.quirk(t, cycle: 6.5, duration: 1.3, seed: 0x7A9)
            let intensity = 1.0 - Double(pause)
            let dy = CGFloat(sin(t * 2 * .pi / 0.36) * 0.95 * intensity + sin(t * 2 * .pi / 2.2) * 0.3 * (1 - intensity))

            let strokeL = MascotMotion.typingStroke(t, cadence: 0.14, seed: 0x1EF7)
            let strokeR = MascotMotion.typingStroke(t, cadence: 0.11, seed: 0x819)
            let armLRaw = (strokeL.active ? sin(t * 2 * .pi / 0.14) : -0.6) * intensity
            let armRRaw = (strokeR.active ? sin(t * 2 * .pi / 0.11) : -0.6) * intensity
            let armLAngle = CGFloat(armLRaw * 24 - 28 + Double(pause) * 45)
            let armRAngle = CGFloat(armRRaw * 24 + 28 - Double(pause) * 45)

            // 小腿 + 身体
            for lx in [3.5, 5.8, 9.0, 11.3] as [CGFloat] {
                ctx.fill(Path(g.rect(lx, 11.2, 1.1, 2.0)), with: .color(bodyC))
            }
            ctx.fill(Path(g.rect(2.5, 4.2, 11.0, 6.8, dy: dy)), with: .color(bodyC))

            // 眼神：敲码时专注微眯；思考停顿时睁大眼向上扫视 + 自然连眨
            let blinkOpen = MascotMotion.blink(t, seed: 0xB1)
            let eyeScale: CGFloat = (pause > 0.25 ? 1.0 : 0.62) * max(0.15, blinkOpen)
            let eyeH: CGFloat = 2.0 * eyeScale
            let eyeY: CGFloat = 6.2 + (2.0 - eyeH) / 2 + (pause > 0.25 ? -0.6 : 0.4)
            ctx.fill(Path(g.rect(4.6, eyeY, 1.4, eyeH, dy: dy)), with: .color(eyeC))
            ctx.fill(Path(g.rect(10.0, eyeY, 1.4, eyeH, dy: dy)), with: .color(eyeC))

            // 6x2 像素键盘 + 同步击键高光
            ctx.fill(Path(g.rect(0.8, 11.6, 14.4, 3.2)), with: .color(Color(red: 0.32, green: 0.37, blue: 0.43)))
            let leftCol = Int(MascotMotion.hash01(strokeL.slot, seed: 0xFA0) * 3)
            let rightCol = 3 + Int(MascotMotion.hash01(strokeR.slot, seed: 0xFA1) * 3)
            let leftHit = strokeL.active && armLRaw > 0.25 && intensity > 0.4
            let rightHit = strokeR.active && armRRaw > 0.25 && intensity > 0.4

            for row in 0..<2 {
                let ky = 12.1 + CGFloat(row) * 1.15
                for col in 0..<6 {
                    let kx = 1.4 + CGFloat(col) * 2.25
                    let lit = (leftHit && col == leftCol && row == strokeL.slot % 2)
                        || (rightHit && col == rightCol && row == strokeR.slot % 2)
                    ctx.fill(
                        Path(g.rect(kx, ky, 1.75, 0.8)),
                        with: .color(lit ? Color.white : Color.white.opacity(0.38))
                    )
                }
            }

            // 旋转敲击双臂（叠在键盘上方）
            ctx.fill(g.rotatedRect(x: 0.5, y: 7.4, w: 2.2, h: 2.1, pivotX: 2.7, pivotY: 8.4, angleDeg: armLAngle, dy: dy), with: .color(bodyC))
            ctx.fill(g.rotatedRect(x: 13.3, y: 7.4, w: 2.2, h: 2.1, pivotX: 13.3, pivotY: 8.4, angleDeg: armRAngle, dy: dy), with: .color(bodyC))
            return
        }

        // 空闲态：清晰立姿小憩 + 柔和顶部珊瑚高光（15~18pt 小尺寸下依然一眼认出 Claude）
        let idleBody = g.rect(2.3, 5.8, 11.4, 6.2)
        for lx in [3.4, 5.8, 9.0, 11.4] as [CGFloat] {
            ctx.fill(Path(g.rect(lx, 12.0, 1.2, 1.8)), with: .color(bodyC.opacity(0.92)))
        }
        ctx.fill(Path(g.rect(0.7, 7.6, 1.8, 2.2)), with: .color(bodyC.opacity(0.92)))
        ctx.fill(Path(g.rect(13.5, 7.6, 1.8, 2.2)), with: .color(bodyC.opacity(0.92)))
        let idleGrad = Gradient(colors: [
            Color(red: 0.96, green: 0.62, blue: 0.49),
            bodyC,
        ])
        ctx.fill(
            Path(roundedRect: idleBody, cornerRadius: g.s * 0.7),
            with: .linearGradient(idleGrad, startPoint: g.pt(8, 5.8), endPoint: g.pt(8, 12.0))
        )
        ctx.fill(Path(g.rect(4.5, 7.9, 1.7, 1.6)), with: .color(eyeC))
        ctx.fill(Path(g.rect(9.8, 7.9, 1.7, 1.6)), with: .color(eyeC))
    }

    // MARK: - Codex (紫蓝蓬松云朵：爆发敲码 / 编译滚屏脉冲点 / 灵感电弧轻跳)

    private func drawCodex(_ ctx: GraphicsContext, size sz: CGSize, state: AgentRunState, t: Double) {
        let g = Grid(sz)
        let working = (state == .running)
        let waiting = (state == .waitingApproval)
        let phase = Int((t * 9.0).rounded(.down))

        // 三套交替戏码：
        // 1) 编译等待/滚屏思考（每 6s 出现 1.5s，>_ 变为流动的 ••• 执行点）
        let compiling = working ? MascotMotion.quirk(t, cycle: 6.0, duration: 1.5, seed: 0xDE2) : 0
        // 2) 灵感火花轻跳（每 4.8s 偶发一次小跳 + 顶部电弧星芒）
        let spark = working ? MascotMotion.quirk(t, cycle: 4.8, duration: 0.75, seed: 0xDE9) : 0
        let typingFactor = max(0.0, 1.0 - Double(compiling))

        let wave = CGFloat(sin(t * 10.0))
        let dy: CGFloat = working
            ? (wave * 0.75 * CGFloat(typingFactor) - spark * 1.45 - 0.3)
            : (waiting ? ((phase % 2 == 0) ? -1.2 : 0.4) : 0)
        let sx: CGFloat = working ? (1.0 - wave * 0.065 * CGFloat(typingFactor) - spark * 0.07) : 1.0
        let sy: CGFloat = working ? (1.0 + wave * 0.065 * CGFloat(typingFactor) + spark * 0.09) : 1.0

        var cloud = Path()
        let lobes: [(cx: CGFloat, cy: CGFloat, r: CGFloat)] = [
            (7.0, 4.9, 3.5),
            (10.8, 5.9, 3.0),
            (4.4, 7.2, 3.1),
            (11.5, 9.1, 2.9),
            (6.0, 10.1, 3.2),
            (8.8, 10.4, 3.0),
            (8.0, 7.8, 3.6),
        ]
        for lobe in lobes {
            let cx = 8.0 + (lobe.cx - 8.0) * sx
            let cy = 7.8 + (lobe.cy - 7.8) * sy
            cloud.addEllipse(in: g.rect(cx - lobe.r * sx, cy - lobe.r * sy, lobe.r * 2 * sx, lobe.r * 2 * sy, dy: dy))
        }

        let cloudGrad = Gradient(colors: [
            Color(red: 0.76, green: 0.66, blue: 1.0),
            Color(red: 0.42, green: 0.48, blue: 1.0),
            Color(red: 0.22, green: 0.28, blue: 0.98),
        ])
        ctx.fill(cloud, with: .linearGradient(cloudGrad, startPoint: g.pt(4.5, 1.8, dy: dy), endPoint: g.pt(11.5, 13.4, dy: dy)))
        ctx.stroke(cloud, with: .color(Color.white.opacity(working ? 0.50 : 0.30)), lineWidth: max(0.55, g.s * 0.38))

        // 表情层：编译态显示 3 颗跳动执行点；常规/敲码态显示 `>_` 终端符
        if compiling > 0.35 {
            for i in 0..<3 {
                let dotBounce = CGFloat(sin(t * 11.0 - Double(i) * 1.1)) * 0.8
                let dotAlpha = 0.5 + 0.5 * Double(sin(t * 11.0 - Double(i) * 1.1))
                ctx.fill(
                    Path(ellipseIn: g.rect(4.6 + CGFloat(i) * 2.7, 7.6 + dotBounce, 1.6, 1.6, dy: dy)),
                    with: .color(Color.white.opacity(dotAlpha))
                )
            }
        } else {
            let stroke = MascotMotion.typingStroke(t, cadence: 0.13, seed: 0xDE3)
            let promptShift: CGFloat = (working && stroke.active) ? 0.55 : 0
            let promptColor = waiting ? Color(red: 1.0, green: 0.82, blue: 0.25) : Color.white
            var chevron = Path()
            chevron.move(to: g.pt(4.9 + promptShift, 6.2, dy: dy))
            chevron.addLine(to: g.pt(6.7 + promptShift, 8.1, dy: dy))
            chevron.addLine(to: g.pt(4.9 + promptShift, 10.0, dy: dy))
            ctx.stroke(chevron, with: .color(promptColor), style: StrokeStyle(lineWidth: max(1.3, g.s * 1.2), lineCap: .round, lineJoin: .round))

            if !working || (phase % 2 == 0) {
                var cursor = Path()
                cursor.move(to: g.pt(8.1, 9.9, dy: dy))
                cursor.addLine(to: g.pt(11.2, 9.9, dy: dy))
                ctx.stroke(
                    cursor,
                    with: .color(working ? Color(red: 0.58, green: 1.0, blue: 0.82) : promptColor),
                    style: StrokeStyle(lineWidth: max(1.3, g.s * 1.2), lineCap: .round)
                )
            }
        }

        // 灵感轻跳时，云朵右上角闪烁四芒星小电花
        if spark > 0.25 {
            let starColor = Color(red: 0.72, green: 0.96, blue: 1.0).opacity(Double(spark))
            ctx.fill(Path(g.rect(12.6, 1.4, 0.9, 2.8)), with: .color(starColor))
            ctx.fill(Path(g.rect(11.6, 2.3, 2.9, 0.9)), with: .color(starColor))
        }

        // 工作中底部拟人节奏敲码键 + 上飘小代码粒子
        if working {
            let stroke = MascotMotion.typingStroke(t, cadence: 0.11, seed: 0xDE5)
            let litCol = Int(MascotMotion.hash01(stroke.slot, seed: 0xDE6) * 4)
            for k in 0..<4 {
                let kx = 3.5 + CGFloat(k) * 2.4
                let lit = stroke.active && typingFactor > 0.4 && (k == litCol)
                ctx.fill(
                    Path(roundedRect: g.rect(kx, 13.7, 1.8, 1.3), cornerRadius: g.s * 0.4),
                    with: .color(lit ? Color.white : Color(red: 0.56, green: 0.64, blue: 1.0).opacity(0.42))
                )
            }
        }
    }

    // MARK: - Antigravity (四色拱形 "A"：水母推进蹬腿 / 歪头悬停扫光 / 双触角欢快连踢)

    private func drawAntigravity(_ ctx: GraphicsContext, size sz: CGSize, state: AgentRunState, t: Double) {
        let g = Grid(sz)
        let working = (state == .running)
        let waiting = (state == .waitingApproval)
        let phase = Int((t * 9.0).rounded(.down))

        // 三套交替反重力剧本：
        // 1) 歪头悬停扫描（每 6.2s 出现 1.5s：身体微倾 + 拱顶划过一道扫光）
        let scanning = working ? MascotMotion.quirk(t, cycle: 6.2, duration: 1.5, seed: 0xA91) : 0
        // 2) 欢快碎步连踢（每 5.0s 出现 1.1s：左右触角交替高频小踢）
        let flutter = working ? MascotMotion.quirk(t, cycle: 5.0, duration: 1.1, seed: 0xA97) : 0
        // 3) 水母反重力推进（主节奏：慢蓄力收腿 → 爆发蹬腿上跃 → 滑翔回落）
        let pulse = MascotMotion.jellyfishPulse(t, period: 1.65)

        let dy: CGFloat = {
            if waiting { return (phase % 2 == 0) ? -1.2 : 0.3 }
            guard working else { return 0 }
            let glide = pulse.lift * (1.0 - scanning * 0.65)
            let scanHover = CGFloat(sin(t * 4.5)) * 0.35 * scanning
            return glide + scanHover - 0.35
        }()

        // 歪头倾角（扫描思考时微微侧倾，极有生命感）
        let tiltAngle: CGFloat = working ? (scanning * CGFloat(sin(t * 3.8)) * 0.16) : 0

        // 双触角形变合成：水母推进（同步收张）+ 碎步连踢（交替摆动）
        let thrustSpread = working ? pulse.thrust * 1.45 * (1.0 - scanning * 0.7) : 0
        let kickL = working ? (flutter * CGFloat(sin(t * 22.0)) * 1.65) : 0
        let kickR = working ? (flutter * CGFloat(sin(t * 22.0 + .pi)) * 1.65) : 0
        let waitSpread: CGFloat = waiting ? ((phase % 2 == 0) ? 1.5 : -0.5) : 0

        let leftTipX = 2.6 - thrustSpread - waitSpread + kickL * 0.55
        let leftTipY = 12.9 + abs(thrustSpread) * 0.35 + kickL * 0.75
        let rightTipX = 13.4 + thrustSpread + waitSpread + kickR * 0.55
        let rightTipY = 12.9 + abs(thrustSpread) * 0.35 + kickR * 0.75

        func buildArch() -> Path {
            var arch = Path()
            arch.move(to: g.pt(leftTipX, leftTipY, dy: dy))
            arch.addCurve(
                to: g.pt(8.0, 2.2, dy: dy),
                control1: g.pt(4.1 - thrustSpread * 0.4, 8.9, dy: dy),
                control2: g.pt(5.4, 2.2, dy: dy)
            )
            arch.addCurve(
                to: g.pt(rightTipX, rightTipY, dy: dy),
                control1: g.pt(10.6, 2.2, dy: dy),
                control2: g.pt(11.9 + thrustSpread * 0.4, 8.9, dy: dy)
            )
            arch.addQuadCurve(
                to: g.pt(rightTipX - 2.0, rightTipY + 0.25, dy: dy),
                control: g.pt(rightTipX - 0.7, rightTipY + 1.05, dy: dy)
            )
            arch.addCurve(
                to: g.pt(8.0, 8.8, dy: dy),
                control1: g.pt(10.3 + thrustSpread * 0.3, 11.0, dy: dy),
                control2: g.pt(9.6, 8.8, dy: dy)
            )
            arch.addCurve(
                to: g.pt(leftTipX + 2.0, leftTipY + 0.25, dy: dy),
                control1: g.pt(6.4, 8.8, dy: dy),
                control2: g.pt(5.7 - thrustSpread * 0.3, 11.0, dy: dy)
            )
            arch.addQuadCurve(
                to: g.pt(leftTipX, leftTipY, dy: dy),
                control: g.pt(leftTipX + 0.7, leftTipY + 1.05, dy: dy)
            )
            arch.closeSubpath()
            return arch
        }

        // 单层零离屏缓冲四色渐变填充（彻底消除双层 drawLayer 离屏合成带来的 15% 后台 CPU 与 MachPort 频繁唤醒）
        let arch = buildArch()
        var drawCtx = ctx
        if abs(tiltAngle) > 0.005 {
            let pivot = g.pt(8.0, 7.5, dy: dy)
            drawCtx.translateBy(x: pivot.x, y: pivot.y)
            drawCtx.rotate(by: .radians(Double(tiltAngle)))
            drawCtx.translateBy(x: -pivot.x, y: -pivot.y)
        }
        drawCtx.fill(
            arch,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(red: 0.24, green: 0.62, blue: 1.0), location: 0.0),
                    .init(color: Color(red: 0.28, green: 0.86, blue: 0.48), location: 0.34),
                    .init(color: Color(red: 1.0, green: 0.78, blue: 0.20), location: 0.62),
                    .init(color: Color(red: 0.98, green: 0.35, blue: 0.26), location: 0.82),
                    .init(color: Color(red: 0.28, green: 0.60, blue: 1.0), location: 1.0),
                ]),
                startPoint: g.pt(2.4, 13.0, dy: dy),
                endPoint: g.pt(13.6, 2.2, dy: dy)
            )
        )
        drawCtx.stroke(
            arch,
            with: .color(Color.white.opacity(scanning > 0.25 ? Double(scanning) * 0.50 : 0.18)),
            lineWidth: max(0.45, g.s * (scanning > 0.25 ? 0.42 : 0.24))
        )

        // 工作中：推进时拱腹喷出 3 颗四色上浮微粒
        if working {
            let specs: [(x: CGFloat, off: Double, c: Color)] = [
                (6.8, 0.0, Color(red: 0.45, green: 0.80, blue: 1.0)),
                (8.2, 0.33, Color(red: 0.98, green: 0.80, blue: 0.28)),
                (9.2, 0.66, Color(red: 0.42, green: 0.88, blue: 0.56)),
            ]
            for sp in specs {
                let p = CGFloat((t * 1.25 + sp.off).truncatingRemainder(dividingBy: 1.0))
                ctx.fill(
                    Path(ellipseIn: g.rect(sp.x, 14.8 - p * 5.2, 1.35, 1.35)),
                    with: .color(sp.c.opacity(Double(1.0 - p) * 0.95))
                )
            }
        } else if waiting && phase % 2 == 0 {
            ctx.fill(
                Path(ellipseIn: g.rect(6.8, 11.8, 2.4, 2.4)),
                with: .color(Color(red: 1.0, green: 0.68, blue: 0.24))
            )
        }
    }
}

/// Orca 极光青蓝品牌微徽标（统一用于折叠态左耳、卡片宿主角标与联机标识，高对比零模糊）
struct OrcaBrandBadgeView: View {
    var size: CGFloat = 10

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.38, green: 0.94, blue: 1.0),
                            Color(red: 0.16, green: 0.70, blue: 0.98),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text("O")
                .font(.system(size: max(6, size * 0.66), weight: .black, design: .rounded))
                .foregroundStyle(.black)
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(Color.black, lineWidth: max(0.8, size * 0.10)))
    }
}

/// 极简 3 柱 GPU 律动波形条（支持单厂商色或多厂商并发分柱品牌色 + 克制微光，仅 active 时局部脉动，静默 0 CPU）
struct LiveWaveformView: View {
    let color: Color
    var colors: [Color]? = nil
    let active: Bool
    var height: CGFloat = 11
    var lowPower: Bool = false
    var ambientGlow: Bool = false

    private var resolvedBarColors: [Color] {
        guard let list = colors, !list.isEmpty else {
            return [color.opacity(0.86), color, color.opacity(0.90)]
        }
        if list.count == 1 {
            return [list[0].opacity(0.84), list[0], list[0].opacity(0.90)]
        }
        if list.count == 2 {
            return [list[0], list[1], list[0].opacity(0.92)]
        }
        return [list[0], list[1], list[2]]
    }

    var body: some View {
        let palette = resolvedBarColors
        ZStack {
            if ambientGlow && active {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: palette.map { $0.opacity(0.32) },
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 15, height: max(8, height + 2))
                    .blur(radius: 3.5)
                    .allowsHitTesting(false)
            }
            Group {
                if active {
                    TimelineView(.periodic(from: .now, by: lowPower ? 0.72 : 0.30)) { ctx in
                        bars(time: ctx.date.timeIntervalSinceReferenceDate, palette: palette)
                    }
                } else {
                    bars(time: nil, palette: palette)
                }
            }
        }
        .frame(width: 12, height: height)
    }

    @ViewBuilder
    private func bars(time t: Double?, palette: [Color]) -> some View {
        Canvas { ctx, sz in
            let barW: CGFloat = 2.3
            let gap: CGFloat = 1.8
            let totalW = barW * 3 + gap * 2
            let startX = (sz.width - totalW) / 2
            for idx in 0..<3 {
                let fraction: CGFloat = {
                    guard let t else { return idx == 1 ? 0.55 : 0.32 }
                    let speed = 5.5 + Double(idx) * 1.4
                    let wave = (sin(t * speed + Double(idx) * 1.7) + 1.0) / 2.0
                    return CGFloat(0.28 + wave * 0.72)
                }()
                let h = max(3, sz.height * fraction)
                let rect = CGRect(
                    x: startX + CGFloat(idx) * (barW + gap),
                    y: (sz.height - h) / 2,
                    width: barW,
                    height: h
                )
                ctx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(palette[idx]))
            }
        }
    }
}
