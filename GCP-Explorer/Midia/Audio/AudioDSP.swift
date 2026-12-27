import Accelerate
import AVFoundation
import CoreAudio
import Foundation

@inline(__always) func audioGain(_ db: Double) -> Double { pow(10, db / 20) }
@inline(__always) func audioDb(_ g: Double) -> Double { g > 0 ? 20 * log10(g) : -120 }

// MARK: Filtros e dinâmica (mesmas fórmulas do desktop, com estado para processar em blocos)

final class FXGain: AudioProcessor {
    private var k: Float
    init(db: Double) { k = Float(audioGain(db)) }
    func process(_ x: [[Float]]) -> [[Float]] {
        x.map { c in var o = c; vDSP_vsmul(c, 1, &k, &o, 1, vDSP_Length(c.count)); return o }
    }
}

/// Biquad do "Audio EQ Cookbook".
final class FXBiquad: AudioProcessor {
    enum Kind { case highpass, lowpass, peaking, lowshelf, highshelf }
    private let k: (b0: Double, b1: Double, b2: Double, a1: Double, a2: Double)
    private var z: [(Double, Double)] = []

    init(_ kind: Kind, _ freq: Double, rate: Double, q: Double = 0.707, db: Double = 0) {
        let w = 2 * Double.pi * min(freq, rate * 0.49) / rate
        let cw = cos(w), al = sin(w) / (2 * q), A = pow(10, db / 40)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch kind {
        case .highpass: b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = b0; a0 = 1 + al; a1 = -2 * cw; a2 = 1 - al
        case .lowpass: b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = b0; a0 = 1 + al; a1 = -2 * cw; a2 = 1 - al
        case .peaking: b0 = 1 + al * A; b1 = -2 * cw; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * cw; a2 = 1 - al / A
        case .lowshelf, .highshelf:
            let s: Double = kind == .lowshelf ? 1 : -1, sA = 2 * A.squareRoot() * al
            let p = A + 1, m = A - 1
            b0 = A * (p - s * m * cw + sA)
            b1 = s * 2 * A * (m - s * p * cw)
            b2 = A * (p - s * m * cw - sA)
            a0 = p + s * m * cw + sA
            a1 = -s * 2 * (m + s * p * cw)
            a2 = p + s * m * cw - sA
        }
        k = (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }
    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) { k = (b0, b1, b2, a1, a2) }

    func process(_ x: [[Float]]) -> [[Float]] {
        while z.count < x.count { z.append((0, 0)) }
        var out = x
        for c in x.indices {
            var (s1, s2) = z[c]
            let (b0, b1, b2, a1, a2) = k
            out[c].withUnsafeMutableBufferPointer { p in
                for i in 0..<p.count {
                    let v = Double(p[i]), y = b0 * v + s1
                    s1 = b1 * v - a1 * y + s2
                    s2 = b2 * v - a2 * y
                    p[i] = Float(y)
                }
            }
            z[c] = (abs(s1) < 1e-25 ? 0 : s1, abs(s2) < 1e-25 ? 0 : s2)
        }
        return out
    }
}

/// Compressor com detector RMS ligado no estéreo e ganho de compensação automático.
final class FXCompressor: AudioProcessor {
    private let at: Double, rt: Double, th: Double, slope: Double, makeup: Double
    private var env = 0.0
    init(rate: Double, threshold: Double = -20, ratio: Double = 3, attack: Double = 0.008, release: Double = 0.15, makeupDb: Double? = nil) {
        at = exp(-1 / (attack * rate)); rt = exp(-1 / (release * rate)); th = threshold; slope = 1 - 1 / max(1, ratio)
        makeup = audioGain(makeupDb ?? max(0, -threshold * slope * 0.5))
    }
    func process(_ x: [[Float]]) -> [[Float]] {
        var out = x
        for i in 0..<(x.first?.count ?? 0) {
            var p = 0.0
            for c in x.indices { let v = Double(x[c][i]); p = max(p, v * v) }
            let k = p > env ? at : rt
            env = k * env + (1 - k) * p
            let over = 10 * log10(env + 1e-12) - th
            let g = Float((over > 0 ? pow(10, -over * slope / 20) : 1) * makeup)
            for c in out.indices { out[c][i] *= g }
        }
        return out
    }
}

/// Limitador com antecipação de 2 ms: o ganho desce antes do pico, sem distorcer nem estourar.
final class FXLimiter: AudioProcessor {
    private let ceiling: Float, look: Int, rel: Double
    private var delay: [[Float]] = []
    private var wanted: [Float] = []      // ganho pedido por amostra ainda não liberada
    private var deque: [Int] = [], head = 0
    private var index = 0, held = 1.0
    private var box: [Double], boxSum: Double, boxPos = 0

    init(rate: Double, ceilingDb: Double = -0.3, release: Double = 0.08) {
        ceiling = Float(audioGain(ceilingDb)); look = max(8, Int(rate * 0.002)); rel = exp(-1 / (release * rate))
        box = [Double](repeating: 1, count: look); boxSum = Double(look)
    }
    func process(_ x: [[Float]]) -> [[Float]] {
        if delay.isEmpty { delay = [[Float]](repeating: [], count: x.count) }
        return push(x)
    }
    func finish() -> [[Float]] {
        guard let n = delay.first?.count, n > 0 else { return [] }
        let out = push([[Float]](repeating: [Float](repeating: 0, count: look), count: delay.count))
        return out.map { Array($0.prefix(n)) }
    }
    private func push(_ x: [[Float]]) -> [[Float]] {
        let n = x.first?.count ?? 0
        let base = delay[0].count
        for c in x.indices { delay[c] += x[c] }
        for i in 0..<n {
            var p: Float = 0
            for c in x.indices { p = max(p, abs(x[c][i])) }
            wanted.append(p > ceiling ? ceiling / p : 1)
        }
        let total = base + n, ready = max(0, total - look)
        var out = [[Float]](repeating: [Float](repeating: 0, count: ready), count: x.count)
        // `index` = posição absoluta de delay[0]; a fila guarda mínimos da janela [i, i+look].
        var fed = fedCount
        for i in 0..<ready {
            while fed <= i + look && fed < total {
                let v = wanted[fed]
                while deque.count > head, wanted[deque[deque.count - 1] - index] >= v { deque.removeLast() }
                deque.append(index + fed); fed += 1
            }
            while head < deque.count, deque[head] < index + i { head += 1 }
            let m = head < deque.count ? Double(wanted[deque[head] - index]) : 1
            held = min(m, rel * held + (1 - rel) * m)
            boxSum += held - box[boxPos]; box[boxPos] = held
            boxPos += 1; if boxPos == look { boxPos = 0; boxSum = box.reduce(0, +) }
            let g = Float(boxSum / Double(look))
            for c in out.indices { out[c][i] = max(-ceiling, min(ceiling, delay[c][i] * g)) }
        }
        fedCount = fed - ready
        index += ready
        for c in delay.indices { delay[c].removeFirst(ready) }
        wanted.removeFirst(ready)
        deque.removeFirst(head); head = 0
        while let f = deque.first, f < index { deque.removeFirst() }
        return out
    }
    private var fedCount = 0
}

final class FXGate: AudioProcessor {
    private let th: Double, floor: Double, at: Double, rt: Double
    private var env = 0.0, g: Double
    init(rate: Double, threshold: Double, floorDb: Double = -30, attack: Double = 0.005, release: Double = 0.12) {
        th = audioGain(threshold); floor = audioGain(floorDb); g = floor
        at = exp(-1 / (attack * rate)); rt = exp(-1 / (release * rate))
    }
    func process(_ x: [[Float]]) -> [[Float]] {
        var out = x
        for i in 0..<(x.first?.count ?? 0) {
            var p = 0.0
            for c in x.indices { p = max(p, Double(abs(x[c][i]))) }
            env = p > env ? p : rt * env + (1 - rt) * p
            let want = env > th ? 1 : floor, k = want > g ? at : rt
            g = k * g + (1 - k) * want
            let f = Float(g)
            for c in out.indices { out[c][i] *= f }
        }
        return out
    }
}

/// De-esser: divide em duas faixas (Linkwitz-Riley, a soma preserva o som) e reduz a aguda só quando o "s" passa do limiar.
final class FXDeEsser: AudioProcessor {
    private let hp: [FXBiquad], lp: [FXBiquad], th: Double, maxCut: Double, at: Double, rt: Double
    private var env = 0.0
    init(rate: Double, freq: Double, threshold: Double, reductionDb: Double) {
        hp = [FXBiquad(.highpass, freq, rate: rate, q: 0.70710678), FXBiquad(.highpass, freq, rate: rate, q: 0.70710678)]
        lp = [FXBiquad(.lowpass, freq, rate: rate, q: 0.70710678), FXBiquad(.lowpass, freq, rate: rate, q: 0.70710678)]
        th = threshold; maxCut = reductionDb
        at = exp(-1 / (0.001 * rate)); rt = exp(-1 / (0.06 * rate))
    }
    func process(_ x: [[Float]]) -> [[Float]] {
        let high = hp[1].process(hp[0].process(x))
        var out = lp[1].process(lp[0].process(x))
        for i in 0..<(x.first?.count ?? 0) {
            var p = 0.0
            for c in x.indices { let v = Double(high[c][i]); p = max(p, v * v) }
            let k = p > env ? at : rt
            env = k * env + (1 - k) * p
            let over = 10 * log10(env + 1e-12) - th
            let g: Float = over > 0 ? Float(audioGain(-min(maxCut, over * 0.8))) : 1
            for c in out.indices { out[c][i] += high[c][i] * g }
        }
        return out
    }
}

final class FXEcho: AudioProcessor {
    private let n: Int, fb: Float, mix: Float
    private var lines: [[Float]] = [], p = 0
    init(rate: Double, delay: Double, feedback: Double, mix: Double) { n = max(1, Int((delay * rate).rounded())); fb = Float(min(0.95, feedback)); self.mix = Float(mix) }
    func process(_ x: [[Float]]) -> [[Float]] {
        if lines.isEmpty { lines = [[Float]](repeating: [Float](repeating: 0, count: n), count: x.count) }
        var out = x
        for c in x.indices {
            var q = p
            for i in x[c].indices {
                let dry = x[c][i], wet = lines[c][q]
                lines[c][q] = dry + wet * fb
                q += 1; if q == n { q = 0 }
                out[c][i] = dry * (1 - mix * 0.5) + wet * mix
            }
            if c == x.count - 1 { p = q }
        }
        return out
    }
}

/// Reverberação tipo Freeverb (8 pentes + 4 passa-tudo).
final class FXReverb: AudioProcessor {
    private struct Line { var buf: [Float]; var p = 0; var f: Float = 0 }
    private var combs: [[Line]] = [], passes: [[Line]] = []
    private let rate: Double, damp: Float, mix: Float, fb: Float
    init(rate: Double, size: Double, damp: Double, mix: Double) { self.rate = rate; self.damp = Float(damp); self.mix = Float(mix); fb = Float(0.7 + size * 0.28) }
    private func setup(_ n: Int) {
        let k = rate / 44100
        for c in 0..<n {
            let spread = c == 0 ? 0 : Int((23 * k).rounded())
            let a: [Double] = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617], b: [Double] = [556, 441, 341, 225]
            combs.append(a.map { Line(buf: [Float](repeating: 0, count: Int(($0 * k).rounded()) + spread)) })
            passes.append(b.map { Line(buf: [Float](repeating: 0, count: Int(($0 * k).rounded()) + spread)) })
        }
    }
    func process(_ x: [[Float]]) -> [[Float]] {
        if combs.isEmpty { setup(x.count) }
        var out = x
        let n = x.first?.count ?? 0
        for c in x.indices {
            var y = [Float](repeating: 0, count: n)
            for k in combs[c].indices {
                var l = combs[c][k]
                combs[c][k].buf = []
                let size = l.buf.count
                l.buf.withUnsafeMutableBufferPointer { b in
                    for i in 0..<n {
                        let o = b[l.p]
                        l.f = o * (1 - damp) + l.f * damp
                        if abs(l.f) < 1e-20 { l.f = 0 }
                        b[l.p] = x[c][i] * 0.015 + l.f * fb
                        l.p += 1; if l.p == size { l.p = 0 }
                        y[i] += o
                    }
                }
                combs[c][k] = l
            }
            for k in passes[c].indices {
                var l = passes[c][k]
                passes[c][k].buf = []
                let size = l.buf.count
                l.buf.withUnsafeMutableBufferPointer { b in
                    for i in 0..<n {
                        let o = b[l.p], v = y[i]
                        b[l.p] = v + o * 0.5
                        l.p += 1; if l.p == size { l.p = 0 }
                        y[i] = o - v
                    }
                }
                passes[c][k] = l
            }
            let dry = 1 - mix * 0.6, wet = mix * 3
            for i in 0..<n { out[c][i] = x[c][i] * dry + y[i] * wet }
        }
        return out
    }
}

/// Fade com potência constante sobre `length` amostras a partir de `start`.
final class FXFade: AudioProcessor {
    private let start: Int, length: Int, fadeIn: Bool
    private var pos = 0
    init(fadeIn: Bool, start: Int, length: Int) { self.fadeIn = fadeIn; self.start = start; self.length = max(1, length) }
    func process(_ x: [[Float]]) -> [[Float]] {
        var out = x
        let n = x.first?.count ?? 0
        for i in 0..<n {
            let t = Double(pos + i - start) / Double(length)
            let g: Double = fadeIn ? (t <= 0 ? 0 : t >= 1 ? 1 : sin(t * .pi / 2)) : (t <= 0 ? 1 : t >= 1 ? 0 : cos(t * .pi / 2))
            if g < 1 { for c in out.indices { out[c][i] *= Float(g) } }
        }
        pos += n
        return out
    }
}

// MARK: Redução de ruído espectral

final class AudioSTFT {
    static let size = 2048, hop = 512, half = 1024
    private let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    let window: [Float] = (0..<size).map { (i: Int) -> Float in
        let a: Double = 2 * Double.pi * Double(i) / Double(size)
        return Float(0.5 - 0.5 * cos(a))
    }
    private var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
    private(set) var mags = [Float](repeating: 0, count: half + 1)
    deinit { vDSP_destroy_fftsetup(setup) }

    /// Transforma `x` (2048 amostras) já aplicando a janela; `mags` recebe as magnitudes.
    func forward(_ x: UnsafePointer<Float>) {
        var w = [Float](repeating: 0, count: Self.size)
        vDSP_vmul(x, 1, window, 1, &w, 1, vDSP_Length(Self.size))
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
            var sc = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
            w.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &sc, 1, vDSP_Length(Self.half)) }
            vDSP_fft_zrip(setup, &sc, 1, 11, FFTDirection(FFT_FORWARD))
            let dc = r[0], ny = m[0]
            vDSP_zvabs(&sc, 1, &mags, 1, vDSP_Length(Self.half))
            mags[0] = abs(dc); mags[Self.half] = abs(ny)
        } }
    }
    /// Aplica os ganhos por faixa e soma o resultado (com janela de síntese) em `out`.
    func inverse(gains g: [Float], addingTo out: UnsafeMutablePointer<Float>) {
        var w = [Float](repeating: 0, count: Self.size)
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
            r[0] *= g[0]; m[0] *= g[Self.half]
            for k in 1..<Self.half { r[k] *= g[k]; m[k] *= g[k] }
            var sc = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
            vDSP_fft_zrip(setup, &sc, 1, 11, FFTDirection(FFT_INVERSE))
            w.withUnsafeMutableBytes { vDSP_ztoc(&sc, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(Self.half)) }
        } }
        // ida+volta do zrip multiplica por 2N; Hann² com passo N/4 soma 1,5.
        var k = 1 / (Float(2 * Self.size) * 1.5)
        vDSP_vsmul(w, 1, &k, &w, 1, vDSP_Length(Self.size))
        vDSP_vma(w, 1, window, 1, out, 1, out, 1, vDSP_Length(Self.size))
    }
}

/// Perfil de ruído: percentil baixo da magnitude de cada faixa ao longo do tempo.
struct AudioNoiseProfile {
    var bands: [[Float]]
    static func measure(_ reader: AudioBlockReader) throws -> AudioNoiseProfile {
        let N = AudioSTFT.size, stft = AudioSTFT()
        let stride = max(AudioSTFT.hop, reader.totalFrames / 400)
        var rows = [[[Float]]](repeating: [], count: reader.channelCount)
        var buf = [[Float]](repeating: [], count: reader.channelCount), skip = 0
        while var b = try reader.next() {
            try Task.checkCancellation()
            if skip > 0 { let k = min(skip, b[0].count); for c in b.indices { b[c].removeFirst(k) }; skip -= k }
            for c in buf.indices { buf[c] += b[c] }
            while buf[0].count >= N {
                for c in buf.indices { buf[c].withUnsafeBufferPointer { stft.forward($0.baseAddress!) }; rows[c].append(stft.mags) }
                let drop = min(stride, buf[0].count)
                for c in buf.indices { buf[c].removeFirst(drop) }
                skip = stride - drop
            }
        }
        // Trechos digitalmente mudos não representam o ruído de fundo.
        let bands: [[Float]] = rows.map { all in
            let r = all.filter { $0.reduce(0, +) > 1e-3 }
            return (0...AudioSTFT.half).map { k in
                guard !r.isEmpty else { return 0 }
                var col = r.map { $0[k] }
                col.sort()
                return col[Int(Double(col.count) * 0.1)]
            }
        }
        return AudioNoiseProfile(bands: bands)
    }
}

final class FXDenoise: AudioProcessor {
    private let profile: AudioNoiseProfile, over: Float, floorG: Float
    private var input: [[Float]] = [], acc: [[Float]] = [], prev: [[Float]] = []
    private var skip: Int, fed = 0, given = 0
    private let stft = AudioSTFT()
    init(profile: AudioNoiseProfile, amount: Double) {
        self.profile = profile; over = Float(1.9 + amount * 2.6); floorG = Float(max(0.05, 0.35 - amount * 0.3))
        skip = AudioSTFT.size - AudioSTFT.hop
    }
    func process(_ x: [[Float]]) -> [[Float]] {
        let N = AudioSTFT.size
        if input.isEmpty {
            input = [[Float]](repeating: [Float](repeating: 0, count: N - AudioSTFT.hop), count: x.count)
            acc = [[Float]](repeating: [Float](repeating: 0, count: N), count: x.count)
            prev = [[Float]](repeating: [Float](repeating: 1, count: AudioSTFT.half + 1), count: x.count)
        }
        fed += x.first?.count ?? 0
        return push(x)
    }
    func finish() -> [[Float]] {
        guard !input.isEmpty else { return [] }
        let zeros = [[Float]](repeating: [Float](repeating: 0, count: AudioSTFT.size), count: input.count)
        let missing = fed - given
        return push(zeros).map { Array($0.prefix(missing)) }
    }
    private func push(_ x: [[Float]]) -> [[Float]] {
        let N = AudioSTFT.size, H = AudioSTFT.hop, half = AudioSTFT.half
        for c in x.indices { input[c] += x[c] }
        var out = [[Float]](repeating: [], count: x.count)
        let frames = input[0].count >= N ? (input[0].count - N) / H + 1 : 0
        for f in 0..<frames {
            for c in input.indices {
                let noise = profile.bands[min(c, profile.bands.count - 1)]
                input[c].withUnsafeBufferPointer { stft.forward($0.baseAddress! + f * H) }
                let m = stft.mags
                var g = [Float](repeating: 1, count: half + 1)
                for k in 0...half {
                    let v = max(floorG, 1 - over * noise[k] / (m[k] + 1e-12))
                    g[k] = 0.6 * v + 0.4 * prev[c][k]
                    prev[c][k] = g[k]
                }
                acc[c].withUnsafeMutableBufferPointer { stft.inverse(gains: g, addingTo: $0.baseAddress!) }
                out[c].append(contentsOf: acc[c].prefix(H))
                acc[c].removeFirst(H)
                acc[c].append(contentsOf: [Float](repeating: 0, count: H))
            }
        }
        for c in input.indices { input[c].removeFirst(frames * H) }
        let drop = min(skip, out[0].count)
        if drop > 0 { for c in out.indices { out[c].removeFirst(drop) }; skip -= drop }
        given += out[0].count
        return out
    }
}

// MARK: Medições

/// Pico, piso de ruído e silêncios, em janelas de 20 ms.
struct AudioScan {
    var peak = 0.0, frames = 0, window = 1
    var windowPeaks: [Float] = []
    init(_ reader: AudioBlockReader) throws {
        window = max(1, Int((reader.sampleRate * 0.02).rounded()))
        var cur: Float = 0, filled = 0
        while let b = try reader.next() {
            try Task.checkCancellation()
            let n = b[0].count
            var i = 0
            while i < n {
                let k = min(window - filled, n - i)
                for c in b { c.withUnsafeBufferPointer { var m: Float = 0; vDSP_maxmgv($0.baseAddress! + i, 1, &m, vDSP_Length(k)); cur = max(cur, m) } }
                i += k; filled += k
                if filled == window { windowPeaks.append(cur); peak = max(peak, Double(cur)); cur = 0; filled = 0 }
            }
            frames += n
        }
        if filled > 0 { windowPeaks.append(cur); peak = max(peak, Double(cur)) }
    }
    var noiseFloorDb: Double {
        let s = windowPeaks.sorted()
        return s.isEmpty ? -90 : audioDb(Double(max(1e-6, s[Int(Double(s.count) * 0.1)])))
    }
    func silences(thresholdDb: Double, minFrames: Int) -> [Range<Int>] {
        let th = Float(audioGain(thresholdDb))
        var out: [Range<Int>] = [], start = -1
        for (k, p) in windowPeaks.enumerated() {
            if p < th { if start < 0 { start = k * window } }
            else if start >= 0 { if k * window - start >= minFrames { out.append(start..<(k * window)) }; start = -1 }
        }
        if start >= 0, frames - start >= minFrames { out.append(start..<frames) }
        return out
    }
    /// O que sai ao cortar o silêncio do começo e do fim (com respiro de 80 ms).
    func edgeCuts(thresholdDb: Double, rate: Double) -> [Range<Int>] {
        let sil = silences(thresholdDb: thresholdDb, minFrames: Int(rate * 0.05)), pad = Int(rate * 0.08)
        if sil.count == 1, sil[0].count >= frames { return [] }
        var cuts: [Range<Int>] = []
        if let f = sil.first, f.lowerBound == 0, f.upperBound > pad { cuts.append(0..<(f.upperBound - pad)) }
        if let l = sil.last, l.upperBound >= frames, l.lowerBound + pad < frames { cuts.append((l.lowerBound + pad)..<frames) }
        return cuts
    }
    func pauseCuts(thresholdDb: Double, minSec: Double, keep: Double, rate: Double) -> [Range<Int>] {
        let half = Int(keep * rate / 2)
        return silences(thresholdDb: thresholdDb, minFrames: Int(minSec * rate)).compactMap { s in
            let a = s.lowerBound + half, z = s.upperBound - half
            return z > a ? a..<z : nil
        }
    }
}

/// Volume percebido (ITU-R BS.1770 / EBU R128, integrado com portões).
enum AudioLoudness {
    static func measure(_ reader: AudioBlockReader) throws -> (lufs: Double, peak: Double) {
        let fs = reader.sampleRate
        var K = tan(.pi * 1681.974450955533 / fs), Q = 0.7071752369554196
        let Vh = pow(10, 3.999843853973347 / 20), Vb = pow(Vh, 0.4996667741545416)
        var a0 = 1 + K / Q + K * K
        let shelf = FXBiquad(b0: (Vh + Vb * K / Q + K * K) / a0, b1: 2 * (K * K - Vh) / a0, b2: (Vh - Vb * K / Q + K * K) / a0, a1: 2 * (K * K - 1) / a0, a2: (1 - K / Q + K * K) / a0)
        K = tan(.pi * 38.13547087602444 / fs); Q = 0.5003270373238773
        a0 = 1 + K / Q + K * K
        let pass = FXBiquad(b0: 1, b1: -2, b2: 1, a1: 2 * (K * K - 1) / a0, a2: (1 - K / Q + K * K) / a0)
        let step = max(1, Int(fs * 0.1))
        var quarters: [Double] = [], acc = 0.0, n = 0, peak = 0.0
        while let b = try reader.next() {
            try Task.checkCancellation()
            for c in b { var m: Float = 0; vDSP_maxmgv(c, 1, &m, vDSP_Length(c.count)); peak = max(peak, Double(m)) }
            let y = pass.process(shelf.process(b))
            var i = 0
            while i < y[0].count {
                let k = min(step - n, y[0].count - i)
                for c in y { var s: Float = 0; c.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + i, 1, &s, vDSP_Length(k)) }; acc += Double(s) }
                i += k; n += k
                if n == step { quarters.append(acc / Double(step)); acc = 0; n = 0 }
            }
        }
        guard peak > 0 else { return (-120, 0) }
        if quarters.count < 4 {
            let short: Double = quarters.isEmpty ? acc / Double(max(1, n)) : quarters.reduce(0, +) / Double(quarters.count)
            quarters = [Double](repeating: short, count: 4)
        }
        var blocks: [Double] = []
        for i in 0...(quarters.count - 4) { blocks.append(quarters[i..<(i + 4)].reduce(0, +) / 4) }
        func lufs(_ v: Double) -> Double { -0.691 + 10 * log10(max(v, 1e-14)) }
        func mean(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
        let loud = blocks.filter { lufs($0) > -70 }
        guard !loud.isEmpty else { return (-70, peak) }
        let gate = lufs(mean(loud)) - 10
        return (lufs(mean(loud.filter { lufs($0) > gate })), peak)
    }
    /// Correção para -16 LUFS com limitador em -1,5 dB (equivale ao loudnorm do desktop).
    static func correction(_ m: (lufs: Double, peak: Double), target: Double = -16, rate: Double) -> [AudioProcessor] {
        guard m.lufs > -70 else { return [] }
        return [FXGain(db: max(-30, min(30, target - m.lufs))), FXLimiter(rate: rate, ceilingDb: -1.5)]
    }
}

// MARK: Duração variável

/// Pula intervalos da fonte (corte de silêncios).
final class AudioSkipReader: AudioBlockReader {
    private let source: AudioBlockReader, cuts: [Range<Int>]
    private var pos = 0
    let totalFrames: Int
    init(_ source: AudioBlockReader, cuts: [Range<Int>]) { self.source = source; self.cuts = cuts; totalFrames = max(0, source.totalFrames - cuts.reduce(0) { $0 + $1.count }) }
    var sampleRate: Double { source.sampleRate }
    var channelCount: Int { source.channelCount }
    func next() throws -> [[Float]]? {
        while let b = try source.next() {
            let n = b[0].count, a = pos
            pos += n
            var keep: [Range<Int>] = [], s = a
            for c in cuts where c.upperBound > a && c.lowerBound < a + n {
                if c.lowerBound > s { keep.append(s..<c.lowerBound) }
                s = max(s, min(a + n, c.upperBound))
            }
            if s < a + n { keep.append(s..<(a + n)) }
            if keep.isEmpty { continue }
            if keep.count == 1, keep[0].count == n { return b }
            return b.map { ch in keep.flatMap { ch[($0.lowerBound - a)..<($0.upperBound - a)] } }
        }
        return nil
    }
}

/// Velocidade (0,25–4×) e tom (semitons) independentes, com o motor de áudio em modo offline.
final class AudioStretchReader: AudioBlockReader {
    private let source: AudioBlockReader
    private let engine = AVAudioEngine(), pitch = AVAudioUnitTimePitch()
    private var node: AVAudioSourceNode?
    private var pending: [[Float]], cursor = 0, ended = false, failure: Error?
    private var skip: Int, left: Int
    private let out: AVAudioPCMBuffer
    let totalFrames: Int

    init(_ source: AudioBlockReader, rate: Double, semitones: Double) throws {
        self.source = source
        pending = [[Float]](repeating: [], count: source.channelCount)
        let r = max(0.25, min(4, rate))
        guard let f = AVAudioFormat(standardFormatWithSampleRate: source.sampleRate, channels: AVAudioChannelCount(source.channelCount)),
              let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4096) else { throw AudioStudioError.format("PCM") }
        out = buf
        totalFrames = Int((Double(source.totalFrames) / r).rounded())
        left = totalFrames; skip = 0
        pitch.rate = Float(r); pitch.pitch = Float(semitones * 100); pitch.overlap = 16
        try engine.enableManualRenderingMode(.offline, format: f, maximumFrameCount: 4096)
        let node = AVAudioSourceNode(format: f) { [unowned self] _, _, count, list in
            let abl = UnsafeMutableAudioBufferListPointer(list)
            var done = 0
            while done < Int(count) {
                if self.cursor >= self.pending[0].count {
                    if self.ended { break }
                    do {
                        if let b = try self.source.next() { self.pending = b; self.cursor = 0 } else { self.ended = true; break }
                    } catch { self.failure = error; self.ended = true; break }
                }
                let k = min(Int(count) - done, self.pending[0].count - self.cursor)
                for c in 0..<abl.count {
                    guard let p = abl[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    self.pending[c].withUnsafeBufferPointer { (p + done).update(from: $0.baseAddress! + self.cursor, count: k) }
                }
                self.cursor += k; done += k
            }
            if done < Int(count) { for c in 0..<abl.count { if let p = abl[c].mData?.assumingMemoryBound(to: Float.self) { (p + done).update(repeating: 0, count: Int(count) - done) } } }
            return noErr
        }
        self.node = node
        engine.attach(node); engine.attach(pitch)
        engine.connect(node, to: pitch, format: f)
        engine.connect(pitch, to: engine.mainMixerNode, format: f)
        engine.prepare()
        try engine.start()
        skip = Int((pitch.latency * source.sampleRate / r).rounded())
    }
    deinit { engine.stop() }
    var sampleRate: Double { source.sampleRate }
    var channelCount: Int { source.channelCount }
    func next() throws -> [[Float]]? {
        while left > 0 {
            let status = try engine.renderOffline(4096, to: out)
            if let failure { throw failure }
            guard status == .success else { throw AudioStudioError.message(L("Não foi possível processar o áudio.")) }
            var b = out.blocks
            if skip > 0 { let k = min(skip, b[0].count); for c in b.indices { b[c].removeFirst(k) }; skip -= k }
            if b[0].isEmpty { continue }
            if b[0].count > left { for c in b.indices { b[c].removeLast(b[c].count - left) } }
            left -= b[0].count
            return b
        }
        return nil
    }
}

final class AudioReverseReader: AudioBlockReader {
    private let file: AudioRawFile
    private var end: Int
    private let start: Int
    let totalFrames: Int
    init(_ file: AudioRawFile) { self.file = file; start = 0; end = file.frames; totalFrames = end }
    var sampleRate: Double { file.sampleRate }
    var channelCount: Int { file.channelCount }
    func next() -> [[Float]]? {
        guard end > start else { return nil }
        let n = min(16384, end - start)
        end -= n
        return file.read(at: end, count: n).map { $0.reversed() }
    }
}
