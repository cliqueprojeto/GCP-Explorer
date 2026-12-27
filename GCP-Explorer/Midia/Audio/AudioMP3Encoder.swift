import Accelerate
import Foundation

/// Codificador MP3 (MPEG-1 Layer III, CBR) escrito para o app: o iOS não traz um.
/// Banco polifásico → MDCT longa → fatores de escala guiados por um limiar de mascaramento simples →
/// quantização → Huffman, com reservatório de bits e estéreo M/S por quadro.
final class AudioMP3Encoder {
    static let bitrates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]

    static func write(_ source: AudioBlockReader, to url: URL, kbps: Int, tags: AudioTags, progress: ((Double) -> Void)?) throws {
        var src: AudioBlockReader = source.channelCount > 2 ? AudioMixReader(source, channels: 2) : source
        if ![32000, 44100, 48000].contains(src.sampleRate) {
            // Múltiplos de 11025 vão para 44,1 kHz; o resto para 48 kHz.
            src = try AudioResampleReader(src, sampleRate: src.sampleRate.truncatingRemainder(dividingBy: 11025) == 0 ? 44100 : 48000)
        }
        let enc = AudioMP3Encoder(rate: Int(src.sampleRate), channels: src.channelCount, kbps: kbps)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        do {
            let id3 = tags.id3()
            try h.write(contentsOf: id3)
            try h.write(contentsOf: enc.infoFrame(samples: 0, bytes: 0)) // reservado; regravado no fim
            var pending = [[Float]](repeating: [], count: src.channelCount), total = 0, bytes = 0
            func flush(_ all: Bool) throws {
                var pos = 0
                while pending[0].count - pos >= 1152 || (all && pending[0].count > pos) {
                    let end = min(pending[0].count, pos + 1152)
                    let part = pending.map { c -> [Float] in
                        let s = Array(c[pos..<end])
                        return s.count == 1152 ? s : s + [Float](repeating: 0, count: 1152 - s.count)
                    }
                    let d = enc.encode(part)
                    bytes += d.count
                    try h.write(contentsOf: d)
                    pos = end
                }
                for c in pending.indices { pending[c].removeFirst(pos) }
            }
            while let b = try src.next() {
                try Task.checkCancellation()
                total += b[0].count
                for c in pending.indices { pending[c] += b[c] }
                try flush(false)
                if src.totalFrames > 0 { progress?(min(1, Double(total) / Double(src.totalFrames))) }
            }
            guard total > 0 else { throw AudioStudioError.empty }
            // Completa o atraso do codificador + decodificador para nada ser cortado no fim.
            for c in pending.indices { pending[c] += [Float](repeating: 0, count: delay + 529) }
            try flush(true)
            let tail = enc.finish()
            bytes += tail.count
            try h.write(contentsOf: tail)
            try h.seek(toOffset: UInt64(id3.count))
            try h.write(contentsOf: enc.infoFrame(samples: total, bytes: bytes))
            try h.close()
        } catch { try? h.close(); try? FileManager.default.removeItem(at: url); throw error }
    }

    /// Atraso declarado no cabeçalho LAME (o decodificador acrescenta 529).
    static let delay = 528

    // MARK: Estado

    private let rate: Int, nch: Int, kbps: Int, rateIndex: Int, bitrateIndex: Int
    private let bands: [Int]
    private var remainder = 0
    private(set) var frames = 0
    private var history: [[Float]], previous: [[Float]]
    private var lastGain = [Int](repeating: 170, count: 2)
    private let matrix: [Float], proto: [Float], mdct: [Float]
    private let cs: [Float], ca: [Float]
    private let ath: [Float]
    private struct Slot { var head: [UInt8]; var room: Int; var data: [UInt8] = [] }
    private var slots: [Slot] = []

    init(rate: Int, channels: Int, kbps: Int) {
        self.rate = rate; nch = channels
        self.kbps = Self.bitrates.last { $0 <= max(32, kbps) } ?? 128
        bitrateIndex = Self.bitrates.firstIndex(of: self.kbps)! + 1
        rateIndex = [44100: 0, 48000: 1, 32000: 2][rate] ?? 0
        bands = AudioMP3Tables.bands[rate] ?? AudioMP3Tables.bands[44100]!
        history = [[Float]](repeating: [Float](repeating: 0, count: 480), count: channels)
        previous = [[Float]](repeating: [Float](repeating: 0, count: 576), count: channels)
        let w = AudioMP3Tables.window
        proto = (0..<512).map { (i: Int) -> Float in Float(w[i <= 256 ? i : 512 - i]) / 2_097_152 }
        // A janela tabelada tem o sinal do protótipo; o cosseno inverte a cada 64 amostras.
        var m = [Float](repeating: 0, count: 32 * 64)
        for k in 0..<32 { for i in 0..<64 { let a: Double = Double((2 * k + 1) * (i - 16)) * Double.pi / 64; m[k * 64 + i] = Float(cos(a)) } }
        matrix = m
        var t = [Float](repeating: 0, count: 18 * 36)
        for i in 0..<18 { for k in 0..<36 {
            let window: Double = sin(Double.pi / 36 * (Double(k) + 0.5))
            let a: Double = Double.pi / 72 * Double((2 * k + 19) * (2 * i + 1))
            t[i * 36 + k] = Float(window * cos(a) / 9)
        } }
        mdct = t
        let ci: [Double] = [-0.6, -0.535, -0.33, -0.185, -0.095, -0.041, -0.0142, -0.0037]
        cs = ci.map { (c: Double) -> Float in Float(1 / (1 + c * c).squareRoot()) }
        ca = ci.map { (c: Double) -> Float in Float(c / (1 + c * c).squareRoot()) }
        let b = bands
        ath = (0..<22).map { (s: Int) -> Float in
            let hz: Double = Double(b[s] + b[s + 1]) / 2 * Double(rate) / 1152
            let f: Double = max(20, hz) / 1000
            let low: Double = 3.64 * pow(f, -0.8), dip: Double = 6.5 * exp(-0.6 * pow(f - 3.3, 2))
            let db: Double = low - dip + 0.001 * pow(f, 4)
            return Float(pow(10, (min(db, 60) - 100) / 10))
        }
    }

    // MARK: Análise

    /// 576 coeficientes de um granulo a partir de 576 amostras novas.
    private func analyze(_ x: UnsafePointer<Float>, _ ch: Int) -> [Float] {
        var line = history[ch]
        line.append(contentsOf: UnsafeBufferPointer(start: x, count: 576))
        var folded = [Float](repeating: 0, count: 64 * 18)
        line.withUnsafeBufferPointer { l in proto.withUnsafeBufferPointer { p in folded.withUnsafeMutableBufferPointer { z in
            for t in 0..<18 {
                let newest = 480 + 32 * t + 31
                for i in 0..<64 {
                    var s: Float = 0, sign: Float = 1
                    var j = i
                    while j < 512 { s += sign * p[j] * l[newest - j]; sign = -sign; j += 64 }
                    z[i * 18 + t] = s
                }
            }
        } } }
        history[ch] = Array(line.suffix(480))
        var sub = [Float](repeating: 0, count: 32 * 18)
        vDSP_mmul(matrix, 1, folded, 1, &sub, 1, 32, 18, 64)
        for k in stride(from: 1, to: 32, by: 2) { for t in stride(from: 1, to: 18, by: 2) { sub[k * 18 + t] = -sub[k * 18 + t] } }
        // MDCT de 36 pontos por sub-banda (metade anterior + metade atual).
        var input = [Float](repeating: 0, count: 36 * 32), xr = [Float](repeating: 0, count: 576)
        for k in 0..<32 { for t in 0..<18 { input[t * 32 + k] = previous[ch][k * 18 + t]; input[(t + 18) * 32 + k] = sub[k * 18 + t] } }
        previous[ch] = sub
        var spec = [Float](repeating: 0, count: 18 * 32)
        vDSP_mmul(mdct, 1, input, 1, &spec, 1, 18, 32, 36)
        for k in 0..<32 { for i in 0..<18 { xr[k * 18 + i] = spec[i * 32 + k] } }
        for k in 1..<32 {
            for i in 0..<8 {
                let u = k * 18 - 1 - i, d = k * 18 + i
                let a = xr[u], b = xr[d]
                xr[u] = a * cs[i] + b * ca[i]
                xr[d] = b * cs[i] - a * ca[i]
            }
        }
        return xr
    }

    // MARK: Quadro

    private struct Granule {
        var ix = [Int32](repeating: 0, count: 576)
        var gain = 210, sf = [Int](repeating: 0, count: 21), compress = 0
        var big = 0, count1 = 0, tables = [0, 0, 0], region = (0, 0), quad = 0
        var part2 = 0, bits = 0
    }

    func encode(_ pcm: [[Float]]) -> Data {
        var spec: [[[Float]]] = [] // [granulo][canal]
        for g in 0..<2 { spec.append((0..<nch).map { c in pcm[c].withUnsafeBufferPointer { analyze($0.baseAddress! + g * 576, c) } }) }
        // M/S quando o lado tem bem menos energia que o meio.
        var ms = false
        if nch == 2 {
            var side: Float = 0, mid: Float = 0
            for g in 0..<2 { for i in 0..<576 { let l = spec[g][0][i], r = spec[g][1][i]; mid += abs(l + r); side += abs(l - r) } }
            ms = min(side, mid) < 0.35 * max(side, mid)
            if ms { for g in 0..<2 { for i in 0..<576 { let l = spec[g][0][i], r = spec[g][1][i]; spec[g][0][i] = (l + r) * 0.70710678; spec[g][1][i] = (l - r) * 0.70710678 } } }
        }
        let sideBytes = nch == 2 ? 32 : 17
        let exact = 144_000 * kbps
        remainder += exact % rate
        let padding = remainder >= rate
        if padding { remainder -= rate }
        let size = exact / rate + (padding ? 1 : 0)
        let room = size - 4 - sideBytes

        // Limiar e demanda de cada granulo/canal.
        var limits: [[[Float]]] = [], demand: [[Double]] = [], sum = 0.0
        for g in 0..<2 {
            var a: [[Float]] = [], b: [Double] = []
            for c in 0..<nch { let (t, pe) = masking(spec[g][c]); a.append(t); b.append(pe); sum += pe }
            limits.append(a); demand.append(b)
        }
        let free = min(511, slots.reduce(0) { $0 + $1.room - $1.data.count })
        let budget = max(0, room + free - 160) * 8            // deixa 160 bytes de reserva para os próximos
        let floorBudget = room * 8
        var left = max(budget, min(floorBudget, (room + free) * 8)), weight = sum
        var grs: [[Granule]] = []
        for g in 0..<2 {
            var row: [Granule] = []
            for c in 0..<nch {
                let even = 1 / Double(max(1, (2 - g) * nch - c))
                let share = weight > 0 ? 0.5 * even + 0.5 * demand[g][c] / weight : even
                let target = min(4095, Int(Double(left) * min(1, share)))
                let gr = quantize(spec[g][c], limits[g][c], target: target, ch: c)
                left -= gr.part2 + gr.bits
                weight -= demand[g][c]
                row.append(gr)
            }
            grs.append(row)
        }

        // Cabeçalho e informação lateral.
        var side = BitWriter()
        side.put(0xfff, 12); side.put(1, 1); side.put(1, 2); side.put(1, 1)
        side.put(bitrateIndex, 4); side.put(rateIndex, 2); side.put(padding ? 1 : 0, 1); side.put(0, 1)
        side.put(nch == 1 ? 3 : 1, 2); side.put(ms ? 2 : 0, 2); side.put(0, 1); side.put(1, 1); side.put(0, 2)
        // Reserva acima do endereçável: preenche com zeros.
        var gap = slots.reduce(0) { $0 + $1.room - $1.data.count }
        if gap > 511 { fill([UInt8](repeating: 0, count: gap - 511)); gap = 511 }
        side.put(gap, 9); side.put(0, nch == 1 ? 5 : 3); side.put(0, 4 * nch)
        var main = BitWriter()
        for g in 0..<2 { for c in 0..<nch {
            let r = grs[g][c]
            side.put(r.part2 + r.bits, 12); side.put(r.big, 9); side.put(r.gain, 8); side.put(r.compress, 4); side.put(0, 1)
            for t in r.tables { side.put(t, 5) }
            side.put(r.region.0, 4); side.put(r.region.1, 3); side.put(0, 1); side.put(0, 1); side.put(r.quad, 1)
            for b in 0..<21 { let n = b < 11 ? AudioMP3Tables.slen1[r.compress] : AudioMP3Tables.slen2[r.compress]; main.put(r.sf[b], n) }
            huffman(r, spec[g][c], &main)
        } }
        main.align()
        slots.append(Slot(head: side.done(), room: room))
        fill(main.done())
        frames += 1
        return drain(all: false)
    }

    private func fill(_ data: [UInt8]) {
        var i = 0
        for s in slots.indices {
            let n = min(slots[s].room - slots[s].data.count, data.count - i)
            if n > 0 { slots[s].data += data[i..<(i + n)]; i += n }
            if i == data.count { return }
        }
    }
    private func drain(all: Bool) -> Data {
        var out = Data(), n = 0
        for s in slots {
            guard all || s.data.count == s.room else { break }
            out.append(contentsOf: s.head); out.append(contentsOf: s.data)
            if s.data.count < s.room { out.append(Data(count: s.room - s.data.count)) }
            n += 1
        }
        slots.removeFirst(n)
        return out
    }
    func finish() -> Data { drain(all: true) }

    // MARK: Psicoacústica simplificada

    /// Ruído permitido por banda (energia) e demanda estimada de bits.
    private func masking(_ x: [Float]) -> ([Float], Double) {
        var e = [Float](repeating: 0, count: 22)
        for b in 0..<22 {
            x.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + bands[b], 1, &e[b], vDSP_Length(bands[b + 1] - bands[b])) }
        }
        var spread = e
        for b in 1..<22 { spread[b] = max(spread[b], spread[b - 1] * 0.03) }
        for b in stride(from: 20, through: 0, by: -1) { spread[b] = max(spread[b], spread[b + 1] * 0.003) }
        var limit = spread, need = 0.0
        for b in 0..<22 {
            let w = Float(bands[b + 1] - bands[b])
            // Relação sinal/máscara: maior nos graves (tonais) que nos agudos.
            let smr: Float = b < 6 ? 0.004 : b < 13 ? 0.008 : 0.02
            limit[b] = max(spread[b] * smr, ath[b] * w)
            if e[b] > limit[b] { need += Double(w) * log2(Double(e[b] / limit[b])) }
        }
        return (limit, need + 20)
    }

    // MARK: Quantização

    private func quantize(_ x: [Float], _ limit: [Float], target: Int, ch: Int) -> Granule {
        var best = Granule()
        var peak: Float = 0
        vDSP_maxmgv(x, 1, &peak, 576)
        guard peak > 1e-7, target > 60 else { return best }
        var mag = x
        vDSP_vabs(x, 1, &mag, 1, 576)
        var pow34 = [Float](repeating: 0, count: 576)
        var n = Int32(576), e: [Float] = [Float](repeating: 0.75, count: 576)
        vvpowf(&pow34, &e, &mag, &n)
        var scaled = pow34, cur = Granule(), bestScore = Float.infinity, found = false
        // Sem estourar 8206 no maior coeficiente.
        let peak34 = pow(peak, 0.75)
        for round in 0..<12 {
            guard fit(&cur, scaled, peak34, target, ch, round == 0) else { break }
            let (score, over) = judge(cur, mag, limit)
            if !found || score < bestScore { best = cur; bestScore = score; found = true }
            if over.isEmpty || Task.isCancelled { break }
            var full = false
            for b in over {
                cur.sf[b] += 1
                if cur.sf[b] > (b < 11 ? 15 : 7) { full = true; break }
                var k = Float(pow(2, 0.375)) // 2^(0,5·3/4): meio passo de amplitude
                scaled.withUnsafeMutableBufferPointer { vDSP_vsmul($0.baseAddress! + bands[b], 1, &k, $0.baseAddress! + bands[b], 1, vDSP_Length(bands[b + 1] - bands[b])) }
            }
            if full || cur.sf.allSatisfy({ $0 > 0 }) { break }
            let m1 = cur.sf[..<11].max() ?? 0, m2 = cur.sf[11...].max() ?? 0
            func cost(_ i: Int) -> Int { let a = 11 * Int(AudioMP3Tables.slen1[i]), b = 10 * Int(AudioMP3Tables.slen2[i]); return a + b }
            let fits: [Int] = (0..<16).filter { (i: Int) -> Bool in
                let l1 = 1 << Int(AudioMP3Tables.slen1[i]), l2 = 1 << Int(AudioMP3Tables.slen2[i])
                return Int(m1) < l1 && Int(m2) < l2
            }
            guard let c = fits.min(by: { (x: Int, y: Int) -> Bool in cost(x) < cost(y) }) else { break }
            cur.compress = c
            cur.part2 = 11 * AudioMP3Tables.slen1[c] + 10 * AudioMP3Tables.slen2[c]
            if cur.part2 > target / 3 { break }
        }
        lastGain[ch] = best.gain
        return best
    }

    /// Menor `global_gain` cujos bits cabem no alvo.
    private func fit(_ g: inout Granule, _ x34: [Float], _ peak34: Float, _ target: Int, _ ch: Int, _ fresh: Bool) -> Bool {
        let limit = target - g.part2
        func bits(_ gain: Int) -> Int {
            // sf eleva o pico no máximo 2^(0,5·15·0,75)
            var top: Float = 0
            var k = Float(pow(2, -0.1875 * Double(gain - 210)))
            vDSP_maxv(x34, 1, &top, 576)
            if top * k > 8205 { return Int.max }
            var r: Float = 0.4054, q = [Float](repeating: 0, count: 576)
            vDSP_vsmsa(x34, 1, &k, &r, &q, 1, 576)
            vDSP_vfix32(q, 1, &g.ix, 1, 576)
            g.gain = gain
            return count(&g)
        }
        var gain = min(255, max(0, fresh ? lastGain[ch] : g.gain)), step = fresh ? 8 : 2
        var ok: Int?, bad = -1
        while true {
            if bits(gain) <= limit {
                ok = gain
                if gain == 0 || gain - 1 == bad { break }
                gain = max(bad + 1, bad >= 0 ? (bad + gain) / 2 : gain - step)
            } else {
                bad = gain
                if let k = ok { if k - bad == 1 { break }; gain = (k + bad) / 2 } else { gain += step; step *= 2 }
                if gain > 255 { if bad >= 255 { return false }; gain = 255 }
            }
            gain = max(0, gain)
            if ok == nil { step = max(step, 2) } else if bad < 0 { step *= 2 }
            if let k = ok, k - bad == 1 { break }
        }
        guard let k = ok else { return false }
        g.bits = bits(k)
        return true
    }

    private func judge(_ g: Granule, _ mag: [Float], _ limit: [Float]) -> (Float, [Int]) {
        var score: Float = 0, over: [Int] = []
        let base = Double(g.gain - 210) / 4
        for b in 0..<22 {
            let step = Float(pow(2, base - (b < 21 ? 0.5 * Double(g.sf[b]) : 0)))
            var noise: Float = 0
            for i in bands[b]..<bands[b + 1] {
                let q = Int(g.ix[i])
                let v = (q < Self.pow43.count ? Self.pow43[q] : pow(Float(q), 4 / 3)) * step
                let d = mag[i] - v
                noise += d * d
            }
            let r = noise / limit[b]
            if r > 1 { score += log2(r); if b < 21 { over.append(b) } }
        }
        return (score, over)
    }
    private static let pow43: [Float] = (0..<8207).map { pow(Float($0), 4 / 3) }

    // MARK: Huffman

    private struct Book { let size: Int, codes: [UInt16], cost: [UInt8] }
    /// Custo já com os bits de sinal.
    private static let table: [Book?] = (0..<32).map { t in
        let key = t >= 24 ? 24 : t >= 16 ? 16 : t
        guard let h = AudioMP3Tables.books[key] else { return nil }
        let cost: [UInt8] = h.lengths.indices.map { (i: Int) -> UInt8 in
            let a: UInt8 = i / h.size > 0 ? 1 : 0, b: UInt8 = i % h.size > 0 ? 1 : 0
            return h.lengths[i] + a + b
        }
        return Book(size: h.size, codes: h.codes, cost: cost)
    }

    private func count(_ g: inout Granule) -> Int {
        g.ix.withUnsafeBufferPointer { ix in
            var end = 576
            while end > 1, ix[end - 1] == 0, ix[end - 2] == 0 { end -= 2 }
            var big = end
            var a = 0, b = 0, quads = 0
            while big > 3, ix[big - 1] <= 1, ix[big - 2] <= 1, ix[big - 3] <= 1, ix[big - 4] <= 1 {
                let i = Int(ix[big - 4]) << 3 | Int(ix[big - 3]) << 2 | Int(ix[big - 2]) << 1 | Int(ix[big - 1])
                let s = i.nonzeroBitCount
                a += Int(AudioMP3Tables.quadLengths[i]) + s; b += 4 + s
                quads += 1; big -= 4
            }
            g.big = big / 2; g.count1 = quads; g.quad = b < a ? 1 : 0
            var total = min(a, b)
            g.tables = [0, 0, 0]
            guard big > 0 else { g.region = (0, 0); return total }
            var sfb = 0
            while sfb < 22, bands[sfb] < big { sfb += 1 }
            g.region = AudioMP3Tables.regions[sfb]
            let r1 = min(big, bands[g.region.0 + 1]), r2 = min(big, bands[min(22, g.region.0 + g.region.1 + 2)])
            for (k, r) in [(0, r1), (r1, r2), (r2, big)].enumerated() where r.1 > r.0 {
                let (t, n) = choose(ix, r.0, r.1)
                g.tables[k] = t; total += n
            }
            return total
        }
    }
    private func choose(_ ix: UnsafeBufferPointer<Int32>, _ a: Int, _ z: Int) -> (Int, Int) {
        var top: Int32 = 0
        for i in a..<z { top = max(top, ix[i]) }
        if top == 0 { return (0, 0) }
        if top <= 15 {
            let options: [Int]
            switch top {
            case 1: options = [1]
            case 2: options = [2, 3]
            case 3: options = [5, 6]
            case 4, 5: options = [7, 8, 9]
            case 6, 7: options = [10, 11, 12]
            default: options = [13, 15]
            }
            var best = (0, Int.max)
            for t in options {
                let b = Self.table[t]!, size = b.size
                var n = 0
                b.cost.withUnsafeBufferPointer { c in
                    var i = a
                    while i < z { n += Int(c[Int(ix[i]) * size + Int(ix[i + 1])]); i += 2 }
                }
                if n < best.1 { best = (t, n) }
            }
            return best
        }
        let extra = Int(top) - 15
        let t1 = (16..<24).first { extra < 1 << AudioMP3Tables.linbits[$0] } ?? 23
        let t2 = (24..<32).first { extra < 1 << AudioMP3Tables.linbits[$0] } ?? 31
        var n1 = 0, n2 = 0, esc = 0
        Self.table[16]!.cost.withUnsafeBufferPointer { c1 in Self.table[24]!.cost.withUnsafeBufferPointer { c2 in
            var i = a
            while i < z {
                let x = Int(ix[i]), y = Int(ix[i + 1])
                if x > 14 { esc += 1 }
                if y > 14 { esc += 1 }
                let k = min(15, x) << 4 | min(15, y)
                n1 += Int(c1[k]); n2 += Int(c2[k]); i += 2
            }
        } }
        n1 += esc * AudioMP3Tables.linbits[t1]; n2 += esc * AudioMP3Tables.linbits[t2]
        return n1 <= n2 ? (t1, n1) : (t2, n2)
    }

    private func huffman(_ g: Granule, _ x: [Float], _ w: inout BitWriter) {
        let big = g.big * 2
        guard big > 0 || g.count1 > 0 else { return }
        let r1 = min(big, bands[g.region.0 + 1]), r2 = min(big, bands[min(22, g.region.0 + g.region.1 + 2)])
        for (k, r) in [(0, r1), (r1, r2), (r2, big)].enumerated() where r.1 > r.0 {
            let t = g.tables[k]
            guard let raw = AudioMP3Tables.books[t >= 24 ? 24 : t >= 16 ? 16 : t] else { continue }
            let lin = AudioMP3Tables.linbits[t]
            for i in stride(from: r.0, to: r.1, by: 2) {
                let a = Int(g.ix[i]), b = Int(g.ix[i + 1])
                let p = min(a, 15), q = min(b, 15), at = p * raw.size + q
                w.put(Int(raw.codes[at]), Int(raw.lengths[at]))
                if lin > 0, a > 14 { w.put(a - 15, lin) }
                if a > 0 { w.put(x[i] < 0 ? 1 : 0, 1) }
                if lin > 0, b > 14 { w.put(b - 15, lin) }
                if b > 0 { w.put(x[i + 1] < 0 ? 1 : 0, 1) }
            }
        }
        for q in 0..<g.count1 {
            let s = big + q * 4
            var v = 0
            for k in 0..<4 { v = v << 1 | Int(g.ix[s + k]) }
            if g.quad == 0 { w.put(Int(AudioMP3Tables.quadCodes[v]), Int(AudioMP3Tables.quadLengths[v])) } else { w.put(15 - v, 4) }
            for k in 0..<4 where g.ix[s + k] != 0 { w.put(x[s + k] < 0 ? 1 : 0, 1) }
        }
    }

    // MARK: Quadro "Info" (duração, busca e corte exato do atraso)

    private func infoFrame(samples: Int, bytes: Int) -> Data {
        let rateKbps = max(kbps, 128), size = 144_000 * rateKbps / rate
        var f = [UInt8](repeating: 0, count: size)
        f[0] = 0xff; f[1] = 0xfb
        f[2] = UInt8((Self.bitrates.firstIndex(of: rateKbps)! + 1) << 4 | rateIndex << 2)
        f[3] = nch == 1 ? 0xc4 : 0x44
        var p = 4 + (nch == 2 ? 32 : 17)
        func put(_ b: [UInt8]) { for v in b { f[p] = v; p += 1 } }
        func be(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        put(Array("Info".utf8)); put(be(7)); put(be(frames)); put(be(bytes + size))
        put((0..<100).map { UInt8($0 * 256 / 100) })
        let start = p
        put(Array("LAME3.100".utf8)); put([0x01, 0]); put([UInt8](repeating: 0, count: 8)); put([0, UInt8(min(255, kbps))])
        let pad = max(0, min(4095, frames * 1152 - Self.delay - samples))
        put([UInt8(Self.delay >> 4), UInt8((Self.delay & 15) << 4 | pad >> 8), UInt8(pad & 255)])
        p = start + 28
        put(be(bytes + size)); put([0, 0])
        var crc: UInt16 = 0
        for b in f[0..<p] { crc ^= UInt16(b); for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xa001 : crc >> 1 } }
        put([UInt8(crc >> 8), UInt8(crc & 255)])
        return Data(f)
    }

    private struct BitWriter {
        private var bytes: [UInt8] = [], acc: UInt64 = 0, n = 0
        mutating func put(_ v: Int, _ bits: Int) {
            guard bits > 0 else { return }
            acc = acc << UInt64(bits) | UInt64(v) & (1 << UInt64(bits) - 1); n += bits
            while n >= 8 { n -= 8; bytes.append(UInt8(truncatingIfNeeded: acc >> UInt64(n))) }
        }
        mutating func align() { if n > 0 { put(0, 8 - n) } }
        func done() -> [UInt8] { bytes }
    }
}
