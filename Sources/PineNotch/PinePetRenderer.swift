import Foundation

/// 精灵缓存：基础帧 + 派生帧 + 腮帮档位 + 门牙，全部预烘焙为整数像素位图
@MainActor
final class PinePetSpriteBank {
    static let shared = PinePetSpriteBank()

    /// 全部可用帧（基础 10 帧 + 派生 5 帧）的字符矩阵
    let frames: [String: [String]]
    private var frameCache: [String: PinePetSprite] = [:]
    private var stretchRowCache: [String: PinePetSprite] = [:]
    private var spikeCache: [String: [(Int, Int)]] = [:]
    let cone: PinePetSprite
    let gift: PinePetSprite
    private var bittenCache: [Int: PinePetSprite] = [:]
    let paw: PinePetSprite
    let footDangle: PinePetSprite
    private var fxCache: [String: PinePetSprite] = [:]

    static let bites: [[(Int, Int, Int, Int)]] = [[], [(8, 4, 3, 3)], [(8, 4, 3, 3), (6, 5, 3, 4), (9, 7, 2, 3)], [(0, 0, 15, 17)]]

    private init() {
        frames = Self.buildFrameTable()
        cone = PinePetSprite(rows: PinePetArt.pinecone, palette: PinePetArt.palette)
        paw = PinePetSprite(rows: PinePetArt.paw, palette: PinePetArt.palette)
        footDangle = PinePetSprite(rows: PinePetArt.footDangle, palette: PinePetArt.palette)
        // 奖励松果：外圈 1px 暖金柔光（与原型同样以 0.55 透明度叠涂），再贴原版松果
        let W = PinePetArt.pinecone[0].count, H = PinePetArt.pinecone.count
        let canvas = PinePetCanvas(width: W + 4, height: H + 4)
        let glow = PinePetArt.fxPalette["z"] ?? 0xFFE59A
        for (r, row) in PinePetArt.pinecone.enumerated() {
            for (i, ch) in row.enumerated() where ch != "." {
                canvas.fill(i + 1, r + 2, 1, 1, rgb: glow, alpha: 0.55)
                canvas.fill(i + 3, r + 2, 1, 1, rgb: glow, alpha: 0.55)
                canvas.fill(i + 2, r + 1, 1, 1, rgb: glow, alpha: 0.55)
                canvas.fill(i + 2, r + 3, 1, 1, rgb: glow, alpha: 0.55)
            }
        }
        canvas.blit(cone, 2, 2)
        var g = PinePetSprite(width: W + 4, height: H + 4)
        g.pixels = canvas.pixels
        gift = g
    }

    /// 由补丁表生成派生帧（纯函数，单测直接校验）
    static func applyEdits(_ rows: [String], _ edits: [PinePetEdit]) -> [String] {
        var g = rows.map { Array($0) }
        for e in edits {
            guard e.r >= 0, e.r < g.count else { continue }
            for (i, ch) in e.s.enumerated() {
                let c = e.c + i
                if c >= 0 && c < g[e.r].count { g[e.r][c] = ch }
            }
        }
        return g.map { String($0) }
    }

    /// 全部帧字符矩阵（只算一次，命中检测复用）
    static let buildFrameTableCached: [String: [String]] = buildFrameTable()

    static func buildFrameTable() -> [String: [String]] {
        var table = PinePetArt.baseFrames
        for p in PinePetArt.patches {
            if let base = PinePetArt.baseFrames[p.base] {
                table[p.name] = applyEdits(base, p.edits)
            }
        }
        return table
    }

    func frameRows(_ name: String, puff: Int, tooth: Bool) -> [String] {
        var rows = frames[name] ?? PinePetArt.baseFrames["SQ_LOOK_CENTER"]!
        if puff > 0 && name != "SQ_SLEEP" && puff < PinePetArt.puff.count { rows = Self.applyEdits(rows, PinePetArt.puff[puff]) }
        if tooth && name != "SQ_SLEEP" { rows = Self.applyEdits(rows, PinePetArt.tooth) }
        return rows
    }

    func frame(_ name: String, puff: Int, tooth: Bool) -> PinePetSprite {
        let key = "\(name)|\(puff)|\(tooth)"
        if let s = frameCache[key] { return s }
        let s = PinePetSprite(rows: frameRows(name, puff: puff, tooth: tooth), palette: PinePetArt.palette)
        frameCache[key] = s
        return s
    }

    /// 身体拉长时补的一行腿毛（第 1 行第 7~14 列）
    func stretchRow(_ name: String, puff: Int, tooth: Bool) -> PinePetSprite {
        let key = "\(name)|\(puff)|\(tooth)"
        if let s = stretchRowCache[key] { return s }
        let rows = frameRows(name, puff: puff, tooth: tooth)
        let r1 = Array(rows[1])
        let mid = String(r1[7..<15])
        let row = String(repeating: ".", count: 7) + mid + String(repeating: ".", count: 7)
        let s = PinePetSprite(rows: [row], palette: PinePetArt.palette)
        stretchRowCache[key] = s
        return s
    }

    /// 尾巴炸毛：沿尾巴外轮廓长出锯齿毛尖（与原型同算法）
    func tailSpikes(_ name: String) -> [(Int, Int)] {
        if let s = spikeCache[name] { return s }
        let rows = (frames[name] ?? PinePetArt.baseFrames["SQ_LOOK_CENTER"]!).map { Array($0) }
        func at(_ r: Int, _ c: Int) -> Character {
            (r >= 0 && r < rows.count && c >= 0 && c < rows[0].count) ? rows[r][c] : "."
        }
        var out: [(Int, Int)] = []
        for r in -1...7 {
            for c in -1...6 {
                if at(r, c) != "." { continue }
                let n = [(r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)].contains { a, b in at(a, b) == "o" && b <= 6 && a <= 7 }
                if n && ((r + c) % 2 + 2) % 2 == 0 { out.append((c, r)) }
            }
        }
        spikeCache[name] = out
        return out
    }

    func giftBitten(_ n: Int) -> PinePetSprite {
        let k = max(0, min(3, n))
        if let s = bittenCache[k] { return s }
        var s = gift
        for (a, b, w, h) in Self.bites[k] {
            for y in b..<(b + h) where y >= 0 && y < s.height {
                for x in a..<(a + w) where x >= 0 && x < s.width {
                    s.pixels[y * s.width + x] = 0
                }
            }
        }
        bittenCache[k] = s
        return s
    }

    func fx(_ name: String) -> PinePetSprite {
        if let s = fxCache[name] { return s }
        let s = PinePetSprite(rows: PinePetArt.fx[name] ?? ["."], palette: PinePetArt.fxPalette)
        fxCache[name] = s
        return s
    }
}

/// 把引擎当前状态绘制到像素画布（逐行对应原型 render / composeSquirrel / drawFx）
@MainActor
final class PinePetRenderer {
    let canvas: PinePetCanvas
    private let local = PinePetCanvas(width: 48, height: 40)
    private let bank = PinePetSpriteBank.shared
    private static let pal = PinePetArt.palette
    private static let fxp = PinePetArt.fxPalette

    init(width: Int, height: Int) {
        canvas = PinePetCanvas(width: width, height: height)
    }

    func resize(width: Int, height: Int) {
        canvas.resize(width: width, height: height)
    }

    /// seam：黑边正上方 1 格纯黑接缝（与胶囊同色，防止亚像素缝隙露底）
    func render(_ e: PinePetEngine, seam: (Int, Int)? = nil) {
        let b = canvas
        b.clipMinY = Int.min
        b.clear()
        let edge = pnRound(e.G.edge)
        if let seam, seam.1 > seam.0 {
            b.fill(seam.0, edge - 1, seam.1 - seam.0, 1, rgb: 0x000000)
        }
        drawCone(e)
        drawGift(e)
        composeSquirrel(e, e.pose)
        // 松鼠：黑边以上全部裁掉（缩回刘海 = 真的钻进黑条里）
        b.clipMinY = edge
        let th = abs(e.sq.th) < 0.035 ? 0 : e.sq.th
        let tx = Double(pnRound(e.T.px + e.pose.jx)), ty = Double(pnRound(e.T.py + e.pose.jy))
        let c = cos(th), s = sin(th), f = e.T.f
        let ma = c * f, mb = s * f, mc = -s, md = c
        let ox = tx - (ma * e.T.lx + mc * e.T.ly)
        let oy = ty - (mb * e.T.lx + md * e.T.ly)
        var sp = PinePetSprite(width: local.width, height: local.height)
        sp.pixels = local.pixels
        b.blitAffine(sp, a: ma, b: mb, c: mc, d: md, tx: ox, ty: oy)
        b.clipMinY = Int.min
        drawFx(e, e.lastDt)
        drawCursor(e)
    }

    private func drawCone(_ e: PinePetEngine) {
        let b = canvas
        if e.cone.mode == .held { return }
        let hx = e.coneHomeX(), left = Int(hx) - Int(PinePetEngine.CW / 2)
        let edge = pnRound(e.G.edge)
        if e.cone.mode == .hung {
            // 挂着摆动用「逐行错位」而不是整体旋转：每一行像素原样保留，只按行号整体平移 0~几格，
            // 小角度也干净锐利；第 0 行（挂枝）永远钉在黑边上，不会裂开
            let q = Double(pnRound(e.cone.ang / PinePetEngine.angQuant)) * PinePetEngine.angQuant
            for j in 0..<bank.cone.height {
                b.blit(bank.cone, left + PinePetEngine.coneRowShift(row: j, angle: q), edge + j, rows: j..<(j + 1))
            }
            return
        }
        b.fill(Int(hx), edge, 1, 1, rgb: Self.pal["b"]!)
        b.blit(bank.cone, pnRound(e.cone.x - PinePetEngine.CW / 2), pnRound(e.cone.y - PinePetEngine.CH / 2))
    }

    private func drawGift(_ e: PinePetEngine) {
        guard e.gift.on, !e.gift.held else { return }
        let b = canvas
        let X = pnRound(e.gift.x)
        let edge = pnRound(e.G.edge)
        let u = e.gift.slide, ease = 1 - pow(1 - u, 3)
        let bounce = u >= 1 ? 0 : (u > 0.7 ? pnRound(sin((u - 0.7) / 0.3 * Double.pi) * 2) : 0)
        let y = edge - 2 - pnRound((PinePetEngine.CH + 4) * (1 - ease)) + bounce
        b.clipMinY = edge
        b.blit(bank.gift, X - Int((PinePetEngine.CW + 4) / 2), y)
        b.clipMinY = Int.min
        if u >= 1 && Int((e.now * 7).rounded(.down)) % 2 != 0 {
            let z = Self.fxp["z"]!
            b.fill(X + 7, edge + 3, 1, 1, rgb: z)
            b.fill(X - 7, edge + 9, 1, 1, rgb: z)
            b.fill(X + 5, edge + 12, 1, 1, rgb: z)
        }
    }

    private func limb(_ c: PinePetCanvas, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        var pts: [(Int, Int)] = []
        var ax = pnRound(x0), ay = pnRound(y0)
        let bx = pnRound(x1), by = pnRound(y1)
        let dx = abs(bx - ax), dy = -abs(by - ay), sx = ax < bx ? 1 : -1, sy = ay < by ? 1 : -1
        var err = dx + dy
        for _ in 0..<200 {
            pts.append((ax, ay))
            if ax == bx && ay == by { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; ax += sx }
            if e2 <= dx { err += dx; ay += sy }
        }
        let o = Self.pal["o"]!, m = Self.pal["m"]!
        for (x, y) in pts { c.fill(x - 1, y - 1, 2, 3, rgb: o) }
        for (x, y) in pts { c.fill(x, y, 1, 1, rgb: m) }
    }

    private func composeSquirrel(_ e: PinePetEngine, _ P: PinePetPose) {
        let c = local
        c.clipMinY = Int.min
        c.clear()
        let O = (x: Int(PinePetEngine.O.x), y: Int(PinePetEngine.O.y))
        let sprite = bank.frame(P.frame, puff: P.puff, tooth: P.tooth)
        let s = max(0, e.stretch())
        c.blit(sprite, O.x, O.y, rows: 0..<2)
        if s > 0 {
            let sr = bank.stretchRow(P.frame, puff: P.puff, tooth: P.tooth)
            for k in 0..<s { c.blit(sr, O.x, O.y + 2 + k) }
        }
        c.blit(sprite, O.x, O.y + 2 + s, rows: 2..<sprite.height)
        if P.tailPuff {
            let o = Self.pal["o"]!
            for (x, y) in bank.tailSpikes(P.frame) {
                c.fill(O.x + x, O.y + y + (y >= 2 ? s : 0), 1, 1, rgb: o)
            }
        }
        if P.dangle {
            c.blit(bank.footDangle, O.x + 13, O.y + 3 + pnRound(sin(e.now * 30)))
        }
        if P.hold {
            let so = P.snapOff ?? (0, 0)
            c.blit(bank.cone, pnRound(Double(O.x) + 15 + so.0), pnRound(Double(O.y + s) + so.1))
            c.blit(bank.paw, O.x + 15, O.y + 4 + s)
            c.blit(bank.paw, O.x + 15, O.y + 7 + s)
        }
        if P.giftHeld && e.gift.on {
            c.blit(bank.giftBitten(e.gift.bites), O.x + 13, O.y + s - 2)
            c.blit(bank.paw, O.x + 15, O.y + 4 + s)
            c.blit(bank.paw, O.x + 15, O.y + 7 + s)
        }
        for a in P.arms {
            let sy = PinePetEngine.SHOULDER.y + Double(s)
            limb(c, PinePetEngine.SHOULDER.x, sy, a.0, a.1)
            c.blit(bank.paw, pnRound(a.0) - 1, pnRound(a.1) - 1)
        }
        if P.tear {
            c.fill(O.x + 11, O.y + 11 + s, 1, 1, rgb: Self.fxp["s"]!)
        }
    }

    private func drawFx(_ e: PinePetEngine, _ dt: Double) {
        let b = canvas
        var i = e.fx.count - 1
        while i >= 0 {
            var f = e.fx[i]
            if f.delay > 0 {
                f.delay -= dt
                e.fx[i] = f
                i -= 1
                continue
            }
            f.t += dt
            if f.t >= f.life {
                e.fx.remove(at: i)
                i -= 1
                continue
            }
            if f.g != 0 { f.vy += f.g * dt }
            f.x += f.vx * dt
            f.y += f.vy * dt
            e.fx[i] = f
            let u = f.t / f.life, X = pnRound(f.x), Y = pnRound(f.y)
            switch f.type {
            case .drop:
                b.blit(bank.fx("DROP"), X - 1, Y - 2, alpha: 1 - u * u)
            case .crumb:
                b.fill(X, Y, 1, 1, rgb: f.col ?? 0xDF9E5B, alpha: 1 - u)
            case .qmark:
                let lift = u < 0.15 ? 2 - pnRound(u / 0.15 * 2) : 0
                b.blit(bank.fx("QMARK"), X - 3, Y - 4 - lift, alpha: u > 0.8 ? (1 - u) * 5 : 1)
            case .excl:
                b.blit(bank.fx("EXCL"), X - 3, Y - 4 - (u < 0.2 ? 1 : 0))
            case .star:
                let star = bank.fx("STAR")
                if u > 0.1 && u < 0.22 {
                    b.blitAffine(star, a: 2, b: 0, c: 0, d: 2, tx: Double(X) - 6, ty: Double(Y - 4) - 6)
                } else {
                    b.blit(star, X - 3, Y - 7 - pnRound(u * 3), alpha: u > 0.75 ? (1 - u) * 4 : 1)
                }
                if u < 0.5 && Int((f.t * 12).rounded(.down)) % 2 != 0 {
                    let q = Self.fxp["q"]!
                    b.fill(X - 6, Y - 9, 1, 1, rgb: q)
                    b.fill(X + 6, Y - 3, 1, 1, rgb: q)
                    b.fill(X + 4, Y - 11, 1, 1, rgb: q)
                }
            case .mstar:
                b.blit(bank.fx("MSTAR"), X - 2, Y - 2, alpha: u > 0.6 ? (1 - u) / 0.4 : 1)
            case .glint:
                let on = Int((f.t * 14).rounded(.down)) % 2 == 0
                let z = Self.fxp["z"]!, a = 1 - u * 0.6
                b.fill(X, Y, 1, 1, rgb: z, alpha: a)
                if on && u < 0.6 {
                    b.fill(X - 1, Y, 1, 1, rgb: z, alpha: a)
                    b.fill(X + 1, Y, 1, 1, rgb: z, alpha: a)
                    b.fill(X, Y - 1, 1, 1, rgb: z, alpha: a)
                    b.fill(X, Y + 1, 1, 1, rgb: z, alpha: a)
                }
            case .heart:
                b.blit(bank.fx("HEART"), X - 3, Y - 3, alpha: u > 0.7 ? (1 - u) / 0.3 : 1)
            case .zed:
                b.blit(bank.fx("ZED"), X - 1, Y - 1, alpha: sin(u * Double.pi))
            case .puff:
                let a = (1 - u) * 0.9
                b.fill(X, Y, 2, 1, rgb: 0xFFFFFF, alpha: a)
                b.fill(X + 1, Y - 1, 1, 1, rgb: 0xFFFFFF, alpha: a)
            case .speck:
                b.fill(X, Y, 1, 1, rgb: Self.pal["h"]!, alpha: 1 - u)
            case .spark:
                let r = 2 + pnRound(u * 3), w: UInt32 = 0xFFFFFF
                b.fill(X - r, Y, 2, 1, rgb: w); b.fill(X + r - 1, Y, 2, 1, rgb: w)
                b.fill(X, Y - r, 1, 2, rgb: w); b.fill(X, Y + r - 1, 1, 2, rgb: w)
                b.fill(X - r + 1, Y - r + 1, 1, 1, rgb: w); b.fill(X + r - 1, Y - r + 1, 1, 1, rgb: w)
                b.fill(X - r + 1, Y + r - 1, 1, 1, rgb: w); b.fill(X + r - 1, Y + r - 1, 1, 1, rgb: w)
            case .ring:
                let R = pnRound(3 + u * 9), a = (1 - u) * 0.95, col = f.col ?? Self.fxp["a"]!
                var x = R, y = 0, er = 1 - R
                while x >= y {
                    for (p, q) in [(x, y), (y, x), (-y, x), (-x, y), (-x, -y), (-y, -x), (y, -x), (x, -y)] {
                        b.fill(X + p, Y + q, 1, 1, rgb: col, alpha: a)
                    }
                    y += 1
                    if er < 0 { er += 2 * y + 1 } else { x -= 1; er += 2 * (y - x) + 1 }
                }
            }
            i -= 1
        }
    }

    private func drawCursor(_ e: PinePetEngine) {
        guard e.demoOn, let cur = e.demoCursor, !cur.hidden else { return }
        canvas.blit(bank.fx("CURSOR"), pnRound(cur.x), pnRound(cur.y), alpha: cur.alpha)
    }
}
