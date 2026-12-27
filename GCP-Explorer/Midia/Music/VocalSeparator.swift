import AVFoundation
import Foundation

struct VocalStems: Equatable {
    let instrumental: URL, vocals: URL
    let sampleRate: Double, length: Int64
    /// Bateria, baixo e outros, quando a separação foi feita em 4 stems.
    var parts: [StemPart: URL] = [:]
    /// Feita pela rede neural (HTDemucs) incluída no app.
    var neural = false
    /// Por que a rede não foi usada, quando ela foi pedida.
    var problem: String?
    var four: Bool { parts.count == 3 }
    var all: [StemPart: URL] { parts.merging([.vocals: vocals]) { $1 } }
}

/// Separação de alta precisão (karaoke-dsp.js com N 4096), em fluxo: não carrega a música inteira
/// na memória. Voz = original − instrumental, alinhadas na amostra.
enum VocalSeparator {
    static func separate(_ url: URL, into dir: URL, params p: KaraokeParams, four: Bool = false, neural: Bool = false, progress: (Double) -> Void = { _ in }) throws -> VocalStems {
        var problem: String?
        if neural {
            do { return try NeuralSeparator.separate(url, into: dir, four: four, progress: progress) }
            catch is CancellationError { throw CancellationError() }
            catch { problem = error.localizedDescription }
        }
        let share = four ? 0.55 : 1
        var s: VocalStems
        do { s = try separate(try MusicDecoder.open(url), into: dir, params: p) { progress($0 * share) } }
        catch SeparationError.mono { s = try mono(try MusicDecoder.open(url), into: dir, params: p) { progress($0 * share) } }
        if four { s.parts = try StemSplitter.instruments(s.instrumental, rate: s.sampleRate, into: dir) { progress(share + $0 * (1 - share)) } }
        s.problem = problem
        return s
    }

    /// Sem diferença entre os lados: separa pelo comportamento do som no tempo.
    private static func mono(_ src: MusicPCMSource, into dir: URL, params p: KaraokeParams, progress: (Double) -> Void) throws -> VocalStems {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let B = 8192, a = MusicFloats(B), b = MusicFloats(B), c = MusicFloats(B), d = MusicFloats(B)
        let whole = dir.appendingPathComponent("inteira.caf"), raw = dir.appendingPathComponent("voz-bruta.caf"), inst = dir.appendingPathComponent("instrumental.caf"), voc = dir.appendingPathComponent("voz.caf")
        defer { for f in [whole, raw] { try? FileManager.default.removeItem(at: f) } }
        let w = try MusicFileWriter(whole, rate: src.sampleRate, format: .float), stereo = src.channels > 1
        var n = 0, total: Int64 = 0
        while true { try Task.checkCancellation(); n = try src.read(a.p, b.p, count: B); if n == 0 { break }; try w.write(a.p, stereo ? b.p : a.p, n); total += Int64(n) }
        w.close()
        guard total > 0 else { throw MusicFormatError.empty }
        try StemSplitter.monoVoice(whole, rate: src.sampleRate, vocals: raw, work: dir) { progress($0 * 0.9) }
        let x = try AudioFileSource(url: whole), v = try AudioFileSource(url: raw), g = max(0, min(1, p.strength))
        let iw = try MusicFileWriter(inst, rate: src.sampleRate, format: .float), vw = try MusicFileWriter(voc, rate: src.sampleRate, format: .float)
        while true {
            n = min(try x.read(a.p, b.p, count: B), try v.read(c.p, d.p, count: B)); if n == 0 { break }
            for i in 0..<n { c.p[i] *= g; d.p[i] *= g; a.p[i] -= c.p[i]; b.p[i] -= d.p[i] }
            try iw.write(a.p, b.p, n); try vw.write(c.p, d.p, n)
        }
        iw.close(); vw.close(); progress(1)
        return VocalStems(instrumental: inst, vocals: voc, sampleRate: src.sampleRate, length: total)
    }

    static func separate(_ src: MusicPCMSource, into dir: URL, params p: KaraokeParams, progress: (Double) -> Void = { _ in }) throws -> VocalStems {
        guard src.channels > 1 else { throw SeparationError.mono }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let inst = dir.appendingPathComponent("instrumental.caf"), voc = dir.appendingPathComponent("voz.caf")
        do {
            let iw = try MusicFileWriter(inst, rate: src.sampleRate, format: .float), vw = try MusicFileWriter(voc, rate: src.sampleRate, format: .float)
            let dsp = KaraokeDSP(sampleRate: src.sampleRate, n: src.sampleRate > 50_000 ? 8192 : 4096)
            dsp.params = p; dsp.params.on = true
            let B = 8192, D = dsp.delay
            let l = MusicFloats(B), r = MusicFloats(B), ol = MusicFloats(B), or = MusicFloats(B), dl = MusicFloats(D + B), dr = MusicFloats(D + B)
            var skip = D, written: Int64 = 0, read: Int64 = 0, side: Float = 0, flush = D, block = 0
            let sz = MemoryLayout<Float>.size
            while true {
                try Task.checkCancellation()
                var n = try src.read(l.p, r.p, count: B)
                if n == 0 {
                    n = min(B, flush)
                    if n == 0 { break }
                    flush -= n
                    l.clear(); r.clear()
                } else { read += Int64(n); for i in stride(from: 0, to: n, by: 7) { side = max(side, abs(l.p[i] - r.p[i])) } }
                dsp.process(l.p, r.p, ol.p, or.p, count: n)
                // Original atrasado o mesmo tanto que o processamento.
                memcpy(dl.p + D, l.p, n * sz); memcpy(dr.p + D, r.p, n * sz)
                let s = min(skip, n), m = n - s
                skip -= s
                if m > 0 {
                    try iw.write(ol.p + s, or.p + s, m)
                    for i in 0..<m { ol.p[i] = dl.p[s + i] - ol.p[s + i]; or.p[i] = dr.p[s + i] - or.p[s + i] }
                    try vw.write(ol.p, or.p, m)
                    written += Int64(m)
                }
                memmove(dl.p, dl.p + n, D * sz); memmove(dr.p, dr.p + n, D * sz)
                block += 1
                if block % 8 == 0 { progress(min(0.99, Double(read) / Double(max(1, src.length)))) }
            }
            iw.close(); vw.close()
            guard written > 0 else { throw MusicFormatError.empty }
            guard side > 1e-4 else { throw SeparationError.mono }
            progress(1)
            return VocalStems(instrumental: inst, vocals: voc, sampleRate: src.sampleRate, length: written)
        } catch {
            try? FileManager.default.removeItem(at: inst); try? FileManager.default.removeItem(at: voc)
            throw error
        }
    }

    enum SeparationError: LocalizedError {
        case mono
        var errorDescription: String? { L("Esta faixa é mono: sem diferença entre os lados não há como separar a voz.") }
    }

    static func mix(_ s: VocalStems, instrumental gi: Float, vocals gv: Float, to out: URL, format: MusicFileWriter.Format, progress: (Double) -> Void = { _ in }) throws {
        try mix([(s.instrumental, gi), (s.vocals, gv)], rate: s.sampleRate, length: s.length, to: out, format: format, progress: progress)
    }
    /// Soma os canais com volumes próprios; se passar de 0 dB, reduz o conjunto.
    static func mix(_ list: [(url: URL, gain: Float)], rate: Double, length: Int64, to out: URL, format: MusicFileWriter.Format, progress: (Double) -> Void = { _ in }) throws {
        let B = 8192, a = MusicFloats(B), b = MusicFloats(B), c = MusicFloats(B), d = MusicFloats(B)
        let used = list.filter { $0.gain > 0 }, channels = used.isEmpty ? Array(list.prefix(1)) : used
        func pass(_ use: (Int) throws -> Void) throws {
            let files = try channels.map { (try AudioFileSource(url: $0.url), $0.gain) }
            while true {
                try Task.checkCancellation()
                a.clear(); b.clear()
                var n = B
                for (f, g) in files { n = min(n, try f.read(c.p, d.p, count: B)); for k in 0..<n { a.p[k] += c.p[k] * g; b.p[k] += d.p[k] * g } }
                if n == 0 { break }
                try use(n)
            }
        }
        if format == .m4a, rate > 48000 {
            // O AAC vai até 48 kHz: mistura em float e reamostra.
            let tmp = out.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try mix(list, rate: rate, length: length, to: tmp, format: .float, progress: { progress($0 * 0.8) })
            let src = try AudioFileSource(url: tmp), rs = try MusicResampler(from: rate, to: 48000), w = try MusicFileWriter(out, rate: 48000, format: .m4a)
            while true {
                try Task.checkCancellation()
                let n = try rs.pull(a.p, b.p, count: B) { try src.read($0, $1, count: $2) }
                if n == 0 { break }
                try w.write(a.p, b.p, n)
            }
            w.close(); progress(1)
            return
        }
        var peak: Float = 0
        try pass { n in for k in 0..<n { peak = max(peak, abs(a.p[k]), abs(b.p[k])) } }
        progress(0.4)
        let g: Float = peak > 0.98 ? 0.96 / peak : 1
        do {
            let w = try MusicFileWriter(out, rate: rate, format: format)
            var done: Int64 = 0
            try pass { n in
                if g != 1 { for k in 0..<n { a.p[k] *= g; b.p[k] *= g } }
                try w.write(a.p, b.p, n)
                done += Int64(n)
                progress(0.4 + 0.6 * Double(done) / Double(max(1, length)))
            }
            w.close()
        } catch { try? FileManager.default.removeItem(at: out); throw error }
    }
}

/// Grava estéreo em CAF float (trabalho), WAV 16/24 bits ou M4A (AAC 256 kbps).
final class MusicFileWriter {
    enum Format { case float, wav16, wav24, m4a
        var ext: String { switch self { case .float: "caf"; case .m4a: "m4a"; default: "wav" } }
    }
    private var file: AVAudioFile?
    private let buf: AVAudioPCMBuffer
    init(_ url: URL, rate: Double, format: Format) throws {
        try? FileManager.default.removeItem(at: url)
        var s: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]
        switch format {
        case .float: s[AVFormatIDKey] = kAudioFormatLinearPCM; s[AVLinearPCMBitDepthKey] = 32; s[AVLinearPCMIsFloatKey] = true
        case .wav16, .wav24: s[AVFormatIDKey] = kAudioFormatLinearPCM; s[AVLinearPCMBitDepthKey] = format == .wav16 ? 16 : 24; s[AVLinearPCMIsFloatKey] = false; s[AVLinearPCMIsBigEndianKey] = false
        case .m4a:
            s[AVFormatIDKey] = kAudioFormatMPEG4AAC; s[AVEncoderBitRateKey] = rate < 32000 ? 96_000 : 256_000
        }
        let f = try AVAudioFile(forWriting: url, settings: s, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 8192) else { throw MusicFormatError.empty }
        file = f; buf = b
    }
    func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) throws {
        guard n > 0, let d = buf.floatChannelData else { return }
        memcpy(d[0], l, n * 4); memcpy(d[1], r, n * 4)
        buf.frameLength = AVAudioFrameCount(n)
        try file?.write(from: buf)
    }
    func close() { file = nil }
}
