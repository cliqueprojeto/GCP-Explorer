import Accelerate
import Foundation

enum KaraokeMode: String, Codable, CaseIterable { case smart, max }

struct KaraokeParams: Codable, Equatable {
    var on = false
    var strength: Float = 0.95
    var guide: Float = 0
    var preserve: Float = 0.5
    var mode: KaraokeMode = .smart
}

/// Port de karaoke-dsp.js. STFT (Hann, 75% de sobreposição): atenua só o que está no centro do
/// panorama, protege percussão (medianas) e notas sustentadas, e nunca toca abaixo de ~120 Hz.
/// Serve para o tempo real (N 2048) e para a separação de alta precisão (N 4096).
final class KaraokeDSP {
    let n: Int, hop: Int, half: Int, latency: Int
    /// Atraso entrada→saída em amostras.
    var delay: Int { n }
    var params = KaraokeParams(on: true)

    private let fft: MusicFFT
    private let win: MusicFloats
    private let inL, inR, outL, outR, accL, accR, frameBuf: MusicFloats
    private let lRe, lIm, rRe, rIm: MusicFloats
    private let mag, ema, prevMask, mask, bandW: MusicFloats
    private let hist: MusicFloats
    private let colT = MusicFloats(32), colF = MusicFloats(32), tmp = MusicFloats(32)
    private let T = 9
    private var histPos = 0, histFill = 0, rover: Int

    init(sampleRate: Double, n: Int = 2048) {
        self.n = n; hop = n / 4; half = n / 2; latency = n - n / 4
        rover = latency
        fft = MusicFFT(n)
        let m = half + 1
        win = .init(n); inL = .init(n); inR = .init(n); outL = .init(n); outR = .init(n)
        accL = .init(2 * n); accR = .init(2 * n); frameBuf = .init(n)
        lRe = .init(m); lIm = .init(m); rRe = .init(m); rIm = .init(m)
        mag = .init(m); ema = .init(m); prevMask = .init(m); mask = .init(m); bandW = .init(m)
        hist = .init(m * T)
        for i in 0..<n { win.p[i] = Float(0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(n)))) }
        let binHz = sampleRate / Double(n)
        for k in 0...half {
            let f = Double(k) * binHz
            let w: Double
            if f < 120 { w = 0 } else if f < 220 { w = (f - 120) / 100 } else if f < 9000 { w = 1 }
            else if f < 15000 { w = 1 - 0.75 * ((f - 9000) / 6000) } else { w = 0.25 }
            bandW.p[k] = Float(w)
        }
    }

    func reset() {
        for b in [inL, inR, outL, outR, accL, accR, ema, prevMask, hist] { b.clear() }
        histPos = 0; histFill = 0; rover = latency
    }

    /// Aceita processamento no lugar (saída = entrada).
    func process(_ iL: UnsafePointer<Float>, _ iR: UnsafePointer<Float>, _ oL: UnsafeMutablePointer<Float>, _ oR: UnsafeMutablePointer<Float>, count: Int) {
        var done = 0
        while done < count {
            let m = min(count - done, n - rover)
            let bytes = m * MemoryLayout<Float>.size
            memcpy(inL.p + rover, iL + done, bytes)
            memcpy(inR.p + rover, iR + done, bytes)
            memcpy(oL + done, outL.p + (rover - latency), bytes)
            memcpy(oR + done, outR.p + (rover - latency), bytes)
            rover += m; done += m
            if rover >= n {
                rover = latency
                frame()
                memmove(inL.p, inL.p + hop, latency * MemoryLayout<Float>.size)
                memmove(inR.p, inR.p + hop, latency * MemoryLayout<Float>.size)
            }
        }
    }

    private func frame() {
        let len = vDSP_Length(n)
        vDSP_vmul(inL.p, 1, win.p, 1, frameBuf.p, 1, len); fft.forward(frameBuf.p, re: lRe.p, im: lIm.p)
        vDSP_vmul(inR.p, 1, win.p, 1, frameBuf.p, 1, len); fft.forward(frameBuf.p, re: rRe.p, im: rIm.p)
        if params.on && params.strength > 0 { applyKaraoke() }
        var norm: Float = 1 / 1.5
        for (re, im, acc, out) in [(lRe, lIm, accL, outL), (rRe, rIm, accR, outR)] as [(MusicFloats, MusicFloats, MusicFloats, MusicFloats)] {
            fft.inverse(re: re.p, im: im.p, out: frameBuf.p)
            vDSP_vmul(frameBuf.p, 1, win.p, 1, frameBuf.p, 1, len)
            vDSP_vsma(frameBuf.p, 1, &norm, acc.p, 1, acc.p, 1, len)
            memcpy(out.p, acc.p, hop * MemoryLayout<Float>.size)
            memmove(acc.p, acc.p + hop, n * MemoryLayout<Float>.size)
            (acc.p + n).update(repeating: 0, count: n)
        }
    }

    @inline(__always)
    private func median(_ a: UnsafePointer<Float>, _ n: Int) -> Float {
        let t = tmp.p
        for i in 0..<n {
            let v = a[i]
            var j = i - 1
            while j >= 0 && t[j] > v { t[j + 1] = t[j]; j -= 1 }
            t[j + 1] = v
        }
        return n & 1 == 1 ? t[n >> 1] : 0.5 * (t[(n >> 1) - 1] + t[n >> 1])
    }

    private func applyKaraoke() {
        let lr = lRe.p, li = lIm.p, rr = rRe.p, ri = rIm.p, mag = self.mag.p, mask = self.mask.p, prev = prevMask.p, band = bandW.p, ema = self.ema.p
        let m1 = half + 1
        let amount = max(0, min(1, params.strength)) * (1 - max(0, min(1, params.guide)))
        let preserve = max(0, min(1, params.preserve))
        let isMax = params.mode == .max
        let narrow: Float = 1.5 + 3 * preserve
        let statW: Float = isMax ? 0 : 0.25 * preserve
        let percW: Float = isMax ? 0 : 0.35 + 0.4 * preserve
        let tsm: Float = isMax ? 0.1 : 0.2
        for k in 0...half {
            mag[k] = 0.5 * ((lr[k] * lr[k] + li[k] * li[k]).squareRoot() + (rr[k] * rr[k] + ri[k] * ri[k]).squareRoot())
        }
        // Histórico "dilatado" (±2 faixas): vibrato e glissando continuam harmônicos.
        let dil = hist.p + histPos * m1
        for k in 0...half {
            var m = mag[k]
            if k > 0 { m = max(m, mag[k - 1]) }
            if k > 1 { m = max(m, mag[k - 2]) }
            if k < half { m = max(m, mag[k + 1]) }
            if k < half - 1 { m = max(m, mag[k + 2]) }
            dil[k] = m
        }
        histPos = (histPos + 1) % T
        if histFill < T { histFill += 1 }
        let nT = histFill, R = 8, ct = colT.p
        for k in 0...half {
            let w = band[k]
            if w <= 0 { mask[k] = 0; continue }
            let pl = lr[k] * lr[k] + li[k] * li[k], pr = rr[k] * rr[k] + ri[k] * ri[k]
            if pl + pr < 1e-14 { mask[k] = 0; continue }
            let cross = lr[k] * rr[k] + li[k] * ri[k], crossIm = li[k] * rr[k] - lr[k] * ri[k]
            let absCross = (cross * cross + crossIm * crossIm).squareRoot()
            let sim = 2 * absCross / (pl + pr + 1e-20)
            let coh = absCross > 0 ? max(0, cross / absCross) : 0
            // O lado mais fraco limita o que pode estar no centro.
            let sr = lr[k] + rr[k], si = li[k] + ri[k]
            let mm = 0.5 * (sr * sr + si * si).squareRoot() + 1e-20
            var center = min(1, min(pl.squareRoot(), pr.squareRoot()) / mm)
            if isMax { center *= coh } else { center = max(center * coh * coh, powf(sim * coh, narrow)) }
            if percW > 0 || statW > 0 {
                for t in 0..<nT { ct[t] = hist.p[t * m1 + k] }
                let H = median(ct, nT)
                let k0 = max(0, k - R), k1 = min(half, k + R)
                let P = median(mag + k0, k1 - k0 + 1)
                var perc = P * P / (P * P + H * H + 1e-20)
                perc *= perc
                let e = ema[k] * 0.985 + mag[k] * 0.015
                ema[k] = e
                let stat = 1 - min(1, abs(mag[k] - e) / (mag[k] + e + 1e-12))
                center *= (1 - percW * perc) * (1 - statW * stat * stat)
            }
            mask[k] = center * w
        }
        var last = mask[0]
        for k in 1..<half {
            let cur = mask[k]
            mask[k] = 0.25 * last + 0.5 * cur + 0.25 * mask[k + 1]
            last = cur
        }
        for k in 0...half {
            let m = (1 - tsm) * mask[k] + tsm * prev[k]
            prev[k] = mask[k]
            let g = min(0.995, amount * (isMax ? powf(max(0, m), 0.3) : max(0, m).squareRoot()))
            if g <= 0 { continue }
            let cr = 0.5 * (lr[k] + rr[k]) * g, ci = 0.5 * (li[k] + ri[k]) * g
            lr[k] -= cr; li[k] -= ci
            rr[k] -= cr; ri[k] -= ci
        }
    }
}
