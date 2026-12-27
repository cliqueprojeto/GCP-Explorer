import Accelerate
import Foundation

/// Decodificador Vorbis I (o sistema não abre .ogg Vorbis). Segue a especificação da Xiph; floor 0, em desuso
/// desde 2001, não é aceito.
final class AudioVorbisReader: AudioBlockReader {
    private struct Bits {
        let b: [UInt8]
        var pos = 0
        var eof = false
        init(_ d: Data) { b = [UInt8](d) }
        @inline(__always) mutating func bit() -> Int {
            let i = pos >> 3
            guard i < b.count else { eof = true; return 0 }
            defer { pos += 1 }
            return Int(b[i] >> UInt8(pos & 7)) & 1
        }
        @inline(__always) mutating func read(_ n: Int) -> Int {
            guard n > 0 else { return 0 }
            guard pos + n <= b.count * 8 else { eof = true; pos = b.count * 8; return 0 }
            var v = 0, got = 0
            while got < n {
                let off = pos & 7, k = min(8 - off, n - got)
                v |= (Int(b[pos >> 3]) >> off & ((1 << k) - 1)) << got
                got += k; pos += k
            }
            return v
        }
        /// Próximos 10 bits sem avançar.
        @inline(__always) func peek10() -> Int {
            let i = pos >> 3
            var v = i < b.count ? Int(b[i]) : 0
            if i + 1 < b.count { v |= Int(b[i + 1]) << 8 }
            if i + 2 < b.count { v |= Int(b[i + 2]) << 16 }
            return v >> (pos & 7) & 1023
        }
    }
    private static func ilog(_ v: Int) -> Int { v <= 0 ? 0 : Int.bitWidth - v.leadingZeroBitCount }

    private final class Book {
        let dims: Int
        private var fast = [Int32](repeating: -1, count: 1024) // entrada << 6 | comprimento
        private var tree: [(Int32, Int32)] = [(-1, -1)]        // filhos; entrada n = -(n + 2)
        private(set) var vectors: [Float] = []
        init(_ r: inout Bits) throws {
            guard r.read(24) == 0x564342 else { throw AudioStudioError.format("Vorbis") }
            let d = r.read(16), entries = r.read(24)
            dims = d
            guard d > 0 || entries == 0, entries < 1 << 20 else { throw AudioStudioError.format("Vorbis") }
            var len = [Int](repeating: 0, count: entries)
            if r.read(1) == 0 {
                let sparse = r.read(1) == 1
                for i in 0..<entries { if !sparse || r.read(1) == 1 { len[i] = r.read(5) + 1 } }
            } else {
                var i = 0, l = r.read(5) + 1
                while i < entries {
                    let n = r.read(AudioVorbisReader.ilog(entries - i))
                    guard i + n <= entries, l <= 32, !r.eof else { throw AudioStudioError.format("Vorbis") }
                    for k in i..<(i + n) { len[k] = l }
                    i += n; l += 1
                }
            }
            var marker = [UInt32](repeating: 0, count: 33)
            for (e, l) in len.enumerated() where l > 0 {
                var word = marker[l]
                let code = word
                if l < 32, word >> UInt32(l) != 0 { throw AudioStudioError.format("Vorbis") }
                var j = l
                while j > 0 {
                    if marker[j] & 1 == 1 { if j == 1 { marker[1] += 1 } else { marker[j] = marker[j - 1] << 1 }; break }
                    marker[j] &+= 1; j -= 1
                }
                j = l + 1
                while j < 33 {
                    if marker[j] >> 1 == word { word = marker[j]; marker[j] = marker[j - 1] << 1 } else { break }
                    j += 1
                }
                insert(e, code, l)
            }
            let kind = r.read(4)
            guard kind <= 2 else { throw AudioStudioError.format("Vorbis") }
            guard kind > 0 else { return }
            func real(_ x: Int) -> Double {
                let m = Double(x & 0x1fffff), e = (x & 0x7fe00000) >> 21
                return (x & 0x80000000 != 0 ? -m : m) * pow(2, Double(e - 788))
            }
            let low = real(r.read(32)), delta = real(r.read(32)), bits = r.read(4) + 1, seq = r.read(1) == 1
            var values = entries * d
            if kind == 1 {
                values = Int(floor(pow(Double(entries), 1 / Double(d))))
                while Self.power(values + 1, d, limit: entries) <= entries { values += 1 }
                while values > 0, Self.power(values, d, limit: entries) > entries { values -= 1 }
            }
            guard values < 1 << 22 else { throw AudioStudioError.format("Vorbis") }
            let mult = (0..<values).map { _ in Double(r.read(bits)) }
            vectors = [Float](repeating: 0, count: entries * d)
            for e in 0..<entries {
                var last = 0.0, div = 1
                for k in 0..<d {
                    let v = mult[kind == 1 ? (e / div) % max(1, values) : e * d + k] * delta + low + last
                    if seq { last = v }
                    vectors[e * d + k] = Float(v)
                    if kind == 1 { div *= max(1, values); if div > entries { div = entries + 1 } }
                }
            }
        }
        private static func power(_ b: Int, _ e: Int, limit: Int) -> Int { var r = 1; for _ in 0..<e { r *= b; if r > limit { return r } }; return r }
        private func insert(_ e: Int, _ code: UInt32, _ l: Int) {
            if l <= 10 {
                var rev = 0
                for i in 0..<l where code >> UInt32(l - 1 - i) & 1 == 1 { rev |= 1 << i }
                var i = rev
                while i < 1024 { fast[i] = Int32(e << 6 | l); i += 1 << l }
                return
            }
            var node = 0
            for i in stride(from: l - 1, through: 0, by: -1) {
                let one = code >> UInt32(i) & 1 == 1
                if i == 0 { if one { tree[node].1 = Int32(-(e + 2)) } else { tree[node].0 = Int32(-(e + 2)) }; return }
                var next = one ? tree[node].1 : tree[node].0
                if next < 0 { tree.append((-1, -1)); next = Int32(tree.count - 1); if one { tree[node].1 = next } else { tree[node].0 = next } }
                node = Int(next)
            }
        }
        @inline(__always) func decode(_ r: inout Bits) -> Int {
            let f = fast[r.peek10()]
            if f >= 0 {
                let l = Int(f & 63)
                guard r.pos + l <= r.b.count * 8 else { r.eof = true; return -1 }
                r.pos += l
                return Int(f >> 6)
            }
            var node = 0
            while true {
                let next = r.bit() == 1 ? tree[node].1 : tree[node].0
                if r.eof || next == -1 { r.eof = true; return -1 }
                if next < -1 { return Int(-next) - 2 }
                node = Int(next)
            }
        }
    }

    private struct Floor {
        var classes: [Int] = [], dims: [Int] = [], subs: [Int] = [], master: [Int] = [], books: [[Int]] = []
        var mult = 1, xs: [Int] = [], order: [Int] = [], low: [Int] = [], high: [Int] = []
    }
    private struct Residue { var kind = 0, begin = 0, end = 0, size = 1, classes = 1, book = 0, books: [[Int]] = [] }
    private struct Mapping { var coupling: [(Int, Int)] = [], mux: [Int] = [], floors: [Int] = [], residues: [Int] = [] }

    let sampleRate: Double, channelCount: Int, totalFrames: Int
    private(set) var comments: [String: String] = [:], cover: Data?
    private let demux: AudioOggDemuxer, sourceChannels: Int
    private let sizes: [Int]
    private var books: [Book] = [], floors: [Floor] = [], residues: [Residue] = [], mappings: [Mapping] = [], modes: [(Bool, Int)] = []
    private let windows: [[Float]], transforms: [AudioDCT4]
    private var previous: [[Float]]?, given = 0
    private static let dbTable: [Float] = (0..<256).map { (i: Int) -> Float in
        let e: Double = Double(255 - i) / 255
        return Float(pow(1.0649863e-07, e))
    }

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        demux = AudioOggDemuxer(data)
        guard let id = demux.next()?.data, id.count >= 30 else { throw AudioStudioError.decode(url.lastPathComponent) }
        var r = Bits(id.dropFirst(7))
        guard r.read(32) == 0 else { throw AudioStudioError.format("Vorbis") }
        sourceChannels = r.read(8); sampleRate = Double(r.read(32)); _ = r.read(32); _ = r.read(32); _ = r.read(32)
        sizes = [1 << r.read(4), 1 << r.read(4)]
        guard (1...8).contains(sourceChannels), sampleRate >= 4000, sizes[0] >= 64, sizes[0] <= sizes[1], sizes[1] <= 8192 else { throw AudioStudioError.format("Vorbis") }
        channelCount = min(2, sourceChannels)
        totalFrames = Int(max(0, AudioOggDemuxer.lastGranule(data)))
        windows = sizes.map { n in (0..<(n / 2)).map { (i: Int) -> Float in
            let a: Double = (Double(i) + 0.5) / Double(n) * Double.pi
            let s: Double = sin(a)
            return Float(sin(Double.pi / 2 * s * s))
        } }
        transforms = sizes.map { AudioDCT4($0 / 2) }
        if let c = demux.next()?.data, c.count > 7 { (comments, cover) = AudioTags.vorbisComments(c.dropFirst(7)) }
        guard let s = demux.next()?.data, s.count > 7 else { throw AudioStudioError.decode(url.lastPathComponent) }
        try setup(Bits(s.dropFirst(7)))
    }

    private func setup(_ bits: Bits) throws {
        var r = bits
        for _ in 0...r.read(8) { books.append(try Book(&r)) }
        for _ in 0...r.read(6) { _ = r.read(16) }
        for _ in 0...r.read(6) {
            guard r.read(16) == 1 else { throw AudioStudioError.format("Vorbis floor 0") }
            var f = Floor()
            f.classes = (0..<r.read(5)).map { _ in r.read(4) }
            for _ in 0..<((f.classes.max() ?? -1) + 1) {
                f.dims.append(r.read(3) + 1)
                let s = r.read(2)
                f.subs.append(s); f.master.append(s > 0 ? r.read(8) : -1)
                f.books.append((0..<(1 << s)).map { _ in r.read(8) - 1 })
            }
            f.mult = r.read(2) + 1
            let range = r.read(4)
            f.xs = [0, 1 << range]
            for c in f.classes { for _ in 0..<f.dims[c] { f.xs.append(r.read(range)) } }
            f.order = f.xs.indices.sorted { f.xs[$0] < f.xs[$1] }
            for i in f.xs.indices {
                var lo = 0, hi = 1
                if i >= 2 { for j in 0..<i { if f.xs[j] < f.xs[i], f.xs[j] > f.xs[lo] || j == 0 { lo = j }; if f.xs[j] > f.xs[i], f.xs[j] < f.xs[hi] { hi = j } } }
                f.low.append(lo); f.high.append(hi)
            }
            floors.append(f)
        }
        for _ in 0...r.read(6) {
            var s = Residue()
            s.kind = r.read(16); s.begin = r.read(24); s.end = r.read(24); s.size = r.read(24) + 1; s.classes = r.read(6) + 1; s.book = r.read(8)
            let cascade = (0..<s.classes).map { _ -> Int in let l = r.read(3); return r.read(1) == 1 ? r.read(5) << 3 | l : l }
            s.books = cascade.map { c in (0..<8).map { c >> $0 & 1 == 1 ? r.read(8) : -1 } }
            guard s.kind <= 2, s.book < books.count, s.books.allSatisfy({ $0.allSatisfy { $0 < books.count } }) else { throw AudioStudioError.format("Vorbis") }
            residues.append(s)
        }
        for _ in 0...r.read(6) {
            _ = r.read(16)
            var m = Mapping()
            let subs = r.read(1) == 1 ? r.read(4) + 1 : 1
            if r.read(1) == 1 { let n = Self.ilog(sourceChannels - 1); m.coupling = (0...r.read(8)).map { _ in (r.read(n), r.read(n)) } }
            _ = r.read(2)
            m.mux = (0..<sourceChannels).map { _ in subs > 1 ? r.read(4) : 0 }
            for _ in 0..<subs { _ = r.read(8); m.floors.append(r.read(8)); m.residues.append(r.read(8)) }
            guard m.mux.allSatisfy({ $0 < subs }), m.floors.allSatisfy({ $0 < floors.count }), m.residues.allSatisfy({ $0 < residues.count }),
                  m.coupling.allSatisfy({ $0.0 < sourceChannels && $0.1 < sourceChannels && $0.0 != $0.1 }) else { throw AudioStudioError.format("Vorbis") }
            mappings.append(m)
        }
        for _ in 0...r.read(6) { let b = r.read(1) == 1; _ = r.read(32); modes.append((b, r.read(8))) }
        guard !r.eof, modes.allSatisfy({ $0.1 < mappings.count }) else { throw AudioStudioError.format("Vorbis") }
    }

    func next() throws -> [[Float]]? {
        var out = [[Float]](repeating: [], count: channelCount)
        while out[0].count < 8192, totalFrames == 0 || given < totalFrames, let p = demux.next() {
            guard let b = block(p.data) else { continue }
            let n = totalFrames > 0 ? min(b[0].count, totalFrames - given) : b[0].count
            given += n
            let mixed = sourceChannels > 2 ? downmix(b) : b
            for c in out.indices { out[c] += mixed[c].prefix(n) }
        }
        return out[0].isEmpty ? nil : out
    }
    /// Ordem Vorbis: 3 = L C R; 4 = L R Ls Rs; 5 = L C R Ls Rs; 6 = + LFE.
    private func downmix(_ b: [[Float]]) -> [[Float]] {
        let k: Float = 0.7071, hasCenter = [3, 5, 6, 7, 8].contains(b.count)
        var l = b[0], r = b[hasCenter ? 2 : 1]
        var rest = Array((hasCenter ? 3 : 2)..<b.count)
        if b.count >= 6 { rest.removeLast() }
        for i in l.indices {
            if hasCenter { l[i] += k * b[1][i]; r[i] += k * b[1][i] }
            for (j, c) in rest.enumerated() { if j % 2 == 0 { l[i] += k * b[c][i] } else { r[i] += k * b[c][i] } }
            l[i] *= 0.5; r[i] *= 0.5
        }
        return [l, r]
    }

    private func block(_ data: Data) -> [[Float]]? {
        var r = Bits(data)
        guard r.read(1) == 0 else { return nil }
        let mi = r.read(Self.ilog(modes.count - 1))
        guard mi < modes.count, !r.eof else { return nil }
        let (long, mapping) = modes[mi]
        let n = sizes[long ? 1 : 0], half = n / 2, map = mappings[mapping]
        var prevLong = false, nextLong = false
        if long { prevLong = r.read(1) == 1; nextLong = r.read(1) == 1 }
        var curves = [[Float]?](repeating: nil, count: sourceChannels)
        for c in 0..<sourceChannels { curves[c] = floorCurve(floors[map.floors[map.mux[c]]], &r, half) }
        var active = curves.map { $0 != nil }
        for (m, a) in map.coupling where active[m] || active[a] { active[m] = true; active[a] = true }
        var spec = [[Float]](repeating: [Float](repeating: 0, count: half), count: sourceChannels)
        for s in map.floors.indices {
            let chans = (0..<sourceChannels).filter { map.mux[$0] == s }
            if !chans.isEmpty { residue(residues[map.residues[s]], chans, active, &r, half, &spec) }
        }
        for (m, a) in map.coupling.reversed() {
            for i in 0..<half {
                let x = spec[m][i], y = spec[a][i]
                if x > 0 { if y > 0 { spec[a][i] = x - y } else { spec[a][i] = x; spec[m][i] = x + y } }
                else if y > 0 { spec[a][i] = x + y } else { spec[a][i] = x; spec[m][i] = x - y }
            }
        }
        let left = long && prevLong ? sizes[1] : sizes[0], right = long && nextLong ? sizes[1] : sizes[0]
        let lw = windows[left == sizes[0] ? 0 : 1], rw = windows[right == sizes[0] ? 0 : 1]
        let q = n / 4
        var first = [[Float]](), second = [[Float]]()
        for c in 0..<sourceChannels {
            if let f = curves[c] { vDSP_vmul(spec[c], 1, f, 1, &spec[c], 1, vDSP_Length(half)) } else { spec[c] = [Float](repeating: 0, count: half) }
            let d = transforms[long ? 1 : 0].run(spec[c])
            // IMDCT a partir da DCT-IV: x[i] = D[i + M/2] com as simetrias da transformada.
            var a = [Float](repeating: 0, count: half), b = a
            let ls = q - left / 4, rs = q - right / 4
            for i in 0..<half {
                let v = i < q ? d[i + q] : -d[2 * half - 1 - (i + q)]
                a[i] = i < ls ? 0 : (i < ls + left / 2 ? v * lw[i - ls] : v)
                let j = i + half + q
                let u = j < 2 * half ? -d[2 * half - 1 - j] : -d[j - 2 * half]
                b[i] = i < rs ? u : (i < rs + right / 2 ? u * rw[right / 2 - 1 - (i - rs)] : 0)
            }
            first.append(a); second.append(b)
        }
        defer { previous = second }
        guard let prev = previous else { return nil }
        let np = prev[0].count, count = np / 2 + half / 2, shift = np / 2 - half / 2
        return (0..<sourceChannels).map { c in
            (0..<count).map { i in
                let j = i - shift
                return (i < np ? prev[c][i] : 0) + (j >= 0 && j < half ? first[c][j] : 0)
            }
        }
    }

    private func floorCurve(_ f: Floor, _ r: inout Bits, _ half: Int) -> [Float]? {
        guard r.read(1) == 1 else { return nil }
        let range = [256, 128, 86, 64][f.mult - 1], bits = Self.ilog(range - 1)
        var y = [r.read(bits), r.read(bits)]
        for c in f.classes {
            let sub = f.subs[c], mask = (1 << sub) - 1
            var v = sub > 0 && f.master[c] < books.count ? max(0, books[f.master[c]].decode(&r)) : 0
            for _ in 0..<f.dims[c] {
                let b = f.books[c][v & mask]
                v >>= sub
                y.append(b >= 0 && b < books.count ? max(0, books[b].decode(&r)) : 0)
            }
        }
        if r.eof { return nil }
        var used = [Bool](repeating: false, count: y.count), z = y
        used[0] = true; used[1] = true
        for i in 2..<max(2, y.count) {
            let lo = f.low[i], hi = f.high[i]
            let dy = z[hi] - z[lo], adx = f.xs[hi] - f.xs[lo], off = abs(dy) * (f.xs[i] - f.xs[lo]) / max(1, adx)
            let pred = dy < 0 ? z[lo] - off : z[lo] + off
            let v = y[i], hr = range - pred, lr = pred, room = min(hr, lr) * 2
            if v > 0 {
                used[lo] = true; used[hi] = true; used[i] = true
                if v >= room { z[i] = hr > lr ? v - lr + pred : pred - v + hr - 1 }
                else { z[i] = v & 1 == 1 ? pred - (v + 1) / 2 : pred + v / 2 }
            } else { z[i] = pred }
        }
        var out = [Float](repeating: 0, count: half)
        var lx = 0, ly = z[f.order[0]] * f.mult
        func value(_ v: Int) -> Float { Self.dbTable[max(0, min(255, v))] }
        for k in f.order.dropFirst() where used[k] {
            let hx = f.xs[k], hy = z[k] * f.mult
            let dy = hy - ly, adx = hx - lx
            if adx > 0 {
                let base = dy / adx, step = dy < 0 ? base - 1 : base + 1, ady = abs(dy) - abs(base) * adx
                var v = ly, err = 0
                if lx < half { out[lx] = value(v) }
                for x in (lx + 1)..<max(lx + 1, min(hx, half)) {
                    err += ady
                    if err >= adx { err -= adx; v += step } else { v += base }
                    out[x] = value(v)
                }
            }
            lx = hx; ly = hy
        }
        if lx < half { for x in lx..<half { out[x] = value(ly) } }
        return out
    }

    private func residue(_ s: Residue, _ chans: [Int], _ active: [Bool], _ r: inout Bits, _ half: Int, _ spec: inout [[Float]]) {
        let joined = s.kind == 2
        if joined, !chans.contains(where: { active[$0] }) { return }
        let actual = joined ? half * chans.count : half
        let begin = min(s.begin, actual), end = min(s.end, actual)
        let parts = (end - begin) / s.size, book = books[s.book], per = max(1, book.dims)
        guard parts > 0 else { return }
        let lanes = joined ? 1 : chans.count
        var cls = [[Int]](repeating: [Int](repeating: 0, count: parts + per), count: lanes)
        var flat = joined ? [Float](repeating: 0, count: actual) : []
        passes: for pass in 0..<8 {
            var p = 0
            while p < parts {
                if pass == 0 {
                    for l in 0..<lanes where joined || active[chans[l]] {
                        var t = book.decode(&r)
                        if t < 0 { break passes }
                        for i in stride(from: per - 1, through: 0, by: -1) { cls[l][p + i] = t % s.classes; t /= s.classes }
                    }
                }
                var i = 0
                while i < per, p < parts {
                    for l in 0..<lanes where joined || active[chans[l]] {
                        let b = s.books[cls[l][p]][pass]
                        guard b >= 0 else { continue }
                        let ok = joined ? add(books[b], s.kind, &flat, begin + p * s.size, s.size, &r) : add(books[b], s.kind, &spec[chans[l]], begin + p * s.size, s.size, &r)
                        if !ok { break passes }
                    }
                    i += 1; p += 1
                }
            }
        }
        if joined { for (k, c) in chans.enumerated() { for i in 0..<half { spec[c][i] = flat[i * chans.count + k] } } }
    }
    private func add(_ b: Book, _ kind: Int, _ v: inout [Float], _ at: Int, _ n: Int, _ r: inout Bits) -> Bool {
        let d = b.dims
        guard !b.vectors.isEmpty else { return false }
        if kind == 0 {
            let step = n / d
            for i in 0..<step {
                let e = b.decode(&r)
                if e < 0 { return false }
                for k in 0..<d { v[at + i + k * step] += b.vectors[e * d + k] }
            }
        } else {
            var i = 0
            while i < n {
                let e = b.decode(&r)
                if e < 0 { return false }
                for k in 0..<min(d, n - i) { v[at + i + k] += b.vectors[e * d + k] }
                i += d
            }
        }
        return true
    }
}

/// DCT-IV rápida (FFT complexa de M/2 pontos).
final class AudioDCT4 {
    private let m: Int, log2: vDSP_Length, setup: FFTSetup
    private let c0: [Float], s0: [Float], c1: [Float], s1: [Float]
    init(_ m: Int) {
        self.m = m
        log2 = vDSP_Length((m / 2).trailingZeroBitCount)
        setup = vDSP_create_fftsetup(max(1, log2), FFTRadix(kFFTRadix2))!
        let h = m / 2, M = Double(m)
        let a0: [Double] = (0..<h).map { (i: Int) -> Double in Double.pi * Double(4 * i + 1) / (4 * M) }
        let a1: [Double] = (0..<h).map { (i: Int) -> Double in Double.pi * Double(i) / M }
        c0 = a0.map { Float(cos($0)) }; s0 = a0.map { Float(-sin($0)) }
        c1 = a1.map { Float(cos($0)) }; s1 = a1.map { Float(-sin($0)) }
    }
    deinit { vDSP_destroy_fftsetup(setup) }
    func run(_ x: [Float]) -> [Float] {
        let h = m / 2
        var re = [Float](repeating: 0, count: h), im = re, y = [Float](repeating: 0, count: m)
        for i in 0..<h {
            let a = x[2 * i], b = x[m - 1 - 2 * i]
            re[i] = a * c0[i] - b * s0[i]; im[i] = a * s0[i] + b * c0[i]
        }
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
            var sc = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            vDSP_fft_zip(setup, &sc, 1, log2, FFTDirection(FFT_FORWARD))
        } }
        for k in 0..<h {
            y[2 * k] = re[k] * c1[k] - im[k] * s1[k]
            y[m - 1 - 2 * k] = -(re[k] * s1[k] + im[k] * c1[k])
        }
        return y
    }
}
