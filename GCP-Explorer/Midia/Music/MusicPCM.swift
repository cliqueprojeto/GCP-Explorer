import AudioToolbox
import AVFoundation
import Foundation

enum MusicFormatError: LocalizedError {
    case unsupported(String), corrupt(String), empty
    var errorDescription: String? {
        switch self {
        case .unsupported(let f): L("O iPadOS não toca arquivos {0}. Converta a faixa para FLAC, M4A ou MP3.", f)
        case .corrupt(let f): L("O arquivo está danificado ou não é áudio válido: {0}.", f)
        case .empty: L("A faixa não tem áudio.")
        }
    }
}

/// Áudio decodificado em estéreo float, na taxa do próprio arquivo.
protocol MusicPCMSource: AnyObject {
    var sampleRate: Double { get }
    var length: Int64 { get }
    var channels: Int { get }
    func seek(to frame: Int64) throws
    /// Quadros lidos; 0 = fim.
    func read(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int) throws -> Int
}

enum MusicDecoder {
    static func open(_ url: URL) throws -> MusicPCMSource {
        let name = url.lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        // Ogg/Opus: o demuxer próprio não depende da versão do sistema.
        if let head = try? FileHandle(forReadingFrom: url).read(upToCount: 4), head == Data("OggS".utf8) {
            if let opus = try OggOpusSource(url: url) { return opus }
        }
        do { return try AudioFileSource(url: url) }
        catch let e as MusicFormatError { throw e }
        catch {
            let ext = url.pathExtension.lowercased()
            if ["wma", "ape", "wv", "mpc", "ogg", "oga", "spx", "mka"].contains(ext) { throw MusicFormatError.unsupported(ext.uppercased()) }
            throw MusicFormatError.corrupt(name)
        }
    }

    /// Mono na taxa pedida (detecção de acordes). Cancelável.
    static func mono(_ url: URL, rate: Double, progress: (Double) -> Void = { _ in }) throws -> [Float] {
        let src = try open(url)
        var out: [Float] = []
        out.reserveCapacity(Int(Double(src.length) / src.sampleRate * rate) + 4096)
        let l = MusicFloats(8192), r = MusicFloats(8192)
        let conv = src.sampleRate == rate ? nil : try MusicResampler(from: src.sampleRate, to: rate)
        var blocks = 0
        while true {
            try Task.checkCancellation()
            let n: Int
            if let conv { n = try conv.pull(l.p, r.p, count: 8192) { try src.read($0, $1, count: $2) } }
            else { n = try src.read(l.p, r.p, count: 8192) }
            if n == 0 { break }
            for i in 0..<n { out.append(0.5 * (l.p[i] + r.p[i])) }
            blocks += 1
            if blocks % 32 == 0 { progress(min(1, Double(out.count) / rate / max(1, Double(src.length) / src.sampleRate))) }
        }
        return out
    }
}

/// Tudo o que o AVFoundation decodifica: MP3, AAC, ALAC, FLAC, WAV, AIFF, CAF, AMR, AC-3…
final class AudioFileSource: MusicPCMSource {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    let sampleRate: Double, length: Int64, channels: Int
    init(url: URL) throws {
        file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let f = file.processingFormat
        sampleRate = f.sampleRate; length = file.length; channels = Int(f.channelCount)
        guard sampleRate > 0, channels > 0, let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 8192) else { throw MusicFormatError.corrupt(url.lastPathComponent) }
        buffer = b
    }
    func seek(to frame: Int64) throws { file.framePosition = max(0, min(length, frame)) }
    func read(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int) throws -> Int {
        guard file.framePosition < length, count > 0 else { return 0 }
        buffer.frameLength = 0
        try file.read(into: buffer, frameCount: AVAudioFrameCount(min(count, 8192)))
        let n = Int(buffer.frameLength)
        guard n > 0, let d = buffer.floatChannelData else { return 0 }
        MusicDownmix.stereo(d, channels: channels, frames: n, l, r)
        return n
    }
}

enum MusicDownmix {
    static func stereo(_ d: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames n: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        let bytes = n * MemoryLayout<Float>.size
        memcpy(l, d[0], bytes)
        memcpy(r, channels > 1 ? d[1] : d[0], bytes)
        guard channels > 2 else { return }
        // 5.1 (L R C LFE Ls Rs); com 4 canais, traseiros em 2 e 3. Ganho total ≤ 1.
        let k: Float = 0.7071, norm: Float = 1 / (1 + 2 * k)
        for i in 0..<n {
            let c: Float = channels == 4 ? 0 : d[2][i]
            let sl: Float = channels == 4 ? d[2][i] : (channels >= 6 ? d[4][i] : 0), sr: Float = channels == 4 ? d[3][i] : (channels >= 6 ? d[5][i] : 0)
            l[i] = (l[i] + k * c + k * sl) * norm
            r[i] = (r[i] + k * c + k * sr) * norm
        }
    }
}

/// Reamostragem contínua: a entrada é puxada por um bloco, então duas faixas de mesma taxa
/// atravessam o mesmo filtro e emendam sem intervalo.
final class MusicResampler {
    let from: Double, to: Double
    private let conv: AVAudioConverter
    private let input: AVAudioPCMBuffer, output: AVAudioPCMBuffer
    private var ended = false, have = 0, taken = 0
    init(from: Double, to: Double) throws {
        self.from = from; self.to = to
        guard let a = AVAudioFormat(standardFormatWithSampleRate: from, channels: 2), let b = AVAudioFormat(standardFormatWithSampleRate: to, channels: 2),
              let c = AVAudioConverter(from: a, to: b),
              let i = AVAudioPCMBuffer(pcmFormat: a, frameCapacity: 8192), let o = AVAudioPCMBuffer(pcmFormat: b, frameCapacity: 2048) else { throw MusicFormatError.empty }
        c.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        conv = c; input = i; output = o
    }
    func pull(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int,
              read: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) throws -> Int) throws -> Int {
        // O conversor enche o buffer inteiro; o que sobra fica para a próxima chamada.
        if taken == have {
            if ended { return 0 }
            try convert(read)
        }
        let n = min(count, have - taken)
        if n > 0, let d = output.floatChannelData {
            memcpy(l, d[0] + taken, n * MemoryLayout<Float>.size); memcpy(r, d[1] + taken, n * MemoryLayout<Float>.size)
        }
        taken += n
        return n
    }
    private func convert(_ read: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) throws -> Int) throws {
        var failure: Error?, problem: NSError?
        let status = withoutActuallyEscaping(read) { read in
            conv.convert(to: output, error: &problem) { want, state in
                guard let d = self.input.floatChannelData else { state.pointee = .endOfStream; return nil }
                do {
                    let n = try read(d[0], d[1], min(8192, max(1, Int(want))))
                    if n == 0 { state.pointee = .endOfStream; return nil }
                    self.input.frameLength = AVAudioFrameCount(n)
                    state.pointee = .haveData
                    return self.input
                } catch { failure = error; state.pointee = .endOfStream; return nil }
            }
        }
        if let failure { throw failure }
        if status == .error { throw problem ?? MusicFormatError.empty }
        if status == .endOfStream { ended = true }
        have = Int(output.frameLength); taken = 0
        if have == 0 { ended = true }
    }
}

/// Ogg Opus: lê as páginas, monta os pacotes e decodifica com o Opus do sistema.
final class OggOpusSource: MusicPCMSource {
    let sampleRate = 48000.0
    let length: Int64
    let channels: Int
    private let data: Data
    private var packets: [[Range<Int>]] = []
    private let frame: Int
    private let preSkip: Int
    private let gain: Float
    private let conv: AVAudioConverter
    private let out: AVAudioPCMBuffer
    private var nextPacket = 0
    private var skip: Int
    private var position: Int64 = 0
    private var pending = 0, offset = 0

    /// nil quando o Ogg não contém Opus (ex.: Vorbis).
    init?(url: URL) throws {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        var pk: [[Range<Int>]] = [], cur: [Range<Int>] = [], granule: Int64 = 0, serial: UInt32?
        var p = 0
        while p + 27 <= d.count, d[p] == 0x4f, d[p + 1] == 0x67, d[p + 2] == 0x67, d[p + 3] == 0x53 {
            let segs = Int(d[p + 26]), s = d.musicLE32(p + 14)
            var body = p + 27 + segs
            guard body <= d.count else { break }
            if serial == nil { serial = s }
            let mine = s == serial
            if mine {
                if d[p + 5] & 1 == 0 { cur = [] }
                let g = Int64(bitPattern: UInt64(d.musicLE32(p + 6)) | UInt64(d.musicLE32(p + 10)) << 32)
                if g > 0 { granule = g }
            }
            for i in 0..<segs {
                let len = Int(d[p + 27 + i])
                guard body + len <= d.count else { break }
                if mine {
                    if len > 0 {
                        if let last = cur.last, last.upperBound == body { cur[cur.count - 1] = last.lowerBound..<(body + len) } else { cur.append(body..<(body + len)) }
                    }
                    if len < 255 { if !cur.isEmpty { pk.append(cur) }; cur = [] }
                }
                body += len
            }
            p = body
            if pk.count == 1 {
                let h = pk[0].reduce(into: Data()) { $0.append(d.subdata(in: $1)) }
                guard h.starts(with: Data("OpusHead".utf8)) else { return nil }
            }
        }
        guard pk.count > 2 else { return nil }
        let head = pk[0].reduce(into: Data()) { $0.append(d.subdata(in: $1)) }
        guard head.count >= 19, head.starts(with: Data("OpusHead".utf8)) else { return nil }
        let ch = Int(head[9])
        guard head[18] == 0, ch == 1 || ch == 2 else { throw MusicFormatError.unsupported("Opus multicanal") }
        packets = Array(pk.dropFirst(2))
        frame = Self.duration(d, packets[0])
        // O conversor do sistema exige pacotes de duração fixa.
        let first = frame
        guard first > 0, !packets.dropLast().contains(where: { OggOpusSource.duration(d, $0) != first }) else { throw MusicFormatError.unsupported("Opus com pacotes de duração variável") }
        data = d; channels = ch
        preSkip = Int(head[10]) | Int(head[11]) << 8
        skip = preSkip
        gain = powf(10, Float(Int16(bitPattern: UInt16(head[16]) | UInt16(head[17]) << 8)) / 256 / 20)
        let total = Int64(packets.count * frame)
        length = max(0, (granule > 0 ? min(granule, total) : total) - Int64(preSkip))
        var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                               mFramesPerPacket: UInt32(frame), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 0, mReserved: 0)
        guard let a = AVAudioFormat(streamDescription: &asbd), let b = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(ch)),
              let c = AVAudioConverter(from: a, to: b), let o = AVAudioPCMBuffer(pcmFormat: b, frameCapacity: AVAudioFrameCount(frame)) else { throw MusicFormatError.unsupported("Opus") }
        c.primeMethod = .none
        conv = c; out = o
    }

    /// Duração do pacote em amostras de 48 kHz, pelo byte TOC (RFC 6716).
    private static func duration(_ d: Data, _ packet: [Range<Int>]) -> Int {
        guard let first = packet.first else { return 0 }
        let toc = d[first.lowerBound], config = Int(toc >> 3)
        let one: Int
        if config < 12 { one = [480, 960, 1920, 2880][config & 3] } else if config < 16 { one = [480, 960][config & 1] } else { one = [120, 240, 480, 960][config & 3] }
        switch toc & 3 {
        case 0: return one
        case 1, 2: return 2 * one
        default:
            let n = first.count > 1 ? d[first.lowerBound + 1] : (packet.count > 1 ? d[packet[1].lowerBound] : 1)
            return Int(n & 63) * one
        }
    }

    func seek(to frame: Int64) throws {
        let target = max(0, min(length, frame))
        let abs = target + Int64(preSkip)
        // 80 ms de preparação para o decodificador convergir.
        let start = max(0, Int(abs - 3840) / self.frame)
        conv.reset()
        nextPacket = start
        skip = Int(abs) - start * self.frame
        position = target; pending = 0; offset = 0
    }

    private func decode() throws -> Bool {
        guard nextPacket < packets.count else { return false }
        let bytes = packets[nextPacket].reduce(into: Data()) { $0.append(data.subdata(in: $1)) }
        nextPacket += 1
        let comp = AVAudioCompressedBuffer(format: conv.inputFormat, packetCapacity: 1, maximumPacketSize: max(1, bytes.count))
        bytes.withUnsafeBytes { if let b = $0.baseAddress { memcpy(comp.data, b, bytes.count) } }
        comp.byteLength = UInt32(bytes.count); comp.packetCount = 1
        comp.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(bytes.count))
        var fed = false, problem: NSError?
        out.frameLength = 0
        let status = conv.convert(to: out, error: &problem) { _, state in
            if fed { state.pointee = .noDataNow; return nil }
            fed = true; state.pointee = .haveData; return comp
        }
        if status == .error { throw problem ?? MusicFormatError.corrupt("Opus") }
        pending = Int(out.frameLength); offset = 0
        return true
    }

    func read(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int) throws -> Int {
        var done = 0
        let want = Int(min(Int64(count), length - position))
        while done < want {
            if offset >= pending { if try !decode() { break }; if pending == 0 { continue } }
            if skip > 0 { let s = min(skip, pending - offset); skip -= s; offset += s; continue }
            guard let d = out.floatChannelData else { break }
            let n = min(want - done, pending - offset), other = channels > 1 ? d[1] : d[0]
            for i in 0..<n { l[done + i] = d[0][offset + i] * gain; r[done + i] = other[offset + i] * gain }
            offset += n; done += n
        }
        position += Int64(done)
        return done
    }
}

extension Data {
    func musicLE32(_ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= count else { return 0 }
        let s = startIndex + o
        return UInt32(self[s]) | UInt32(self[s + 1]) << 8 | UInt32(self[s + 2]) << 16 | UInt32(self[s + 3]) << 24
    }
    func musicBE32(_ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= count else { return 0 }
        let s = startIndex + o
        return UInt32(self[s]) << 24 | UInt32(self[s + 1]) << 16 | UInt32(self[s + 2]) << 8 | UInt32(self[s + 3])
    }
}
