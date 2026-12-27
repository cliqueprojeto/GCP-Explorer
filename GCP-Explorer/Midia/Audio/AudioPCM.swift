import Accelerate
import AVFoundation
import Foundation

enum AudioStudioError: LocalizedError {
    case decode(String), encode(String), format(String), empty, noAudio(String), denied(String), message(String)
    var errorDescription: String? {
        switch self {
        case .decode(let n): L("Não foi possível abrir o áudio \"{0}\".", n)
        case .encode(let n): L("Não foi possível salvar o áudio.") + (n.isEmpty ? "" : " (\(n))")
        case .format(let n): L("Formato não disponível neste aparelho: {0}.", n)
        case .empty: L("O áudio está vazio.")
        case .noAudio(let n): L("“{0}” não tem áudio.", n)
        case .denied(let n), .message(let n): n
        }
    }
}

/// Áudio na memória: um vetor por canal.
struct AudioPCM {
    var sampleRate: Double
    var channels: [[Float]]
    var frames: Int { channels.first?.count ?? 0 }
    var duration: Double { Double(frames) / sampleRate }
}

/// Fonte de áudio lida em blocos (tudo no estúdio e no conversor passa por aqui: memória constante).
protocol AudioBlockReader: AnyObject {
    var sampleRate: Double { get }
    var channelCount: Int { get }
    /// Estimativa para a barra de progresso; 0 quando desconhecida.
    var totalFrames: Int { get }
    func next() throws -> [[Float]]?
}
extension AudioBlockReader {
    func readAll() throws -> AudioPCM {
        var out = [[Float]](repeating: [], count: channelCount)
        for c in 0..<channelCount { out[c].reserveCapacity(totalFrames) }
        while let b = try next() {
            try Task.checkCancellation()
            for c in 0..<channelCount { out[c].append(contentsOf: b[min(c, b.count - 1)]) }
        }
        return AudioPCM(sampleRate: sampleRate, channels: out)
    }
}

final class AudioMemoryReader: AudioBlockReader {
    let pcm: AudioPCM
    private var pos = 0
    init(_ pcm: AudioPCM) { self.pcm = pcm }
    var sampleRate: Double { pcm.sampleRate }
    var channelCount: Int { pcm.channels.count }
    var totalFrames: Int { pcm.frames }
    func next() -> [[Float]]? {
        guard pos < pcm.frames else { return nil }
        let end = min(pcm.frames, pos + 16384)
        defer { pos = end }
        return pcm.channels.map { Array($0[pos..<end]) }
    }
}

// MARK: Arquivo bruto do estúdio

/// Float32 intercalado com cabeçalho de 32 bytes. Cresce por acréscimo: uma gravação interrompida
/// (queda do app, bateria) continua legível até a última amostra gravada.
final class AudioRawFile {
    static let magic: [UInt8] = Array("GCPRAW01".utf8)
    static let header = 32
    let url: URL
    let sampleRate: Double
    let channelCount: Int
    let frames: Int
    private let data: Data

    init(_ url: URL) throws {
        self.url = url
        data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= Self.header, Array(data.prefix(8)) == Self.magic else { throw AudioStudioError.decode(url.lastPathComponent) }
        let sr = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Float64.self) }
        let ch = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) })
        guard sr >= 1000, sr <= 768_000, (1...2).contains(ch) else { throw AudioStudioError.decode(url.lastPathComponent) }
        sampleRate = sr; channelCount = ch
        frames = (data.count - Self.header) / (4 * ch)
    }

    func read(at start: Int, count: Int) -> [[Float]] {
        var out = [[Float]](repeating: [Float](repeating: 0, count: max(0, count)), count: channelCount)
        let a = max(0, start), z = min(frames, start + count)
        guard z > a else { return out }
        let nc = channelCount
        data.withUnsafeBytes { raw in
            let p = raw.baseAddress!.advanced(by: Self.header + a * nc * 4).assumingMemoryBound(to: Float.self)
            for c in 0..<nc {
                out[c].withUnsafeMutableBufferPointer { o in
                    var gain: Float = 1
                    vDSP_vsmul(p + c, nc, &gain, o.baseAddress! + (a - start), 1, vDSP_Length(z - a))
                }
            }
        }
        return out
    }
    func reader(from: Int = 0, to: Int? = nil) -> AudioRawReader { AudioRawReader(self, from: from, to: to ?? frames) }
}

final class AudioRawReader: AudioBlockReader {
    private let file: AudioRawFile
    private var pos: Int
    private let end: Int
    let totalFrames: Int
    init(_ file: AudioRawFile, from: Int, to: Int) { self.file = file; pos = max(0, from); end = min(file.frames, to); totalFrames = max(0, end - pos) }
    var sampleRate: Double { file.sampleRate }
    var channelCount: Int { file.channelCount }
    func next() -> [[Float]]? {
        guard pos < end else { return nil }
        let n = min(16384, end - pos)
        defer { pos += n }
        return file.read(at: pos, count: n)
    }
}

final class AudioRawWriter {
    let url: URL
    let channelCount: Int
    private(set) var frames = 0
    private let handle: FileHandle

    init(_ url: URL, sampleRate: Double, channels: Int) throws {
        self.url = url; channelCount = channels
        var head = Data(AudioRawFile.magic)
        withUnsafeBytes(of: sampleRate) { head.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(channels)) { head.append(contentsOf: $0) }
        head.append(Data(count: AudioRawFile.header - head.count))
        try head.write(to: url)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }
    func write(_ block: [[Float]]) throws {
        guard let n = block.first?.count, n > 0 else { return }
        if channelCount == 1 {
            try block[0].withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        } else {
            var inter = [Float](repeating: 0, count: n * channelCount)
            for c in 0..<channelCount {
                let src = block[min(c, block.count - 1)]
                inter.withUnsafeMutableBufferPointer { o in cblas_scopy(Int32(n), src, 1, o.baseAddress! + c, Int32(channelCount)) }
            }
            try inter.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        }
        frames += n
    }
    func close() throws { try handle.synchronize(); try handle.close() }

    /// Copia uma fonte inteira para um arquivo bruto.
    @discardableResult
    static func write(_ reader: AudioBlockReader, to url: URL, progress: ((Double) -> Void)? = nil) throws -> Int {
        let w = try AudioRawWriter(url, sampleRate: reader.sampleRate, channels: min(2, reader.channelCount))
        do {
            while let b = try reader.next() {
                try Task.checkCancellation()
                try w.write(b)
                if reader.totalFrames > 0 { progress?(min(1, Double(w.frames) / Double(reader.totalFrames))) }
            }
            try w.close()
        } catch {
            try? w.close(); try? FileManager.default.removeItem(at: url)
            throw error
        }
        return w.frames
    }
}

// MARK: Transformações em cadeia

/// Mono ↔ estéreo.
final class AudioMixReader: AudioBlockReader {
    private let source: AudioBlockReader
    let channelCount: Int
    init(_ source: AudioBlockReader, channels: Int) { self.source = source; channelCount = channels }
    var sampleRate: Double { source.sampleRate }
    var totalFrames: Int { source.totalFrames }
    func next() throws -> [[Float]]? {
        guard let b = try source.next() else { return nil }
        return Self.mix(b, to: channelCount)
    }
    static func mix(_ b: [[Float]], to n: Int) -> [[Float]] {
        if b.count == n { return b }
        if n == 1 {
            var sum = b[0]
            for c in b.dropFirst() { vDSP_vadd(sum, 1, c, 1, &sum, 1, vDSP_Length(sum.count)) }
            var k = 1 / Float(b.count)
            vDSP_vsmul(sum, 1, &k, &sum, 1, vDSP_Length(sum.count))
            return [sum]
        }
        if b.count == 1 { return [[Float]](repeating: b[0], count: n) }
        return Array(b.prefix(n))
    }
}

/// Reamostragem com o conversor do sistema (qualidade máxima).
final class AudioResampleReader: AudioBlockReader {
    private let source: AudioBlockReader
    private let converter: AVAudioConverter
    private let inFormat: AVAudioFormat, outFormat: AVAudioFormat
    private var ended = false, failure: Error?, produced = 0
    let sampleRate: Double
    var channelCount: Int { source.channelCount }
    let totalFrames: Int

    init(_ source: AudioBlockReader, sampleRate: Double) throws {
        self.source = source; self.sampleRate = sampleRate
        let ch = AVAudioChannelCount(source.channelCount)
        guard let a = AVAudioFormat(standardFormatWithSampleRate: source.sampleRate, channels: ch),
              let b = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: ch),
              let c = AVAudioConverter(from: a, to: b) else { throw AudioStudioError.format("\(Int(sampleRate)) Hz") }
        inFormat = a; outFormat = b; converter = c
        c.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        c.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        c.primeMethod = .normal
        totalFrames = Int((Double(source.totalFrames) * sampleRate / source.sampleRate).rounded())
    }
    func next() throws -> [[Float]]? {
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 16384) else { return nil }
        var err: NSError?
        let status = converter.convert(to: out, error: &err) { [self] _, state in
            if ended { state.pointee = .endOfStream; return nil }
            do {
                guard let b = try source.next(), let buf = AVAudioPCMBuffer.from(b, format: inFormat) else { ended = true; state.pointee = .endOfStream; return nil }
                state.pointee = .haveData
                return buf
            } catch { failure = error; ended = true; state.pointee = .endOfStream; return nil }
        }
        if let failure { throw failure }
        if status == .error { throw err ?? AudioStudioError.format("\(Int(sampleRate)) Hz") }
        return out.frameLength > 0 ? out.blocks : nil
    }
    static func ifNeeded(_ s: AudioBlockReader, _ rate: Double?) throws -> AudioBlockReader {
        guard let rate, rate > 0, abs(rate - s.sampleRate) > 0.5 else { return s }
        return try AudioResampleReader(s, sampleRate: rate)
    }
}

/// Aplica processadores em sequência.
final class AudioChainReader: AudioBlockReader {
    private let source: AudioBlockReader
    private let chain: [AudioProcessor]
    private var finished = false
    init(_ source: AudioBlockReader, _ chain: [AudioProcessor]) { self.source = source; self.chain = chain }
    var sampleRate: Double { source.sampleRate }
    var channelCount: Int { source.channelCount }
    var totalFrames: Int { source.totalFrames }
    func next() throws -> [[Float]]? {
        while !finished {
            if var b = try source.next() {
                for p in chain { b = p.process(b) }
                if !(b.first?.isEmpty ?? true) { return b }
            } else {
                finished = true
                // O final de cada processador ainda passa pelos seguintes.
                var tail = [[Float]](repeating: [], count: channelCount)
                for p in chain {
                    var x = tail[0].isEmpty ? tail : p.process(tail)
                    let end = p.finish()
                    if !end.isEmpty { for c in x.indices { x[c] += end[c] } }
                    tail = x
                }
                return tail[0].isEmpty ? nil : tail
            }
        }
        return nil
    }
}

/// Processador com estado: a saída pode atrasar em relação à entrada; `finish` devolve o resto.
protocol AudioProcessor: AnyObject {
    func process(_ x: [[Float]]) -> [[Float]]
    func finish() -> [[Float]]
}
extension AudioProcessor { func finish() -> [[Float]] { [] } }

extension AVAudioPCMBuffer {
    static func from(_ block: [[Float]], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let n = block.first?.count, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, n))), let data = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        for c in 0..<Int(format.channelCount) { block[min(c, block.count - 1)].withUnsafeBufferPointer { p in if n > 0 { data[c].update(from: p.baseAddress!, count: n) } } }
        return buf
    }
    /// Um vetor por canal (só para formatos float não intercalados).
    var blocks: [[Float]] {
        guard let d = floatChannelData else { return [] }
        return (0..<Int(format.channelCount)).map { Array(UnsafeBufferPointer(start: d[$0], count: Int(frameLength))) }
    }
}

enum AudioTime {
    /// 1:02.35
    static func clock(_ sec: Double, cents: Bool = true) -> String {
        let s = max(0, sec.isFinite ? sec : 0)
        let h = Int(s / 3600), m = Int(s / 60) % 60, x = Int(s) % 60
        let base = h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
        return cents ? base + String(format: ".%02d", Int((s - s.rounded(.down)) * 100)) : base
    }
    static func precise(_ frames: Int, _ rate: Double) -> String {
        let ms = Int((max(0, Double(frames)) / rate * 1000).rounded())
        return String(format: "%d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000)
    }
    /// "1:02.350", "62.35", "1:02:03" → amostras.
    static func parse(_ text: String, _ rate: Double) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var sec = 0.0
        for p in parts {
            guard let v = Double(p), v >= 0, v.isFinite else { return nil }
            sec = sec * 60 + v
        }
        guard sec < 360_000 else { return nil }
        return Int((sec * rate).rounded())
    }
}

enum AudioPaths {
    static var studio: URL { URL.applicationSupportDirectory.appendingPathComponent("AudioStudio", isDirectory: true) }
    static func temp(_ name: String) throws -> URL {
        let dir = URL.temporaryDirectory.appendingPathComponent("audio-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(safe(name))
    }
    static func safe(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        let s = name.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "audio" : String(s.prefix(120))
    }
    static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }
    static func discard(_ url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: dir.lastPathComponent.hasPrefix("audio-") ? dir : url)
    }
}

/// Executa trabalho pesado fora da MainActor, propagando o cancelamento da tarefa que chamou.
func audioDetached<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let t = Task.detached(priority: .userInitiated) { try await work() }
    return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
}
