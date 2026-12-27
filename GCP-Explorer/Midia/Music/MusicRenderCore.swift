import Accelerate
import Foundation
import os

enum MusicEQ {
    static let bands: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let presets: [(id: String, name: String, gains: [Double])] = [
        ("flat", "Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("bass", "Graves+", [6, 5, 4, 2, 0, 0, 0, 0, 1, 2]),
        ("vocal", "Vocal", [-2, -2, -1, 0, 2, 4, 4, 3, 1, 0]),
        ("rock", "Rock", [4, 3, 2, 0, -1, -1, 1, 3, 4, 4]),
        ("pop", "Pop", [-1, 1, 2, 3, 2, 0, -1, 0, 1, 2]),
        ("electronic", "Eletrônica", [5, 4, 2, 0, -1, 1, 0, 2, 4, 5]),
        ("acoustic", "Acústico", [2, 2, 1, 1, 2, 2, 3, 3, 2, 1]),
        ("jazz", "Jazz", [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        ("classical", "Clássica", [3, 2, 1, 0, 0, 0, -1, 0, 2, 3]),
        ("loudness", "Volume baixo", [5, 3, 0, 0, -1, 0, 0, 0, 3, 4]),
    ]
}

/// Equalizador de 10 bandas (shelf nas pontas, sino Q 1 no meio), com as fórmulas do Web Audio.
/// Os ganhos deslizam até o alvo para não estalar.
final class MusicEQProcessor {
    private let sr: Double, count = MusicEQ.bands.count
    private let target: UnsafeMutablePointer<Double>, gain: UnsafeMutablePointer<Double>
    private let c: UnsafeMutablePointer<Double>, z: UnsafeMutablePointer<Double>
    private(set) var idle = true
    init(sampleRate: Double) {
        sr = sampleRate
        target = .allocate(capacity: 10); target.initialize(repeating: 0, count: 10)
        gain = .allocate(capacity: 10); gain.initialize(repeating: 0, count: 10)
        c = .allocate(capacity: 50); c.initialize(repeating: 0, count: 50)
        z = .allocate(capacity: 40); z.initialize(repeating: 0, count: 40)
    }
    deinit { target.deallocate(); gain.deallocate(); c.deallocate(); z.deallocate() }

    func setTarget(_ i: Int, _ db: Double) { target[i] = db }

    private func design(_ i: Int) {
        let f = min(MusicEQ.bands[i], sr / 2 - 100), A = pow(10, gain[i] / 40), w = 2 * Double.pi * f / sr, cw = cos(w), sw = sin(w)
        let b0, b1, b2, a0, a1, a2: Double
        if i == 0 || i == count - 1 {
            let alpha = sw / 2 * 2.squareRoot(), k = 2 * A.squareRoot() * alpha, s: Double = i == 0 ? 1 : -1
            b0 = A * ((A + 1) - s * (A - 1) * cw + k)
            b1 = s * 2 * A * ((A - 1) - s * (A + 1) * cw)
            b2 = A * ((A + 1) - s * (A - 1) * cw - k)
            a0 = (A + 1) + s * (A - 1) * cw + k
            a1 = -s * 2 * ((A - 1) + s * (A + 1) * cw)
            a2 = (A + 1) + s * (A - 1) * cw - k
        } else {
            let alpha = sw / 2
            b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A
        }
        let p = c + i * 5
        p[0] = b0 / a0; p[1] = b1 / a0; p[2] = b2 / a0; p[3] = a1 / a0; p[4] = a2 / a0
    }

    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count n: Int) {
        var done = 0
        while done < n {
            let m = min(128, n - done)
            var silent = true
            for i in 0..<count {
                if gain[i] != target[i] {
                    let d = target[i] - gain[i]
                    gain[i] = abs(d) < 0.01 ? target[i] : gain[i] + d * 0.15
                    design(i)
                }
                if gain[i] != 0 { silent = false }
            }
            if silent { if !idle { z.update(repeating: 0, count: 40); idle = true } }
            else {
                idle = false
                for i in 0..<count where gain[i] != 0 {
                    band(i, l + done, 0, m); band(i, r + done, 1, m)
                }
            }
            done += m
        }
    }
    @inline(__always)
    private func band(_ i: Int, _ x: UnsafeMutablePointer<Float>, _ ch: Int, _ n: Int) {
        let p = c + i * 5, s = z + (i * 4 + ch * 2)
        let b0 = p[0], b1 = p[1], b2 = p[2], a1 = p[3], a2 = p[4]
        var z1 = s[0], z2 = s[1]
        for k in 0..<n {
            let v = Double(x[k]), y = b0 * v + z1
            z1 = b1 * v - a1 * y + z2
            z2 = b2 * v - a2 * y
            x[k] = Float(y)
        }
        s[0] = z1; s[1] = z2
    }
}

struct MusicDSPSettings: Equatable {
    var volume: Float = 1
    var eqOn = false
    var eq = [Double](repeating: 0, count: 10)
    var karaoke = KaraokeParams()
    /// Sinal intocado: sem EQ, sem karaokê, volume 100%.
    var hifi = false
}

/// Cadeia do render: fluxo → karaokê → equalizador → volume → analisador.
final class MusicRenderCore {
    let rate: Double
    let stream: MusicStream
    private let eq: MusicEQProcessor
    private let karaoke: KaraokeDSP
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    // Escritos sob `lock`, copiados no início de cada render.
    private var volume: Float = 1, hifi = false, eqOn = false, kar = KaraokeParams()
    private let eqGains: UnsafeMutablePointer<Double>
    private var fadeOut = false

    private var level: Float = 0, ramp: Float = 0, epoch = -1, karaokeWasOn = false
    private let specSize = 4096
    private let specRing: MusicFloats
    private var specAt = 0

    init(rate: Double) {
        self.rate = rate
        stream = MusicStream(rate: rate)
        eq = MusicEQProcessor(sampleRate: rate)
        karaoke = KaraokeDSP(sampleRate: rate, n: rate > 100_000 ? 8192 : rate > 50_000 ? 4096 : 2048)
        eqGains = .allocate(capacity: 10); eqGains.initialize(repeating: 0, count: 10)
        lock = .allocate(capacity: 1); lock.initialize(to: os_unfair_lock())
        specRing = .init(specSize)
    }
    deinit { lock.deallocate(); eqGains.deallocate() }

    func apply(_ s: MusicDSPSettings) {
        os_unfair_lock_lock(lock)
        volume = s.hifi ? 1 : max(0, min(1, s.volume)); hifi = s.hifi
        eqOn = s.eqOn && !s.hifi; kar = s.karaoke; if s.hifi { kar.on = false }
        for i in 0..<10 { eqGains[i] = i < s.eq.count ? s.eq[i] : 0 }
        os_unfair_lock_unlock(lock)
    }
    /// Baixa o som em ~10 ms antes de pausar.
    func setFadeOut(_ on: Bool) { os_unfair_lock_lock(lock); fadeOut = on; os_unfair_lock_unlock(lock) }

    @discardableResult
    func render(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count n: Int) -> Int {
        os_unfair_lock_lock(lock)
        let vol = volume, on = eqOn, k = kar, quiet = fadeOut
        for i in 0..<10 { eq.setTarget(i, on ? eqGains[i] : 0) }
        os_unfair_lock_unlock(lock)

        let (got, e) = stream.take(l, r, count: n)
        if e != epoch { epoch = e; ramp = 0; level = vol; karaoke.reset() }
        if k.on {
            if !karaokeWasOn { karaoke.reset() }
            karaoke.params = k
            karaoke.process(l, r, l, r, count: n)
        }
        karaokeWasOn = k.on
        eq.process(l, r, count: n)

        let aim: Float = quiet ? 0 : 1, step = Float(1 / (rate * 0.005))
        if ramp != aim || level != vol {
            let vs = Float(1 / (rate * 0.03))
            for i in 0..<n {
                if ramp < aim { ramp = min(aim, ramp + step) } else if ramp > aim { ramp = max(aim, ramp - step) }
                if level < vol { level = min(vol, level + vs) } else if level > vol { level = max(vol, level - vs) }
                let g = ramp * level
                l[i] *= g; r[i] *= g
            }
        } else if vol != 1 || ramp != 1 {
            var g = vol * ramp
            vDSP_vsmul(l, 1, &g, l, 1, vDSP_Length(n)); vDSP_vsmul(r, 1, &g, r, 1, vDSP_Length(n))
        }
        for i in 0..<n {
            specRing.p[specAt] = 0.5 * (l[i] + r[i])
            specAt = (specAt + 1) & (specSize - 1)
        }
        return got
    }

    /// Sem eco pendente do karaokê: o sistema pode tratar o bloco como silêncio.
    var idleTail: Bool { !karaokeWasOn }
    /// Atraso do karaokê, em segundos.
    var latency: Double { karaokeWasOn ? Double(karaoke.delay) / rate : 0 }

    // MARK: Espectro (interface)

    private let fft = MusicFFT(2048), sx = MusicFloats(2048), sre = MusicFloats(1025), sim = MusicFloats(1025), smooth = MusicFloats(1025)
    /// Barras 0…1 em escala logarítmica, como o AnalyserNode (Blackman, suavização 0,78, −100…−30 dB).
    func spectrum(bars: Int) -> [Float] {
        let start = specAt
        for i in 0..<2048 {
            let a = 2 * Float.pi * Float(i) / 2048
            sx.p[i] = specRing.p[(start &- 2048 &+ i) & (specSize - 1)] * (0.42 - 0.5 * cosf(a) + 0.08 * cosf(2 * a))
        }
        fft.forward(sx.p, re: sre.p, im: sim.p)
        for k in 0..<1024 {
            let m = (sre.p[k] * sre.p[k] + sim.p[k] * sim.p[k]).squareRoot() / 2048
            smooth.p[k] = 0.78 * smooth.p[k] + 0.22 * m
        }
        return (0..<bars).map { i in
            let a = Int(powf(1024, Float(i) / Float(bars))), b = max(a + 1, Int(powf(1024, Float(i + 1) / Float(bars))))
            var v: Float = 0
            for k in a..<min(b, 1024) { v = max(v, smooth.p[k]) }
            return max(0, min(1, (20 * log10f(max(v, 1e-10)) + 100) / 70))
        }
    }
}
