import CoreGraphics
import Foundation

// Seleção, remoção de fundo por cor, céu e preenchimento sensível ao conteúdo
// (porta de removal.js, detect-local.js e contentaware.js). Sem rede.

enum Regions {
    struct Component { var pixels: [Int], minX: Int, minY: Int, maxX: Int, maxY: Int }

    /// Manchas ligadas (4 vizinhos) de pixels > 127.
    static func components(_ m: [UInt8], _ w: Int, _ h: Int) -> [Component] {
        var seen = [Bool](repeating: false, count: w * h), out: [Component] = [], stack: [Int] = []
        for s in 0..<(w * h) where m[s] > 127 && !seen[s] {
            var c = Component(pixels: [], minX: w, minY: h, maxX: 0, maxY: 0)
            stack.append(s); seen[s] = true
            while let p = stack.popLast() {
                c.pixels.append(p)
                let x = p % w, y = p / w
                c.minX = min(c.minX, x); c.maxX = max(c.maxX, x); c.minY = min(c.minY, y); c.maxY = max(c.maxY, y)
                if x > 0, !seen[p - 1], m[p - 1] > 127 { seen[p - 1] = true; stack.append(p - 1) }
                if x < w - 1, !seen[p + 1], m[p + 1] > 127 { seen[p + 1] = true; stack.append(p + 1) }
                if y > 0, !seen[p - w], m[p - w] > 127 { seen[p - w] = true; stack.append(p - w) }
                if y < h - 1, !seen[p + w], m[p + w] > 127 { seen[p + w] = true; stack.append(p + w) }
            }
            out.append(c)
        }
        return out
    }
    static func bounds(_ m: [UInt8], _ w: Int, _ h: Int, _ thr: UInt8) -> CGRect? {
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h { for x in 0..<w where m[y * w + x] > thr { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 < 0 ? nil : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
    static func area(_ m: [UInt8]) -> Int { m.reduce(0) { $0 + ($1 > 127 ? 1 : 0) } }
    /// Furos internos pequenos viram parte da seleção.
    static func fillHoles(_ m: [UInt8], _ w: Int, _ h: Int, _ maxFrac: Double) -> [UInt8] {
        var o = m
        let lim = Int(Double(w * h) * maxFrac)
        for c in components(m.map { $0 > 127 ? 0 : 255 }, w, h) where c.pixels.count <= lim && c.minX > 0 && c.minY > 0 && c.maxX < w - 1 && c.maxY < h - 1 { for p in c.pixels { o[p] = 255 } }
        return o
    }
    static func dropIslands(_ m: [UInt8], _ w: Int, _ h: Int, _ minFrac: Double) -> [UInt8] {
        let cs = components(m, w, h), total = cs.reduce(0) { $0 + $1.pixels.count }
        var o = m
        for c in cs where Double(c.pixels.count) < Double(total) * minFrac { for p in c.pixels { o[p] = 0 } }
        return o
    }

    // MARK: Varinha

    /// Seleção por cor em Lab, com borda suave e parada em contornos fortes.
    static func wand(_ img: PixelImage, _ sx: Int, _ sy: Int, tolerance: Double, contiguous: Bool) -> [UInt8] {
        let w = img.width, h = img.height, n = w * h
        guard sx >= 0, sy >= 0, sx < w, sy < h else { return [UInt8](repeating: 0, count: n) }
        let L = lab(img)
        var s = SIMD3<Float>(repeating: 0), c: Float = 0
        for y in max(0, sy - 1)...min(h - 1, sy + 1) { for x in max(0, sx - 1)...min(w - 1, sx + 1) { s += L[y * w + x]; c += 1 } }
        s /= c
        let tol = Float(1.5 + max(1, min(100, tolerance)) * 0.55), band = tol * 0.35
        @inline(__always) func len(_ v: SIMD3<Float>) -> Float { (v * v).sum().squareRoot() }
        @inline(__always) func soft(_ d: Float) -> UInt8 { d <= tol ? 255 : d < tol + band ? UInt8(255 * (1 - (d - tol) / band)) : 0 }
        var m = [UInt8](repeating: 0, count: n)
        if !contiguous { for p in 0..<n { m[p] = soft(len(L[p] - s)) }; return dropIslands(m, w, h, 0.0005) }
        let edge = max(10, tol * 1.1)
        var seen = [Bool](repeating: false, count: n), stack = [sy * w + sx]
        seen[stack[0]] = true; m[stack[0]] = 255
        while let p = stack.popLast() {
            let x = p % w, y = p / w
            for q in [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, y > 0 ? p - w : -1, y < h - 1 ? p + w : -1] where q >= 0 && !seen[q] {
                let d = len(L[q] - s), v = soft(d)
                if v == 0 { continue }
                seen[q] = true
                if d > tol || (d > tol * 0.45 && len(L[p] - L[q]) > edge) { m[q] = max(m[q], d > tol ? v : 160); continue }
                m[q] = 255; stack.append(q)
            }
        }
        return fillHoles(m, w, h, 0.01)
    }
    static func lab(_ img: PixelImage) -> [SIMD3<Float>] {
        var o = [SIMD3<Float>](repeating: .zero, count: img.width * img.height)
        o.withUnsafeMutableBufferPointer { b0 in
            let b = GrayOps.Unsafe(b0)
            DispatchQueue.concurrentPerform(iterations: img.height) { y in for p in (y * img.width)..<((y + 1) * img.width) { b.p[p] = PixelMath.lab(img.data[p * 4], img.data[p * 4 + 1], img.data[p * 4 + 2]) } }
        }
        return o
    }

    /// Remover cor: devolve a transparência e a foto sem o reflexo da cor.
    static func colorKey(_ img: PixelImage, samples: [[UInt8]], tolerance tl: Double, softness sf: Double, seeds: [CGPoint]?, despill: Bool, invert: Bool) -> (alpha: [UInt8], image: PixelImage) {
        let w = img.width, h = img.height, n = w * h
        var out = img, alpha = [UInt8](repeating: 255, count: n)
        guard !samples.isEmpty else { return (alpha, img) }
        let labs = samples.map { PixelMath.lab($0[0], $0[1], $0[2]) }, L = lab(img)
        let tol = Float(tl * 0.6), soft = Float(max(0.5, sf * 0.3)), band = tol + soft
        let dist: [Float] = L.map { v in labs.map { let d = v - $0; return (d * d).sum().squareRoot() }.min() ?? 999 }
        var reach: [Bool]?
        if let seeds {
            var r = [Bool](repeating: false, count: n), stack: [Int] = []
            for s in seeds {
                let x = Int(s.x), y = Int(s.y)
                if x >= 0, y >= 0, x < w, y < h, dist[y * w + x] < band, !r[y * w + x] { r[y * w + x] = true; stack.append(y * w + x) }
            }
            while let p = stack.popLast() {
                let x = p % w, y = p / w
                for q in [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, y > 0 ? p - w : -1, y < h - 1 ? p + w : -1] where q >= 0 && !r[q] && dist[q] < band { r[q] = true; stack.append(q) }
            }
            reach = r
        }
        var key: [Float] = [0, 0, 0]
        for s in samples { for c in 0..<3 { key[c] += Float(s[c]) / Float(samples.count) } }
        let kb = -0.1687 * key[0] - 0.3313 * key[1] + 0.5 * key[2], kr = 0.5 * key[0] - 0.4187 * key[1] - 0.0813 * key[2], kl = hypotf(kb, kr), spill = despill && kl > 10
        for p in 0..<n {
            let d = dist[p]
            var a: Float = reach.map { !$0[p] } == true ? 1 : d <= tol ? 0 : d >= band ? 1 : (d - tol) / soft
            if invert { a = 1 - a }
            alpha[p] = UInt8(a * 255)
            if invert || a <= 0 || !despill || (a >= 1 && d >= band + soft * 2 + 12) { continue }
            if a >= 1, reach.map({ !$0[p] }) == true, !near(reach, p, w, h) { continue }
            var c = [Float(img.data[p * 4]), Float(img.data[p * 4 + 1]), Float(img.data[p * 4 + 2])]
            if a < 1, a > 0.02 { for i in 0..<3 { c[i] = (c[i] - (1 - a) * key[i]) / a } }
            if spill {
                let y = 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]
                var cb = -0.1687 * c[0] - 0.3313 * c[1] + 0.5 * c[2], cr = 0.5 * c[0] - 0.4187 * c[1] - 0.0813 * c[2]
                let proj = (cb * kb + cr * kr) / kl
                if proj > 0 {
                    let g = max(0, min(1, 1 - (d - tol) / (soft * 3 + 12)))
                    cb -= proj * kb / kl * g; cr -= proj * kr / kl * g
                    c = [y + 1.402 * cr, y - 0.344136 * cb - 0.714136 * cr, y + 1.772 * cb]
                }
            }
            for i in 0..<3 { out.data[p * 4 + i] = UInt8(max(0, min(255, c[i]))) }
        }
        return (alpha, out)
    }
    /// O pixel encosta na área removida? (só ali há reflexo a limpar)
    private static func near(_ r: [Bool]?, _ p: Int, _ w: Int, _ h: Int) -> Bool {
        guard let r else { return true }
        let x = p % w, y = p / w
        for dy in -2...2 { for dx in -2...2 { let X = x + dx, Y = y + dy; if X >= 0, Y >= 0, X < w, Y < h, r[Y * w + X] { return true } } }
        return false
    }

    // MARK: Bordas

    /// Filtro guiado: ajusta a máscara às bordas da foto.
    static func guided(_ img: PixelImage, _ mask: [UInt8], _ r: Int, eps: Float = 0.004) -> [UInt8] {
        let w = img.width, h = img.height, n = w * h
        var I: [[Float]] = (0..<3).map { c in (0..<n).map { Float(img.data[$0 * 4 + c]) / 255 } }
        let P = mask.map { Float($0) / 255 }
        func box(_ a: [Float]) -> [Float] { GrayOps.box(a, w, h, r) }
        func mul(_ a: [Float], _ b: [Float]) -> [Float] { var o = a; for i in 0..<n { o[i] *= b[i] }; return o }
        let m = I.map(box), mp = box(P), ip = I.map { box(mul($0, P)) }
        let v = [(0, 0), (0, 1), (0, 2), (1, 1), (1, 2), (2, 2)].map { box(mul(I[$0.0], I[$0.1])) }
        var a = I, bb = P
        for i in 0..<n {
            let m0 = m[0][i], m1 = m[1][i], m2 = m[2][i], q = mp[i]
            let c0 = ip[0][i] - m0 * q, c1 = ip[1][i] - m1 * q, c2 = ip[2][i] - m2 * q
            let rr = v[0][i] - m0 * m0 + eps, rg = v[1][i] - m0 * m1, rb = v[2][i] - m0 * m2, gg = v[3][i] - m1 * m1 + eps, gb = v[4][i] - m1 * m2, b2 = v[5][i] - m2 * m2 + eps
            let i00 = gg * b2 - gb * gb, i01 = gb * rb - rg * b2, i02 = rg * gb - gg * rb, i11 = rr * b2 - rb * rb, i12 = rb * rg - rr * gb, i22 = rr * gg - rg * rg
            let det = max(1e-9, rr * i00 + rg * i01 + rb * i02)
            let x = (c0 * i00 + c1 * i01 + c2 * i02) / det, y = (c0 * i01 + c1 * i11 + c2 * i12) / det, z = (c0 * i02 + c1 * i12 + c2 * i22) / det
            a[0][i] = x; a[1][i] = y; a[2][i] = z; bb[i] = q - x * m0 - y * m1 - z * m2
        }
        let ma = a.map(box), mb = box(bb)
        var o = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            var q = mb[i]
            for c in 0..<3 { q += ma[c][i] * I[c][i] }
            o[i] = UInt8(max(0, min(1, (q - 0.06) / 0.88)) * 255)
        }
        I = []
        return o
    }
    /// Refina na resolução de até 1400 px e volta ao tamanho pedido.
    static func refine(_ img: PixelImage, _ mask: [UInt8], space: CGColorSpace) -> [UInt8] {
        let k = min(1, 1400 / Double(max(img.width, img.height)))
        let w = max(1, Int(Double(img.width) * k)), h = max(1, Int(Double(img.height) * k))
        let small = k < 1 ? img.cgImage(space: space).flatMap { PixelImage($0, space: space, width: w, height: h) } ?? img : img
        guard small.width == w else { return mask }
        let r = max(4, max(w, h) / 220)
        return GrayOps.resize(guided(small, GrayOps.resize(mask, img.width, img.height, w, h), r), w, h, img.width, img.height)
    }
    /// Tira a cor do fundo que sobra na borda semitransparente.
    static func decontaminate(_ img: PixelImage, _ alpha: [UInt8], radius: Int = 2) -> PixelImage {
        var o = img
        let w = img.width, h = img.height
        for y in 0..<h { for x in 0..<w {
            let p = y * w + x, a = alpha[p]
            if a == 0 || a == 255 { continue }
            var s: (Float, Float, Float) = (0, 0, 0), n: Float = 0
            for yy in max(0, y - radius)...min(h - 1, y + radius) { for xx in max(0, x - radius)...min(w - 1, x + radius) {
                let q = yy * w + xx
                if alpha[q] > 240 { s.0 += Float(img.data[q * 4]); s.1 += Float(img.data[q * 4 + 1]); s.2 += Float(img.data[q * 4 + 2]); n += 1 }
            } }
            guard n > 0 else { continue }
            let k = Float(a) / 255
            o.data[p * 4] = UInt8(Float(img.data[p * 4]) * k + s.0 / n * (1 - k)); o.data[p * 4 + 1] = UInt8(Float(img.data[p * 4 + 1]) * k + s.1 / n * (1 - k)); o.data[p * 4 + 2] = UInt8(Float(img.data[p * 4 + 2]) * k + s.2 / n * (1 - k))
        } }
        return o
    }

    // MARK: Céu

    /// Máscara do céu pela cor e textura, a partir do alto da foto. nil = sem céu.
    static func sky(_ img: PixelImage) -> [UInt8]? {
        let w = img.width, h = img.height, n = w * h, y1 = Int(Double(h) * 0.85)
        guard w > 8, h > 8 else { return nil }
        let D = img.data
        @inline(__always) func lum(_ p: Int) -> Float { img.luma(p) }
        func tex(_ p: Int) -> Float {
            let x = p % w, y = p / w
            if x < 1 || y < 1 || x >= w - 1 || y >= h - 1 { return 0 }
            return (abs(lum(p - 1) - lum(p + 1)) + abs(lum(p - w) - lum(p + w)) + abs(lum(p - w - 1) - lum(p + w + 1)) + abs(lum(p - w + 1) - lum(p + w - 1))) / 4
        }
        var seeds = (0..<(max(2, Int(Double(y1) * 0.12)) * w)).filter { tex($0) < 6 }
        guard seeds.count >= 16 else { return nil }
        seeds.sort { lum($0) > lum($1) }
        seeds = Array(seeds.prefix(max(16, Int(Double(seeds.count) * 0.6))))
        func med(_ c: Int) -> Float { let v = seeds.map { D[$0 * 4 + c] }.sorted(); return Float(v[v.count / 2]) }
        let m = SIMD3<Float>(med(0), med(1), med(2))
        @inline(__always) func px(_ p: Int) -> SIMD3<Float> { SIMD3(Float(D[p * 4]), Float(D[p * 4 + 1]), Float(D[p * 4 + 2])) }
        @inline(__always) func d2(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = a - b; return (d * d).sum() }
        let dev = seeds.map { (d2(px($0), m) / 3).squareRoot() }.sorted(), mad = dev[Int(Double(dev.count) * 0.75)]
        let far = pow(max(14, mad * 3), 2) * 3, close = pow(max(9, mad * 1.5), 2) * 3, ml = 0.299 * m.x + 0.587 * m.y + 0.114 * m.z
        // Azul ou cinza claro perto do horizonte também é céu; verde e marrom não.
        func skyish(_ q: Int) -> Bool {
            let c = px(q), dc = d2(c, m)
            if dc <= far { return true }
            if lum(q) < ml - 4 { return false }
            let bluish = c.z >= c.y - 2 && c.z >= c.x - 4 && m.z >= m.x
            return bluish || (abs((c.x - c.y) - (m.x - m.y)) < 10 && abs((c.z - c.y) - (m.z - m.y)) < 12 && dc <= far * 6)
        }
        var out = [UInt8](repeating: 0, count: n), stack: [Int] = []
        for p in seeds { out[p] = 255; stack.append(p) }
        while let p = stack.popLast() {
            let x = p % w, y = p / w, c = px(p)
            for q in [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, y > 0 ? p - w : -1, y < y1 - 1 ? p + w : -1] where q >= 0 && out[q] == 0 {
                if d2(px(q), c) > 147 || !skyish(q) || tex(q) > 10 { continue }
                out[q] = 255; stack.append(q)
            }
        }
        let grown = GrayOps.grow(out, w, h, 6)
        for p in 0..<(y1 * w) where out[p] == 0 && grown[p] > 0 && d2(px(p), m) <= close && tex(p) <= 8 { out[p] = 255 }
        out = fillHoles(out, w, h, 0.01)
        return Double(area(out)) < Double(n) * 0.01 ? nil : out
    }

    /// Elementos por cor, quando o Vision não acha nada: manchas grandes de tons parecidos.
    static func segments(_ img: PixelImage, k: Int = 9) -> [(mask: [UInt8], lab: SIMD3<Float>, background: Bool)] {
        let w = img.width, h = img.height, n = w * h, L = lab(img)
        var seed: UInt64 = 7
        func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        var cs = [L[rnd(n)]]
        func d2(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = a - b; return (d * d).sum() }
        while cs.count < k {
            // O mais distante entre alguns sorteados.
            let cand = (0..<24).map { _ in L[rnd(n)] }
            if let c = cand.max(by: { a, b in (cs.map { d2($0, a) }.min() ?? 0) < (cs.map { d2($0, b) }.min() ?? 0) }) { cs.append(c) }
        }
        var lab = [Int](repeating: 0, count: n)
        for _ in 0..<8 {
            var s = [SIMD3<Float>](repeating: .zero, count: k), c = [Float](repeating: 0, count: k)
            for p in 0..<n { var b = 0, bd = Float.infinity; for i in 0..<k { let d = d2(L[p], cs[i]); if d < bd { bd = d; b = i } }; lab[p] = b; s[b] += L[p]; c[b] += 1 }
            for i in 0..<k where c[i] > 0 { cs[i] = s[i] / c[i] }
        }
        var out: [(mask: [UInt8], lab: SIMD3<Float>, background: Bool, area: Int)] = []
        for i in 0..<k {
            for c in components(lab.map { $0 == i ? 255 : 0 }, w, h) where Double(c.pixels.count) > Double(n) * 0.006 {
                var m = [UInt8](repeating: 0, count: n), edge = 0
                for p in c.pixels { m[p] = 255; let x = p % w, y = p / w; if x == 0 || y == 0 || x == w - 1 || y == h - 1 { edge += 1 } }
                out.append((fillHoles(m, w, h, 0.02), cs[i], edge > (w + h) / 3, c.pixels.count))
            }
        }
        return out.sorted { $0.area > $1.area }.prefix(14).map { ($0.mask, $0.lab, $0.background) }
    }
    static func colorName(_ c: SIMD3<Float>) -> String {
        let ch = hypotf(c.y, c.z)
        if ch < 9 { return c.x > 85 ? "Branco" : c.x < 22 ? "Preto" : "Cinza" }
        var h = atan2f(c.z, c.y) * 180 / .pi; if h < 0 { h += 360 }
        if h > 40, h < 85, c.x < 55 { return "Marrom" }
        switch h { case ..<12: return "Rosa"; case ..<45: return "Vermelho"; case ..<72: return "Laranja"; case ..<108: return "Amarelo"; case ..<165: return "Verde"; case ..<225: return "Ciano"; case ..<295: return "Azul"; case ..<330: return "Roxo"; default: return "Rosa" }
    }
}

// MARK: Preenchimento sensível ao conteúdo (PatchMatch)

enum ContentFill {
    private struct Level { var w: Int, h: Int, col: [Float], hole: [UInt8] }
    private struct RNG { var s: UInt32; mutating func next() -> Float { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return Float(s >> 8) / 16777216 } }

    /// Reconstrói a área marcada (máscara > 20) com trechos da própria imagem.
    static func fill(_ img: PixelImage, _ mask: [UInt8], patch: Int = 7, iterations: Int = 8, progress: ((Double) -> Void)? = nil) throws -> PixelImage {
        let W = img.width, H = img.height, R = patch / 2
        guard let bb = Regions.bounds(mask, W, H, 20) else { return img }
        var rng = RNG(s: 7)
        var col = [Float](repeating: 0, count: W * H * 3), hole = [UInt8](repeating: 0, count: W * H)
        for p in 0..<(W * H) { for c in 0..<3 { col[p * 3 + c] = Float(img.data[p * 4 + c]) }; if mask[p] > 20 { hole[p] = 1 } }
        // Fontes só numa faixa ao redor do buraco: o que está longe vira remendo estranho.
        let reach = Double(max(bb.width, bb.height)) * 0.6 + Double(patch * 2)
        var levels = [Level(w: W, h: H, col: col, hole: hole)]
        while let L = levels.last, min(L.w, L.h) >= patch * 6, levels.count <= 9 {
            let nw = L.w / 2, nh = L.h / 2
            var c2 = [Float](repeating: 0, count: nw * nh * 3), h2 = [UInt8](repeating: 0, count: nw * nh), holes = 0
            for y in 0..<nh { for x in 0..<nw {
                var s: (Float, Float, Float) = (0, 0, 0), n: Float = 0, any = false
                for k in 0..<4 {
                    let p = (2 * y + (k >> 1)) * L.w + 2 * x + (k & 1)
                    if L.hole[p] != 0 { any = true; continue }
                    s.0 += L.col[p * 3]; s.1 += L.col[p * 3 + 1]; s.2 += L.col[p * 3 + 2]; n += 1
                }
                let q = y * nw + x
                if any { h2[q] = 1; holes += 1 }
                if n > 0 { c2[q * 3] = s.0 / n; c2[q * 3 + 1] = s.1 / n; c2[q * 3 + 2] = s.2 / n }
            } }
            if Double(holes) > Double(nw * nh) * 0.6 { break }
            levels.append(Level(w: nw, h: nh, col: c2, hole: h2))
        }
        var prev: (map: [Int32], w: Int, h: Int)?
        for li in stride(from: levels.count - 1, through: 0, by: -1) {
            try Task.checkCancellation()
            progress?(Double(levels.count - 1 - li) / Double(levels.count))
            let w = levels[li].w, h = levels[li].h, holeL = levels[li].hole, coarsest = li == levels.count - 1
            var C = levels[li].col
            let dil = GrayOps.grow(holeL, w, h, R)
            var valid = [Bool](repeating: false, count: w * h), src: [Int32] = [], tgt: [Int32] = [], tIndex = [Int32](repeating: -1, count: w * h)
            guard w > 2 * R + 1, h > 2 * R + 1 else { onion(&C, holeL, w, h); levels[li].col = C; continue }
            let sc = Double(w) / Double(W), fx0 = (Double(bb.minX) - reach) * sc, fy0 = (Double(bb.minY) - reach) * sc, fx1 = (Double(bb.maxX) + reach) * sc, fy1 = (Double(bb.maxY) + reach) * sc
            for pass in 0..<3 {
                if (pass == 1 && src.count >= 64) || (pass == 2 && !src.isEmpty) { break }
                for y in R..<(h - R) { for x in R..<(w - R) {
                    let p = y * w + x
                    let ok = pass == 0 ? dil[p] == 0 && Double(x) >= fx0 && Double(x) <= fx1 && Double(y) >= fy0 && Double(y) <= fy1 : pass == 1 ? dil[p] == 0 : holeL[p] == 0
                    if ok, !valid[p] { valid[p] = true; src.append(Int32(p)) }
                } }
            }
            if src.isEmpty { onion(&C, holeL, w, h); levels[li].col = C; continue }
            for y in R..<(h - R) { for x in R..<(w - R) { let p = y * w + x; if dil[p] != 0 { tIndex[p] = Int32(tgt.count); tgt.append(Int32(p)) } } }
            let nT = tgt.count
            var nnf = [Int32](repeating: 0, count: nT), nnd = [Float](repeating: 0, count: nT)
            let conf = confidence(holeL, w, h, 1.3)
            var tconf = [Float](repeating: 0, count: nT)
            for i in 0..<nT { let t = Int(tgt[i]); var s: Float = 0; for dy in -R...R { for dx in -R...R { s += conf[t + dy * w + dx] } }; tconf[i] = s / Float(patch * patch) }

            // Distância entre trechos, com parada antecipada.
            @inline(__always) func dist(_ c: UnsafePointer<Float>, _ t: Int, _ s: Int, _ best: Float) -> Float {
                var d: Float = 0
                for dy in -R...R {
                    var tp = c + (t + dy * w - R) * 3, sp = c + (s + dy * w - R) * 3
                    for _ in 0..<(patch * 3) { let e = tp.pointee - sp.pointee; d += e * e; tp += 1; sp += 1 }
                    if d >= best { return d }
                }
                return d
            }
            func rescore() { C.withUnsafeBufferPointer { c in guard let b = c.baseAddress else { return }; for i in 0..<nT { nnd[i] = dist(b, Int(tgt[i]), Int(nnf[i]), .infinity) } } }
            func vote(_ sharp: Bool) {
                var sample = (0..<min(nT, 3000)).map { _ in nnd[min(nT - 1, Int(rng.next() * Float(nT)))] }
                sample.sort()
                let s2 = max(1, sample.isEmpty ? 1 : sample[Int(Double(sample.count) * (sharp ? 0.5 : 0.75))])
                var acc = [Float](repeating: 0, count: w * h * 3), wa = [Float](repeating: 0, count: w * h)
                C.withUnsafeBufferPointer { c in acc.withUnsafeMutableBufferPointer { acc in wa.withUnsafeMutableBufferPointer { wa in holeL.withUnsafeBufferPointer { hole in
                    for i in 0..<nT {
                        let t = Int(tgt[i]), s = Int(nnf[i]), wt = (expf(-nnd[i] / (2 * s2)) + 1e-6) * tconf[i]
                        for dy in -R...R { for dx in -R...R {
                            let q = t + dy * w + dx
                            if hole[q] == 0 { continue }
                            let sp = (s + dy * w + dx) * 3
                            acc[q * 3] += c[sp] * wt; acc[q * 3 + 1] += c[sp + 1] * wt; acc[q * 3 + 2] += c[sp + 2] * wt; wa[q] += wt
                        } }
                    }
                } } } }
                for q in 0..<(w * h) where holeL[q] != 0 && wa[q] > 0 { for k in 0..<3 { C[q * 3 + k] = acc[q * 3 + k] / wa[q] } }
            }
            func pick() -> Int32 { src[min(src.count - 1, Int(rng.next() * Float(src.count)))] }
            onion(&C, holeL, w, h)
            if let prev, !coarsest {
                for i in 0..<nT {
                    let p = Int(tgt[i]), x = p % w, y = p / w, c = Int(prev.map[min(prev.h - 1, y / 2) * prev.w + min(prev.w - 1, x / 2)])
                    var s: Int32 = -1
                    if c >= 0 {
                        let sx = max(R, min(w - 1 - R, 2 * (c % prev.w) + (x & 1))), sy = max(R, min(h - 1 - R, 2 * (c / prev.w) + (y & 1)))
                        if valid[sy * w + sx] { s = Int32(sy * w + sx) }
                    }
                    nnf[i] = s >= 0 ? s : pick()
                }
                vote(false); rescore()
            } else {
                for i in 0..<nT { nnf[i] = pick() }
                rescore()
            }
            let iters = coarsest ? iterations + 2 : max(2, iterations - 2 * (levels.count - 1 - li))
            for it in 0..<iters {
                try Task.checkCancellation()
                C.withUnsafeBufferPointer { cb in nnf.withUnsafeMutableBufferPointer { nnf in nnd.withUnsafeMutableBufferPointer { nnd in valid.withUnsafeBufferPointer { valid in tIndex.withUnsafeBufferPointer { tIndex in tgt.withUnsafeBufferPointer { tgt in
                    guard let c = cb.baseAddress else { return }
                    for pass in 0..<2 {
                        let step = pass == 0 ? 1 : -1
                        for j in 0..<nT {
                            let k = pass == 0 ? j : nT - 1 - j, t = Int(tgt[k])
                            var best = Int(nnf[k]), bd = nnd[k]
                            for off in [step, step * w] {
                                let ni = Int(tIndex[t - off])
                                if ni < 0 { continue }
                                let cand = Int(nnf[ni]) + off
                                if cand < 0 || cand >= w * h || !valid[cand] || cand == best { continue }
                                let d = dist(c, t, cand, bd)
                                if d < bd { bd = d; best = cand }
                            }
                            let bx = best % w, by = best / w
                            var rad = max(w, h)
                            while rad >= 1 {
                                let sx = max(R, min(w - 1 - R, bx + Int((rng.next() * 2 - 1) * Float(rad)))), sy = max(R, min(h - 1 - R, by + Int((rng.next() * 2 - 1) * Float(rad)))), cand = sy * w + sx
                                rad >>= 1
                                if !valid[cand] || cand == best { continue }
                                let d = dist(c, t, cand, bd)
                                if d < bd { bd = d; best = cand }
                            }
                            nnf[k] = Int32(best); nnd[k] = bd
                        }
                    }
                } } } } } }
                // No nível fino a última rodada copia o pixel central: textura nítida.
                if li == 0, it == iters - 1 {
                    for i in 0..<nT { let q = Int(tgt[i]); if holeL[q] != 0 { let s = Int(nnf[i]); for k in 0..<3 { C[q * 3 + k] = C[s * 3 + k] } } }
                } else { vote(false) }
                rescore()
            }
            var map = [Int32](repeating: -1, count: w * h)
            for i in 0..<nT { map[Int(tgt[i])] = nnf[i] }
            prev = (map, w, h)
            levels[li].col = C
        }
        var out = img
        let fin = levels[0].col
        for p in 0..<(W * H) where hole[p] != 0 { for c in 0..<3 { out.data[p * 4 + c] = UInt8(max(0, min(255, fin[p * 3 + c] + 0.5))) }; out.data[p * 4 + 3] = 255 }
        return out
    }
    /// "Descasca" o buraco de fora para dentro com a média dos vizinhos.
    private static func onion(_ c: inout [Float], _ hole: [UInt8], _ w: Int, _ h: Int) {
        var known = hole.map { $0 == 0 }, front = (0..<(w * h)).filter { hole[$0] != 0 }
        while !front.isEmpty {
            var next: [Int] = [], done: [Int] = []
            for p in front {
                let x = p % w, y = p / w
                var s: (Float, Float, Float) = (0, 0, 0), n: Float = 0
                for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) where known[yy * w + xx] { let q = (yy * w + xx) * 3; s.0 += c[q]; s.1 += c[q + 1]; s.2 += c[q + 2]; n += 1 } }
                if n > 0 { c[p * 3] = s.0 / n; c[p * 3 + 1] = s.1 / n; c[p * 3 + 2] = s.2 / n; done.append(p) } else { next.append(p) }
            }
            if done.isEmpty { return }
            for p in done { known[p] = true }
            front = next
        }
    }
    private static func confidence(_ hole: [UInt8], _ w: Int, _ h: Int, _ gamma: Float) -> [Float] {
        var conf: [Float] = hole.map { $0 == 0 ? 1 : 0 }, seen = hole.map { $0 == 0 }
        var front: [Int] = []
        func around(_ p: Int) -> [Int] { let x = p % w, y = p / w; return [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, y > 0 ? p - w : -1, y < h - 1 ? p + w : -1].filter { $0 >= 0 } }
        for p in 0..<(w * h) where hole[p] != 0 && around(p).contains(where: { hole[$0] == 0 }) { front.append(p) }
        for p in front { seen[p] = true }
        var k: Float = 1
        while !front.isEmpty {
            k /= gamma
            var next: [Int] = []
            for p in front { conf[p] = k; for q in around(p) where !seen[q] { seen[q] = true; next.append(q) } }
            front = next
        }
        return conf
    }

    /// Remove o conteúdo da máscara; devolve a foto preenchida.
    static func remove(_ img: PixelImage, _ mask: [UInt8], space: CGColorSpace, progress: ((Double) -> Void)? = nil) throws -> PixelImage {
        let W = img.width, H = img.height
        let hard = GrayOps.grow(mask.map { $0 > 100 ? 255 : 0 }, W, H, max(3, max(W, H) / 400))
        guard let bb = Regions.bounds(hard, W, H, 10) else { return img }
        let side = max(384, max(bb.width, bb.height) * 3)
        let rw = min(CGFloat(W), side), rh = min(CGFloat(H), side)
        let r = CGRect(x: max(0, min(CGFloat(W) - rw, bb.midX - rw / 2)), y: max(0, min(CGFloat(H) - rh, bb.midY - rh / 2)), width: rw, height: rh).integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        var reg = PixelImage(width: w, height: h), m = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let a = ((y0 + y) * W + x0) * 4
            reg.data.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: img.data[a..<(a + w * 4)])
            m.replaceSubrange((y * w)..<((y + 1) * w), with: hard[((y0 + y) * W + x0)..<((y0 + y) * W + x0 + w)])
        }
        let k = min(1, 1200 / Double(max(w, h))), cw = max(8, Int((Double(w) * k).rounded())), ch = max(8, Int((Double(h) * k).rounded()))
        var small = reg, sm = m
        if k < 1, let c = reg.cgImage(space: space), let s = PixelImage(c, space: space, width: cw, height: ch) { small = s; sm = GrayOps.resize(m, w, h, cw, ch) }
        let patch = max(5, min(9, (max(cw, ch) / 120) | 1))
        var done = try fill(small, sm.map { $0 > 30 ? 255 : 0 }, patch: patch, progress: progress)
        if k < 1, let c = done.cgImage(space: space), let b = PixelImage(c, space: space, width: w, height: h) { done = b }
        // Junta só dentro da máscara suavizada.
        let soft = GrayOps.blur(GrayOps.grow(m, w, h, 2), w, h, Double(max(2, max(w, h) / 300)))
        var out = img
        for y in 0..<h { for x in 0..<w {
            let p = y * w + x, a = m[p] > 0 ? 255 : Int(soft[p])
            if a == 0 { continue }
            let q = ((y0 + y) * W + x0 + x) * 4
            for c in 0..<4 { out.data[q + c] = UInt8((Int(done.data[p * 4 + c]) * a + Int(reg.data[p * 4 + c]) * (255 - a)) / 255) }
        } }
        return out
    }
}

// MARK: Céus prontos

enum SkyArt {
    struct Def { let name: String, stops: [(Double, UInt32)], clouds: Double, cloud: [Double], shade: Double; var sun: (Double, Double, UInt32)? = nil, stars = 0.0, moon = false, aurora = false }
    static let order = ["blue", "clouds", "sunset", "golden", "pastel", "dramatic", "night", "aurora"]
    static let defs: [String: Def] = [
        "blue": Def(name: "Azul", stops: [(0, 0x2c64c8), (0.6, 0x5d97e0), (1, 0xbcdcf5)], clouds: 0.35, cloud: [255, 255, 255], shade: 0.12),
        "clouds": Def(name: "Nuvens", stops: [(0, 0x3f74c4), (0.7, 0x86b3e6), (1, 0xd4e6f6)], clouds: 0.62, cloud: [250, 251, 255], shade: 0.22),
        "sunset": Def(name: "Pôr do sol", stops: [(0, 0x26245e), (0.35, 0x7a3a7c), (0.62, 0xe0577a), (0.82, 0xff9a3c), (1, 0xffd27a)], clouds: 0.32, cloud: [255, 170, 130], shade: 0.35, sun: (0.72, 0.97, 0xfff2c0)),
        "golden": Def(name: "Dourado", stops: [(0, 0x5b8fd0), (0.55, 0xa9c4e0), (0.85, 0xf3cf94), (1, 0xffc46e)], clouds: 0.38, cloud: [255, 226, 180], shade: 0.2, sun: (0.25, 0.98, 0xfff6d8)),
        "pastel": Def(name: "Pastel", stops: [(0, 0x9fbfe8), (0.6, 0xcfd8f2), (1, 0xf7d6e0)], clouds: 0.3, cloud: [255, 244, 248], shade: 0.1),
        "dramatic": Def(name: "Dramático", stops: [(0, 0x1d242e), (0.6, 0x4a5566), (1, 0x8c96a3)], clouds: 0.85, cloud: [196, 202, 210], shade: 0.55),
        "night": Def(name: "Noite", stops: [(0, 0x040817), (0.7, 0x0f1c42), (1, 0x26386b)], clouds: 0.1, cloud: [70, 80, 120], shade: 0.3, stars: 1, moon: true),
        "aurora": Def(name: "Aurora", stops: [(0, 0x030714), (0.7, 0x0a1834), (1, 0x13264a)], clouds: 0, cloud: [0, 0, 0], shade: 0, stars: 0.8, aurora: true),
    ]
    private struct RNG { var s: UInt32; mutating func next() -> Double { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return Double(s % 1_000_000) / 1e6 } }
    private static func fbm(_ w: Int, _ h: Int, _ seed: UInt32, _ oct: Int, _ base: Double) -> [Double] {
        var out = [Double](repeating: 0, count: w * h), rng = RNG(s: seed), amp = 1.0, tot = 0.0
        let L = Double(max(w, h))
        for o in 0..<oct {
            let f = base * pow(2, Double(o)), gx = Int((f * Double(w) / L).rounded(.up)) + 2, gy = Int((f * Double(h) / L).rounded(.up)) + 2
            let g = (0..<(gx * gy)).map { _ in rng.next() }
            for y in 0..<h {
                let fy = Double(y) / Double(h) * Double(gy - 2), iy = Int(fy), ty = fy - Double(iy), sy = ty * ty * (3 - 2 * ty)
                for x in 0..<w {
                    let fx = Double(x) / Double(w) * Double(gx - 2), ix = Int(fx), tx = fx - Double(ix), sx = tx * tx * (3 - 2 * tx), i = iy * gx + ix
                    let top = g[i] + (g[i + 1] - g[i]) * sx, bot = g[i + gx] + (g[i + gx + 1] - g[i + gx]) * sx
                    out[y * w + x] += (top + (bot - top) * sy) * amp
                }
            }
            tot += amp; amp *= 0.5
        }
        return out.map { $0 / tot }
    }
    private static func color(_ v: UInt32, _ a: Double = 1) -> CGColor { let c = DevelopEngine.rgb(v); return CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: a) }
    private static func layer(_ w: Int, _ h: Int, _ f: (Int, Double, Double) -> (Double, Double, Double, Double)) -> CGImage? {
        var p = PixelImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let c = f(y * w + x, Double(x) / Double(w), Double(y) / Double(h)), a = max(0, min(1, c.3)), i = (y * w + x) * 4
            p.data[i] = UInt8(max(0, min(255, c.0)) * a); p.data[i + 1] = UInt8(max(0, min(255, c.1)) * a); p.data[i + 2] = UInt8(max(0, min(255, c.2)) * a); p.data[i + 3] = UInt8(a * 255)
        } }
        return p.cgImage(space: PhotoRenderer.srgb)
    }
    static func draw(_ id: String, _ w: Int, _ h: Int) -> CGImage? {
        guard let d = defs[id], w > 1, h > 1, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: PhotoRenderer.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let W = CGFloat(w), H = CGFloat(h), full = CGRect(x: 0, y: 0, width: W, height: H)
        c.translateBy(x: 0, y: H); c.scaleBy(x: 1, y: -1)
        c.interpolationQuality = .high
        if let g = CGGradient(colorsSpace: PhotoRenderer.srgb, colors: d.stops.map { color($0.1) } as CFArray, locations: d.stops.map { CGFloat($0.0) }) { c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: H), options: []) }
        func glow(_ p: CGPoint, _ r0: CGFloat, _ r1: CGFloat, _ cs: [CGColor], _ ls: [CGFloat]) { if let g = CGGradient(colorsSpace: PhotoRenderer.srgb, colors: cs as CFArray, locations: ls) { c.drawRadialGradient(g, startCenter: p, startRadius: r0, endCenter: p, endRadius: r1, options: []) } }
        if let s = d.sun { glow(CGPoint(x: s.0 * W, y: s.1 * H), 0, max(W, H) * 0.55, [color(s.2), color(s.2, 0.8), color(s.2, 0.2), color(s.2, 0)], [0, 0.08, 0.35, 1]) }
        if d.stars > 0 {
            var r = RNG(s: 7 * 31 + 3)
            for _ in 0..<Int(Double(w * h) / 900 * d.stars) {
                let x = r.next() * Double(w), y = r.next() * Double(h) * 0.92, a = pow(r.next(), 2.2), q = (r.next() < 0.04 ? 1.4 : 0.7) * max(1, Double(w) / 1600)
                c.setFillColor(CGColor(gray: 1, alpha: 0.25 + a * 0.75)); c.fillEllipse(in: CGRect(x: x - q, y: y - q, width: 2 * q, height: 2 * q))
            }
        }
        if d.moon {
            let p = CGPoint(x: 0.78 * W, y: 0.2 * H), r = min(W, H) * 0.05
            glow(p, r * 0.8, r * 5, [CGColor(srgbRed: 0.86, green: 0.9, blue: 1, alpha: 0.35), CGColor(srgbRed: 0.86, green: 0.9, blue: 1, alpha: 0)], [0, 1])
            c.setFillColor(color(0xf4f1e6)); c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        func put(_ i: CGImage?, _ mode: CGBlendMode) { guard let i else { return }; c.saveGState(); c.setBlendMode(mode); c.translateBy(x: 0, y: H); c.scaleBy(x: 1, y: -1); c.draw(i, in: full); c.restoreGState() }
        if d.aurora {
            let sw = 480, sh = max(2, 480 * h / w), n = fbm(sw, sh, 18, 4, 3)
            put(layer(sw, sh) { p, u, v in
                let q = n[p], center = 0.42 + sin(u * 5.2 + q * 2.4) * 0.12 + sin(u * 13.1) * 0.03
                let band = exp(-pow((v - center) / 0.17, 2)), streak = 0.55 + 0.45 * pow(sin(u * 140 + q * 9), 2)
                let k = band * streak * (0.6 + q * 0.6), up = max(0, min(1, (center - v) / 0.25 + 0.5))
                return (60 + 120 * up, 255 - 170 * up, 150 + 90 * up, min(1, k * 1.25) * 0.92)
            }, .screen)
        }
        if d.clouds > 0 {
            let sw = 420, sh = max(2, 420 * h / w), n = fbm(sw, sh, 7, 6, 3), thr = 1 - d.clouds
            func sm(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
            put(layer(sw, sh) { p, _, v in
                let a = sm(thr * 0.78 + 0.18, thr * 0.78 + 0.42, n[p] + (v - 0.5) * 0.08), s = 1 - d.shade * sm(0.45, 0.8, n[min(n.count - 1, p + sw * 2)])
                return (d.cloud[0] * s, d.cloud[1] * s, d.cloud[2] * s, a * 0.94)
            }, .normal)
        }
        return c.makeImage()
    }
    /// Compõe o céu (pronto ou foto) sobre a máscara, levando luz e cor para o resto.
    static func compose(_ base: PixelImage, _ mask: [UInt8], sky: CGImage, photo: Bool, harmonize k: Double) -> PixelImage {
        let W = base.width, H = base.height, n = W * H
        guard let bb = Regions.bounds(mask, W, H, 128) else { return base }
        let skyH = max(8, min(CGFloat(H), bb.maxY * 1.04))
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: PhotoRenderer.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        c.interpolationQuality = .high
        var r = CGRect(x: 0, y: CGFloat(H) - skyH, width: CGFloat(W), height: skyH)
        if photo {
            let s = max(CGFloat(W) / CGFloat(sky.width), skyH / CGFloat(sky.height)), w = CGFloat(sky.width) * s, h = CGFloat(sky.height) * s
            r = CGRect(x: (CGFloat(W) - w) / 2, y: CGFloat(H) - skyH, width: w, height: h)
        }
        c.draw(sky, in: r)
        guard let i = c.makeImage(), var S = PixelImage(i, space: PhotoRenderer.srgb) else { return base }
        let last = max(0, min(H - 1, Int(skyH) - 2))
        for y in (last + 1)..<max(last + 1, H) { for x in 0..<(W * 4) { S.data[y * W * 4 + x] = S.data[last * W * 4 + x] } }
        var a = [0.0, 0, 0], b = a, an = 0.0, bn = 0.0
        for p in stride(from: 0, to: n, by: max(1, n / 200_000)) {
            if mask[p] > 128 { if p / W > Int(bb.maxY) / 2 { for c in 0..<3 { a[c] += Double(S.data[p * 4 + c]) }; an += 1 } } else { for c in 0..<3 { b[c] += Double(base.data[p * 4 + c]) }; bn += 1 }
        }
        var gain = 1.0, t = [0.0, 0, 0]
        if an > 0, bn > 0, k > 0 {
            a = a.map { $0 / an }; b = b.map { $0 / bn }
            let sl = 0.299 * a[0] + 0.587 * a[1] + 0.114 * a[2], fl = max(1, 0.299 * b[0] + 0.587 * b[1] + 0.114 * b[2])
            gain = 1 + (max(0.4, min(1.25, sl / fl * 1.1)) - 1) * k * 0.6
            t = a.map { ($0 - sl) * 0.22 * k }
        }
        var out = base
        for p in 0..<n { let m = Double(mask[p]) / 255; for c in 0..<3 { out.data[p * 4 + c] = UInt8(max(0, min(255, Double(S.data[p * 4 + c]) * m + (Double(base.data[p * 4 + c]) * gain + t[c]) * (1 - m)))) } }
        return out
    }
}

extension PixelEdit {
    /// Remendo com só o que mudou entre as duas imagens. nil = nada mudou.
    static func patch(_ name: String, before a: PixelImage, after b: PixelImage, space: CGColorSpace, amount: Double = 1) throws -> PixelEdit? {
        guard a.width == b.width, a.height == b.height else { return nil }
        let W = a.width, H = a.height
        var m = [UInt8](repeating: 0, count: W * H)
        for p in 0..<(W * H) { let i = p * 4; if a.data[i] != b.data[i] || a.data[i + 1] != b.data[i + 1] || a.data[i + 2] != b.data[i + 2] || a.data[i + 3] != b.data[i + 3] { m[p] = 255 } }
        m = GrayOps.grow(m, W, H, 2)
        guard let bb = Regions.bounds(m, W, H, 0) else { return nil }
        let x0 = Int(bb.minX), y0 = Int(bb.minY), w = Int(bb.width), h = Int(bb.height)
        var o = PixelImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let q = (y0 + y) * W + x0 + x
            if m[q] > 0 { for c in 0..<4 { o.data[(y * w + x) * 4 + c] = b.data[q * 4 + c] } }
        } }
        guard let cg = o.cgImage(space: space) else { return nil }
        var e = PixelEdit(.patch, name, file: try PhotoRasters.save(cg), rect: CGRect(x: bb.minX / CGFloat(W), y: bb.minY / CGFloat(H), width: bb.width / CGFloat(W), height: bb.height / CGFloat(H)))
        e.amount = amount
        return e
    }
}
