import Accelerate
import Foundation

/// Trecho da linha do tempo: aponta para um intervalo de um arquivo bruto (ou silêncio).
struct AudioClipItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Nome do arquivo em Projects/<id>/; nil = silêncio.
    var source: String?
    var offset = 0
    var frames: Int
    var gain = 0.0 // dB
    var fadeIn = 0, fadeOut = 0
    var name = ""
}
struct AudioMarkItem: Codable, Identifiable, Equatable, Sendable { var id = UUID(); var at: Int; var name: String }
struct AudioRegionItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID(); var start: Int; var end: Int; var name: String; var color: String
    static let colors = ["#ffb020", "#4cc9f0", "#f72585", "#80ed99", "#b388ff", "#ff6b6b", "#ffd60a", "#2ec4b6"]
}

/// Documento de edição não destrutivo. Posições em amostras; desfazer = guardar cópias deste valor.
struct AudioEditDoc: Codable, Equatable, Sendable {
    var sampleRate: Double
    var channels: Int
    var clips: [AudioClipItem] = []
    var markers: [AudioMarkItem] = []
    var regions: [AudioRegionItem] = []

    var frames: Int { clips.reduce(0) { $0 + $1.frames } }
    var starts: [Int] { var p = 0; return clips.map { c in defer { p += c.frames }; return p } }
    func range(_ i: Int) -> Range<Int> { let s = starts[i]; return s..<(s + clips[i].frames) }
    func index(at pos: Int) -> Int? {
        var p = 0
        for (i, c) in clips.enumerated() { if pos < p + c.frames { return i }; p += c.frames }
        return clips.isEmpty ? nil : clips.count - 1
    }
    /// Junções internas entre trechos.
    var joints: [Int] { Array(starts.dropFirst()) }

    // MARK: Operações

    /// Divide no ponto; os fades ficam cada um na sua metade. Devolve false se já era uma junção.
    @discardableResult
    mutating func split(at pos: Int) -> Bool {
        guard pos > 0, pos < frames, let i = index(at: pos) else { return false }
        let k = pos - starts[i]
        guard k > 0 else { return false }
        var a = clips[i], b = clips[i]
        a.frames = k; a.fadeOut = 0; a.fadeIn = min(a.fadeIn, k)
        b.id = UUID(); b.offset += k; b.frames -= k; b.fadeIn = 0; b.fadeOut = min(b.fadeOut, b.frames)
        clips.replaceSubrange(i...i, with: [a, b])
        return true
    }
    private mutating func indexes(_ r: Range<Int>) -> Range<Int> {
        split(at: r.lowerBound); split(at: r.upperBound)
        let s = starts
        let a = s.firstIndex { $0 >= r.lowerBound } ?? clips.count
        let z = s.firstIndex { $0 >= r.upperBound } ?? clips.count
        return a..<max(a, z)
    }
    /// Exclui com ímã: o que vem depois encosta, e marcadores e regiões acompanham.
    mutating func remove(_ r: Range<Int>) {
        let r = r.clamped(to: 0..<frames)
        guard !r.isEmpty else { return }
        clips.removeSubrange(indexes(r))
        markers = markers.compactMap { m in
            if r.contains(m.at) { return nil }
            var m = m; if m.at >= r.upperBound { m.at -= r.count }; return m
        }
        func map(_ v: Int) -> Int { v <= r.lowerBound ? v : v >= r.upperBound ? v - r.count : r.lowerBound }
        regions = regions.compactMap { g in var g = g; g.start = map(g.start); g.end = map(g.end); return g.end > g.start ? g : nil }
    }
    mutating func remove(_ ranges: [Range<Int>]) { for r in Self.merge(ranges).reversed() { remove(r) } }
    /// Troca o intervalo por silêncio (excluir deixando espaço).
    mutating func silence(_ r: Range<Int>) {
        let r = r.clamped(to: 0..<frames)
        guard !r.isEmpty else { return }
        clips.replaceSubrange(indexes(r), with: [AudioClipItem(source: nil, frames: r.count)])
    }
    func copy(_ r: Range<Int>) -> [AudioClipItem] {
        var d = self
        let r = r.clamped(to: 0..<frames)
        guard !r.isEmpty else { return [] }
        return d.clips[d.indexes(r)].map { var c = $0; c.id = UUID(); return c }
    }
    mutating func insert(_ new: [AudioClipItem], at pos: Int) {
        let pos = max(0, min(frames, pos)), n = new.reduce(0) { $0 + $1.frames }
        guard n > 0 else { return }
        split(at: pos)
        let i = starts.firstIndex { $0 >= pos } ?? clips.count
        clips.insert(contentsOf: new.map { var c = $0; c.id = UUID(); return c }, at: i)
        for k in markers.indices where markers[k].at >= pos { markers[k].at += n }
        for k in regions.indices {
            if regions[k].start >= pos { regions[k].start += n }
            if regions[k].end > pos { regions[k].end += n }
        }
    }
    mutating func crop(to r: Range<Int>) {
        let n = frames
        remove(r.upperBound..<max(r.upperBound, n)); remove(0..<max(0, r.lowerBound))
    }
    /// Muda a ordem dos trechos; marcadores e regiões internas andam junto com o seu trecho.
    mutating func move(from: Int, to: Int) {
        guard clips.indices.contains(from), from != to else { return }
        let old = starts, before = clips
        let c = clips.remove(at: from)
        clips.insert(c, at: max(0, min(clips.count, to)))
        let now = Dictionary(uniqueKeysWithValues: zip(clips.map(\.id), starts))
        func owner(_ v: Int) -> Int { max(0, old.lastIndex { $0 <= v } ?? 0) }
        func shift(_ v: Int, _ i: Int) -> Int { v - old[i] + (now[before[i].id] ?? 0) }
        for k in markers.indices { markers[k].at = shift(markers[k].at, owner(markers[k].at)) }
        markers.sort { $0.at < $1.at }
        regions = regions.compactMap { g in
            let a = owner(g.start), z = owner(max(g.start, g.end - 1))
            guard a == z else { return nil }
            var g = g; g.start = shift(g.start, a); g.end = shift(g.end, a); return g
        }.sorted { $0.start < $1.start }
    }
    /// Substitui o intervalo pelo resultado de um efeito. Com a mesma duração, as divisões ficam onde estavam.
    mutating func replace(_ r: Range<Int>, source: String, frames n: Int) {
        let r = r.clamped(to: 0..<frames), ix = indexes(r)
        if n == r.count {
            var at = 0
            for i in ix {
                clips[i].source = source; clips[i].offset = at; clips[i].gain = 0; clips[i].fadeIn = 0; clips[i].fadeOut = 0
                at += clips[i].frames
            }
            return
        }
        clips.replaceSubrange(ix, with: n > 0 ? [AudioClipItem(source: source, frames: n)] : [])
        let k = Double(n) / Double(max(1, r.count))
        func map(_ v: Int) -> Int { v <= r.lowerBound ? v : v >= r.upperBound ? v + n - r.count : r.lowerBound + Int(Double(v - r.lowerBound) * k) }
        for i in markers.indices { markers[i].at = map(markers[i].at) }
        regions = regions.compactMap { g in var g = g; g.start = map(g.start); g.end = map(g.end); return g.end > g.start ? g : nil }
    }
    /// Une trechos vizinhos que continuam um ao outro na mesma fonte.
    mutating func joinContiguous() {
        var out: [AudioClipItem] = []
        for c in clips {
            if let l = out.last, l.source == c.source, l.gain == c.gain, l.fadeOut == 0, c.fadeIn == 0, c.source == nil || l.offset + l.frames == c.offset {
                out[out.count - 1].frames += c.frames; out[out.count - 1].fadeOut = c.fadeOut
            } else { out.append(c) }
        }
        clips = out
    }
    static func merge(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for r in ranges.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let l = out.last, r.lowerBound <= l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, r.upperBound) } else { out.append(r) }
        }
        return out
    }
    var sourceNames: Set<String> { Set(clips.compactMap(\.source)) }
}

enum AudioFadeCurve {
    /// Meio seno ao quadrado, igual na tela, na prévia e na exportação.
    @inline(__always) static func gain(_ x: Double) -> Double { let s = sin(max(0, min(1, x)) * .pi / 2); return s * s }
}
extension AudioClipItem {
    /// Ganho (linear) na posição `k` do trecho.
    func level(at k: Int) -> Double {
        var g = gain == 0 ? 1 : audioGain(gain)
        if fadeIn > 0, k < fadeIn { g *= AudioFadeCurve.gain(Double(k) / Double(fadeIn)) }
        if fadeOut > 0, k >= frames - fadeOut { g *= AudioFadeCurve.gain(Double(frames - 1 - k) / Double(fadeOut)) }
        return g
    }
}

/// Renderiza a linha do tempo a partir dos arquivos brutos.
struct AudioEditRenderer: @unchecked Sendable {
    let doc: AudioEditDoc
    let sources: [String: AudioRawFile]
    /// Suaviza (1,5 ms) emendas entre pontos que não são contínuos na fonte.
    var smoothJoins = true

    func render(at start: Int, count: Int) -> [[Float]] {
        var out = [[Float]](repeating: [Float](repeating: 0, count: count), count: doc.channels)
        var p = 0
        let ramp = smoothJoins ? max(1, Int(doc.sampleRate * 0.0015)) : 0
        for (i, c) in doc.clips.enumerated() {
            let a = max(start, p), z = min(start + count, p + c.frames)
            defer { p += c.frames }
            if p >= start + count { break }
            guard z > a, let name = c.source, let file = sources[name] else { continue }
            let k = a - p, n = z - a
            var b = AudioMixReader.mix(file.read(at: c.offset + k, count: n), to: doc.channels)
            if c.gain != 0 { var g = Float(audioGain(c.gain)); for ch in b.indices { vDSP_vsmul(b[ch], 1, &g, &b[ch], 1, vDSP_Length(n)) } }
            func shape(_ from: Int, _ to: Int, _ f: (Int) -> Double) {
                for j in max(0, from - k)..<max(max(0, from - k), min(n, to - k)) { let g = Float(f(j + k)); for ch in b.indices { b[ch][j] *= g } }
            }
            if c.fadeIn > 0 { shape(0, c.fadeIn) { AudioFadeCurve.gain(Double($0) / Double(c.fadeIn)) } }
            if c.fadeOut > 0 { shape(c.frames - c.fadeOut, c.frames) { AudioFadeCurve.gain(Double(c.frames - 1 - $0) / Double(c.fadeOut)) } }
            if ramp > 0, c.frames > ramp * 3 {
                if i > 0, !continuous(i - 1), c.fadeIn < ramp { shape(0, ramp) { Double($0 + 1) / Double(ramp + 1) } }
                if i < doc.clips.count - 1, !continuous(i), c.fadeOut < ramp { shape(c.frames - ramp, c.frames) { Double(c.frames - $0) / Double(ramp + 1) } }
            }
            for ch in out.indices { out[ch].replaceSubrange((a - start)..<(z - start), with: b[ch]) }
        }
        return out
    }
    private func continuous(_ i: Int) -> Bool {
        let a = doc.clips[i], b = doc.clips[i + 1]
        return a.source == b.source && a.offset + a.frames == b.offset && a.gain == b.gain
    }
    func reader(_ r: Range<Int>? = nil) -> AudioEditReader { AudioEditReader(self, r ?? 0..<doc.frames) }
}

final class AudioEditReader: AudioBlockReader {
    private let r: AudioEditRenderer
    private var pos: Int
    private let end: Int
    let totalFrames: Int
    init(_ r: AudioEditRenderer, _ range: Range<Int>) { self.r = r; pos = range.lowerBound; end = range.upperBound; totalFrames = range.count }
    var sampleRate: Double { r.doc.sampleRate }
    var channelCount: Int { r.doc.channels }
    func next() -> [[Float]]? {
        guard pos < end else { return nil }
        let n = min(16384, end - pos)
        defer { pos += n }
        return r.render(at: pos, count: n)
    }
}

/// Picos em várias resoluções (256, 2048 e 16384 amostras por ponto) para desenhar qualquer zoom sem reler o áudio.
final class AudioPeakMap: @unchecked Sendable {
    static let base = 256, factor = 8, levels = 3
    private let mins: [[[Float]]], maxs: [[[Float]]] // [nível][canal]
    private let file: AudioRawFile

    init(_ file: AudioRawFile) throws {
        self.file = file
        var lo = [[Float]](repeating: [], count: file.channelCount), hi = lo
        let block = Self.base * 256
        var p = 0
        while p < file.frames {
            try Task.checkCancellation()
            let n = min(block, file.frames - p), b = file.read(at: p, count: n)
            for c in b.indices {
                b[c].withUnsafeBufferPointer { q in
                    var i = 0
                    while i < n {
                        let k = vDSP_Length(min(Self.base, n - i))
                        var a: Float = 0, z: Float = 0
                        vDSP_minv(q.baseAddress! + i, 1, &a, k); vDSP_maxv(q.baseAddress! + i, 1, &z, k)
                        lo[c].append(a); hi[c].append(z)
                        i += Self.base
                    }
                }
            }
            p += n
        }
        var ml = [lo], mh = [hi]
        for _ in 1..<Self.levels {
            func fold(_ x: [[Float]], _ pick: (Float, Float) -> Float) -> [[Float]] {
                x.map { c in stride(from: 0, to: c.count, by: Self.factor).map { i in c[i..<min(c.count, i + Self.factor)].reduce(c[i], pick) } }
            }
            ml.append(fold(ml.last!, min)); mh.append(fold(mh.last!, max))
        }
        mins = ml; maxs = mh
    }
    /// Mínimo e máximo do canal no intervalo.
    func range(_ ch: Int, _ a: Int, _ z: Int) -> (Float, Float) {
        let c = min(ch, file.channelCount - 1), a = max(0, a), z = min(file.frames, max(z, a + 1))
        guard z > a else { return (0, 0) }
        var level = -1, size = Self.base
        while level + 1 < Self.levels, z - a >= size * 2 { level += 1; size *= Self.factor }
        if level < 0 {
            let b = file.read(at: a, count: z - a)[c]
            return (b.min() ?? 0, b.max() ?? 0)
        }
        size /= Self.factor
        let i = a / size, j = min(mins[level][c].count, max(i + 1, z / size))
        guard i < j else { return (0, 0) }
        return (mins[level][c][i..<j].min() ?? 0, maxs[level][c][i..<j].max() ?? 0)
    }
}

enum AudioSnap {
    /// Cruzamento por zero mais próximo (evita estalos).
    static func zero(_ r: AudioEditRenderer, _ pos: Int, radius: Int = 400) -> Int {
        let n = r.doc.frames
        guard pos > 0, pos < n else { return max(0, min(n, pos)) }
        let a = max(1, pos - radius), z = min(n - 1, pos + radius)
        guard z > a else { return pos }
        let x = r.render(at: a - 1, count: z - a + 2)[0]
        var best = pos, score = Double.infinity
        for i in a...z {
            let p = x[i - a], q = x[i - a + 1]
            if (p <= 0 && q >= 0) || (p >= 0 && q <= 0) {
                let d = Double(abs(i - pos)) + Double(abs(q)) * 1000
                if d < score { score = d; best = i }
            }
        }
        return best
    }
    static func magnet(_ pos: Int, _ targets: [Int], tolerance: Int) -> Int {
        guard let t = targets.min(by: { abs($0 - pos) < abs($1 - pos) }), abs(t - pos) <= tolerance else { return pos }
        return t
    }
}
