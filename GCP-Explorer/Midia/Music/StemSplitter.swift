import Accelerate
import Foundation

/// Divide um estéreo em partes por máscaras de espectro (separação harmônico-percussiva por medianas),
/// em fluxo e alinhado na amostra: a soma das partes é o original.
final class SpectralSplitter {
    /// Recebe os pesos (0…1) de cada parte na faixa `k`, dados harmônico `h` e percussivo `p`.
    typealias Rule = (_ k: Int, _ h: Float, _ p: Float, _ w: UnsafeMutablePointer<Float>) -> Void
    private let n: Int, hop: Int, half: Int, T: Int, R: Int, outs: Int, rule: Rule
    private let fft: MusicFFT, win: MusicFloats, buf: MusicFloats, inL: MusicFloats, inR: MusicFloats
    private let spec: [MusicFloats], mags: MusicFloats, acc: [MusicFloats], weights: MusicFloats, re: MusicFloats, im: MusicFloats
    private let sortBuf = MusicFloats(64)

    init(n: Int, time: Int, bins: Int, parts: Int, rule: @escaping Rule) {
        self.n = n; hop = n / 4; half = n / 2; T = time | 1; R = bins / 2; outs = parts; self.rule = rule
        fft = MusicFFT(n); win = .init(n); buf = .init(n); inL = .init(n); inR = .init(n)
        let m = half + 1, frames = time | 1
        spec = (0..<4).map { _ in MusicFloats(m * frames) }; mags = .init(m * frames)
        acc = (0..<(parts * 2)).map { _ in MusicFloats(2 * n) }
        weights = .init(m * parts); re = .init(m); im = .init(m)
        for i in 0..<n { win.p[i] = Float(0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(n)))) }
    }

    @inline(__always)
    private func median(_ count: Int, _ at: (Int) -> Float) -> Float {
        let t = sortBuf.p
        for i in 0..<count {
            let v = at(i)
            var j = i - 1
            while j >= 0 && t[j] > v { t[j + 1] = t[j]; j -= 1 }
            t[j + 1] = v
        }
        return t[count >> 1]
    }

    /// `write` recebe as partes em ordem: esquerda e direita da parte 0, da parte 1…
    func run(length: Int64, read: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) throws -> Int,
             write: ([UnsafePointer<Float>], Int) throws -> Void, progress: (Double) -> Void) throws {
        let m = half + 1, sz = MemoryLayout<Float>.size, lead = n - hop, back = T / 2
        var skip = lead, written: Int64 = 0, got: Int64 = 0, ended = false, frame = 0
        while !ended || written < got {
            try Task.checkCancellation()
            memmove(inL.p, inL.p + hop, lead * sz); memmove(inR.p, inR.p + hop, lead * sz)
            var fill = 0
            while !ended, fill < hop { let k = try read(inL.p + lead + fill, inR.p + lead + fill, hop - fill); if k == 0 { ended = true } else { fill += k; got += Int64(k) } }
            if fill < hop { (inL.p + lead + fill).update(repeating: 0, count: hop - fill); (inR.p + lead + fill).update(repeating: 0, count: hop - fill) }
            let slot = (frame % T) * m
            vDSP_vmul(inL.p, 1, win.p, 1, buf.p, 1, vDSP_Length(n)); fft.forward(buf.p, re: spec[0].p + slot, im: spec[1].p + slot)
            vDSP_vmul(inR.p, 1, win.p, 1, buf.p, 1, vDSP_Length(n)); fft.forward(buf.p, re: spec[2].p + slot, im: spec[3].p + slot)
            for k in slot..<(slot + m) {
                mags.p[k] = 0.5 * ((spec[0].p[k] * spec[0].p[k] + spec[1].p[k] * spec[1].p[k]).squareRoot() + (spec[2].p[k] * spec[2].p[k] + spec[3].p[k] * spec[3].p[k]).squareRoot())
            }
            frame += 1
            guard frame > back else { continue }
            let c = ((frame - 1 - back) % T) * m
            for k in 0..<m {
                let h = median(T) { self.mags.p[$0 * m + k] }
                let a = max(0, k - R), b = min(half, k + R)
                let p = median(b - a + 1) { self.mags.p[c + a + $0] }
                rule(k, h, p, weights.p + k * outs)
            }
            var norm: Float = 1 / 1.5
            for o in 0..<outs {
                for side in 0..<2 {
                    let sr = spec[side * 2].p + c, si = spec[side * 2 + 1].p + c
                    for k in 0..<m { let w = weights.p[k * outs + o]; re.p[k] = sr[k] * w; im.p[k] = si[k] * w }
                    fft.inverse(re: re.p, im: im.p, out: buf.p)
                    vDSP_vmul(buf.p, 1, win.p, 1, buf.p, 1, vDSP_Length(n))
                    let x = acc[o * 2 + side].p
                    vDSP_vsma(buf.p, 1, &norm, x, 1, x, 1, vDSP_Length(n))
                }
            }
            let s = min(skip, hop), count = Int(min(Int64(hop - s), got - written))
            skip -= s
            if count > 0 { try write(acc.map { UnsafePointer($0.p + s) }, count); written += Int64(count) }
            for x in acc { memmove(x.p, x.p + hop, n * sz); (x.p + n).update(repeating: 0, count: hop) }
            if frame % 32 == 0 { progress(min(1, Double(written) / Double(max(1, length)))) }
        }
        progress(1)
    }
}

enum StemPart: String, CaseIterable, Codable, Identifiable {
    case vocals = "voz", drums = "bateria", bass = "baixo", other = "outros"
    var id: String { rawValue }
    var title: String { switch self { case .vocals: "Voz"; case .drums: "Bateria"; case .bass: "Baixo"; case .other: "Outros instrumentos" } }
}

enum StemSplitter {
    private static func smooth(_ x: Float) -> Float { let t = max(0, min(1, x)); return t * t * (3 - 2 * t) }
    private static func size(_ base: Int, _ rate: Double) -> Int { rate > 50_000 ? base * 2 : rate < 24_000 ? base / 2 : base }

    static func split(_ url: URL, to out: [URL], n: Int, time: Int, bins: Int, progress: (Double) -> Void, rule: @escaping SpectralSplitter.Rule) throws {
        let src = try AudioFileSource(url: url)
        let files = try out.map { try MusicFileWriter($0, rate: src.sampleRate, format: .float) }
        let s = SpectralSplitter(n: n, time: time, bins: bins, parts: out.count, rule: rule)
        // o arquivo de trabalho grava até 8192 quadros por vez
        try s.run(length: src.length, read: { try src.read($0, $1, count: min($2, 8192)) }, write: { p, count in
            for (i, f) in files.enumerated() { var d = 0; while d < count { let k = min(8192, count - d); try f.write(p[i * 2] + d, p[i * 2 + 1] + d, k); d += k } }
        }, progress: progress)
        files.forEach { $0.close() }
    }

    /// Bateria, baixo e outros a partir do instrumental.
    static func instruments(_ inst: URL, rate: Double, into dir: URL, progress: (Double) -> Void) throws -> [StemPart: URL] {
        let n = size(4096, rate), hz = Float(rate) / Float(n)
        let parts: [StemPart] = [.drums, .bass, .other], out = parts.map { dir.appendingPathComponent($0.rawValue + ".caf") }
        try split(inst, to: out, n: n, time: 17, bins: 31, progress: progress) { k, h, p, w in
            let f = Float(k) * hz, h2 = h * h, p2 = p * p
            let d = p2 / (h2 + p2 + 1e-20), low = 1 - smooth((f - 180) / 140)
            w[0] = d; w[1] = (1 - d) * low; w[2] = (1 - d) * (1 - low)
        }
        return Dictionary(uniqueKeysWithValues: zip(parts, out))
    }

    /// Gravação mono: a voz não está "no centro", mas treme. Numa janela longa ela parece percussiva;
    /// numa janela curta, harmônica. As duas passagens juntas isolam a voz.
    static func monoVoice(_ url: URL, rate: Double, vocals: URL, work: URL, progress: (Double) -> Void) throws {
        let steady = work.appendingPathComponent("fixo.caf"), moving = work.appendingPathComponent("movel.caf"), hits = work.appendingPathComponent("batidas.caf")
        defer { for f in [steady, moving, hits] { try? FileManager.default.removeItem(at: f) } }
        try split(url, to: [steady, moving], n: size(16384, rate), time: 11, bins: 31, progress: { progress($0 * 0.5) }) { _, h, p, w in
            let m = p * p / (h * h + p * p + 1e-20); w[0] = 1 - m; w[1] = m
        }
        let n = size(2048, rate), hz = Float(rate) / Float(n)
        try split(moving, to: [vocals, hits], n: n, time: 17, bins: 17, progress: { progress(0.5 + $0 * 0.5) }) { k, h, p, w in
            let f = Float(k) * hz, band = smooth((f - 100) / 80) * (1 - 0.7 * smooth((f - 9000) / 5000))
            let m = h * h / (h * h + p * p + 1e-20) * band; w[0] = m; w[1] = 1 - m
        }
    }
}
