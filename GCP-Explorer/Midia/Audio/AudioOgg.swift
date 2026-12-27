import AVFoundation
import Foundation

/// Contêiner Ogg (RFC 3533): leitura sequencial de pacotes e escrita de páginas.
final class AudioOggDemuxer {
    struct Packet { var data: Data; var granule: Int64; var last: Bool }
    private let data: Data
    private var pos = 0
    private var serial: UInt32?
    private var partial = Data(), queue: [Packet] = [], qi = 0
    private(set) var finished = false

    init(_ data: Data) { self.data = data }

    /// Granule da última página do primeiro fluxo (duração total).
    static func lastGranule(_ data: Data) -> Int64 {
        var i = data.count - 27
        let low = max(0, data.count - 70_000)
        while i >= low {
            if data[data.startIndex + i] == 0x4f, isPage(data, i) {
                let g = Int64(bitPattern: u64(data, i + 6))
                if g >= 0 { return g }
            }
            i -= 1
        }
        return 0
    }
    private static func isPage(_ d: Data, _ i: Int) -> Bool {
        let s = d.startIndex + i
        return i + 27 <= d.count && d[s] == 0x4f && d[s + 1] == 0x67 && d[s + 2] == 0x67 && d[s + 3] == 0x53 && d[s + 4] == 0
    }
    private static func u32(_ d: Data, _ i: Int) -> UInt32 { d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt32.self) } }
    private static func u64(_ d: Data, _ i: Int) -> UInt64 { d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt64.self) } }

    func next() -> Packet? {
        while qi >= queue.count {
            if finished { return nil }
            queue.removeAll(keepingCapacity: true); qi = 0
            readPage()
        }
        defer { qi += 1 }
        return queue[qi]
    }

    private func readPage() {
        // Procura a próxima página (tolera lixo e trechos corrompidos).
        while pos + 27 <= data.count, !Self.isPage(data, pos) { pos += 1 }
        guard pos + 27 <= data.count else { finished = true; return }
        let s = data.startIndex + pos
        let flags = data[s + 5], granule = Int64(bitPattern: Self.u64(data, pos + 6)), number = Self.u32(data, pos + 14), count = Int(data[s + 26])
        guard pos + 27 + count <= data.count else { finished = true; return }
        let lacing = Array(data[(s + 27)..<(s + 27 + count)])
        var body = pos + 27 + count
        let size = lacing.reduce(0) { $0 + Int($1) }
        if serial == nil { serial = number }
        guard serial == number else { pos = body + size; return }
        if flags & 1 == 0 { partial = Data() }
        var packets: [Data] = []
        for l in lacing {
            let end = min(data.count, body + Int(l))
            partial.append(data[(data.startIndex + body)..<(data.startIndex + end)])
            body = end
            if l < 255 { packets.append(partial); partial = Data() }
        }
        pos = body
        let eos = flags & 4 != 0
        for (i, p) in packets.enumerated() { queue.append(Packet(data: p, granule: i == packets.count - 1 ? granule : -1, last: eos && i == packets.count - 1)) }
        if eos || pos >= data.count { finished = true }
    }
}

final class AudioOggMuxer {
    private let handle: FileHandle, serial = UInt32.random(in: 1...UInt32.max)
    private var sequence: UInt32 = 0
    private var lacing: [UInt8] = [], body = Data(), granule: Int64 = 0, bos = true
    init(_ url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }
    private static let crc: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04c1_1db7 : r << 1 }
        return r
    }
    /// `flush` encerra a página depois do pacote (obrigatório nos cabeçalhos).
    func write(_ packet: Data, granule g: Int64, flush: Bool = false, last: Bool = false) throws {
        let need = packet.count / 255 + 1
        if !lacing.isEmpty, lacing.count + need > 255 { try page(last: false) }
        guard need <= 255 else {
            // Pacote maior que uma página (capa nos comentários): continua nas seguintes.
            var left = packet, first = true
            while !left.isEmpty || first {
                let chunk = left.prefix(255 * 255)
                let whole = chunk.count == left.count && left.count < 255 * 255
                body = Data(chunk)
                lacing = [UInt8](repeating: 255, count: chunk.count / 255) + (whole ? [UInt8(chunk.count % 255)] : [])
                granule = whole ? g : -1
                try page(last: last && whole, continued: !first)
                first = false
                left = Data(left.dropFirst(chunk.count))
                if whole { return }
            }
            lacing = [0]; body = Data(); granule = g
            try page(last: last, continued: true)
            return
        }
        lacing += [UInt8](repeating: 255, count: need - 1) + [UInt8(packet.count % 255)]
        body.append(packet); granule = g
        if flush || last || body.count > 4000 || lacing.count >= 50 { try page(last: last) }
    }
    private func page(last: Bool, continued: Bool = false) throws {
        var p = Data("OggS".utf8)
        p.append(0)
        p.append((continued ? 1 : 0) | (bos ? 2 : 0) | (last ? 4 : 0))
        withUnsafeBytes(of: granule.littleEndian) { p.append(contentsOf: $0) }
        withUnsafeBytes(of: serial.littleEndian) { p.append(contentsOf: $0) }
        withUnsafeBytes(of: sequence.littleEndian) { p.append(contentsOf: $0) }
        p.append(contentsOf: [0, 0, 0, 0])
        p.append(UInt8(lacing.count))
        p.append(contentsOf: lacing)
        p.append(body)
        var c: UInt32 = 0
        for b in p { c = (c << 8) ^ Self.crc[Int((c >> 24) ^ UInt32(b))] }
        p.withUnsafeMutableBytes { $0.storeBytes(of: c.littleEndian, toByteOffset: 22, as: UInt32.self) }
        try handle.write(contentsOf: p)
        sequence += 1; bos = false
        lacing = []; body = Data()
    }
    func close() throws { try handle.close() }
}

// MARK: Opus

enum AudioOpusPacket {
    /// Amostras (a 48 kHz) de um pacote, pelo byte TOC (RFC 6716 §3.1).
    static func frames(_ d: Data) -> Int {
        guard let toc = d.first else { return 0 }
        let cfg = Int(toc >> 3)
        let size: Int
        switch cfg {
        case 0..<12: size = [480, 960, 1920, 2880][cfg & 3]
        case 12..<16: size = [480, 960][cfg & 1]
        default: size = [120, 240, 480, 960][cfg & 3]
        }
        let n: Int
        switch toc & 3 { case 0: n = 1; case 1, 2: n = 2; default: n = d.count > 1 ? Int(d[d.startIndex + 1] & 63) : 0 }
        return n * size
    }
    /// Separa os quadros de um pacote (códigos 0–3) em pacotes de um quadro só: o decodificador
    /// do sistema exige duração fixa e o WhatsApp mistura pacotes de 1 a 3 quadros.
    static func split(_ d: Data) -> [Data] {
        let b = [UInt8](d)
        guard let toc = b.first else { return [] }
        let head = toc & 0xfc, code = toc & 3
        func pack(_ a: Int, _ n: Int) -> Data { Data([head] + b[a..<min(b.count, a + n)]) }
        if code == 0 { return [d] }
        if code == 1 { let n = (b.count - 1) / 2; return [pack(1, n), pack(1 + n, n)] }
        func length(_ i: inout Int) -> Int? {
            guard i < b.count else { return nil }
            let v = Int(b[i]); i += 1
            if v < 252 { return v }
            guard i < b.count else { return nil }
            defer { i += 1 }
            return v + 4 * Int(b[i])
        }
        if code == 2 {
            var i = 1
            guard let n = length(&i), i + n <= b.count else { return [] }
            return [pack(i, n), pack(i + n, b.count - i - n)]
        }
        guard b.count > 1 else { return [] }
        let m = Int(b[1] & 63), vbr = b[1] & 0x80 != 0, padded = b[1] & 0x40 != 0
        var i = 2, end = b.count
        if padded {
            while i < b.count { let p = Int(b[i]); i += 1; end -= p == 255 ? 254 : p; if p < 255 { break } }
        }
        guard m > 0, end >= i else { return [] }
        var sizes: [Int] = []
        if vbr {
            for _ in 0..<(m - 1) { guard let n = length(&i) else { return [] }; sizes.append(n) }
            sizes.append(end - i - sizes.reduce(0, +))
        } else { sizes = [Int](repeating: (end - i) / m, count: m) }
        guard sizes.allSatisfy({ $0 >= 0 }) else { return [] }
        var out: [Data] = []
        for n in sizes { guard i + n <= end else { break }; out.append(pack(i, n)); i += n }
        return out
    }
}

/// Decodifica pacotes Opus soltos (de Ogg ou Matroska) com o codec do sistema.
final class AudioOpusDecoder {
    private var converter: AVAudioConverter?
    private var input: AVAudioFormat?, output: AVAudioFormat
    private var size = 0
    let channels: Int
    init(channels: Int) throws {
        self.channels = channels
        guard let f = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(channels)) else { throw AudioStudioError.format("Opus") }
        output = f
    }
    private func prepare(_ n: Int) throws {
        guard n != size else { return }
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: UInt32(n), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        guard let f = AVAudioFormat(streamDescription: &d), let c = AVAudioConverter(from: f, to: output) else { throw AudioStudioError.format("Opus") }
        c.primeMethod = .none
        input = f; converter = c; size = n
    }
    func decode(_ packet: Data) throws -> [[Float]] {
        var out = [[Float]](repeating: [], count: channels)
        for frame in AudioOpusPacket.split(packet) {
            let n = AudioOpusPacket.frames(frame)
            guard n > 0 else { continue }
            try prepare(n)
            guard let converter, let input, let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(n)) else { continue }
            let comp = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: max(1, frame.count))
            frame.withUnsafeBytes { comp.data.copyMemory(from: $0.baseAddress!, byteCount: frame.count) }
            comp.byteLength = UInt32(frame.count); comp.packetCount = 1
            comp.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(frame.count))
            var given = false, err: NSError?
            let st = converter.convert(to: pcm, error: &err) { _, s in
                if given { s.pointee = .noDataNow; return nil }
                given = true; s.pointee = .haveData
                return comp
            }
            let got = st == .error ? 0 : Int(pcm.frameLength)
            let b = pcm.blocks
            for c in 0..<channels {
                if got > 0 { out[c] += b[c] }
                // Quadro perdido ou vazio (DTX): silêncio, para não perder o sincronismo.
                if got < n { out[c] += [Float](repeating: 0, count: n - got) }
            }
        }
        return out
    }
}

final class AudioOggOpusReader: AudioBlockReader {
    private let demux: AudioOggDemuxer, decoder: AudioOpusDecoder
    private let gain: Float
    private var skip: Int, left: Int
    let channelCount: Int, sampleRate = 48000.0, totalFrames: Int
    private(set) var comments: [String: String] = [:]
    private(set) var cover: Data?

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        demux = AudioOggDemuxer(data)
        guard let head = demux.next()?.data, head.count >= 19, head.prefix(8) == Data("OpusHead".utf8) else { throw AudioStudioError.decode(url.lastPathComponent) }
        let h = [UInt8](head)
        guard h[9] == 1 || h[9] == 2 else { throw AudioStudioError.format("Opus \(h[9])ch") }
        channelCount = Int(h[9])
        skip = Int(h[10]) | Int(h[11]) << 8
        let g = Int16(bitPattern: UInt16(h[16]) | UInt16(h[17]) << 8)
        gain = Float(audioGain(Double(g) / 256))
        decoder = try AudioOpusDecoder(channels: channelCount)
        if let tags = demux.next()?.data, tags.prefix(8) == Data("OpusTags".utf8) { (comments, cover) = AudioTags.vorbisComments(tags.dropFirst(8)) }
        let total = Int(AudioOggDemuxer.lastGranule(data)) - skip
        totalFrames = max(0, total)
        left = total > 0 ? total : Int.max
    }
    func next() throws -> [[Float]]? {
        guard left > 0 else { return nil }
        var out = [[Float]](repeating: [], count: channelCount)
        while out[0].count < 9600, let p = demux.next() {
            if p.data.isEmpty { continue }
            let b = try decoder.decode(p.data)
            for c in out.indices { out[c] += b[c] }
        }
        guard !out[0].isEmpty else { return nil }
        let k = min(skip, out[0].count)
        skip -= k
        let n = min(left, out[0].count - k)
        left -= n
        if n == 0 { return try next() }
        return out.map { ch in
            let part = ch[k..<(k + n)]
            return gain == 1 ? Array(part) : part.map { $0 * gain }
        }
    }
}

/// Codifica Ogg Opus (o mesmo formato das mensagens de voz do WhatsApp).
enum AudioOpusEncoder {
    static func write(_ source: AudioBlockReader, to url: URL, kbps: Int, voice: Bool, tags: AudioTags, progress: ((Double) -> Void)?) throws {
        let src = try AudioResampleReader.ifNeeded(AudioMixReader(source, channels: min(2, source.channelCount)), 48000)
        let ch = src.channelCount
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(ch)) else { throw AudioStudioError.format("Opus") }
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &d), let conv = AVAudioConverter(from: pcm, to: opus) else { throw AudioStudioError.format("Opus") }
        conv.bitRate = max(6000, min(kbps * 1000, ch == 1 ? 256_000 : 510_000))
        conv.bitRateStrategy = AVAudioBitRateStrategy_Variable
        let preSkip = 312
        let mux = try AudioOggMuxer(url)
        do {
            var head = Data("OpusHead".utf8)
            head.append(contentsOf: [1, UInt8(ch), UInt8(preSkip & 255), UInt8(preSkip >> 8)])
            withUnsafeBytes(of: UInt32(source.sampleRate).littleEndian) { head.append(contentsOf: $0) }
            head.append(contentsOf: [0, 0, 0])
            try mux.write(head, granule: 0, flush: true)
            try mux.write(Data("OpusTags".utf8) + tags.vorbisBlock(vendor: "GCP Explorer"), granule: 0, flush: true)
            var ended = false, failure: Error?, fed = 0
            var granule: Int64 = 0, held: Data?
            func emit(_ p: Data?, last: Bool) throws {
                if let h = held {
                    granule += Int64(AudioOpusPacket.frames(h))
                    try mux.write(h, granule: last ? min(granule, Int64(fed + preSkip)) : granule, last: last)
                }
                held = p
            }
            while true {
                try Task.checkCancellation()
                let out = AVAudioCompressedBuffer(format: opus, packetCapacity: 32, maximumPacketSize: conv.maximumOutputPacketSize)
                var err: NSError?
                let st = conv.convert(to: out, error: &err) { _, s in
                    if ended { s.pointee = .endOfStream; return nil }
                    do {
                        guard let b = try src.next(), let buf = AVAudioPCMBuffer.from(b, format: pcm) else { ended = true; s.pointee = .endOfStream; return nil }
                        fed += b[0].count; s.pointee = .haveData
                        return buf
                    } catch { failure = error; ended = true; s.pointee = .endOfStream; return nil }
                }
                if let failure { throw failure }
                if st == .error { throw err ?? AudioStudioError.encode("Opus") }
                if let desc = out.packetDescriptions {
                    for i in 0..<Int(out.packetCount) {
                        let p = desc[i]
                        // O último pacote só pode passar do fim uma vez: o resto é atraso do codificador.
                        try emit(Data(bytes: out.data.advanced(by: Int(p.mStartOffset)), count: Int(p.mDataByteSize)), last: false)
                    }
                }
                if src.totalFrames > 0 { progress?(min(1, Double(fed) / Double(src.totalFrames))) }
                if st == .endOfStream || (out.packetCount == 0 && ended) { break }
            }
            guard fed > 0 else { throw AudioStudioError.empty }
            try emit(nil, last: true)
            try mux.close()
        } catch { try? mux.close(); try? FileManager.default.removeItem(at: url); throw error }
    }
}

// MARK: Matroska / WebM (só a faixa de áudio Opus)

/// O sistema não abre .webm/.mkv; daqui sai a faixa Opus (downloads e gravações de navegador).
final class AudioMatroskaOpusReader: AudioBlockReader {
    private let d: Data
    private var pos = 0, track: UInt64 = 0
    private var decoder: AudioOpusDecoder!
    private var skip = 0
    private(set) var channelCount = 2
    let sampleRate = 48000.0
    private(set) var totalFrames = 0
    private var scale = 1_000_000.0

    init(_ url: URL) throws {
        d = try Data(contentsOf: url, options: .alwaysMapped)
        guard d.prefix(4) == Data([0x1a, 0x45, 0xdf, 0xa3]) else { throw AudioStudioError.decode(url.lastPathComponent) }
        var ms = 0.0
        // Entra em Segment; lê Info e Tracks; para no primeiro Cluster.
        while let (id, size, body) = element(at: pos) {
            if id == 0x1853_8067 { pos = body; continue }
            if id == 0x1f43_b675 { break }
            let end = min(d.count, size < 0 ? d.count : body + size)
            if id == 0x1549_a966 {
                each(body, end) { i, a, z in if i == 0x2ad7b1 { scale = Double(uint(a, z)) } else if i == 0x4489 { ms = float(a, z) } }
            } else if id == 0x1654_ae6b {
                each(body, end) { i, a, z in
                    guard i == 0xae, track == 0 else { return }
                    var number: UInt64 = 0, codec = "", ch = 1, priv = 0..<0
                    each(a, z) { j, b, e in
                        switch j {
                        case 0xd7: number = uint(b, e)
                        case 0x86: codec = String(decoding: d[(d.startIndex + b)..<(d.startIndex + e)], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
                        case 0x63a2: priv = b..<e
                        case 0xe1: each(b, e) { k, x, y in if k == 0x9f { ch = Int(uint(x, y)) } }
                        default: break
                        }
                    }
                    if codec == "A_OPUS", (1...2).contains(ch) {
                        track = number; channelCount = ch
                        if priv.count >= 12 { let s = d.startIndex + priv.lowerBound; skip = Int(d[s + 10]) | Int(d[s + 11]) << 8 }
                    }
                }
            }
            pos = end
        }
        guard track != 0 else { throw AudioStudioError.decode(url.lastPathComponent) }
        totalFrames = Int(ms * scale / 1e9 * 48000)
        decoder = try AudioOpusDecoder(channels: channelCount)
    }
    private func byte(_ i: Int) -> UInt8 { d[d.startIndex + i] }
    private func element(at p: Int) -> (id: UInt32, size: Int, body: Int)? {
        guard p + 2 <= d.count, byte(p) != 0 else { return nil }
        let n = byte(p).leadingZeroBitCount + 1
        guard n <= 4, p + n < d.count else { return nil }
        var id: UInt32 = 0
        for i in 0..<n { id = id << 8 | UInt32(byte(p + i)) }
        guard let (s, m) = vint(p + n) else { return nil }
        return (id, s, p + n + m)
    }
    private func vint(_ p: Int) -> (Int, Int)? {
        guard p < d.count, byte(p) != 0 else { return nil }
        let n = byte(p).leadingZeroBitCount + 1
        guard p + n <= d.count else { return nil }
        var v = UInt64(byte(p)) & (UInt64(1) << (8 - UInt64(n)) - 1), ones = v == (UInt64(1) << (8 - UInt64(n)) - 1)
        for i in 1..<max(1, n) { let b = byte(p + i); v = v << 8 | UInt64(b); if b != 255 { ones = false } }
        return (ones ? -1 : Int(clamping: v), n)
    }
    private func each(_ a: Int, _ z: Int, _ f: (UInt32, Int, Int) -> Void) {
        var p = a
        while p < z, let (id, size, body) = element(at: p), size >= 0, body + size <= z { f(id, body, body + size); p = body + size }
    }
    private func uint(_ a: Int, _ z: Int) -> UInt64 { var v: UInt64 = 0; for i in a..<min(z, a + 8) { v = v << 8 | UInt64(byte(i)) }; return v }
    private func float(_ a: Int, _ z: Int) -> Double { z - a == 4 ? Double(Float(bitPattern: UInt32(uint(a, z)))) : Double(bitPattern: uint(a, z)) }

    func next() throws -> [[Float]]? {
        var out = [[Float]](repeating: [], count: channelCount)
        while out[0].count < 9600, let (id, size, body) = element(at: pos) {
            if id == 0x1f43_b675 || id == 0xa0 || id == 0x1853_8067 { pos = body; continue } // Cluster, BlockGroup
            guard size >= 0 else { break }
            let end = min(d.count, body + size)
            pos = end
            guard id == 0xa3 || id == 0xa1, let (t, n) = vint(body), UInt64(t) == track, body + n + 3 < end else { continue }
            let flags = byte(body + n + 2)
            guard flags & 0x06 == 0 else { continue } // sem entrelaçamento (padrão para Opus)
            let b = try decoder.decode(Data(d[(d.startIndex + body + n + 3)..<(d.startIndex + end)]))
            for c in out.indices { out[c] += b[c] }
        }
        guard !out[0].isEmpty else { return nil }
        let k = min(skip, out[0].count)
        skip -= k
        if k == out[0].count { return try next() }
        return k == 0 ? out : out.map { Array($0.dropFirst(k)) }
    }
}
