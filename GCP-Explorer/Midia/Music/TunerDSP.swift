import Accelerate
import Foundation

enum TunerDSP {
    struct Tuning { let id: String, name: String, strings: [String] }
    struct Instrument { let id: String, name: String, tunings: [Tuning] }
    static let instruments: [Instrument] = [
        Instrument(id: "guitar", name: "Violão / guitarra", tunings: [
            Tuning(id: "standard", name: "Padrão", strings: ["E2", "A2", "D3", "G3", "B3", "E4"]),
            Tuning(id: "dropD", name: "Drop D", strings: ["D2", "A2", "D3", "G3", "B3", "E4"]),
            Tuning(id: "halfDown", name: "Meio tom abaixo", strings: ["Eb2", "Ab2", "Db3", "Gb3", "Bb3", "Eb4"]),
            Tuning(id: "fullDown", name: "Um tom abaixo", strings: ["D2", "G2", "C3", "F3", "A3", "D4"]),
            Tuning(id: "dadgad", name: "DADGAD", strings: ["D2", "A2", "D3", "G3", "A3", "D4"]),
            Tuning(id: "openG", name: "Aberta em Sol", strings: ["D2", "G2", "D3", "G3", "B3", "D4"]),
            Tuning(id: "openE", name: "Aberta em Mi", strings: ["E2", "B2", "E3", "G#3", "B3", "E4"])]),
        Instrument(id: "bass", name: "Contrabaixo", tunings: [
            Tuning(id: "standard", name: "Padrão", strings: ["E1", "A1", "D2", "G2"]),
            Tuning(id: "five", name: "5 cordas", strings: ["B0", "E1", "A1", "D2", "G2"]),
            Tuning(id: "dropD", name: "Drop D", strings: ["D1", "A1", "D2", "G2"])]),
        Instrument(id: "ukulele", name: "Ukulele", tunings: [
            Tuning(id: "standard", name: "Padrão", strings: ["G4", "C4", "E4", "A4"]), Tuning(id: "low", name: "Sol grave", strings: ["G3", "C4", "E4", "A4"])]),
        Instrument(id: "cavaquinho", name: "Cavaquinho", tunings: [
            Tuning(id: "standard", name: "Padrão", strings: ["D4", "G4", "B4", "D5"]), Tuning(id: "dgbe", name: "Ré Sol Si Mi", strings: ["D4", "G4", "B4", "E5"])]),
        Instrument(id: "violin", name: "Violino", tunings: [Tuning(id: "standard", name: "Padrão", strings: ["G3", "D4", "A4", "E5"])]),
    ]
    enum Tone: String, CaseIterable, Codable { case acoustic, electric, fork
        var name: String { switch self { case .acoustic: "Violão"; case .electric: "Guitarra"; case .fork: "Diapasão" } }
    }

    static func midi(_ n: String) -> Int {
        guard let o = n.last?.wholeNumberValue, let p = ChordTheory.pitchClass(String(n.dropLast())) else { return 69 }
        return p + (o + 1) * 12
    }
    static func frequency(_ midi: Int, a4: Double = 440) -> Double { a4 * pow(2, Double(midi - 69) / 12) }
    static func noteName(_ midi: Int) -> String { ChordTheory.sharp[((midi % 12) + 12) % 12] }
    static func cents(_ f: Double, _ target: Double) -> Double { 1200 * log2(f / target) }

    /// Autocorrelação normalizada (McLeod). freq 0 = nada confiável.
    static func detect(_ input: [Float], rate: Double) -> (freq: Double, clarity: Float, rms: Float) {
        let n = input.count
        guard n > 512 else { return (0, 0, 0) }
        let x = vDSP.add(-vDSP.mean(input), input)
        let rms = vDSP.rootMeanSquare(x)
        guard rms >= 0.003 else { return (0, 0, rms) }
        let lo = Int(rate / 1400), hi = min(Int(rate / 28), n / 2)
        guard hi > lo + 2 else { return (0, 0, rms) }
        // Energia acumulada: evita somar os quadrados em cada atraso.
        var sq = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { sq[i + 1] = sq[i] + Double(x[i] * x[i]) }
        var d = [Float](repeating: 0, count: hi + 2)
        x.withUnsafeBufferPointer { p in
            for lag in lo...(hi + 1) {
                var acf: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &acf, vDSP_Length(n - lag))
                let m = sq[n - lag] + sq[n] - sq[lag]
                d[lag] = m > 0 ? Float(2 * Double(acf) / m) : 0
            }
        }
        var peaks: [Int] = [], lag = lo
        while lag <= hi, d[lag] > 0 { lag += 1 }
        while lag <= hi {
            if d[lag] > 0 {
                var best = lag
                while lag <= hi, d[lag] > 0 { if d[lag] > d[best] { best = lag }; lag += 1 }
                peaks.append(best)
            } else { lag += 1 }
        }
        guard let top = peaks.map({ d[$0] }).max(), let p = peaks.first(where: { d[$0] >= top * 0.9 }), p > lo else { return (0, 0, rms) }
        let a = d[p - 1], b = d[p], c = d[p + 1], den = a - 2 * b + c
        let shift = den != 0 ? Double(0.5 * (a - c) / den) : 0
        return (rate / (Double(p) + shift), b, rms)
    }

    /// Corda dedilhada (Karplus-Strong com atraso fracionário) ou diapasão.
    static func tone(_ kind: Tone, _ freq: Double, rate sr: Double) -> [Float] {
        let len = Int(sr * (kind == .fork ? 4 : kind == .electric ? 3.5 : 3))
        var y = [Double](repeating: 0, count: len)
        if kind == .fork {
            for i in 0..<len {
                let t = Double(i) / sr, env = min(1, t / 0.004) * exp(-t * 0.9)
                y[i] = 0.55 * env * sin(2 * .pi * freq * t) + exp(-t * 28) * 0.12 * sin(2 * .pi * freq * 6.27 * t) * min(1, t / 0.004)
            }
        } else {
            let D = sr / freq - 0.5, P = max(2, Int(D.rounded(.up)) + 2)
            let decay = kind == .electric ? 0.9985 : 0.9965 - min(0.004, freq / 400_000), smooth = kind == .electric ? 0.25 : 0.6
            var s: UInt32 = 0x1234567, prev = 0.0
            for i in 0..<P {
                s ^= s << 13; s ^= s >> 17; s ^= s << 5
                prev = prev * smooth + (Double(s) / 4294967296 * 2 - 1) * (1 - smooth)
                y[i] = prev * 0.8
            }
            func at(_ x: Double) -> Double { let i = Int(x.rounded(.down)); return i < 0 ? 0 : (1 - (x - Double(i))) * y[i] + (x - Double(i)) * y[i + 1] }
            for n in P..<len { y[n] = decay * 0.5 * (at(Double(n) - D) + at(Double(n) - D - 1)) }
            var px = 0.0, py = 0.0
            for n in 0..<len { let v = y[n] - px + 0.995 * py; px = y[n]; py = v; y[n] = v }
            if kind == .electric { for n in 0..<len { y[n] = tanh(y[n] * 2.2) * 0.6 } }
            else { var lp = 0.0; let k = min(0.9, 0.25 + 2600 / sr); for n in 0..<len { lp += (y[n] - lp) * k; y[n] = y[n] * 0.35 + lp * 0.65 } }
        }
        let peak = y.reduce(0) { max($0, abs($1)) }, g = peak > 0 ? 0.7 / peak : 1
        return y.enumerated().map { Float($1 * g * min(1, Double(len - $0) / (sr * 0.2))) }
    }
}
