import AVFoundation
import Foundation

/// Banco de sons sintetizados no aparelho: 24 efeitos e 16 trilhas, livres para qualquer uso.
enum FilmSoundBank {
    static let rate = 44100.0

    /// Arquivo (em cache) de um som "sfx:pop" ou "bed:news:32".
    static func url(for id: String) async throws -> URL {
        let dir = URL.cachesDirectory.appendingPathComponent("FilmSounds", isDirectory: true)
        let url = dir.appendingPathComponent(id.replacingOccurrences(of: ":", with: "-") + ".wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let work = Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let part = dir.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: part) }
            try write(try render(id), to: part)
            if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.moveItem(at: part, to: url) }
        }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        return url
    }

    static func duration(_ id: String) -> Double {
        let p = id.split(separator: ":").map(String.init)
        guard p.count > 1 else { return 1 }
        if p[0] == "sfx" { return lengths[p[1]] ?? 1 }
        let bar = 240 / (styles[p[1]] ?? styles["pop"]!).bpm
        return max(bar * 2, ((Double(p.count > 2 ? p[2] : "") ?? 24) / bar).rounded(.up) * bar) + 2
    }

    static func render(_ id: String) throws -> FilmSynth {
        let p = id.split(separator: ":").map(String.init), seconds = duration(id)
        guard p.count > 1 else { throw CocoaError(.featureUnsupported) }
        let s = FilmSynth(seconds: seconds, rate: rate)
        if p[0] == "sfx" {
            effect(s, p[1])
            s.finish(wet: ["ding", "chime", "tada", "impact", "thunder", "riser"].contains(p[1]) ? 0.3 : 0.1, lowpass: nil)
        } else {
            let st = styles[p[1]] ?? styles["pop"]!
            try bed(s, st, seconds - 2)
            s.finish(wet: st.wet, lowpass: st.lowpass)
        }
        try Task.checkCancellation()
        return s
    }

    static func write(_ s: FilmSynth, to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65536), let ch = buffer.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
        var at = 0
        while at < s.left.count {
            let n = min(65536, s.left.count - at)
            s.left.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress! + at, count: n) }
            s.right.withUnsafeBufferPointer { ch[1].update(from: $0.baseAddress! + at, count: n) }
            buffer.frameLength = AVAudioFrameCount(n)
            try file.write(from: buffer)
            at += n
        }
    }

    // MARK: Efeitos

    private static let lengths: [String: Double] = ["whoosh": 1, "riser": 2.2, "pop": 0.3, "click": 0.15, "ding": 1.6, "chime": 1.8, "boing": 0.9, "impact": 2, "shutter": 0.4, "typing": 1.8, "notify": 0.9, "glitch": 0.8, "heartbeat": 1.6, "applause": 3, "drumroll": 2.6, "tada": 1.8, "laser": 0.5, "coin": 0.6, "fail": 1.6, "wind": 4, "swipe": 0.5, "bubble": 0.8, "alarm": 2, "thunder": 3.5]
    private static func midi(_ n: Double) -> Double { 440 * pow(2, (n - 69) / 12) }

    private static func effect(_ s: FilmSynth, _ id: String) {
        let t = 0.01
        func r() -> Double { s.random() }
        switch id {
        case "whoosh": s.hiss(t, 0.35, 0.5, 0.8, f: 300, to: 3500, q: 1.5)
        case "riser": s.hiss(t, 1.9, 0.2, 0.6, f: 200, to: 9000, q: 2); s.tone(.saw, 110, to: 880, t, 1.9, 0.2, 0.12)
        case "pop": s.tone(.sine, 700, to: 140, t, 0.005, 0.09, 0.8)
        case "click": s.hiss(t, 0.003, 0.012, 0.9, .high, f: 3000); s.tone(.square, 2400, t, 0.005, 0.02, 0.25)
        case "ding": s.tone(.sine, 1318, t, 0.005, 1.4, 0.45); s.tone(.sine, 2636, t, 0.005, 0.8, 0.12); s.tone(.sine, 3951, t, 0.005, 0.4, 0.05)
        case "chime": for (i, n) in [72.0, 76, 79, 84].enumerated() { s.tone(.sine, midi(n), t + Double(i) * 0.12, 0.005, 1.2, 0.3, pan: (Double(i) - 1.5) * 0.3) }
        case "boing": s.tone(.sine, 180, to: 420, t, 0.005, 0.7, 0.6, vibrato: (14, 60))
        case "impact": s.tone(.sine, 90, to: 28, t, 0.005, 1.6, 1); s.hiss(t, 0.003, 0.9, 0.6, .low, f: 1200, to: 80)
        case "shutter": s.hiss(t, 0.003, 0.03, 0.8, f: 2500); s.hiss(t + 0.12, 0.003, 0.05, 0.6, f: 1800)
        case "typing": var x = t; while x < 1.6 { s.hiss(x, 0.003, 0.015, 0.5 + r() * 0.3, f: 2500 + r() * 2500, q: 2); x += 0.06 + r() * 0.12 }
        case "notify": s.tone(.sine, 880, t, 0.005, 0.25, 0.4); s.tone(.sine, 1320, t + 0.14, 0.005, 0.5, 0.4)
        case "glitch": for i in 0..<10 { s.tone(.square, 80 + r() * 2000, t + Double(i) * 0.06, 0.005, 0.04, 0.25) }; s.hiss(t + 0.2, 0.003, 0.2, 0.3, .high, f: 4000)
        case "heartbeat": for (i, d) in [0, 0.22, 0.8, 1.02].enumerated() { s.tone(.sine, 70, to: 40, t + d, 0.005, 0.18, i % 2 == 1 ? 0.6 : 0.9) }
        case "applause": for _ in 0..<260 { s.hiss(t + r() * 2.6, 0.003, 0.02 + r() * 0.03, 0.15 + r() * 0.25, f: 900 + r() * 2500, q: 1.2) }
        case "drumroll":
            var x = t, gap = 0.09
            while x < 2.1 { snare(s, x, 0.18 + x / 2.1 * 0.3); x += gap; gap = max(0.035, gap * 0.96) }
            kick(s, 2.15, 1); s.hiss(2.15, 0.003, 0.4, 0.4, .high, f: 5000)
        case "tada": for n in [60.0, 64, 67, 72] { s.tone(.saw, midi(n), t, 0.005, 0.12, 0.12); s.tone(.saw, midi(n), t + 0.18, 0.02, 1.4, 0.14) }
        case "laser": s.tone(.square, 1800, to: 180, t, 0.005, 0.3, 0.25)
        case "coin": s.tone(.square, 988, t, 0.005, 0.08, 0.2); s.tone(.square, 1319, t + 0.08, 0.005, 0.4, 0.2)
        case "fail": for (i, n) in [63.0, 62, 61].enumerated() { s.tone(.saw, midi(n - 12), t + Double(i) * 0.35, 0.005, 0.3, 0.2) }; s.tone(.saw, midi(48), to: midi(46), t + 1.05, 0.005, 0.5, 0.2)
        case "wind": s.hiss(t, 1.5, 2.3, 0.5, f: 400, to: 900, q: 3, speed: 0.5); s.hiss(t + 0.8, 1, 2, 0.3, f: 700, to: 300, q: 4, speed: 0.6)
        case "swipe": s.hiss(t, 0.08, 0.2, 0.6, f: 3000, to: 900, q: 2)
        case "bubble": for i in 0..<5 { s.tone(.sine, 300 + Double(i) * 120, to: 900 + Double(i) * 200, t + Double(i) * 0.12, 0.005, 0.08, 0.35) }
        case "alarm": for i in 0..<8 { s.tone(.square, i % 2 == 1 ? 660 : 880, t + Double(i) * 0.22, 0.005, 0.2, 0.15) }
        case "thunder": s.hiss(t, 0.05, 3.2, 0.9, .low, f: 600, to: 60, speed: 0.4); s.tone(.sine, 55, to: 30, t, 0.005, 2.5, 0.6)
        default: s.tone(.sine, 660, t, 0.005, 0.3, 0.4)
        }
    }
    private static func kick(_ s: FilmSynth, _ t: Double, _ v: Double = 0.9) { s.tone(.sine, 150, to: 40, t, 0.002, 0.28, v) }
    private static func snare(_ s: FilmSynth, _ t: Double, _ v: Double = 0.45) { s.hiss(t, 0.003, 0.16, v, f: 1800, q: 0.7); s.tone(.triangle, 200, to: 120, t, 0.005, 0.1, v * 0.5) }
    private static func hat(_ s: FilmSynth, _ t: Double, _ v: Double = 0.12) { s.hiss(t, 0.003, 0.04, v, .high, f: 7000) }
    private static func clap(_ s: FilmSynth, _ t: Double, _ v: Double = 0.35) { for i in 0..<3 { s.hiss(t + Double(i) * 0.011, 0.003, i == 2 ? 0.14 : 0.02, v, f: 1300, q: 1.4) } }

    // MARK: Trilhas

    private struct Style { let bpm: Double, prog: String, root: Double, drums, bass, lead: String, pad, wet: Double; var lowpass: Double? }
    private static let progressions: [String: [[Double]]] = [
        "maj": [[0, 4, 7], [7, 11, 14], [9, 12, 16], [5, 9, 12]], "min": [[9, 12, 16], [5, 9, 12], [0, 4, 7], [7, 11, 14]],
        "epic": [[9, 12, 16], [5, 9, 12], [0, 4, 7], [7, 11, 14]], "dark": [[0, 3, 7], [1, 5, 8], [0, 3, 7], [-1, 3, 6]],
    ]
    private static let styles: [String: Style] = [
        "news": Style(bpm: 120, prog: "min", root: 57, drums: "four", bass: "pulse", lead: "stab", pad: 0.05, wet: 0.2),
        "sports": Style(bpm: 140, prog: "epic", root: 52, drums: "rock", bass: "eighth", lead: "power", pad: 0.04, wet: 0.15),
        "education": Style(bpm: 108, prog: "maj", root: 60, drums: "light", bass: "root", lead: "pluck", pad: 0.06, wet: 0.25),
        "pop": Style(bpm: 118, prog: "maj", root: 60, drums: "pop", bass: "eighth", lead: "pluck", pad: 0.05, wet: 0.2),
        "documentary": Style(bpm: 70, prog: "min", root: 50, drums: "none", bass: "long", lead: "piano", pad: 0.12, wet: 0.45),
        "epic": Style(bpm: 90, prog: "epic", root: 45, drums: "taiko", bass: "long", lead: "brass", pad: 0.1, wet: 0.4),
        "horror": Style(bpm: 60, prog: "dark", root: 38, drums: "sparse", bass: "drone", lead: "cluster", pad: 0.1, wet: 0.6),
        "cartoon": Style(bpm: 150, prog: "maj", root: 65, drums: "bounce", bass: "oompah", lead: "square", pad: 0, wet: 0.1),
        "travel": Style(bpm: 100, prog: "maj", root: 62, drums: "shaker", bass: "root", lead: "uke", pad: 0.05, wet: 0.2),
        "romantic": Style(bpm: 72, prog: "maj", root: 55, drums: "none", bass: "long", lead: "piano", pad: 0.1, wet: 0.5),
        "gaming": Style(bpm: 130, prog: "min", root: 57, drums: "four", bass: "chip", lead: "chip", pad: 0, wet: 0.1),
        "podcast": Style(bpm: 88, prog: "maj", root: 57, drums: "lofi", bass: "root", lead: "piano", pad: 0.07, wet: 0.3),
        "corporate": Style(bpm: 112, prog: "maj", root: 60, drums: "light", bass: "eighth", lead: "pluck", pad: 0.07, wet: 0.25),
        "lofi": Style(bpm: 80, prog: "min", root: 57, drums: "lofi", bass: "root", lead: "piano", pad: 0.08, wet: 0.35, lowpass: 2200),
        "ambient": Style(bpm: 60, prog: "maj", root: 48, drums: "none", bass: "none", lead: "none", pad: 0.16, wet: 0.7),
        "suspense": Style(bpm: 96, prog: "dark", root: 45, drums: "tick", bass: "pulse", lead: "cluster", pad: 0.08, wet: 0.4),
    ]
    private static func bed(_ s: FilmSynth, _ st: Style, _ seconds: Double) throws {
        let beat = 60 / st.bpm, bar = beat * 4, prog = progressions[st.prog] ?? [[0, 4, 7]], bars = Int((seconds / bar - 1e-6).rounded(.up))
        for b in 0..<max(1, bars) {
            try Task.checkCancellation()
            let t0 = 0.02 + Double(b) * bar, ch = prog[b % prog.count].map { $0 + st.root }
            if st.pad > 0 {
                for (i, n) in ch.enumerated() {
                    s.tone(.saw, midi(n), t0, bar * 0.3, bar * 0.75, st.pad * 0.5, detune: Double(i - 1) * 7, pan: Double(i - 1) * 0.4)
                    s.tone(.triangle, midi(n + 12), t0, bar * 0.3, bar * 0.75, st.pad * 0.6)
                }
            }
            let bn = midi(ch[0] - 12), half = beat / 2
            func at(_ i: Int, _ step: Double) -> Double { t0 + Double(i) * step }
            switch st.bass {
            case "pulse": for i in 0..<8 { s.tone(.saw, bn, at(i, half), 0.005, beat * 0.35, 0.16) }
            case "eighth": for i in 0..<8 { s.tone(.triangle, i % 4 == 3 ? bn * 1.5 : bn, at(i, half), 0.005, beat * 0.4, 0.3) }
            case "root": for i in [0, 2] { s.tone(.triangle, bn, at(i, beat), 0.005, beat * 1.6, 0.3) }
            case "long": s.tone(.triangle, bn, t0, 0.1, bar * 0.95, 0.3)
            case "drone": s.tone(.saw, bn / 2, t0, bar * 0.4, bar * 0.7, 0.12); s.tone(.sine, bn / 2 * 1.06, t0, bar * 0.5, bar * 0.6, 0.12)
            case "oompah": for i in 0..<4 { s.tone(.triangle, i % 2 == 1 ? bn * 1.5 : bn, at(i, beat), 0.005, beat * 0.3, 0.35) }
            case "chip": for i in 0..<8 { s.tone(.square, i % 2 == 1 ? bn * 2 : bn, at(i, half), 0.005, beat * 0.3, 0.1) }
            default: break
            }
            let arp = ch + [ch[0] + 12, ch[1] + 12]
            switch st.lead {
            case "pluck": for i in 0..<8 { s.tone(.triangle, midi(arp[(i * 2 + b) % arp.count] + 12), at(i, half), 0.005, beat * 0.6, 0.12, pan: i % 2 == 1 ? 0.3 : -0.3) }
            case "uke": for i in 0..<8 { for (k, n) in ch.enumerated() { s.tone(.triangle, midi(n + 12), at(i, half) + Double(k) * 0.012, 0.005, beat * 0.4, [0.1, 0.05, 0.08, 0.05][i % 4]) } }
            case "piano": for i in 0..<4 { let f = midi(arp[(i + b) % arp.count] + 12); s.tone(.sine, f, at(i, beat), 0.005, beat * 2.2, 0.16); s.tone(.sine, f * 2, at(i, beat), 0.005, beat * 0.8, 0.04) }
            case "stab": for q in [0, 1.5, 2.5] { for n in ch { s.tone(.saw, midi(n + 12), t0 + q * beat, 0.005, beat * 0.25, 0.06) } }
            case "power": for n in ch.prefix(2) { for d in [-8.0, 8] { s.tone(.saw, midi(n), t0, 0.005, bar * 0.9, 0.08, detune: d) } }
            case "brass": for n in ch { s.tone(.saw, midi(n), t0 + beat * 2, 0.15, beat * 1.8, 0.07) }
            case "cluster": for (i, d) in [0.0, 1, 6].enumerated() { s.tone(.sine, midi(ch[0] + 24 + d), at(i, beat * 1.3), beat, beat * 2, 0.05) }
            case "square": for i in 0..<8 where i != 3 && i != 7 { s.tone(.square, midi(arp[(i + b * 3) % arp.count] + 12), at(i, half), 0.005, beat * 0.3, 0.06) }
            case "chip": for i in 0..<16 { s.tone(.square, midi(arp[i % arp.count] + 24), at(i, beat / 4), 0.005, beat * 0.2, 0.04) }
            default: break
            }
            for i in 0..<4 {
                let tb = at(i, beat), odd = i % 2 == 1
                switch st.drums {
                case "four": kick(s, tb); hat(s, tb + half); if odd { clap(s, tb, 0.25) }
                case "rock": kick(s, tb); if i == 2 { kick(s, tb + half) }; if odd { snare(s, tb, 0.5) }; hat(s, tb, 0.1); hat(s, tb + half, 0.08)
                case "pop": odd ? clap(s, tb, 0.3) : kick(s, tb, 0.8); hat(s, tb + half, 0.1)
                case "light": if !odd { kick(s, tb, 0.5) }; hat(s, tb + half, 0.07)
                case "lofi": odd ? snare(s, tb, 0.2) : kick(s, tb, 0.6); hat(s, tb + beat * 0.55, 0.06); hat(s, tb, 0.05)
                case "taiko": if i == 0 || i == 3 { s.tone(.sine, 90, to: 45, tb, 0.005, 0.6, 0.9); s.hiss(tb, 0.003, 0.1, 0.25, .low, f: 800) }
                case "sparse": if i == 0, b % 2 == 0 { s.tone(.sine, 60, to: 30, tb, 0.005, 1.2, 0.7) }
                case "bounce": kick(s, tb, 0.5); hat(s, tb + half, 0.08)
                case "shaker": for k in 0..<4 { s.hiss(tb + Double(k) * beat / 4, 0.003, 0.05, k % 2 == 1 ? 0.05 : 0.1, .high, f: 5000) }; if i == 0 { kick(s, tb, 0.4) }
                case "tick": hat(s, tb, 0.08); hat(s, tb + half, 0.04); if i == 0 { kick(s, tb, 0.6) }
                default: break
                }
            }
            if b == bars - 1 { s.tone(.triangle, midi(st.root - 12), t0 + bar, 0.005, 2, 0.3) }
        }
    }
}

/// Sintetizador simples: osciladores e ruído filtrado com envelope exponencial, reverberação e compressor.
final class FilmSynth {
    enum Wave { case sine, triangle, saw, square }
    enum Filter { case band, low, high }
    private(set) var left, right: [Float]
    private let rate: Double
    private var seed: UInt64 = 0x9E3779B97F4A7C15
    private var noise: [Float] = []

    init(seconds: Double, rate: Double) {
        self.rate = rate
        left = [Float](repeating: 0, count: Int(seconds * rate)); right = left
        noise = (0..<Int(rate * 2)).map { _ in Float(random() * 2 - 1) }
    }
    func random() -> Double {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Double(seed >> 11) / Double(1 << 53)
    }

    func tone(_ w: Wave, _ f: Double, to f2: Double? = nil, _ t0: Double, _ a: Double, _ d: Double, _ peak: Double, detune: Double = 0, pan: Double = 0, vibrato: (Double, Double)? = nil) {
        let first = Int(t0 * rate), n = min(Int((a + d) * rate), left.count - first)
        guard first >= 0, n > 0 else { return }
        var freq = f * pow(2, detune / 1200), phase = 0.0
        let ratio = f2.map { pow(max(1, $0) / f, 1 / ((a + d) * rate)) } ?? 1
        let p = max(0.0002, peak), na = max(1, Int(max(0.002, a) * rate))
        let up = pow(p / 0.0001, 1 / Double(na)), down = pow(0.0001 / p, 1 / (max(0.01, d) * rate))
        var env = 0.0001
        let gl = Float(pan <= 0 ? 1 : cos(pan * .pi / 2)), gr = Float(pan >= 0 ? 1 : cos(pan * .pi / 2))
        func blep(_ t: Double, _ dt: Double) -> Double {
            if t < dt { let x = t / dt; return x + x - x * x - 1 }
            if t > 1 - dt { let x = (t - 1) / dt; return x * x + x + x + 1 }
            return 0
        }
        left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
            for i in 0..<n {
                var fr = freq
                if let v = vibrato { fr += v.1 * sin(2 * .pi * v.0 * Double(i) / rate) }
                let dt = max(1e-6, fr / rate)
                var y: Double
                switch w {
                case .sine: y = sin(2 * .pi * phase)
                case .triangle: y = phase < 0.25 ? 4 * phase : phase < 0.75 ? 2 - 4 * phase : 4 * phase - 4
                case .saw: y = 2 * phase - 1 - blep(phase, dt)
                case .square:
                    y = (phase < 0.5 ? 1 : -1) + blep(phase, dt)
                    y -= blep((phase + 0.5).truncatingRemainder(dividingBy: 1), dt)
                }
                let v = Float(y * env)
                l[first + i] += v * gl; r[first + i] += v * gr
                env *= i < na ? up : down
                freq *= ratio; phase += dt
                if phase >= 1 { phase -= phase.rounded(.down) }
            }
        } }
    }

    func hiss(_ t0: Double, _ a: Double, _ d: Double, _ peak: Double, _ type: Filter = .band, f: Double, to f2: Double? = nil, q: Double = 1, speed: Double = 1) {
        let first = Int(t0 * rate), n = min(Int((a + d) * rate), left.count - first)
        guard first >= 0, n > 0 else { return }
        let na = max(1, Int(max(0.002, a) * rate)), p = max(0.0002, peak)
        let up = pow(p / 0.0001, 1 / Double(na)), down = pow(0.0001 / p, 1 / (max(0.01, d) * rate))
        var env = 0.0001, pos = random() * Double(noise.count - 2)
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        let ratio = f2.map { pow($0 / f, 1 / Double(n)) } ?? 1
        var freq = f
        left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
            for i in 0..<n {
                if i % 32 == 0 {
                    let w = 2 * Double.pi * min(freq, rate * 0.45) / rate, c = cos(w)
                    let al = sin(w) / (2 * (type == .band ? q : pow(10, q / 20)))
                    let a0 = 1 + al
                    switch type {
                    case .band: b0 = al / a0; b1 = 0; b2 = -al / a0
                    case .low: b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = b0
                    case .high: b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = b0
                    }
                    a1 = -2 * c / a0; a2 = (1 - al) / a0
                }
                let k = Int(pos), fr = pos - Double(k)
                let x = Double(noise[k]) * (1 - fr) + Double(noise[k + 1]) * fr
                let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = x; y2 = y1; y1 = y
                let v = Float(y * env)
                l[first + i] += v; r[first + i] += v
                env *= i < na ? up : down
                freq *= ratio; pos += speed
                if pos >= Double(noise.count - 2) { pos -= Double(noise.count - 2) }
            }
        } }
    }

    /// Reverberação, filtro opcional, compressor e nível final de −1 dB.
    func finish(wet: Double, lowpass: Double?) {
        if let f = lowpass {
            let k = Float(1 - exp(-2 * .pi * f / rate))
            var a: Float = 0, b: Float = 0, c: Float = 0, d: Float = 0
            for i in left.indices { a += (left[i] - a) * k; b += (a - b) * k; left[i] = b; c += (right[i] - c) * k; d += (c - d) * k; right[i] = d }
        }
        if wet > 0 {
            let mono = zip(left, right).map { ($0 + $1) * 0.5 }
            let wl = Self.reverb(mono, 0), wr = Self.reverb(mono, 23), g = Float(wet) * 0.55
            for i in left.indices { left[i] += wl[i] * g; right[i] += wr[i] * g }
        }
        let attack = Float(1 - exp(-1 / (0.005 * rate))), release = Float(1 - exp(-1 / (0.2 * rate))), threshold = Float(pow(10, -14.0 / 20))
        var env: Float = 0, peak: Float = 0
        for i in left.indices {
            let v = max(abs(left[i]), abs(right[i]))
            env += (v - env) * (v > env ? attack : release)
            if env > threshold { let g = powf(threshold / env, 1 - 1 / 3); left[i] *= g; right[i] *= g }
            peak = max(peak, abs(left[i]), abs(right[i]))
        }
        guard peak > 0 else { return }
        let g = min(8, 0.89 / peak)
        for i in left.indices { left[i] *= g; right[i] *= g }
    }
    private static func reverb(_ x: [Float], _ spread: Int) -> [Float] {
        var out = [Float](repeating: 0, count: x.count)
        for d in [1557, 1617, 1491, 1422, 1277, 1356, 1188, 1116] {
            var buf = [Float](repeating: 0, count: d + spread), p = 0, low: Float = 0
            for i in x.indices { let y = buf[p]; low += (y - low) * 0.7; buf[p] = x[i] * 0.12 + low * 0.83; out[i] += y; p += 1; if p == buf.count { p = 0 } }
        }
        for d in [225, 556, 441, 341] {
            var buf = [Float](repeating: 0, count: d + spread), p = 0
            for i in out.indices { let y = buf[p]; let v = out[i]; buf[p] = v + y * 0.5; out[i] = y - v * 0.5; p += 1; if p == buf.count { p = 0 } }
        }
        return out
    }
}
