import CoreGraphics
import Foundation

/// Codificador WebP próprio (o ImageIO do iOS só lê): VP8L sem perdas com paleta de até 256 cores e animação ANMF.
enum WebPEncoder {
    // MARK: API

    static func still(_ im: CGImage, colors: Int = 256, dither: Double = 0) throws -> Data {
        guard let px = Pixels(im) else { throw MediaFailure.noExport }
        let q = Quantizer(sampling: [px], colors: colors), idx = q.map(px, dither: dither)
        return riff(chunk("VP8L", encode(idx, px.w, px.h, q.palette)))
    }
    /// `frame(i)` é chamado sob demanda (algumas vezes para escolher a paleta e uma para gravar), então os quadros não ficam na memória.
    static func animated(count: Int, delays: [Int], colors: Int = 256, dither: Double = 0, progress: (Double) -> Void = { _ in }, frame: (Int) throws -> CGImage) throws -> Data {
        guard count > 0, delays.count == count else { throw MediaFailure.noExport }
        let picks = count <= 8 ? Array(0..<count) : (0..<8).map { $0 * (count - 1) / 7 }
        var samples: [Pixels] = []
        for i in picks { try Task.checkCancellation(); try autoreleasepool { if let p = Pixels(try frame(i)) { samples.append(p) } } }
        guard let first = samples.first else { throw MediaFailure.noExport }
        let W = first.w, H = first.h, q = Quantizer(sampling: samples, colors: colors)
        samples = []
        struct Frame { let data: Data, x: Int, y: Int, w: Int, h: Int, blend: Bool; var ms: Int }
        var out: [Frame] = [], last: [UInt8] = []
        for i in 0..<count {
            try Task.checkCancellation(); progress(Double(i) / Double(count))
            try autoreleasepool {
                guard let px = Pixels(try frame(i)), px.w == W, px.h == H else { throw MediaFailure.noExport }
                var idx = q.map(px, dither: dither); let ms = max(8, delays[i])
                if last.isEmpty { out.append(Frame(data: encode(idx, W, H, q.palette), x: 0, y: 0, w: W, h: H, blend: false, ms: ms)); last = idx; return }
                // Só o retângulo que mudou; dentro dele, o que ficou igual vira transparente.
                var x0 = W, y0 = H, x1 = -1, y1 = -1, solid = true
                for y in 0..<H { for x in 0..<W where idx[y * W + x] != last[y * W + x] {
                    x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = y
                    if q.palette[Int(idx[y * W + x])] >> 24 != 255 { solid = false }
                } }
                if x1 < 0, let k = out.indices.last { out[k].ms += ms; return }
                x0 &= ~1; y0 &= ~1
                let w = x1 - x0 + 1, h = y1 - y0 + 1
                var part = [UInt8](); part.reserveCapacity(w * h)
                for y in y0...y1 { for x in x0...x1 { let k = y * W + x; part.append(solid && idx[k] == last[k] ? 0 : idx[k]) } }
                out.append(Frame(data: encode(part, w, h, q.palette), x: x0, y: y0, w: w, h: h, blend: solid, ms: ms))
                swap(&last, &idx)
            }
        }
        var body = Data()
        var x = Data([0x12, 0, 0, 0]); x.append(le(W - 1, 3)); x.append(le(H - 1, 3)); body.append(chunk("VP8X", x))
        body.append(chunk("ANIM", Data(count: 6)))
        for f in out {
            var d = Data()
            for (v, n) in [(f.x / 2, 3), (f.y / 2, 3), (f.w - 1, 3), (f.h - 1, 3), (f.ms, 3), (f.blend ? 0 : 2, 1)] { d.append(le(v, n)) }
            d.append(chunk("VP8L", f.data)); body.append(chunk("ANMF", d))
        }
        return riff(body)
    }

    // MARK: Contêiner

    private static func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
    private static func chunk(_ id: String, _ d: Data) -> Data { var o = Data(id.utf8); o.append(le(d.count, 4)); o.append(d); if d.count & 1 == 1 { o.append(0) }; return o }
    private static func riff(_ body: Data) -> Data { var o = Data("RIFF".utf8); o.append(le(body.count + 4, 4)); o.append(Data("WEBP".utf8)); o.append(body); return o }

    // MARK: Cores

    /// Pixels RGBA sem pré-multiplicação.
    struct Pixels {
        let w: Int, h: Int
        var rgba: [UInt8]
        init?(_ im: CGImage) {
            w = im.width; h = im.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let (cw, ch) = (w, h)
            let ok: Bool = buf.withUnsafeMutableBytes { p in
                guard let c = CGContext(data: p.baseAddress, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4, space: LayerColor.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                c.draw(im, in: CGRect(x: 0, y: 0, width: cw, height: ch))
                for i in stride(from: 0, to: cw * ch * 4, by: 4) {
                    let a = Int(p[i + 3])
                    if a == 255 { continue }
                    if a < 6 { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; p[i + 3] = 0; continue }
                    for k in 0..<3 { p[i + k] = UInt8(min(255, (Int(p[i + k]) * 255 + a / 2) / a)) }
                }
                return true
            }
            if !ok { return nil }
            rgba = buf
        }
    }
    /// Corte mediano sobre um histograma RGB 5 bits + alfa 3 bits. O índice 0 é sempre transparente.
    final class Quantizer {
        private(set) var palette: [UInt32] = [0]
        private var table = [Int16](repeating: -1, count: 1 << 18)
        private struct Bin { var n = 0, r = 0, g = 0, b = 0, a = 0 }
        private struct Tone { let c: (Int, Int, Int, Int), n: Int
            func v(_ k: Int) -> Int { k == 0 ? c.0 : k == 1 ? c.1 : k == 2 ? c.2 : c.3 } }
        private static func key(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Int { (a >> 5) << 15 | (r >> 3) << 10 | (g >> 3) << 5 | b >> 3 }

        init(sampling images: [Pixels], colors: Int) {
            var bins = [Bin](repeating: Bin(), count: 1 << 18)
            for im in images { im.rgba.withUnsafeBufferPointer { p in bins.withUnsafeMutableBufferPointer { b in
                for i in stride(from: 0, to: p.count, by: 4) where p[i + 3] > 0 {
                    let r = Int(p[i]), g = Int(p[i + 1]), bl = Int(p[i + 2]), a = Int(p[i + 3]), k = Self.key(r, g, bl, a)
                    b[k].n += 1; b[k].r += r; b[k].g += g; b[k].b += bl; b[k].a += a
                }
            } } }
            var tones: [Tone] = []
            for b in bins where b.n > 0 { tones.append(Tone(c: (b.r / b.n, b.g / b.n, b.b / b.n, b.a / b.n), n: b.n)) }
            struct Box { var lo: Int, hi: Int, axis: Int, score: Double }
            func box(_ lo: Int, _ hi: Int) -> Box {
                var best = Box(lo: lo, hi: hi, axis: 0, score: 0), n = 0
                for i in lo..<hi { n += tones[i].n }
                for k in 0..<4 {
                    var a = 255, z = 0
                    for i in lo..<hi { let v = tones[i].v(k); a = min(a, v); z = max(z, v) }
                    let s = Double(z - a) * [1.0, 1.2, 0.8, 1.0][k] * Double(n).squareRoot()
                    if s > best.score { best.axis = k; best.score = s }
                }
                return best
            }
            var boxes = tones.isEmpty ? [] : [box(0, tones.count)]
            while boxes.count < max(1, colors - 1) {
                guard let i = boxes.indices.max(by: { boxes[$0].score < boxes[$1].score }), boxes[i].score > 0 else { break }
                let b = boxes[i], ax = b.axis
                tones[b.lo..<b.hi].sort { $0.v(ax) < $1.v(ax) }
                var total = 0, seen = 0, cut = b.lo + 1
                for k in b.lo..<b.hi { total += tones[k].n }
                for k in b.lo..<(b.hi - 1) { seen += tones[k].n; cut = k + 1; if seen * 2 >= total { break } }
                boxes[i] = box(b.lo, cut); boxes.append(box(cut, b.hi))
            }
            for b in boxes {
                var n = 0, s = (0, 0, 0, 0)
                for i in b.lo..<b.hi { let t = tones[i]; n += t.n; s.0 += t.c.0 * t.n; s.1 += t.c.1 * t.n; s.2 += t.c.2 * t.n; s.3 += t.c.3 * t.n }
                let a = s.3 / n >= 250 ? 255 : s.3 / n, rgb = UInt32(s.0 / n) << 16 | UInt32(s.1 / n) << 8 | UInt32(s.2 / n)
                palette.append(UInt32(a) << 24 | rgb)
            }
            // Cores parecidas em índices vizinhos comprimem melhor.
            let sorted = palette.dropFirst().sorted { Self.luma($0) < Self.luma($1) }
            palette = [0] + sorted
        }
        private static func luma(_ c: UInt32) -> Int { Int(c >> 24) * 4 + Int(c >> 16 & 255) * 3 + Int(c >> 8 & 255) * 6 + Int(c & 255) }
        private func nearest(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Int16 {
            var best = 0, d = Int.max
            for i in 1..<max(2, palette.count) where i < palette.count {
                let c = palette[i], dr = r - Int(c >> 16 & 255), dg = g - Int(c >> 8 & 255), db = b - Int(c & 255), da = a - Int(c >> 24)
                let e = dr * dr * 3 + dg * dg * 4 + db * db * 2 + da * da * 4
                if e < d { d = e; best = i }
            }
            return Int16(best)
        }
        private static let bayer: [Int] = [0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22, 3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25, 15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21]
        /// Pontilhado ordenado: depende só da posição, então o que está parado não cintila entre quadros.
        func map(_ im: Pixels, dither: Double) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: im.w * im.h)
            let amp = Int(dither * 24)
            im.rgba.withUnsafeBufferPointer { p in
                for y in 0..<im.h { for x in 0..<im.w {
                    let i = (y * im.w + x) * 4, a = Int(p[i + 3])
                    if a == 0 { continue }
                    let d = amp == 0 ? 0 : (Self.bayer[(y & 7) * 8 + (x & 7)] * 2 - 63) * amp / 126
                    let r = min(255, max(0, Int(p[i]) + d)), g = min(255, max(0, Int(p[i + 1]) + d)), b = min(255, max(0, Int(p[i + 2]) + d)), k = Self.key(r, g, b, a)
                    if table[k] < 0 { table[k] = nearest(r, g, b, a) }
                    out[y * im.w + x] = UInt8(table[k])
                } }
            }
            return out
        }
    }

    // MARK: VP8L

    private struct Bits {
        var data = Data(), acc: UInt64 = 0, n = 0
        mutating func put(_ v: Int, _ bits: Int) {
            if bits == 0 { return }
            acc |= UInt64(v) << UInt64(n); n += bits
            while n >= 8 { data.append(UInt8(truncatingIfNeeded: acc)); acc >>= 8; n -= 8 }
        }
        mutating func finish() -> Data { if n > 0 { data.append(UInt8(truncatingIfNeeded: acc)); acc = 0; n = 0 }; return data }
    }
    /// Literal ARGB (len 0) ou cópia.
    private struct Token { var argb: UInt32 = 0, len = 0, dist = 0 }

    private static func encode(_ idx: [UInt8], _ w: Int, _ h: Int, _ full: [UInt32]) -> Data {
        // Só as cores usadas entram na paleta deste quadro.
        var used = [Bool](repeating: false, count: 256)
        for v in idx { used[Int(v)] = true }
        var remap = [UInt8](repeating: 0, count: 256), palette: [UInt32] = []
        for i in 0..<256 where used[i] && i < full.count { remap[i] = UInt8(palette.count); palette.append(full[i]) }
        if palette.isEmpty { palette = [0] }
        var o = Bits()
        o.put(0x2f, 8); o.put(w - 1, 14); o.put(h - 1, 14); o.put(1, 1); o.put(0, 3)
        o.put(1, 1); o.put(3, 2); o.put(palette.count - 1, 8)
        // Paleta: diferença por componente em relação à cor anterior.
        var prev: UInt32 = 0, delta: [Token] = []
        for c in palette {
            var d: UInt32 = 0
            for s: UInt32 in [0, 8, 16, 24] { let a = c >> s & 255, b = prev >> s & 255; d |= ((a &- b) & 255) << s }
            delta.append(Token(argb: d)); prev = c
        }
        o.put(0, 1); write(delta, &o)
        // Até 16 cores, vários pixels por símbolo.
        let shift = palette.count <= 2 ? 3 : palette.count <= 4 ? 2 : palette.count <= 16 ? 1 : 0, per = 1 << shift, bits = 8 >> shift, pw = (w + per - 1) >> shift
        var px = [UInt8](repeating: 0, count: pw * h)
        for y in 0..<h { let row = y * pw; for x in 0..<w { px[row + (x >> shift)] |= remap[Int(idx[y * w + x])] << UInt8((x & (per - 1)) * bits) } }
        o.put(0, 1); o.put(0, 1); o.put(0, 1)
        write(matches(px, pw), &o)
        return o.finish()
    }
    private static func matches(_ px: [UInt8], _ width: Int) -> [Token] {
        let n = px.count, mask = (1 << 15) - 1
        var out: [Token] = [], head = [Int32](repeating: -1, count: mask + 1), prev = [Int32](repeating: -1, count: n)
        px.withUnsafeBufferPointer { p in prev.withUnsafeMutableBufferPointer { prev in head.withUnsafeMutableBufferPointer { head in
            func hash(_ i: Int) -> Int { let v = UInt32(p[i]) | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2]) << 16 | UInt32(p[i + 3]) << 24; return Int((v &* 2654435761) >> 17) & mask }
            func run(_ i: Int, _ j: Int) -> Int { let cap = min(4096, n - i); var k = 0; while k < cap, p[i + k] == p[j + k] { k += 1 }; return k }
            func insert(_ i: Int) { if i + 3 < n { let h = hash(i); prev[i] = head[h]; head[h] = Int32(i) } }
            func find(_ i: Int) -> (Int, Int) {
                var best = 0, dist = 0
                // Vizinhos primeiro: seus códigos de distância são os mais curtos.
                for d in [1, width, width - 1, width + 1] where d > 0 && d <= i { let l = run(i, i - d); if l > best { best = l; dist = d } }
                if i + 3 < n {
                    var j = Int(head[hash(i)]), tries = 40
                    while j >= 0, tries > 0, best < 512, i - j < 1_000_000 {
                        if i + best < n, p[j + best] == p[i + best] { let l = run(i, j); if l > best + 1 { best = l; dist = i - j } }
                        j = Int(prev[j]); tries -= 1
                    }
                }
                return (best, dist)
            }
            var i = 0, next: (Int, Int)?
            while i < n {
                let (l, d) = next ?? find(i); next = nil
                insert(i)
                if l >= 4 {
                    if l < 64, i + 1 < n { let f = find(i + 1); if f.0 > l + 1 { out.append(Token(argb: UInt32(p[i]) << 8)); i += 1; next = f; continue } }
                    out.append(Token(len: l, dist: d))
                    for k in 1..<l { insert(i + k) }
                    i += l
                } else { out.append(Token(argb: UInt32(p[i]) << 8)); i += 1 }
            }
        } } }
        let near = Dictionary([(width, 1), (1, 2), (width + 1, 3), (width - 1, 4), (2 * width, 5), (2, 6)], uniquingKeysWith: { a, _ in a })
        for k in out.indices where out[k].len > 0 { let d = out[k].dist; out[k].dist = (width > 2 ? near[d] : nil) ?? d + 120 }
        return out
    }
    /// Prefixo e bits extras de um comprimento ou distância.
    private static func prefix(_ v: Int) -> (code: Int, bits: Int, extra: Int) {
        if v <= 4 { return (v - 1, 0, 0) }
        let u = v - 1, hb = Int.bitWidth - 1 - u.leadingZeroBitCount, second = u >> (hb - 1) & 1
        return (2 * hb + second, hb - 1, u & ((1 << (hb - 1)) - 1))
    }
    private static func write(_ tokens: [Token], _ o: inout Bits) {
        var hist = [[Int](repeating: 0, count: 280), [Int](repeating: 0, count: 256), [Int](repeating: 0, count: 256), [Int](repeating: 0, count: 256), [Int](repeating: 0, count: 40)]
        for t in tokens {
            if t.len == 0 { hist[0][Int(t.argb >> 8 & 255)] += 1; hist[1][Int(t.argb >> 16 & 255)] += 1; hist[2][Int(t.argb & 255)] += 1; hist[3][Int(t.argb >> 24)] += 1 }
            else { hist[0][256 + prefix(t.len).code] += 1; hist[4][prefix(t.dist).code] += 1 }
        }
        let codes = hist.map { table($0, &o) }
        for t in tokens {
            func sym(_ k: Int, _ s: Int) { let c = codes[k][s]; o.put(c.code, c.len) }
            if t.len == 0 { sym(0, Int(t.argb >> 8 & 255)); sym(1, Int(t.argb >> 16 & 255)); sym(2, Int(t.argb & 255)); sym(3, Int(t.argb >> 24)) }
            else {
                let l = prefix(t.len), d = prefix(t.dist)
                sym(0, 256 + l.code); o.put(l.extra, l.bits); sym(4, d.code); o.put(d.extra, d.bits)
            }
        }
    }
    private typealias Code = (code: Int, len: Int)
    /// Grava os comprimentos de um alfabeto e devolve os códigos.
    private static func table(_ hist: [Int], _ o: inout Bits) -> [Code] {
        var hist = hist
        var used = hist.indices.filter { hist[$0] > 0 }
        if used.isEmpty { used = [0] }
        var out = [Code](repeating: (0, 0), count: hist.count)
        if used.count <= 2, used.allSatisfy({ $0 < 256 }) {
            o.put(1, 1); o.put(used.count - 1, 1)
            let wide = used[0] > 1; o.put(wide ? 1 : 0, 1); o.put(used[0], wide ? 8 : 1)
            if used.count == 2 { o.put(used[1], 8); out[used[0]] = (0, 1); out[used[1]] = (1, 1) }
            return out
        }
        if used.count == 1 { hist[0] += 1 }
        let lens = lengths(hist, limit: 15)
        o.put(0, 1)
        // RLE dos comprimentos: 16 repete, 17 e 18 são zeros.
        var ops: [(s: Int, bits: Int, extra: Int)] = [], i = 0, prev = 8
        while i < lens.count {
            var run = 1
            while i + run < lens.count, lens[i + run] == lens[i] { run += 1 }
            let v = lens[i]; i += run
            if v == 0 {
                while run >= 11 { let r = min(138, run); ops.append((18, 7, r - 11)); run -= r }
                if run >= 3 { ops.append((17, 3, run - 3)); run = 0 }
            } else {
                if v != prev { ops.append((v, 0, 0)); prev = v; run -= 1 }
                while run >= 3 { let r = min(6, run); ops.append((16, 2, r - 3)); run -= r }
            }
            for _ in 0..<run { ops.append((v, 0, 0)) }
        }
        var ch = [Int](repeating: 0, count: 19)
        for p in ops { ch[p.s] += 1 }
        if ch.filter({ $0 > 0 }).count == 1 { ch[ch[0] > 0 ? 1 : 0] += 1 }
        let cl = lengths(ch, limit: 7), cc = canonical(cl), order = [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
        var last = 18
        while last > 3, cl[order[last]] == 0 { last -= 1 }
        o.put(last + 1 - 4, 4)
        for k in 0...last { o.put(cl[order[k]], 3) }
        o.put(0, 1)
        for p in ops { o.put(cc[p.s].code, cc[p.s].len); o.put(p.extra, p.bits) }
        return canonical(lens)
    }
    /// Huffman com comprimento máximo: achata as frequências até caber.
    private static func lengths(_ hist: [Int], limit: Int) -> [Int] {
        var floor = 1
        while true {
            var nodes: [(n: Int, l: Int, r: Int)] = [], queue: [Int] = [], leaf: [Int] = []
            for (s, c) in hist.enumerated() where c > 0 { leaf.append(s); nodes.append((max(c, floor), -1, -1)) }
            queue = nodes.indices.sorted { nodes[$0].n > nodes[$1].n }
            let leaves = nodes.count
            while queue.count > 1 {
                let a = queue.removeLast(), b = queue.removeLast(), sum = nodes[a].n + nodes[b].n
                nodes.append((sum, a, b))
                var lo = 0, hi = queue.count
                while lo < hi { let m = (lo + hi) / 2; if nodes[queue[m]].n > sum { lo = m + 1 } else { hi = m } }
                queue.insert(nodes.count - 1, at: lo)
            }
            var depth = [Int](repeating: 0, count: nodes.count), deepest = 0
            for i in stride(from: nodes.count - 1, through: leaves, by: -1) { for c in [nodes[i].l, nodes[i].r] { depth[c] = depth[i] + 1; deepest = max(deepest, depth[c]) } }
            if deepest <= limit { var out = [Int](repeating: 0, count: hist.count); for i in 0..<leaves { out[leaf[i]] = depth[i] }; return out }
            floor *= 2
        }
    }
    /// Códigos canônicos, já com os bits invertidos (o VP8L lê do menos significativo).
    private static func canonical(_ lens: [Int]) -> [Code] {
        var count = [Int](repeating: 0, count: 17), next = [Int](repeating: 0, count: 17), c = 0
        for l in lens where l > 0 { count[l] += 1 }
        for l in 1...16 { c = (c + count[l - 1]) << 1; next[l] = c }
        return lens.map { l in
            if l == 0 { return (0, 0) }
            var v = next[l], r = 0; next[l] += 1
            for _ in 0..<l { r = r << 1 | v & 1; v >>= 1 }
            return (r, l)
        }
    }
}
