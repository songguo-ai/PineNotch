import Foundation

/// 与浏览器 `Math.round` 一致的四舍五入（-0.5 → 0，而非 Swift 的 -1），保证与 v8 原型逐像素同位
@inline(__always) func pnRound(_ v: Double) -> Int {
    guard v.isFinite else { return 0 }
    return Int((v + 0.5).rounded(.down))
}

@inline(__always) func pnClamp(_ v: Double, _ a: Double, _ b: Double) -> Double {
    max(a, min(b, v))
}

/// 预烘焙的像素精灵：每格一个预乘 ARGB（0 = 透明），整数像素、零插值
struct PinePetSprite {
    let width: Int
    let height: Int
    var pixels: [UInt32]

    init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.pixels = Array(repeating: 0, count: self.width * self.height)
    }

    /// 由字符矩阵 + 调色板烘焙；未知字符与 "." 均视为透明
    init(rows: [String], palette: [Character: UInt32]) {
        let w = rows.first?.count ?? 0
        self.init(width: w, height: rows.count)
        for (j, row) in rows.enumerated() {
            for (i, ch) in row.enumerated() where i < w {
                if let rgb = palette[ch] {
                    pixels[j * w + i] = 0xFF00_0000 | rgb
                }
            }
        }
    }

    @inline(__always) func at(_ x: Int, _ y: Int) -> UInt32 {
        guard x >= 0, y >= 0, x < width, y < height else { return 0 }
        return pixels[y * width + x]
    }
}

/// 极简软件光栅画布（替代 Canvas2D）：整数像素填充 / 精灵贴图 / 最近邻仿射贴图，支持上沿裁剪
final class PinePetCanvas {
    private(set) var width: Int
    private(set) var height: Int
    var pixels: [UInt32]
    /// 裁剪：仅绘制 y >= clipMinY 的像素（用于「黑边以上不可见」）
    var clipMinY: Int = Int.min

    init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.pixels = Array(repeating: 0, count: self.width * self.height)
    }

    func resize(width w: Int, height h: Int) {
        let nw = max(1, w), nh = max(1, h)
        guard nw != width || nh != height else { return }
        width = nw
        height = nh
        pixels = Array(repeating: 0, count: nw * nh)
    }

    func clear() {
        pixels.withUnsafeMutableBufferPointer { p in
            p.update(repeating: 0)
        }
    }

    /// 预乘 source-over 混合
    @inline(__always) private func blend(_ idx: Int, _ src: UInt32, _ alpha: Double) {
        if alpha >= 1, (src >> 24) == 0xFF {
            pixels[idx] = src
            return
        }
        let sa = Double(src >> 24) / 255.0 * alpha
        if sa <= 0 { return }
        let k = alpha
        let sr = Double((src >> 16) & 0xFF) * k
        let sg = Double((src >> 8) & 0xFF) * k
        let sb = Double(src & 0xFF) * k
        let dst = pixels[idx]
        let inv = 1 - sa
        let da = Double(dst >> 24)
        let dr = Double((dst >> 16) & 0xFF)
        let dg = Double((dst >> 8) & 0xFF)
        let db = Double(dst & 0xFF)
        let oa = UInt32(min(255, (sa * 255 + da * inv).rounded()))
        let orr = UInt32(min(255, (sr + dr * inv).rounded()))
        let og = UInt32(min(255, (sg + dg * inv).rounded()))
        let ob = UInt32(min(255, (sb + db * inv).rounded()))
        pixels[idx] = (oa << 24) | (orr << 16) | (og << 8) | ob
    }

    func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, rgb: UInt32, alpha: Double = 1) {
        guard w > 0, h > 0, alpha > 0 else { return }
        let x0 = max(0, x), y0 = max(max(0, y), clipMinY)
        let x1 = min(width, x + w), y1 = min(height, y + h)
        guard x0 < x1, y0 < y1 else { return }
        let src = 0xFF00_0000 | (rgb & 0xFFFFFF)
        let a = min(1, alpha)
        for yy in y0..<y1 {
            let row = yy * width
            for xx in x0..<x1 { blend(row + xx, src, a) }
        }
    }

    /// 整数位置贴图（可只贴源精灵的部分行）
    func blit(_ s: PinePetSprite, _ x: Int, _ y: Int, alpha: Double = 1, rows: Range<Int>? = nil) {
        guard alpha > 0 else { return }
        let r = rows ?? 0..<s.height
        let a = min(1, alpha)
        for j in r where j >= 0 && j < s.height {
            let dy = y + (j - r.lowerBound)
            if dy < 0 || dy >= height || dy < clipMinY { continue }
            let drow = dy * width
            let srow = j * s.width
            for i in 0..<s.width {
                let p = s.pixels[srow + i]
                if p == 0 { continue }
                let dx = x + i
                if dx < 0 || dx >= width { continue }
                blend(drow + dx, p, a)
            }
        }
    }

    /// 最近邻仿射贴图：dest = [a c; b d]·src + (tx, ty)，与 Canvas 关闭平滑后的旋转/镜像一致（像素保持锐利）
    func blitAffine(_ s: PinePetSprite, a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double, alpha: Double = 1) {
        let det = a * d - b * c
        guard abs(det) > 1e-9, alpha > 0 else { return }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        let corners: [(Double, Double)] = [(0, 0), (Double(s.width), 0), (0, Double(s.height)), (Double(s.width), Double(s.height))]
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for (u, v) in corners {
            let X = a * u + c * v + tx, Y = b * u + d * v + ty
            minX = min(minX, X); maxX = max(maxX, X); minY = min(minY, Y); maxY = max(maxY, Y)
        }
        let x0 = max(0, Int(minX.rounded(.down))), x1 = min(width, Int(maxX.rounded(.up)))
        let y0 = max(max(0, Int(minY.rounded(.down))), clipMinY), y1 = min(height, Int(maxY.rounded(.up)))
        guard x0 < x1, y0 < y1 else { return }
        let al = min(1, alpha)
        for yy in y0..<y1 {
            let py = Double(yy) + 0.5 - ty
            let drow = yy * width
            for xx in x0..<x1 {
                let px = Double(xx) + 0.5 - tx
                let u = ia * px + ic * py, v = ib * px + id * py
                if u < 0 || v < 0 { continue }
                let iu = Int(u), iv = Int(v)
                if iu >= s.width || iv >= s.height { continue }
                let p = s.pixels[iv * s.width + iu]
                if p == 0 { continue }
                blend(drow + xx, p, al)
            }
        }
    }
}
