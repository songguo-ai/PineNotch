import Foundation
import Testing
@testable import PineNotch

// MARK: - 测试工具

@MainActor
private final class PetHarness {
    let e: PinePetEngine
    var ms: Double = 1000
    var rings = 0
    var hops = 0

    init(seed: UInt64 = 42) {
        e = PinePetEngine(seed: seed)
        var G = PinePetGeometry()
        G.edge = 34
        G.cx = 150
        G.left = 40
        G.right = 260
        G.halfW = 130
        G.bellX = 232
        G.bellY = 20
        G.bubX = 214
        G.bubY = 20
        G.bw = 300
        G.bh = 108
        e.G = G
        e.clockMs = { [unowned self] in self.ms }
        e.onRingBell = { [unowned self] in self.rings += 1 }
        e.onHopBubble = { [unowned self] in self.hops += 1 }
        e.step(1.0 / 60)
    }

    /// 以 60fps 推进，onFrame 可每帧观察
    func run(_ seconds: Double, dt: Double = 1.0 / 60, onFrame: (() -> Void)? = nil) {
        var t = 0.0
        while t < seconds {
            ms += dt * 1000
            e.step(dt)
            onFrame?()
            t += dt
        }
    }

    func move(_ x: Double, _ y: Double) {
        ms += 16
        e.onMove(x, y, ms)
    }

    /// 在 limit 秒内等待条件成立，返回耗时（失败返回 nil）
    func waitUntil(_ limit: Double, _ cond: () -> Bool) -> Double? {
        var t = 0.0
        let dt = 1.0 / 60
        while t <= limit {
            if cond() { return t }
            ms += dt * 1000
            e.step(dt)
            t += dt
        }
        return cond() ? t : nil
    }

    var coneSettled: Bool { e.cone.mode == .hung && e.cone.x.isFinite && e.cone.y.isFinite }

    /// 统一不变量：松果挂稳、奖励松果只在庆功里、树洞只在缩回里、单脚只在脚滑里、无 NaN
    func assertInvariants(_ label: String) {
        #expect(e.cone.mode == .hung, "\(label)：松果必须挂稳")
        if e.M.name != .celebrate { #expect(!e.gift.on && !e.gift.held, "\(label)：奖励松果必须清零") }
        if e.M.name != .hide { #expect(e.sq.hide == 0, "\(label)：树洞深度必须归零") }
        if e.M.name != .slip { #expect(!e.sq.pivotLeft, "\(label)：必须双脚抓稳") }
        #expect(e.sq.x.isFinite && e.sq.th.isFinite && e.sq.st.isFinite, "\(label)：数值不得为 NaN")
        let (a, b) = e.range()
        #expect(e.sq.x >= a - 0.01 && e.sq.x <= b + 0.01, "\(label)：松鼠必须在胶囊范围内")
    }
}

@Suite("PinePet 像素精灵完整性")
struct PinePetArtTests {

    private static func check(_ rows: [String], width: Int, height: Int, palette: [Character: UInt32], name: String) -> [String] {
        var errs: [String] = []
        if rows.count != height { errs.append("\(name) 行数 \(rows.count) ≠ \(height)") }
        for (i, r) in rows.enumerated() {
            if r.count != width { errs.append("\(name) 第 \(i) 行宽 \(r.count) ≠ \(width)") }
            for ch in r where ch != "." && palette[ch] == nil { errs.append("\(name) 第 \(i) 行未知色 \(ch)") }
        }
        return errs
    }

    @Test("10 套锁定基础帧 22×16、松果 11×13，行列与调色板 0 错误")
    func lockedFramesIntegrity() {
        var errs: [String] = []
        #expect(PinePetArt.baseFrameNames.count == 10)
        for n in PinePetArt.baseFrameNames {
            guard let rows = PinePetArt.baseFrames[n] else { errs.append("缺帧 \(n)"); continue }
            errs += Self.check(rows, width: 22, height: 16, palette: PinePetArt.palette, name: n)
        }
        errs += Self.check(PinePetArt.pinecone, width: 11, height: 13, palette: PinePetArt.palette, name: "PINECONE")
        #expect(errs.isEmpty, "\(errs)")
    }

    @Test("锁定形象指纹与定稿 v5 原版逐字节一致")
    func lockedArtFingerprint() {
        let names = PinePetArt.baseFrameNames
        var s = names.map { "\($0):" + PinePetArt.baseFrames[$0]!.joined(separator: "/") }.joined(separator: "|")
        s += "|PINECONE:" + PinePetArt.pinecone.joined(separator: "/")
        let order: [Character] = ["o", "d", "m", "h", "c", "e", "w", "p", "n", "g", "G", "b", "k", "l"]
        s += "|PAL:" + order.map { String($0) + String(format: "%06X", PinePetArt.palette[$0]!) }.joined(separator: ",")
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in s.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100_0000_01B3
        }
        #expect(PinePetArt.palette.count == 14)
        #expect(h == 0x67FC_CC37_A445_BA74, "指纹 \(String(h, radix: 16))")
    }

    @Test("派生喜剧帧 / 腮帮 / 门牙补丁不越界，结果仍为 22×16 且 0 未知色")
    @MainActor
    func derivedFramesIntegrity() {
        var errs: [String] = []
        let table = PinePetSpriteBank.buildFrameTable()
        #expect(table.count == 15)
        for p in PinePetArt.patches {
            for e in p.edits where e.r < 0 || e.r >= 16 || e.c < 0 || e.c + e.s.count > 22 {
                errs.append("\(p.name) 补丁越界 \(e)")
            }
            errs += Self.check(table[p.name] ?? [], width: 22, height: 16, palette: PinePetArt.palette, name: p.name)
        }
        for (i, edits) in PinePetArt.puff.enumerated() {
            for e in edits where e.r < 0 || e.r >= 16 || e.c + e.s.count > 22 { errs.append("PUFF\(i) 越界") }
        }
        let bank = PinePetSpriteBank.shared
        for n in table.keys {
            for puff in 0...2 {
                for tooth in [false, true] {
                    errs += Self.check(bank.frameRows(n, puff: puff, tooth: tooth), width: 22, height: 16, palette: PinePetArt.palette, name: "\(n)|\(puff)|\(tooth)")
                }
            }
        }
        // 派生帧只改动极少像素：最小补丁原则
        for p in PinePetArt.patches {
            let base = PinePetArt.baseFrames[p.base]!, d = table[p.name]!
            var diff = 0
            for (r1, r2) in zip(base, d) { diff += zip(r1, r2).filter { $0 != $1 }.count }
            #expect(diff > 0 && diff <= 16, "\(p.name) 改动 \(diff) 像素")
        }
        #expect(errs.isEmpty, "\(errs)")
    }

    @Test("特效与小件精灵矩形完整、只用特效调色板")
    @MainActor
    func fxIntegrity() {
        var errs: [String] = []
        for (k, rows) in PinePetArt.fx {
            errs += Self.check(rows, width: rows[0].count, height: rows.count, palette: PinePetArt.fxPalette, name: k)
        }
        errs += Self.check(PinePetArt.paw, width: 2, height: 2, palette: PinePetArt.palette, name: "PAW")
        errs += Self.check(PinePetArt.footDangle, width: 3, height: 3, palette: PinePetArt.palette, name: "FOOT")
        #expect(errs.isEmpty, "\(errs)")
        let bank = PinePetSpriteBank.shared
        #expect(bank.gift.width == 15 && bank.gift.height == 17)
        #expect(bank.giftBitten(3).pixels.allSatisfy { $0 == 0 })
        #expect(bank.giftBitten(1).pixels.filter { $0 != 0 }.count < bank.gift.pixels.filter { $0 != 0 }.count)
    }

    @Test("渲染：松鼠只出现在黑边以下（缩回刘海即被裁掉）")
    @MainActor
    func renderClipsAboveEdge() {
        let h = PetHarness()
        let r = PinePetRenderer(width: 300, height: 108)
        r.render(h.e)
        let w = r.canvas.width
        let below = (34..<108).reduce(0) { acc, y in acc + (0..<w).filter { r.canvas.pixels[y * w + $0] != 0 }.count }
        #expect(below > 100, "黑边下方应画出松鼠和松果")
        h.e.triggerHide()
        _ = h.waitUntil(1.0) { h.e.M.ph == .hidden }
        h.e.fx.removeAll()
        r.render(h.e)
        let sx = Int(h.e.sqWX())
        var visible = 0
        for y in 34..<108 { for x in max(0, sx - 12)..<min(w, sx + 12) where r.canvas.pixels[y * w + x] != 0 { visible += 1 } }
        #expect(visible == 0, "完全缩回时黑边下不应露出松鼠像素")
    }
}

@Suite("PinePet 六种互动状态机")
@MainActor
struct PinePetStateMachineTests {

    @Test("① 拔河：抓松果 → 拉扯 → 被抢 → 松手飞回 → 抱住 → 挂回")
    func tugOfWar() {
        let h = PetHarness()
        let e = h.e
        let (cx, cy) = e.coneCenter()
        #expect(e.onDown(cx, cy))
        #expect(e.M.name == .tug && e.cone.mode == .drag)
        h.run(0.6)
        #expect(e.M.ph == .pull)
        h.move(cx + 40, cy + 40)
        #expect(h.waitUntil(1.0) { e.M.ph == .stolen } != nil)
        e.onUp()
        #expect(e.M.ph == .fly)
        #expect(h.waitUntil(1.0) { e.cone.mode == .held } != nil)
        #expect(h.waitUntil(3.0) { e.M.name != .tug } != nil)
        #expect(h.waitUntil(1.0) { h.coneSettled } != nil)
        h.assertInvariants("拔河结束")
    }

    @Test("② 脚滑：单脚悬挂 → 使劲爬回 → 拍胸口 → 双脚抓稳")
    func slip() {
        let h = PetHarness()
        let e = h.e
        e.triggerSlip()
        #expect(e.M.name == .slip && e.M.ph == .fall && e.sq.pivotLeft)
        var phases: Set<PinePetPhase> = []
        h.run(3.0) { if e.M.name == .slip { phases.insert(e.M.ph) } }
        #expect(phases.isSuperset(of: [.fall, .heave, .relief]))
        #expect(e.M.name != .slip)
        h.assertInvariants("脚滑结束")
    }

    @Test("③ 偷吃被抓：快速划过 → 缩回树洞 → 探耳 → 偷瞄 → 溜出，可重复")
    func caughtSnacking() {
        let h = PetHarness()
        let e = h.e
        for round in 0..<2 {
            let (hx, hy) = e.L2W(PinePetEngine.O.x + 12, PinePetEngine.O.y + 10)
            // 与原型演示同一条快速划线：0.07 秒从左下扫向松鼠右上
            for k in 0...6 {
                let u = Double(k) / 6
                h.ms += 12
                e.onMove(hx - 70 + 100 * u, hy + 60 - 66 * u, h.ms)
            }
            e.onLeave()
            #expect(e.M.name == .hide, "第 \(round + 1) 次划过应触发缩回")
            var phases: Set<PinePetPhase> = []
            var maxHide = 0.0
            h.run(6.0) {
                if e.M.name == .hide { phases.insert(e.M.ph); maxHide = max(maxHide, e.sq.hide) }
            }
            #expect(phases.isSuperset(of: [.alarm, .zip, .hidden, .peek, .emerge]))
            #expect(maxHide >= 16)
            h.assertInvariants("缩回第 \(round + 1) 轮结束")
            e.onLeave()
        }
    }

    @Test("④ 逗猫棒：光标在刘海下慢慢晃 → 追着跑伸爪；打盹时不追")
    func teaserWand() {
        let h = PetHarness()
        let e = h.e
        h.move(e.G.cx - 40, e.G.edge + 22)
        #expect(h.waitUntil(1.0) { e.M.name == .chase } != nil)
        h.run(1.5)
        #expect(e.M.name == .chase)

        let h2 = PetHarness(seed: 7)
        h2.e.setApp(.idle)
        h2.move(h2.e.G.cx - 40, h2.e.G.edge + 22)
        h2.run(1.5)
        #expect(h2.e.M.name == .doze)
    }

    @Test("⑤ 等你拍板：冲到铃下连拍 3 下 → 眼巴巴约 7 秒；展开面板开心不催；没人理就退回撒欢，35~45 秒后温和再拍 2 下")
    func patBell() {
        let h = PetHarness()
        let e = h.e
        e.setApp(.decide)
        #expect(e.M.name == .pat && e.M.ph == .dash)
        #expect(h.waitUntil(4.0) { e.M.ph == .stare } != nil)
        #expect(h.rings == 3)
        // 盯着时展开面板：开心、停在铃铛正下方、不再拍
        e.panelOpen = true
        h.run(1.0)
        #expect(e.pose.frame == "HAPPY" || e.pose.frame == "SQ_BLINK")
        #expect(abs(e.sqWX() - (e.G.bellX - 9)) < 2, "应停在铃铛正下方")
        #expect(h.rings == 3, "展开后不应再拍铃")
        e.panelOpen = false
        // 6~8 秒没人处理：退回正常撒欢，不再僵在铃下
        #expect(h.waitUntil(8.0) { e.M.name != .pat } != nil, "盯太久必须退回撒欢")
        #expect(h.rings == 3)
        // 休息期内不催
        h.run(30)
        #expect(h.rings == 3, "35 秒休息期内不应再拍铃")
        // 35~45 秒后温和再拍 2 下
        #expect(h.waitUntil(20) { h.rings >= 5 } != nil, "休息期过后应再拍 2 下")
        #expect(h.rings == 5)
    }

    @Test("⑥ 摘果庆功：气泡弹跳 → 冲过去 → 摘果 → 抱住 → 啃三口 → 仓鼠脸，全程不旋转")
    func celebrate() {
        let h = PetHarness()
        let e = h.e
        #expect(e.requestCelebrate())
        #expect(e.M.name == .celebrate && e.M.ph == .pop)
        var phases: [PinePetPhase] = []
        var maxBites = 0
        var maxTilt = 0.0
        var stashCheek = 0.0
        h.run(8.0) {
            if e.M.name == .celebrate && e.M.ph == .stash { stashCheek = max(stashCheek, e.sq.cheek) }
            if e.M.name == .celebrate {
                if phases.last != e.M.ph { phases.append(e.M.ph) }
                maxBites = max(maxBites, e.gift.bites)
                maxTilt = max(maxTilt, abs(e.sq.th))
            }
        }
        #expect(phases == [.pop, .dash, .grab, .hug, .munch, .stash], "\(phases)")
        #expect(maxBites == 3)
        #expect(maxTilt < 0.05, "庆功全程不旋转")
        #expect(h.hops >= 2, "真实气泡至少弹跳两次")
        #expect(e.M.name == .patrol)
        #expect(stashCheek >= 2, "收尾是鼓腮仓鼠脸")
        h.assertInvariants("庆功结束")
    }

    @Test("打盹：空闲进入 doze，回到工作恢复巡逻")
    func doze() {
        let h = PetHarness()
        h.e.setApp(.idle)
        #expect(h.e.M.name == .doze)
        h.run(2.0)
        #expect(h.e.pose.frame == "SQ_SLEEP")
        #expect(!h.e.wantsHighFrameRate, "打盹走省电帧率")
        h.e.setApp(.working)
        #expect(h.e.M.name == .patrol)
    }
}

@Suite("PinePet 真机防呆硬防线")
@MainActor
struct PinePetHardeningTests {

    /// 回归：拔河中被其他状态打断，松果 1 秒内必须挂回黑边（v8 悬空 bug 永不复发）
    @Test("拔河被拍板 / 庆功 / 打盹 / 缩回 / 脚滑打断 → 松果 1 秒内挂回")
    func tugInterruptedByOtherStates() {
        let interrupts: [(String, (PinePetEngine) -> Void)] = [
            ("拍板", { $0.setApp(.decide) }),
            ("庆功", { $0.setApp(.done) }),
            ("打盹", { $0.setApp(.idle) }),
            ("工作", { $0.setApp(.working) }),
            ("缩回", { $0.triggerHide() }),
            ("脚滑", { $0.runDemo(.slip) }),
            ("缩树洞演示", { $0.runDemo(.hide) }),
        ]
        for (name, act) in interrupts {
            for heldPhase in [PinePetPhase.pull, .stolen] {
                let h = PetHarness()
                let e = h.e
                let (cx, cy) = e.coneCenter()
                #expect(e.onDown(cx, cy))
                h.run(0.6)
                if heldPhase == .stolen {
                    h.move(cx + 40, cy + 40)
                    _ = h.waitUntil(1.0) { e.M.ph == .stolen }
                } else {
                    h.move(cx + 6, cy + 8)
                    h.run(0.2)
                }
                act(e)
                let t = h.waitUntil(1.0) { h.coneSettled }
                #expect(t != nil, "\(name) 打断（\(heldPhase)）后松果未在 1 秒内挂回")
                #expect(!e.ptr.down)
            }
        }
    }

    @Test("拖拽中失焦 / 切应用 / 鼠标移出：interrupt 后 1 秒内挂回，不粘鼠标")
    func dragInterruptedByBlur() {
        let h = PetHarness()
        let e = h.e
        let (cx, cy) = e.coneCenter()
        #expect(e.onDown(cx, cy))
        h.run(0.7)
        h.move(cx + 18, cy + 30)
        h.run(0.3)
        e.interrupt()
        #expect(!e.ptr.down)
        // 失焦后鼠标继续乱动也不能再拖动松果
        h.move(cx + 80, cy + 60)
        #expect(h.waitUntil(1.0) { h.coneSettled } != nil)
        h.run(3.0)
        h.assertInvariants("失焦后")
    }

    @Test("拖拽中松手事件丢失：没有按住鼠标的拖拽态被不变量自动收口")
    func lostMouseUp() {
        let h = PetHarness()
        let e = h.e
        let (cx, cy) = e.coneCenter()
        #expect(e.onDown(cx, cy))
        h.run(0.6)
        e.ptr.down = false      // 模拟 mouseUp 被系统吞掉
        #expect(h.waitUntil(1.0) { e.cone.mode == .held || e.cone.mode == .hung } != nil)
        h.run(3.0)
        h.assertInvariants("丢失松手事件")
    }

    @Test("拖拽中切屏 / 分辨率变化：重算挂点并钳制松鼠，松果挂回新黑边")
    func dragThenScreenChange() {
        let h = PetHarness()
        let e = h.e
        let (cx, cy) = e.coneCenter()
        #expect(e.onDown(cx, cy))
        h.run(0.6)
        h.move(cx + 30, cy + 30)
        h.run(0.2)
        // 换到更窄的胶囊
        var G = e.G
        G.cx = 90
        G.left = 50
        G.right = 130
        G.halfW = 50
        G.bellX = 120
        G.bubX = 112
        e.G = G
        e.interrupt()
        e.clampIntoRange()
        let (a, b) = e.range()
        #expect(e.sq.x >= a && e.sq.x <= b)
        #expect(h.waitUntil(1.0) { h.coneSettled } != nil)
        #expect(abs(e.cone.x - e.coneHomeX()) < 0.01, "松果挂点必须跟随新胶囊")
        h.run(4.0)
        h.assertInvariants("换屏后")
    }

    @Test("拖拽中关闭挂件再打开：硬复位后立即挂稳、零悬空")
    func toggleOffOnMidDrag() {
        let h = PetHarness()
        let e = h.e
        let (cx, cy) = e.coneCenter()
        #expect(e.onDown(cx, cy))
        h.run(0.6)
        h.move(cx + 40, cy + 40)
        _ = h.waitUntil(1.0) { e.M.ph == .stolen }
        e.hardSettle()          // 关闭
        h.assertInvariants("关闭瞬间")
        e.hardSettle()          // 再打开
        h.run(0.1)
        h.assertInvariants("重新打开")
        #expect(e.fx.isEmpty || e.fx.allSatisfy { $0.type == .zed || $0.type == .crumb || $0.type == .drop })
    }

    @Test("庆功中被关闭 / 展开打断：奖励松果清零，不残留")
    func celebrateInterrupted() {
        let h = PetHarness()
        let e = h.e
        #expect(e.requestCelebrate())
        _ = h.waitUntil(3.0) { e.M.ph == .hug }
        #expect(e.gift.on)
        e.setApp(.decide)
        h.run(0.05)
        #expect(!e.gift.on && !e.gift.held)
        e.hardSettle()
        h.assertInvariants("庆功打断")
    }

    @Test("多状态高频连切 + 随机拖拽 / 失焦 / 换屏 / 开关：静置 1.2 秒后全部不变量成立")
    func rapidStateStorm() {
        for seed in UInt64(1)...UInt64(12) {
            let h = PetHarness(seed: seed)
            let e = h.e
            var rng = PinePetRandom(seed: seed &* 7919)
            for _ in 0..<160 {
                let r = rng.next()
                switch Int(r * 12) {
                case 0: e.setApp(.decide)
                case 1: _ = e.requestCelebrate()
                case 2: e.setApp(.idle)
                case 3: e.setApp(.working)
                case 4: e.triggerHide()
                case 5: e.triggerSlip()
                case 6:
                    let (cx, cy) = e.coneCenter()
                    _ = e.onDown(cx, cy)
                case 7: h.move(e.G.cx + (rng.next() - 0.5) * 120, e.G.edge + rng.next() * 60)
                case 8: e.onUp()
                case 9: e.interrupt()
                case 10:
                    var G = e.G
                    G.halfW = 60 + rng.next() * 90
                    G.left = G.cx - G.halfW + 26
                    G.right = G.cx + G.halfW - 26
                    e.G = G
                    e.clampIntoRange()
                default: e.hardSettle()
                }
                e.panelOpen = rng.next() < 0.3
                h.run(rng.next() * 0.25)
            }
            e.interrupt()
            h.run(1.2)
            #expect(h.coneSettled, "seed \(seed)：松果未挂稳（\(e.cone.mode)）")
            h.run(12.0)
            h.assertInvariants("seed \(seed) 风暴静置后")
        }
    }

    @Test("庆功 4 秒冷却：同批任务接连完成不连环鬼畜")
    func celebrateCooldown() {
        let h = PetHarness()
        let e = h.e
        #expect(e.requestCelebrate())
        h.run(0.5)
        #expect(!e.requestCelebrate())
        h.run(7.0)
        #expect(e.M.name != .celebrate)
        #expect(e.requestCelebrate(), "冷却结束后可再次庆功")
    }
}

@Suite("PinePet 业务闸门去抖")
struct PinePetBusinessGateTests {
    private func keys(_ n: Int, prefix: String = "s") -> Set<String> { Set((0..<n).map { "\(prefix)\($0)#fp" }) }

    @Test("橙铃抖动不足 0.5 秒不触发拍铃；稳定亮起才触发，熄灭需稳定 0.8 秒")
    func decideDebounce() {
        var g = PinePetBusinessGate()
        var out: [PinePetBusinessGate.Output] = []
        var t = 0.0
        for i in 0..<20 {
            out += g.update(now: t, urgent: i % 2 == 0, running: true, completionKeys: [])
            t += 0.2
        }
        #expect(!out.contains(.setApp(.decide)), "抖动期间不得拍铃")
        out = []
        for _ in 0..<5 { out += g.update(now: t, urgent: true, running: true, completionKeys: []); t += 0.2 }
        #expect(out == [.setApp(.decide)])
        out = []
        for i in 0..<10 { out += g.update(now: t, urgent: i % 3 != 0, running: true, completionKeys: []); t += 0.2 }
        #expect(out.isEmpty, "短暂熄灭不退出拍板态")
        for _ in 0..<6 { out += g.update(now: t, urgent: false, running: true, completionKeys: []); t += 0.2 }
        #expect(out == [.setApp(.working)])
    }

    @Test("同批连续完成只庆功一次；首帧已有完成不误触发")
    func celebrateGate() {
        var g = PinePetBusinessGate()
        var out = g.update(now: 0, urgent: false, running: true, completionKeys: keys(5))
        #expect(out.isEmpty, "启动时已有完成不应庆功")
        out = []
        var t = 0.1
        for n in 6...10 { out += g.update(now: t, urgent: false, running: true, completionKeys: keys(n)); t += 0.3 }
        #expect(out.filter { $0 == .celebrate }.count == 1)
        t += 5
        out = g.update(now: t, urgent: false, running: true, completionKeys: keys(11))
        #expect(out == [.celebrate])
    }

    @Test("P1-4：0.75s 进入拍板 → 1s 解除并新增完成 → 2s 回常态，必定补发一次庆功")
    func celebrateAfterDecide() {
        var g = PinePetBusinessGate()
        var out: [PinePetBusinessGate.Output] = []
        var t = 0.0
        let base = keys(2)
        while t < 7.0 {
            let urgent = t >= 0.0 && t < 1.0
            let ks = t >= 1.0 ? base.union(["new#1"]) : base
            out += g.update(now: t, urgent: urgent, running: true, completionKeys: ks)
            t += 0.25
        }
        #expect(out.filter { $0 == .celebrate }.count == 1, "\(out)")
    }

    @Test("P1-4：一条读完、一条新完成（同数换单）也必定庆功一次")
    func celebrateSameCountSwap() {
        var g = PinePetBusinessGate()
        _ = g.update(now: 0, urgent: false, running: true, completionKeys: ["a#1"])
        let out = g.update(now: 1, urgent: false, running: true, completionKeys: ["b#1"])
        #expect(out == [.celebrate])
        // 同一会话出了新回复（指纹变化）也算新完成
        let out2 = g.update(now: 6, urgent: false, running: true, completionKeys: ["b#2"])
        #expect(out2 == [.celebrate])
    }

    @Test("P1-4：试演 / 冷却 / 引擎忙时暂存，解除后合并补发一次")
    func celebrateDeferred() {
        var g = PinePetBusinessGate()
        _ = g.update(now: 0, urgent: false, running: true, completionKeys: [])
        var out = g.update(now: 1, urgent: false, running: true, completionKeys: ["a#1"], blocked: true)
        out += g.update(now: 2, urgent: false, running: true, completionKeys: ["a#1", "b#1"], blocked: true)
        #expect(out.isEmpty)
        #expect(g.pendingCelebration)
        out = g.update(now: 3, urgent: false, running: true, completionKeys: ["a#1", "b#1"])
        #expect(out == [.celebrate])
        g.deferCelebration()
        out = g.update(now: 3.3, urgent: false, running: true, completionKeys: ["a#1", "b#1"])
        #expect(out == [.celebrate], "引擎没接住的庆功稍后补发")
        out = g.update(now: 3.6, urgent: false, running: true, completionKeys: ["a#1", "b#1"])
        #expect(out.isEmpty, "只补一次")
    }

    @Test("正在连拍橙铃时新完成暂存，退回巡逻后即使常驻 🔔 3 仍在也立刻补发庆功")
    func celebrateAllowedDuringPersistentDecideAfterBellBurst() {
        var g = PinePetBusinessGate()
        _ = g.update(now: 0, urgent: true, running: true, completionKeys: [])
        // t=1.0 刚切入拍板态，连拍橙铃中（blocked = true）：新完成先暂存不打断拍铃
        let o1 = g.update(now: 1, urgent: true, running: true, completionKeys: [])
        #expect(o1 == [.setApp(.decide)])
        let o2 = g.update(now: 2, urgent: true, running: true, completionKeys: ["x#1"], blocked: true)
        #expect(!o2.contains(.celebrate), "正在连拍橙铃的 3 秒内不得打断拍铃")
        #expect(g.pendingCelebration)

        // t=6.0 松鼠已拍完退回盯/巡逻（blocked = false），即便顶栏仍有常驻 🔔 3（urgent = true），必须立刻放行庆功！
        let o3 = g.update(now: 6, urgent: true, running: true, completionKeys: ["x#1"], blocked: false)
        #expect(o3 == [.celebrate], "常驻待拍板不得永久卡死新完成庆功")
        #expect(!g.pendingCelebration)
    }

    @Test("常驻 🔔 3 期间：松鼠退回巡逻后新待回复触发庆功，且庆功收尾不立刻重拍橙铃")
    @MainActor
    func persistentDecideCelebratesAndSettlesQuietly() {
        let h = PetHarness()
        let e = h.e
        var g = PinePetBusinessGate()
        var t = 0.0

        // 1. 常驻 3 条待拍板上线：先连拍 3 下，再等待退回巡逻
        _ = g.update(now: t, urgent: true, running: true, completionKeys: ["old#1"])
        t += 0.6
        let enter = g.update(now: t, urgent: true, running: true, completionKeys: ["old#1"])
        #expect(enter == [.setApp(.decide)])
        e.setApp(.decide)
        h.run(12.0) // 拍完 3 下 + 盯完 7 秒 → 叹气退回巡逻
        t += 12.0
        #expect(!e.isActivelyPattingBell, "松鼠应已退回巡逻，不再处于连拍高潮")
        let bellsBeforeCelebrate = h.rings

        // 2. 常驻 🔔 3 仍在，此时新任务完成进入「待你回复」
        let out = g.update(now: t, urgent: true, running: true, completionKeys: ["old#1", "taskA#reply:turn1"], blocked: e.isActivelyPattingBell)
        #expect(out == [.celebrate], "常驻待拍板巡逻态下新待回复必须触发庆功")
        #expect(e.requestCelebrate())
        #expect(e.M.name == .celebrate)

        // 3. 跑完整个摘果庆功，验证绿气泡弹跳 + 庆功收尾静默回到 .decide 且不会立刻回头再拍 3 下橙铃
        h.run(7.5)
        #expect(h.hops >= 1, "真实绿气泡必须弹跳")
        #expect(e.M.name != .celebrate)
        e.settleAppSilently(g.stableApp)
        #expect(e.app == .decide)
        h.run(3.0)
        #expect(h.rings == bellsBeforeCelebrate, "庆功刚结束静默回 .decide 不应立刻回头重拍 3 下")
    }

    @Test("同一会话再次完成新一轮回复（即使回复短句相同、凭新回合令牌）也必须再次触发庆功")
    func sameSessionSecondTurnCelebratesAgain() {
        var g = PinePetBusinessGate()
        _ = g.update(now: 0, urgent: false, running: true, completionKeys: ["s1#fp0"])
        // 第 1 轮完成
        let r1 = g.update(now: 1, urgent: false, running: true, completionKeys: ["s1#reply:turn-1", "s1#len:10:p:same:s:same"])
        #expect(r1 == [.celebrate])
        // 冷却过后，同一会话再次完成第 2 轮（即便文本指纹一致，新 banner 令牌不同也必触发）
        let r2 = g.update(now: 6.5, urgent: false, running: true, completionKeys: ["s1#reply:turn-2", "s1#len:10:p:same:s:same"])
        #expect(r2 == [.celebrate])
    }

    @Test("完整链路：任务完成 → Whisper「待你回复 ✓」暂缓 → 缩回露出绿气泡 💬 瞬间立刻弹跳 + 翠绿波纹 + 摘果庆功")
    @MainActor
    func whisperRetractThenCelebrateUnderLiveGreenBubble() {
        let h = PetHarness()
        let e = h.e
        var g = PinePetBusinessGate()

        // 建立冷启动基线
        _ = g.update(now: 0, urgent: true, running: true, completionKeys: [])
        _ = g.update(now: 0.6, urgent: true, running: true, completionKeys: [])
        e.setApp(.decide)
        h.run(12.0) // 常驻 🔔 下松鼠已退回巡逻

        // t=13.0 任务完成：同时拉出 Whisper「待你回复 ✓」（持续 2.5s），期间 whisperSettling=true 暂缓庆功
        let duringWhisper = g.update(now: 13.0, urgent: true, running: true, completionKeys: ["s-new#reply:u1"], blocked: true)
        #expect(duringWhisper.isEmpty)
        #expect(g.pendingCelebration)

        // t=15.8 Whisper 缩回，常规收起态 353pt 露出真实绿气泡 💬，上报真实屏幕锚点
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let cx: CGFloat = 756
        let px: CGFloat = 1.15
        let layout = PinePetOverlayLayout.compute(
            centerX: cx, bottom: screen.maxY - 33, maxWindowWidth: 608,
            screen: screen, px: px, backingScale: 2,
            edgeArt: 16, belowArt: 44, sideMarginPt: 40
        )
        let realBubbleScreen = CGPoint(x: cx + 148, y: screen.maxY - 16.5)
        e.G = PinePetAnchorMath.engineGeometry(
            base: e.G, centerX: cx, bodyWidth: 337, bottomRadius: 12,
            frame: layout.frame, px: px, bw: layout.bw, bh: layout.bh, edgeArt: 16,
            bell: CGPoint(x: cx + 114, y: screen.maxY - 16.5),
            bubble: realBubbleScreen,
            fallback: realBubbleScreen
        )

        // Whisper 收回稳定 → blocked=false → 立刻触发庆功
        let afterRetract = g.update(now: 15.8, urgent: true, running: true, completionKeys: ["s-new#reply:u1"], blocked: false)
        #expect(afterRetract == [.celebrate])
        #expect(e.requestCelebrate())
        h.run(0.08)

        // 校验：真实绿气泡弹跳 + 双层翠绿波纹精确落在绿气泡正中（<= 2pt）+ 奖励松果滑出
        #expect(h.hops >= 1, "绿气泡必须弹跳")
        #expect(e.G.bubAnchored, "绿气泡锚点必须有效")
        let greenRings = e.fx.filter { $0.type == .ring && $0.col == 0x8CF5A8 }
        #expect(greenRings.count == 2, "必须生成双层翠绿波纹")
        let ringScreenX = PinePetAnchorMath.screenX(canvasX: greenRings[0].x, ox: layout.frame.minX, px: px)
        #expect(abs(ringScreenX - realBubbleScreen.x) <= 2.0, "翠绿波纹必须对准绿气泡正中（差 \(abs(ringScreenX - realBubbleScreen.x))pt）")
        #expect(e.gift.on, "暖金奖励松果必须滑出")

        // 跑完全程：松鼠冲过去摘果连啃三口鼓腮冒爱心
        h.run(7.0)
        #expect(h.hops >= 2, "摘果瞬间绿气泡再次弹跳")
        #expect(e.M.name != .celebrate, "庆功自然收尾回巡逻")
    }

    @Test("无任务运行 45 秒后打盹，有任务立即醒来")
    func idleGate() {
        var g = PinePetBusinessGate()
        var out: [PinePetBusinessGate.Output] = []
        out += g.update(now: 0, urgent: false, running: false, completionKeys: [])
        out += g.update(now: 30, urgent: false, running: false, completionKeys: [])
        #expect(out.isEmpty)
        out += g.update(now: 46, urgent: false, running: false, completionKeys: [])
        #expect(out == [.setApp(.idle)])
        out = g.update(now: 47, urgent: false, running: true, completionKeys: [])
        #expect(out == [.setApp(.working)])
    }
}

@Suite("PinePet P0-3 窗口弹簧与离屏防线")
struct PinePetSpringLayoutTests {

    @Test("10/12/15/30/60Hz 及 dt=0.1s 下面板 169→560→33→420→33 反复突变：不发散、无 NaN、不离屏")
    func springNeverDiverges() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let heights: [Double] = [169, 560, 33, 420, 33, 560, 33]
        for hz in [10.0, 12, 15, 30, 60, 1 / 0.1] {
            let dt = 1 / hz
            for px in [1.15, 1.725] as [CGFloat] {
                var spring = PinePetCritSpring(value: 982 - 33)
                for h in heights {
                    let target = 982 - h
                    var t = 0.0
                    var maxOvershoot = 0.0
                    let startSign = (spring.value - target).sign
                    while t < 1.5 {
                        spring.step(to: target, dt: dt)
                        #expect(spring.value.isFinite && spring.velocity.isFinite)
                        let off = spring.value - target
                        if off != 0 && off.sign != startSign { maxOvershoot = max(maxOvershoot, abs(off)) }
                        let L = PinePetOverlayLayout.compute(centerX: 756, bottom: CGFloat(spring.value), maxWindowWidth: 640,
                                                             screen: screen, px: px, backingScale: 2,
                                                             edgeArt: 34, belowArt: 84, sideMarginPt: 44)
                        #expect(L.frame.minY >= screen.minY - 0.01, "\(hz)Hz 窗口底部离屏 \(L.frame.minY)")
                        #expect(L.bottom <= screen.maxY && L.bottom >= screen.minY, "\(hz)Hz 挂点离屏 \(L.bottom)")
                        #expect(L.frame.minX >= screen.minX && L.frame.maxX <= screen.maxX)
                        t += dt
                    }
                    #expect(abs(spring.value - target) < 0.3, "\(hz)Hz 1.5 秒内必须贴齐")
                    #expect(maxOvershoot <= 0.01, "临界阻尼不应超调")
                }
            }
        }
    }

    @Test("非有限值 / 超大步长立即贴齐目标")
    func springSnapsOnGarbage() {
        var s = PinePetCritSpring(value: .nan)
        s.step(to: 100, dt: 1 / 60)
        #expect(s.value.isFinite)
        var s2 = PinePetCritSpring(value: 0)
        s2.velocity = .infinity
        s2.step(to: 50, dt: 1 / 60)
        #expect(s2.value == 50 && s2.velocity == 0)
        var s3 = PinePetCritSpring(value: 0)
        s3.step(to: 500, dt: 10)
        #expect(abs(s3.value - 500) < 0.3)
    }

    @Test("挂点钳制：越界 / 负坐标副屏 / 无刘海屏都贴在屏幕内")
    func clampCovers() {
        let side = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let L = PinePetOverlayLayout.compute(centerX: -960, bottom: 5000, maxWindowWidth: 640, screen: side,
                                             px: 1.15, backingScale: 1, edgeArt: 34, belowArt: 84, sideMarginPt: 44)
        #expect(L.bottom == side.maxY)
        #expect(L.frame.minX >= side.minX && L.frame.maxX <= side.maxX)
        let L2 = PinePetOverlayLayout.compute(centerX: -960, bottom: -5000, maxWindowWidth: 640, screen: side,
                                              px: 1.725, backingScale: 2, edgeArt: 34, belowArt: 84, sideMarginPt: 44)
        #expect(L2.frame.minY >= side.minY - 0.01)
        let L3 = PinePetOverlayLayout.compute(centerX: .nan, bottom: .nan, maxWindowWidth: 640, screen: side,
                                              px: 1.15, backingScale: 1, edgeArt: 34, belowArt: 84, sideMarginPt: 44)
        #expect(L3.frame.minX.isFinite && L3.frame.minY.isFinite)
    }

    @Test("真实黑壳底边真源：NSPanel 预留 560pt 但真实黑色外壳仅 310pt 时，挂件紧贴 310pt 底边绝不悬空")
    func realShellBottomIgnoresOversizedTransparentPanel() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        // NSPanel 预留了 560pt 高度（minY = 422, maxY = 982）
        let oversizedPanel = CGRect(x: 452, y: screen.maxY - 560, width: 608, height: 560)
        // NotchView 真实渲染的黑色 LiquidNotchShape 高度仅 310pt
        let realShell = PinePetShellRect(
            localRect: CGRect(x: 0, y: 0, width: 608, height: 310),
            shoulder: 10,
            bottomRadius: 22,
            isOpen: true,
            isWhisper: false
        )

        let edge = PinePetAnchorMath.resolvedCapsuleEdge(
            panelFrame: oversizedPanel,
            shell: realShell,
            expectedIsOpen: true,
            expectedIsWhisper: false,
            fallbackCenterX: 756,
            fallbackTopY: screen.maxY,
            fallbackBodyWidth: 588,
            fallbackHeight: 560,
            fallbackBottomRadius: 22
        )

        // 必须精确贴在 982 - 310 = 672pt，绝不能掉到 982 - 560 = 422pt！
        #expect(abs(edge.bottomY - (screen.maxY - 310)) < 0.01)
        #expect(abs(edge.bodyWidth - 588) < 0.01)
        #expect(abs(edge.centerX - 756) < 0.01)
        #expect(edge.bottomRadius == 22)

        // 同时校验展开态巡逻边界避开 22pt 左右底边大圆角，稳抓平直段
        let layout = PinePetOverlayLayout.compute(
            centerX: edge.centerX, bottom: edge.bottomY, maxWindowWidth: 608,
            screen: screen, px: 1.15, backingScale: 2, edgeArt: 34, belowArt: 84, sideMarginPt: 44
        )
        let G = PinePetAnchorMath.engineGeometry(
            base: PinePetGeometry(), centerX: edge.centerX, bodyWidth: edge.bodyWidth, bottomRadius: edge.bottomRadius,
            frame: layout.frame, px: 1.15, bw: layout.bw, bh: layout.bh, edgeArt: 34,
            bell: nil, bubble: nil, fallback: CGPoint(x: edge.centerX + 100, y: screen.maxY - 16)
        )
        let leftScreenX = PinePetAnchorMath.screenX(canvasX: G.left, ox: layout.frame.minX, px: 1.15)
        let rightScreenX = PinePetAnchorMath.screenX(canvasX: G.right, ox: layout.frame.minX, px: 1.15)
        let flatLeft = edge.centerX - edge.bodyWidth / 2 + edge.bottomRadius
        let flatRight = edge.centerX + edge.bodyWidth / 2 - edge.bottomRadius
        #expect(leftScreenX >= flatLeft, "左巡逻边界 \(leftScreenX) 必须位于左圆角平直段内（>= \(flatLeft)）")
        #expect(rightScreenX <= flatRight, "右巡逻边界 \(rightScreenX) 必须位于右圆角平直段内（<= \(flatRight)）")
    }

    @Test("彻底移除 1px 贯穿黑线：渲染浮层在 edge 上方不含任何独立黑色横线像素")
    @MainActor
    func rendererNeverDrawsFullWidthBlackSeamLine() {
        let h = PetHarness()
        let renderer = PinePetRenderer(width: 300, height: 108)
        renderer.render(h.e)
        let edge = pnRound(h.e.G.edge)
        let w = renderer.canvas.width
        // 检查 edge - 1 整行及上方区域：不再有 0xFF000000 贯穿接缝横线
        var opaqueAboveEdge = 0
        for y in 0..<edge {
            for x in 0..<w {
                let px = renderer.canvas.pixels[y * w + x]
                if (px >> 24) != 0 {
                    opaqueAboveEdge += 1
                }
            }
        }
        #expect(opaqueAboveEdge == 0, "黑边上方（y < \(edge)）不应绘制任何接缝黑线，实测非透明像素数 \(opaqueAboveEdge)")
    }

    @Test("展开 ↔ 收起过渡淡隐状态机：60ms 淡出隐藏、仅在落定后贴边淡入、高频连切永不卡隐")
    func transitionFadePreventsMidAirFloatAndNeverSticksHidden() {
        var f = PinePetTransitionFade()
        #expect(f.phase == .visible && f.alpha == 1.0)

        // 触发打开：60ms 内淡出到 0，期间不发出 snap
        f.begin(now: 1.0, settleDelay: 0.34)
        #expect(f.phase == .fadingOut)
        let s1 = f.step(now: 1.03)
        #expect(!s1)
        #expect(f.alpha > 0.0 && f.alpha < 1.0)
        let s2 = f.step(now: 1.07)
        #expect(!s2)
        #expect(f.phase == .hidden && f.alpha == 0.0)

        // 隐藏中途发生高度测高修正（如 520 -> 310）：略顺延但不超过 maxHiddenDuration
        f.begin(now: 1.25, settleDelay: 0.14)
        #expect(f.phase == .hidden && f.alpha == 0.0)
        let s3 = f.step(now: 1.35)
        #expect(!s3)
        #expect(f.alpha == 0.0)

        // 到点揭示：本帧返回 true 通知立刻 snap 贴边，随后 120ms 柔和淡入回 1.0
        let s4 = f.step(now: 1.40)
        #expect(s4)
        #expect(f.phase == .fadingIn && f.alpha == 0.0)
        let s5 = f.step(now: 1.46)
        #expect(!s5)
        #expect(f.alpha > 0.0 && f.alpha < 1.0)
        let s6 = f.step(now: 1.55)
        #expect(!s6)
        #expect(f.phase == .visible && f.alpha == 1.0)

        // 极限连切风暴：持续触发 begin，也必须在 maxHiddenDuration 硬上限后恢复可见
        var storm = PinePetTransitionFade()
        var t = 10.0
        storm.begin(now: t, settleDelay: 0.34)
        var revealed = false
        for _ in 0..<40 {
            t += 0.02
            if t < 10.50 { storm.begin(now: t, settleDelay: 0.24) }
            if storm.step(now: t) { revealed = true }
        }
        #expect(revealed, "高频连切也必须在硬上限内揭示，绝不卡隐")
        #expect(storm.phase == .visible && storm.alpha == 1.0)
    }
}

@Suite("PinePet P1 互动修复")
@MainActor
struct PinePetP1Tests {

    @Test("P1-2：透明边缘点不命中，松鼠 / 松果实体像素命中")
    func alphaMaskHit() {
        let h = PetHarness()
        let e = h.e
        h.run(0.1)
        // 松果中心必中
        let (cx, cy) = e.coneCenter()
        #expect(e.hitConeMask(cx, cy))
        // 松果包围盒右下角是透明区：不得命中
        #expect(!e.hitConeMask(cx + 6.4, cy + 7.4))
        // 松鼠身体实心处命中
        let (bx, by) = e.L2W(PinePetEngine.O.x + 10, PinePetEngine.O.y + 6)
        #expect(e.hitSquirrelMask(bx, by))
        // 松鼠包围盒内、远离实体像素的透明角落：不得命中（老的矩形命中会误吞）
        var missFound = false
        for dy in stride(from: -8.5, through: 8.5, by: 1) {
            for dx in stride(from: -9.5, through: 9.5, by: 1) {
                let (hx, hy) = e.L2W(PinePetEngine.O.x + 10, PinePetEngine.O.y + 7)
                let x = hx + dx, y = hy + dy
                if e.hitSquirrel(x, y) && !e.hitSquirrelMask(x, y) { missFound = true }
            }
        }
        #expect(missFound, "矩形内应存在被精确命中排除的透明区")
    }

    @Test("P1-2：拖拽到画布外极端坐标，松果始终留在可见画布内")
    func dragClampedInsideCanvas() {
        let h = PetHarness()
        let e = h.e
        let (cx, cy) = e.coneCenter()
        #expect(e.onDown(cx, cy))
        h.run(0.6)
        for (x, y) in [(cx + 20, 400.0), (-300, cy), (900, 200), (cx, -50)] {
            h.move(x, y)
            h.run(0.5) {
                if e.cone.mode == .drag {
                    #expect(e.cone.x >= 0 && e.cone.x <= e.G.bw, "x=\(e.cone.x)")
                    #expect(e.cone.y >= e.G.edge - 1 && e.cone.y <= e.G.bh, "y=\(e.cone.y)")
                }
            }
        }
        e.onUp()
        #expect(h.waitUntil(4.0) { h.coneSettled } != nil)
    }

    @Test("P1-3：缩树洞试演 0.33s 后切入待处理 / 空闲，demoOn 立即归零、帧率回落")
    func demoCancelledByBusiness() {
        for target in [PinePetApp.decide, .idle] {
            let h = PetHarness()
            let e = h.e
            e.runDemo(.hide)
            #expect(e.demoOn)
            h.run(0.33)
            e.setApp(target)
            #expect(!e.demoOn, "\(target) 接管后试演必须立即收尾")
            #expect(e.demoCursor == nil)
            if target == .idle {
                h.run(2.0)
                #expect(!e.wantsHighFrameRate)
            }
        }
    }

    @Test("P1-3：任何试演都有 12 秒硬上限")
    func demoHardCap() {
        let h = PetHarness()
        let e = h.e
        e.runDemo(.hide)
        e.setMode(.patrol, ph: .pause)   // 让脚本永远等不到期望的子状态
        h.run(12.5)
        #expect(!e.demoOn)
    }

    @Test("P1-1：显式试演「拍橙铃」不被展开态吞掉；顶栏没有真实橙铃时不对空气拍、不画错位波纹")
    func patDemoNotSuppressed() {
        let h = PetHarness()
        let e = h.e
        e.panelOpen = true
        e.runDemo(.decide)
        _ = h.waitUntil(4.0) { e.M.ph == .stare }
        #expect(h.rings == 3, "试演拍铃不应被展开态吞掉")
        let h2 = PetHarness(seed: 9)
        h2.e.G.bellAnchored = false
        h2.e.G.bubAnchored = false
        h2.e.setApp(.decide)
        _ = h2.waitUntil(4.0) { h2.e.M.ph == .stare }
        #expect(!h2.e.fx.contains { $0.type == .ring }, "图标不可见时不得画波纹")
        #expect(h2.rings == 0, "顶栏没有真实橙铃（如横幅展开）时绝不对着空气拍")
    }
}


@Suite("PinePet 活人感：松果微风 / 轻扫 / 逗果 / 常驻待拍板")
@MainActor
struct PinePetAliveTests {

    @Test("空闲挂着 10 秒：松果持续柔和微风摆动，幅度 > 0 且不超过安全上限，量化后也确实逐格变化")
    func ambientSway() {
        let h = PetHarness(seed: 3)
        let e = h.e
        var minA = Double.infinity, maxA = -Double.infinity
        var quantSteps = Set<Int>()
        var hungFrames = 0
        h.run(10) {
            guard e.cone.mode == .hung, e.M.name != .eat, !(e.M.name == .patrol && e.M.ph == .reach) else { return }
            hungFrames += 1
            minA = min(minA, e.cone.ang)
            maxA = max(maxA, e.cone.ang)
            quantSteps.insert(pnRound(e.cone.ang / PinePetEngine.angQuant))
        }
        #expect(hungFrames > 60)
        #expect(maxA - minA > 0.06, "松果不能僵死在 0°")
        #expect(quantSteps.count >= 3, "渲染量化后至少要有 3 个不同角度帧")
        #expect(max(abs(minA), abs(maxA)) < 0.75, "任何时候都不超过硬上限")
    }

    @Test("小角度摆动用逐行错位：挂枝行永不移动、越往下错位越大、微风幅度下底部最多错 2 格")
    func rowShearClean() {
        for k in -10...10 {
            let q = Double(k) * PinePetEngine.angQuant
            #expect(PinePetEngine.coneRowShift(row: 0, angle: q) == 0, "挂枝必须钉在黑边上")
            var prev = 0
            for r in 0..<Int(PinePetEngine.CH) {
                let sh = abs(PinePetEngine.coneRowShift(row: r, angle: q))
                #expect(sh >= prev && sh - prev <= 1, "相邻行错位最多差 1 格，轮廓连续不裂")
                prev = sh
            }
        }
        #expect(abs(PinePetEngine.coneRowShift(row: 12, angle: PinePetEngine.swayMax)) <= 2)
        #expect(abs(PinePetEngine.coneRowShift(row: 12, angle: 0.09)) >= 1, "微风幅度下必须肉眼可见")
    }

    @Test("纯微风待机不占高帧率：没有冲量时 coneExcited 为假")
    func swayStaysLowPower() {
        let h = PetHarness(seed: 11)
        let e = h.e
        e.setApp(.idle)
        h.run(3)
        var excitedFrames = 0, frames = 0
        h.run(6) {
            frames += 1
            if e.coneExcited { excitedFrames += 1 }
        }
        #expect(Double(excitedFrames) / Double(frames) < 0.05, "纯微风待机应几乎全程低帧率")
        #expect(e.M.name == .doze)
    }

    @Test("鼠标不按键快速轻扫松果：明显角速度冲量 + 小碎屑 + 松鼠回头，随后阻尼回到微风幅度")
    func hoverBrush() {
        let h = PetHarness(seed: 5)
        let e = h.e
        e.setApp(.idle)
        h.run(2)
        let (cx, cy) = e.coneCenter()
        let before = abs(e.cone.angV)
        let crumbsBefore = e.fx.filter { $0.type == .crumb }.count
        for i in 0..<6 { h.move(cx - 9 + Double(i) * 3.6, cy) }
        #expect(!e.ptr.down)
        #expect(abs(e.cone.angV) > before + 1.0, "轻扫应给出明显冲量")
        #expect(e.fx.filter { $0.type == .crumb }.count > crumbsBefore, "应伴随像素碎屑")
        #expect(e.sq.lookConeUntil > e.now, "松鼠应好奇回头看松果")
        var peak = 0.0
        h.run(0.6) { peak = max(peak, abs(e.cone.ang)) }
        #expect(peak > PinePetEngine.swayMax, "被扫后摆幅应明显大于微风")
        e.onLeave()
        h.run(4)
        #expect(abs(e.cone.ang) <= PinePetEngine.swayMax + 0.04, "4 秒内阻尼回到微风幅度")
        #expect(!e.coneExcited)
    }

    @Test("巡逻期间会主动凑过去伸爪拍松果，把松果拍得荡起来")
    func squirrelBatsCone() {
        let h = PetHarness(seed: 9)
        let e = h.e
        e.setApp(.working)
        var sawReach = false, sawEat = false, peak = 0.0
        h.run(60) {
            if e.M.name == .patrol && e.M.ph == .reach { sawReach = true }
            if e.M.name == .eat { sawEat = true }
            if e.cone.mode == .hung { peak = max(peak, abs(e.cone.ang)) }
        }
        #expect(sawReach, "60 秒巡逻里应至少主动拍一次松果")
        #expect(sawReach || sawEat)
        #expect(peak > PinePetEngine.swayMax, "被拍后松果应明显荡起")
    }

    @Test("常驻待拍板 20 秒不操作：松鼠不会永久卡在铃下，会回去巡逻 / 逗果，并按周期再温和催")
    func persistentDecideNotStuck() {
        let h = PetHarness(seed: 21)
        let e = h.e
        e.setApp(.decide)
        var patTime = 0.0, playTime = 0.0
        let dt = 1.0 / 60
        h.run(20) {
            if e.M.name == .pat { patTime += dt } else if [.patrol, .eat].contains(e.M.name) { playTime += dt }
        }
        #expect(e.app == .decide, "待拍板仍在")
        #expect(patTime < 12, "20 秒里在铃下的时间应有限（实际 \(patTime)）")
        #expect(playTime > 8, "应回去巡逻 / 逗果（实际 \(playTime)）")
        #expect(e.decideRestUntil > e.now, "处于休息期")
        // 周期温和再催
        let r0 = h.rings
        #expect(h.waitUntil(50) { h.rings >= r0 + 2 } != nil, "休息期过后应再催")
    }

    @Test("待拍板期间又来新的：立刻重新跑回铃下连拍 3 下")
    func newDecideNudges() {
        let h = PetHarness(seed: 4)
        let e = h.e
        e.setApp(.decide)
        _ = h.waitUntil(12) { e.M.name == .patrol }
        #expect(e.M.name == .patrol)
        let r0 = h.rings
        e.nudgeDecide()
        #expect(e.M.name == .pat && e.M.ph == .dash)
        #expect(h.waitUntil(4) { h.rings >= r0 + 3 } != nil)
    }
}

// MARK: - 灵动岛被拉长时的真实对位

@MainActor
@Suite("PinePet 对位：胶囊 353 / 465 / 608pt × 1:1 / 1.5× 时拍铃、波纹、摘果都落在真实图标正下方")
struct PinePetAnchorAlignmentTests {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let cx: CGFloat = 756

    private struct Case { let window: CGFloat; let shoulder: CGFloat; let radius: CGFloat; let px: CGFloat; let backing: CGFloat }

    private var cases: [Case] {
        var list: [Case] = []
        for (w, sh, r) in [(CGFloat(353), CGFloat(8), CGFloat(12)), (465, 8, 14), (608, 10, 22)] {
            for px in [CGFloat(1.15), 1.15 * 1.5] {
                for bs in [CGFloat(1), 2] { list.append(Case(window: w, shoulder: sh, radius: r, px: px, backing: bs)) }
            }
        }
        return list
    }

    /// 按控制器同一条链路换算：图标面板内坐标 → 屏幕 → 画布几何
    private func geometry(_ k: Case, bellScreenX: CGFloat, bubScreenX: CGFloat, bellAnchored: Bool = true)
        -> (PinePetGeometry, CGRect) {
        let body = k.window - k.shoulder * 2
        let top = screen.maxY, bottom = top - 33
        let L = PinePetOverlayLayout.compute(centerX: cx, bottom: bottom, maxWindowWidth: 608, screen: screen,
                                             px: k.px, backingScale: k.backing, edgeArt: PinePetController.edgeArt,
                                             belowArt: PinePetController.belowArt, sideMarginPt: PinePetController.sideMarginPt)
        // 面板窗口比胶囊宽且不一定从胶囊左缘起算：锚点只认面板真实屏幕位置
        let panel = CGRect(x: cx - 330, y: top - 220, width: 660, height: 220)
        func viaPanel(_ x: CGFloat) -> CGPoint {
            let local = CGPoint(x: x - panel.minX, y: panel.maxY - (top - 16.5))
            return PinePetAnchorMath.screenPoint(panelLocal: local, panelFrame: panel)
        }
        let G = PinePetAnchorMath.engineGeometry(
            base: PinePetGeometry(), centerX: cx, bodyWidth: body, bottomRadius: k.radius,
            frame: L.frame, px: k.px, bw: L.bw, bh: L.bh, edgeArt: PinePetController.edgeArt,
            bell: bellAnchored ? viaPanel(bellScreenX) : nil, bubble: viaPanel(bubScreenX),
            fallback: CGPoint(x: cx + 120, y: top - 16.5))
        return (G, L.frame)
    }

    @Test("拍铃点 / 波纹中心 / 摘果点与真实图标中心差 ≤ 2pt（含贴近外缘的铃铛）")
    func strikeAndPickAlignWithRealIcon() {
        for k in cases {
            let body = k.window - k.shoulder * 2
            for bellOffset in [CGFloat(16), 40] {
                let bellReal = cx + body / 2 - bellOffset
                let bubReal = cx + body / 2 - bellOffset - 18
                let (G, frame) = geometry(k, bellScreenX: bellReal, bubScreenX: bubReal)
                let tag = "宽\(k.window) px\(k.px) 背板\(k.backing) 铃距外缘\(bellOffset)"
                // 波纹 / 晃铃落点
                let ringX = PinePetAnchorMath.screenX(canvasX: G.bellX, ox: frame.minX, px: k.px)
                #expect(abs(ringX - bellReal) <= 2, "\(tag)：波纹中心偏 \(ringX - bellReal)pt")
                let giftX = PinePetAnchorMath.screenX(canvasX: G.bubX, ox: frame.minX, px: k.px)
                #expect(abs(giftX - bubReal) <= 2, "\(tag)：摘果点偏 \(giftX - bubReal)pt")

                // 真跑引擎：冲到铃下连拍，站位不被巡逻边界截短，拍击点 = 真铃
                let h = PetHarness()
                let e = h.e
                e.px = Double(k.px)
                e.G = G
                e.clampIntoRange()
                e.setApp(.decide)
                var strikeX: Double?
                let hit = h.waitUntil(5) {
                    if e.M.name == .pat && e.M.ph == .hits, let s = e.fx.last(where: { $0.type == .spark }) { strikeX = s.x }
                    return h.rings >= 1
                }
                #expect(hit != nil, "\(tag)：应冲到铃下拍响")
                #expect(abs(e.sqWX() - (G.bellX - 9)) < 1.5, "\(tag)：站位被截短 \(e.sqWX() - (G.bellX - 9)) 格")
                if let sx = strikeX {
                    let sxPt = PinePetAnchorMath.screenX(canvasX: sx, ox: frame.minX, px: k.px)
                    #expect(abs(sxPt - bellReal) <= 2, "\(tag)：拍击点偏 \(sxPt - bellReal)pt")
                }

                // 庆功：气泡落点 = 真气泡，松鼠能站到摘果位
                let h2 = PetHarness()
                let e2 = h2.e
                e2.px = Double(k.px)
                e2.G = G
                e2.clampIntoRange()
                #expect(e2.requestCelebrate())
                #expect(h2.waitUntil(5) { e2.M.name == .celebrate && e2.M.ph == .grab } != nil, "\(tag)：应摘到果")
                #expect(e2.gift.x == G.bubX)
                let spot = G.bubX - G.cx - (15 + PinePetEngine.CW / 2 - 11)
                #expect(abs(e2.sq.x - spot) < 1.5, "\(tag)：摘果站位偏 \(e2.sq.x - spot) 格")
            }
        }
    }

    @Test("横幅 / 卡片展开（顶栏没有真实橙铃）：绝不对着空气拍，也不画波纹")
    func noStrikeWithoutRealBell() {
        let k = cases[cases.count - 1]
        let (G, _) = geometry(k, bellScreenX: cx + 200, bubScreenX: cx + 180, bellAnchored: false)
        let h = PetHarness()
        let e = h.e
        e.G = G
        e.clampIntoRange()
        e.setApp(.decide)
        h.run(4)
        #expect(h.rings == 0)
        #expect(!e.fx.contains { $0.type == .ring })
        #expect(!(e.M.name == .pat && e.M.ph == .hits))
    }

    @Test("锚点只认面板真实屏幕位置：面板平移 / 胶囊变宽，换算结果随之精确变化")
    func anchorFollowsPanelFrame() {
        let a = PinePetAnchorMath.screenPoint(panelLocal: CGPoint(x: 500, y: 16), panelFrame: CGRect(x: 426, y: 762, width: 660, height: 220))
        #expect(a == CGPoint(x: 926, y: 966))
        let b = PinePetAnchorMath.screenPoint(panelLocal: CGPoint(x: 500, y: 16), panelFrame: CGRect(x: 446, y: 762, width: 620, height: 220))
        #expect(b.x - a.x == 20)
    }
}
