import AVFoundation
import Compression
import CryptoKit
import Foundation
import VideoToolbox

/// Abre arquivos que o iPadOS não toca direto: MKV/WebM com H.264, HEVC ou AV1 viram um MP4 em cache, sem recodificar a imagem.
enum MediaCompat {
    struct Subtitle: Equatable { let name, language: String; let url: URL }

    /// Endereço que o AVFoundation consegue abrir. Converte MKV/WebM (uma vez) ou explica por que não dá.
    static func playableURL(for url: URL) async throws -> URL { try await playableURL(for: url) { _ in } }
    static func playableURL(for url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if isMatroska(url) { return try await MatroskaCache.shared.convert(url, progress: progress) }
        let asset = AVURLAsset(url: url)
        if (try? await asset.load(.isPlayable)) == true { return url }
        throw FilmFailure.message(reason(url))
    }
    static func isMatroska(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 4)) == Data([0x1A, 0x45, 0xDF, 0xA3])
    }
    private static func reason(_ url: URL) -> String {
        let ext = url.pathExtension.uppercased()
        guard FileManager.default.fileExists(atPath: url.path) else { return L("Arquivo não encontrado: {0}", url.lastPathComponent) }
        if ["AVI", "WMV", "FLV", "MPG", "MPEG", "VOB", "TS", "M2TS", "MTS", "RMVB", "ASF", "OGV", "DIVX"].contains(ext) {
            return L("O iPadOS não abre vídeos {0}. Converta para MP4 (H.264 ou HEVC) e importe de novo.", ext)
        }
        return L("O iPadOS não conseguiu abrir “{0}”. O arquivo pode estar incompleto ou usar um codec não suportado.", url.lastPathComponent)
    }

    static func cached(_ url: URL) throws -> URL {
        let v = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = "\(url.lastPathComponent)|\(v.fileSize ?? 0)|\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appendingPathComponent("MediaCompat", isDirectory: true).appendingPathComponent(hash + ".mp4")
    }
    /// Legendas de texto que vieram dentro do MKV (disponíveis depois da conversão).
    static func subtitles(for url: URL) -> [Subtitle] {
        guard isMatroska(url), let base = try? cached(url).deletingPathExtension() else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: base.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(base.lastPathComponent + ".") && $0.pathExtension == "srt" }.sorted { $0.path < $1.path }.map {
            let p = $0.lastPathComponent.components(separatedBy: "."), lang = p.count > 3 ? p[2] : "und"
            let name = p.count > 4 ? (p[3].removingPercentEncoding ?? "") : ""
            return Subtitle(name: name.isEmpty ? (Locale.current.localizedString(forLanguageCode: lang) ?? lang) : name, language: lang, url: $0)
        }
    }
    /// Aviso sobre o que ficou de fora na conversão (ex.: som DTS).
    static func note(for url: URL) -> String? {
        guard isMatroska(url), let u = try? cached(url).deletingPathExtension().appendingPathExtension("txt") else { return nil }
        return try? String(contentsOf: u, encoding: .utf8)
    }
}

private actor MatroskaCache {
    static let shared = MatroskaCache()
    private var running: [URL: Task<URL, Error>] = [:]
    func convert(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let out = try MediaCompat.cached(url)
        if FileManager.default.fileExists(atPath: out.path) { return out }
        if let t = running[out] { return try await t.value }
        let t = Task.detached(priority: .userInitiated) { () throws -> URL in
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            let file = try MatroskaFile(url)
            try FilmEngine.room(for: file.size, at: out.deletingLastPathComponent())
            try await MatroskaRemux(file, name: url.lastPathComponent).write(to: out, progress: progress)
            return out
        }
        running[out] = t
        defer { running[out] = nil }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }
}

// MARK: Leitura do contêiner

private final class MatroskaFile {
    struct Sample { var offset: Int64; var size: Int; var pts: Double; var key: Bool; var duration: Double; var frame: Int }
    final class Track {
        var number = 0, type = 0, codec = "", priv = Data(), lang = "eng", name = "", isDefault = true
        var defaultDuration = 0.0, delay = 0.0, width = 0, height = 0, dw = 0, dh = 0, unit = 0, matrix = 2, transfer = 2, primaries = 2
        var rate = 8000.0, outRate = 0.0, channels = 1, bits = 16, strip = Data(), zlib = false, unsupportedEncoding = false
        var samples: [Sample] = []
    }
    let size: Int64
    private(set) var tracks: [Track] = []
    private let fd: Int32
    private var window = Data(), windowAt: Int64 = -1
    private var scale = 1_000_000.0

    init(_ url: URL) throws {
        fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        size = lseek(fd, 0, SEEK_END)
        try scan(url.lastPathComponent)
    }
    deinit { if fd >= 0 { close(fd) } }

    func read(_ at: Int64, _ n: Int) -> Data? {
        guard at >= 0, n >= 0, n < 400_000_000, at + Int64(n) <= size else { return nil }
        guard n > 0 else { return Data() }
        var d = Data(count: n)
        var done = 0
        while done < n {
            let r = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, n - done, off_t(at) + off_t(done)) }
            if r <= 0 { return nil }
            done += r
        }
        return d
    }
    private func bytes(_ at: Int64, _ n: Int) -> [UInt8] {
        if windowAt < 0 || at < windowAt || at + Int64(n) > windowAt + Int64(window.count) {
            window = read(at, Int(min(262_144, max(0, size - at)))) ?? Data(); windowAt = at
        }
        let o = Int(at - windowAt)
        return o < window.count ? [UInt8](window[o..<min(window.count, o + n)]) : []
    }
    private static func vint(_ b: [UInt8], _ i: Int, keep: Bool) -> (value: UInt64, length: Int)? {
        guard i < b.count, b[i] != 0 else { return nil }
        let len = b[i].leadingZeroBitCount + 1
        guard i + len <= b.count else { return nil }
        var v = UInt64(b[i]) & (keep ? 0xFF : (1 << UInt64(8 - len)) - 1)
        for k in 1..<max(1, len) { v = v << 8 | UInt64(b[i + k]) }
        return (v, len)
    }
    /// (id, início dos dados, tamanho ou -1 se desconhecido)
    private func header(_ at: Int64) -> (UInt64, Int64, Int64)? {
        let b = bytes(at, 12)
        guard let id = Self.vint(b, 0, keep: true), id.length <= 4, let s = Self.vint(b, id.length, keep: false) else { return nil }
        let unknown = s.value == (UInt64(1) << UInt64(7 * s.length)) - 1
        return (id.value, at + Int64(id.length + s.length), unknown ? -1 : Int64(clamping: s.value))
    }
    private func children(_ at: Int64, _ n: Int64, _ f: (UInt64, Data) -> Void) {
        var p = at
        while p < at + n, let (id, d, s) = header(p), s >= 0, d + s <= at + n { f(id, read(d, Int(s)) ?? Data()); p = d + s }
    }
    private static func uint(_ d: Data) -> UInt64 { d.prefix(8).reduce(0) { $0 << 8 | UInt64($1) } }
    private static func float(_ d: Data) -> Double { d.count == 4 ? Double(Float(bitPattern: UInt32(uint(d)))) : d.count == 8 ? Double(bitPattern: uint(d)) : 0 }
    private static func string(_ d: Data) -> String { String(decoding: d.prefix { $0 != 0 }, as: UTF8.self) }
    /// Percorre elementos aninhados num bloco já lido.
    private static func each(_ d: Data, _ f: (UInt64, Data) -> Void) {
        let b = [UInt8](d)
        var i = 0
        while i < b.count, let id = vint(b, i, keep: true), let s = vint(b, i + id.length, keep: false) {
            let start = i + id.length + s.length
            guard s.value <= UInt64(b.count - start) else { return }
            let end = start + Int(s.value)
            f(id.value, Data(b[start..<end])); i = end
        }
    }

    private func parseTrack(_ d: Data) {
        let t = Track()
        Self.each(d) { id, v in
            switch id {
            case 0xD7: t.number = Int(clamping: Self.uint(v))
            case 0x83: t.type = Int(clamping: Self.uint(v))
            case 0x86: t.codec = Self.string(v)
            case 0x63A2: t.priv = v
            case 0x23E383: t.defaultDuration = Double(Self.uint(v)) / 1e9
            case 0x22B59C, 0x22B59D: t.lang = Self.string(v)
            case 0x536E: t.name = Self.string(v)
            case 0x88: t.isDefault = Self.uint(v) != 0
            case 0x56AA: t.delay = Double(Self.uint(v)) / 1e9
            case 0xE0: Self.each(v) { id, v in
                let n = Int(clamping: Self.uint(v))
                switch id {
                case 0xB0: t.width = n
                case 0xBA: t.height = n
                case 0x54B0: t.dw = n
                case 0x54BA: t.dh = n
                case 0x54B2: t.unit = n
                case 0x55B0: Self.each(v) { id, v in
                    let n = Int(clamping: Self.uint(v))
                    if id == 0x55B1 { t.matrix = n } else if id == 0x55BA { t.transfer = n } else if id == 0x55BB { t.primaries = n }
                }
                default: break
                }
            }
            case 0xE1: Self.each(v) { id, v in
                switch id {
                case 0xB5: t.rate = Self.float(v)
                case 0x78B5: t.outRate = Self.float(v)
                case 0x9F: t.channels = Int(clamping: Self.uint(v))
                case 0x6264: t.bits = Int(clamping: Self.uint(v))
                default: break
                }
            }
            case 0x6D80: Self.each(v) { id, v in if id == 0x6240 { Self.each(v) { id, v in
                if id == 0x5035 { t.unsupportedEncoding = true }
                if id == 0x5034 {
                    var algo = 0, set = Data()
                    Self.each(v) { id, v in if id == 0x4254 { algo = Int(clamping: Self.uint(v)) } else if id == 0x4255 { set = v } }
                    if algo == 3 { t.strip = set } else if algo == 0 { t.zlib = true } else { t.unsupportedEncoding = true }
                }
            } } }
            default: break
            }
        }
        tracks.append(t)
    }

    private func scan(_ name: String) throws {
        var p: Int64 = 0, cluster = 0.0
        var last: [(Track, Int)] = []
        var byNumber: [Int: Track] = [:]
        while p < size, let (id, d, s) = header(p) {
            if Task.isCancelled { throw CancellationError() }
            switch id {
            case 0x18538067, 0x1F43B675, 0xA0: p = d; continue
            case 0x1549A966: children(d, max(0, s)) { id, v in if id == 0x2AD7B1 { self.scale = Double(Self.uint(v)) } }
            case 0x1654AE6B:
                children(d, max(0, s)) { id, v in if id == 0xAE { self.parseTrack(v) } }
                for t in tracks { byNumber[t.number] = t }
            case 0xE7: cluster = Double(Self.uint(read(d, Int(max(0, min(8, s)))) ?? Data()))
            case 0xA3, 0xA1:
                guard s > 3 else { break }
                last = block(d, s, cluster, simple: id == 0xA3, byNumber)
            case 0x9B:
                let v = Double(Self.uint(read(d, Int(max(0, min(8, s)))) ?? Data())) * scale / 1e9
                for (t, i) in last { t.samples[i].duration = v / Double(last.count) }
            case 0xFB: for (t, i) in last { t.samples[i].key = false }
            default: break
            }
            guard s >= 0 else { break }
            p = d + s
        }
        guard tracks.contains(where: { !$0.samples.isEmpty }) else { throw FilmFailure.message(L("“{0}” está incompleto ou não tem vídeo.", name)) }
    }

    private func block(_ at: Int64, _ size: Int64, _ cluster: Double, simple: Bool, _ tracks: [Int: Track]) -> [(Track, Int)] {
        let head = bytes(at, Int(min(size, 2100)))
        guard let n = Self.vint(head, 0, keep: false), let t = tracks[Int(clamping: n.value)], n.length + 3 <= head.count else { return [] }
        var i = n.length
        let rel = Int16(bitPattern: UInt16(head[i]) << 8 | UInt16(head[i + 1])), flags = head[i + 2]
        i += 3
        let pts = (cluster + Double(rel)) * scale / 1e9
        var sizes: [Int] = []
        let lacing = flags & 0x06
        if lacing == 0 { sizes = [Int(size) - i] } else {
            guard i < head.count else { return [] }
            let count = Int(head[i]) + 1
            i += 1
            if lacing == 0x04 { sizes = Array(repeating: (Int(size) - i) / count, count: count) } else {
                if lacing == 0x02 {
                    for _ in 0..<(count - 1) { var v = 0; while i < head.count { let b = Int(head[i]); i += 1; v += b; if b < 255 { break } }; sizes.append(v) }
                } else {
                    for k in 0..<(count - 1) {
                        guard let v = Self.vint(head, i, keep: false) else { return [] }
                        i += v.length
                        sizes.append(k == 0 ? Int(clamping: v.value) : (sizes.last ?? 0) + Int(clamping: v.value) - ((1 << (7 * v.length - 1)) - 1))
                    }
                }
                sizes.append(Int(size) - i - sizes.reduce(0, +))
            }
        }
        var out: [(Track, Int)] = [], o = at + Int64(i)
        for (k, z) in sizes.enumerated() {
            guard z >= 0, o + Int64(z) <= at + size else { break }
            t.samples.append(Sample(offset: o, size: z, pts: pts + Double(k) * t.defaultDuration, key: simple ? flags & 0x80 != 0 : true, duration: 0, frame: k))
            out.append((t, t.samples.count - 1)); o += Int64(z)
        }
        return out
    }

    func data(_ t: Track, _ s: Sample) -> Data? {
        guard let raw = read(s.offset, s.size) else { return nil }
        if t.zlib { return Self.inflate(raw) }
        return t.strip.isEmpty ? raw : t.strip + raw
    }
    private static func inflate(_ d: Data) -> Data? {
        guard d.count > 6 else { return nil }
        var cap = max(4096, d.count * 8)
        while cap < 100_000_000 {
            var out = Data(count: cap)
            let body = d.dropFirst(2)
            let n = out.withUnsafeMutableBytes { o in body.withUnsafeBytes { i in compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, cap, i.bindMemory(to: UInt8.self).baseAddress!, body.count, nil, COMPRESSION_ZLIB) } }
            if n == 0 { return nil }
            if n < cap { return out.prefix(n) }
            cap *= 4
        }
        return nil
    }
}

// MARK: Gravação do MP4

private final class MatroskaRemux {
    private let file: MatroskaFile, name: String
    private let lock = NSLock()
    private var stopped = false, failure: Error?
    init(_ f: MatroskaFile, name: String) { file = f; self.name = name }
    private var halted: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    private func stop(_ e: Error? = nil) { lock.lock(); stopped = true; if failure == nil { failure = e }; lock.unlock() }

    func write(to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        var notes: [String] = []
        let videos = file.tracks.filter { $0.type == 1 && !$0.samples.isEmpty }
        guard let video = videos.first(where: \.isDefault) ?? videos.first else {
            throw FilmFailure.message(L("“{0}” não tem uma faixa de vídeo que o iPadOS abra.", name))
        }
        guard !video.unsupportedEncoding, let vf = Self.videoFormat(video) else {
            let codec = video.codec.replacingOccurrences(of: "V_", with: "").replacingOccurrences(of: "MPEG4/ISO/", with: "").replacingOccurrences(of: "MPEGH/ISO/", with: "")
            throw FilmFailure.message(L("“{0}” usa vídeo {1}, que o iPadOS não decodifica. Converta para MP4 (H.264 ou HEVC) no computador e importe de novo.", name, codec))
        }
        let part = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: part) }
        let writer = try AVAssetWriter(outputURL: part, fileType: .mp4)
        // o MKV guarda só o instante de exibição: a ordem de decodificação sai da lista ordenada
        let sorted = video.samples.map(\.pts).sorted()
        let first = file.tracks.filter { $0.type != 17 }.compactMap { $0.samples.map(\.pts).min() }.min() ?? 0
        var delay = 0.0
        for (i, s) in video.samples.enumerated() { delay = max(delay, sorted[i] - s.pts) }
        let shift = delay - first
        var pumps: [() async -> Void] = []
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vf)
        vin.expectsMediaDataInRealTime = false; vin.mediaTimeScale = 90000
        guard writer.canAdd(vin) else { throw MediaFailure.unsupported(name) }
        writer.add(vin)
        let end = max(0.01, (sorted.last ?? 0) - first)
        var vi = 0, lastDTS = CMTime(value: -1, timescale: 90000)
        pumps.append { await self.pump(vin, "compat.video") {
            guard vi < video.samples.count else { return nil }
            let s = video.samples[vi]
            let pts = CMTime(seconds: s.pts + shift, preferredTimescale: 90000)
            var dts = CMTime(seconds: sorted[vi] - delay + shift, preferredTimescale: 90000)
            if dts <= lastDTS { dts = CMTimeAdd(lastDTS, CMTime(value: 1, timescale: 90000)) }
            if dts > pts { dts = pts }
            lastDTS = dts
            let next = vi + 1 < sorted.count ? sorted[vi + 1] - sorted[vi] : (video.defaultDuration > 0 ? video.defaultDuration : 1.0 / 30)
            vi += 1
            if vi % 60 == 0 { progress(min(0.99, (s.pts - first) / end)) }
            guard let d = self.file.data(video, s) else { throw CocoaError(.fileReadCorruptFile) }
            return try Self.sample(d, vf, pts: pts, dts: dts, duration: CMTime(seconds: max(next, 1.0 / 240), preferredTimescale: 90000), key: s.key)
        } }
        var audioInputs: [AVAssetWriterInput] = []
        for t in file.tracks where t.type == 2 && !t.samples.isEmpty {
            guard !t.unsupportedEncoding, let source = MatroskaAudio(file, t, shift: shift) else {
                notes.append(L("O som {0} não é compatível com o iPadOS e ficou de fora.", t.codec.replacingOccurrences(of: "A_", with: ""))); continue
            }
            let ain = AVAssetWriterInput(mediaType: .audio, outputSettings: source.settings, sourceFormatHint: source.settings == nil ? source.format : nil)
            ain.expectsMediaDataInRealTime = false
            if t.lang.count >= 2, t.lang != "und" { ain.languageCode = t.lang.count == 3 ? t.lang : nil; ain.extendedLanguageTag = Locale.canonicalLanguageIdentifier(from: t.lang) }
            guard writer.canAdd(ain) else { notes.append(L("O som {0} não é compatível com o iPadOS e ficou de fora.", t.codec)); continue }
            writer.add(ain); audioInputs.append(ain)
            pumps.append { await self.pump(ain, "compat.audio") { try source.next() } }
        }
        if audioInputs.count > 1 {
            let g = AVAssetWriterInputGroup(inputs: audioInputs, defaultInput: audioInputs[0])
            if writer.canAdd(g) { writer.add(g) }
        }
        guard writer.startWriting() else { throw writer.error ?? MediaFailure.noExport }
        writer.startSession(atSourceTime: CMTime(seconds: delay, preferredTimescale: 90000))
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { g in for p in pumps { g.addTask { await p() } } }
        } onCancel: { self.stop(CancellationError()) }
        if let failure { writer.cancelWriting(); throw failure }
        guard writer.status == .writing else { throw writer.error ?? MediaFailure.noExport }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MediaFailure.noExport }
        writeSubtitles(next: url, first: first)
        if !notes.isEmpty { try? notes.joined(separator: "\n").write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8) }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
        progress(1)
    }

    private func pump(_ input: AVAssetWriterInput, _ label: String, _ next: @escaping () throws -> CMSampleBuffer?) async {
        let q = DispatchQueue(label: label, qos: .userInitiated)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: q) { [self] in
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    let ok: Bool = autoreleasepool {
                        guard !halted else { return false }
                        do { guard let s = try next() else { return false }; if input.append(s) { return true }; stop(); return false }
                        catch { stop(error); return false }
                    }
                    if !ok { finished = true; input.markAsFinished(); done.resume(); return }
                }
            }
        }
    }

    static func sample(_ d: Data, _ f: CMFormatDescription, pts: CMTime, dts: CMTime, duration: CMTime, key: Bool) throws -> CMSampleBuffer {
        let block = try self.block(d)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: dts), size = d.count, out: CMSampleBuffer?
        let st = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: f, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &out)
        guard st == noErr, let out else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
        if !key, let a = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true) as? [NSMutableDictionary] {
            a.first?[kCMSampleAttachmentKey_NotSync] = true; a.first?[kCMSampleAttachmentKey_DependsOnOthers] = true
        }
        return out
    }
    static func block(_ d: Data) throws -> CMBlockBuffer {
        var b: CMBlockBuffer?
        let st = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: d.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: d.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &b)
        guard st == noErr, let b else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
        _ = d.withUnsafeBytes { p in p.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: b, offsetIntoDestination: 0, dataLength: d.count) } }
        return b
    }

    private static func videoFormat(_ t: MatroskaFile.Track) -> CMFormatDescription? {
        let kind: (CMVideoCodecType, String)
        switch t.codec {
        case "V_MPEG4/ISO/AVC": kind = (kCMVideoCodecType_H264, "avcC")
        case "V_MPEGH/ISO/HEVC": kind = (kCMVideoCodecType_HEVC, "hvcC")
        case "V_AV1": guard VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) else { return nil }; kind = (kCMVideoCodecType_AV1, "av1C")
        default: return nil
        }
        guard !t.priv.isEmpty, t.width > 0, t.height > 0 else { return nil }
        var ext: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [kind.1: t.priv]]
        if t.dw > 0, t.dh > 0, t.unit == 0 || t.unit == 3, abs(Double(t.dw * t.height) / Double(t.dh * t.width) - 1) > 0.01 {
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: t.dw * t.height, kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: t.dh * t.width]
        }
        if t.primaries != 2, let s = CVColorPrimariesGetStringForIntegerCodePoint(Int32(clamping: t.primaries)) { ext[kCMFormatDescriptionExtension_ColorPrimaries] = s.takeUnretainedValue() }
        if t.transfer != 2, let s = CVTransferFunctionGetStringForIntegerCodePoint(Int32(clamping: t.transfer)) { ext[kCMFormatDescriptionExtension_TransferFunction] = s.takeUnretainedValue() }
        if t.matrix != 2, let s = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(clamping: t.matrix)) { ext[kCMFormatDescriptionExtension_YCbCrMatrix] = s.takeUnretainedValue() }
        var f: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kind.0, width: Int32(clamping: t.width), height: Int32(clamping: t.height), extensions: ext as CFDictionary, formatDescriptionOut: &f)
        return f
    }

    private func writeSubtitles(next url: URL, first: Double) {
        for (n, t) in file.tracks.enumerated() where t.type == 17 && t.codec.hasPrefix("S_TEXT") && !t.samples.isEmpty {
            let ass = t.codec.contains("ASS") || t.codec.contains("SSA")
            var cues: [FilmCue] = []
            for s in t.samples {
                guard let d = file.data(t, s) else { continue }
                var text = String(decoding: d, as: UTF8.self)
                if ass { text = FilmSubtitles.assText(text.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false).last.map(String.init) ?? "") }
                cues.append(FilmCue(start: s.pts - first, end: s.pts - first + (s.duration > 0 ? s.duration : 3), text: text))
            }
            let label = t.name.replacingOccurrences(of: ".", with: " ").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let out = url.deletingPathExtension().appendingPathExtension("\(n).\(t.lang.isEmpty ? "und" : t.lang).\(label.isEmpty ? "%20" : label).srt")
            try? FilmSubtitles.srt(cues).write(to: out, atomically: true, encoding: .utf8)
        }
    }
}

/// Som do MKV: AAC e AC-3 passam direto; Opus, MP3, FLAC e PCM são decodificados e regravados em AAC.
private final class MatroskaAudio {
    private(set) var format: CMAudioFormatDescription?
    private(set) var settings: [String: Any]?
    private let file: MatroskaFile, track: MatroskaFile.Track, shift: Double
    private var i = 0, clock: CMTime?
    private var perPacket = 1024, rate = 48000.0
    private var converter: AVAudioConverter?, input: AVAudioFormat?, pcm: AVAudioFormat?, skip = 0

    init?(_ f: MatroskaFile, _ t: MatroskaFile.Track, shift: Double) {
        file = f; track = t; self.shift = shift
        rate = t.rate > 0 ? t.rate : 48000
        var a = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: 0, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(clamping: max(1, t.channels)), mBitsPerChannel: 0, mReserved: 0)
        var cookie = Data(), decode = false
        switch t.codec {
        case let c where c.hasPrefix("A_AAC"):
            var asc = t.priv
            let table = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
            if asc.count < 2 {
                let idx = table.firstIndex(of: Int(rate)) ?? 3
                asc = Data([UInt8(2 << 3 | idx >> 1), UInt8((idx & 1) << 7 | min(7, t.channels) << 3)])
            }
            let he = asc[asc.startIndex] >> 3 == 5 || asc[asc.startIndex] >> 3 == 29
            a.mFormatID = he ? kAudioFormatMPEG4AAC_HE : kAudioFormatMPEG4AAC
            if he, t.outRate > rate { rate = t.outRate; a.mSampleRate = rate }
            perPacket = he ? 2048 : 1024
            cookie = Self.esds(asc)
        case "A_AC3": a.mFormatID = kAudioFormatAC3; perPacket = 1536
        case "A_EAC3": a.mFormatID = kAudioFormatEnhancedAC3; perPacket = 1536
        case "A_MPEG/L3": a.mFormatID = kAudioFormatMPEGLayer3; perPacket = rate < 32000 ? 576 : 1152; decode = true
        case "A_OPUS":
            guard let s = t.samples.first, let d = f.data(t, s), let toc = d.first else { return nil }
            rate = 48000; a.mSampleRate = rate; a.mFormatID = kAudioFormatOpus
            perPacket = Self.opusFrames(toc, d); decode = true
            if t.priv.count >= 12 { skip = Int(t.priv[t.priv.startIndex + 10]) | Int(t.priv[t.priv.startIndex + 11]) << 8 } else { skip = Int(t.delay * 48000) }
        case "A_FLAC":
            guard t.priv.count > 41 else { return nil }
            a.mFormatID = kAudioFormatFLAC; decode = true
            let body = t.priv.starts(with: Array("fLaC".utf8)) ? t.priv.dropFirst(4) : t.priv
            perPacket = max(16, Int(body[body.startIndex + 6]) << 8 | Int(body[body.startIndex + 7]))
            let n = UInt32(12 + body.count)
            cookie = Data([UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]) + Data("dfLa".utf8) + Data([0, 0, 0, 0]) + body
            a.mFormatFlags = t.bits > 16 ? 3 : 1
        case "A_PCM/INT/LIT", "A_PCM/FLOAT/IEEE":
            let isFloat = t.codec.hasSuffix("IEEE")
            a.mFormatID = kAudioFormatLinearPCM; a.mFormatFlags = isFloat ? kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked : kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
            a.mBitsPerChannel = UInt32(clamping: t.bits); a.mBytesPerFrame = a.mBitsPerChannel / 8 * a.mChannelsPerFrame; a.mBytesPerPacket = a.mBytesPerFrame; a.mFramesPerPacket = 1; perPacket = 1; decode = true
        default: return nil
        }
        if a.mFormatID != kAudioFormatLinearPCM { a.mFramesPerPacket = UInt32(perPacket) }
        let st = cookie.withUnsafeBytes { CMAudioFormatDescriptionCreate(allocator: nil, asbd: &a, layoutSize: 0, layout: nil, magicCookieSize: cookie.count, magicCookie: cookie.isEmpty ? nil : $0.baseAddress, extensions: nil, formatDescriptionOut: &format) }
        guard st == noErr, format != nil else { return nil }
        guard decode else { return }
        let inF: AVAudioFormat?
        if a.mChannelsPerFrame > 2 {
            let tag = a.mChannelsPerFrame == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : a.mChannelsPerFrame == 8 ? kAudioChannelLayoutTag_MPEG_7_1_C : kAudioChannelLayoutTag_DiscreteInOrder | a.mChannelsPerFrame
            inF = AVAudioChannelLayout(layoutTag: tag).flatMap { AVAudioFormat(streamDescription: &a, channelLayout: $0) }
        } else { inF = AVAudioFormat(streamDescription: &a) }
        guard let inF, let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: min(2, AVAudioChannelCount(a.mChannelsPerFrame)), interleaved: true), let c = AVAudioConverter(from: inF, to: out) else { return nil }
        if !cookie.isEmpty { c.magicCookie = cookie }
        c.downmix = a.mChannelsPerFrame > 2
        converter = c; input = inF; pcm = out
        settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate > 48000 ? 48000 : rate, AVNumberOfChannelsKey: Int(out.channelCount), AVEncoderBitRateKey: out.channelCount == 1 ? 96000 : 192000]
        if rate < 32000 { settings?[AVEncoderBitRateKey] = nil }
        var o = out.streamDescription.pointee
        format = nil
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &o, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    }

    private static func esds(_ asc: Data) -> Data {
        let a = asc.prefix(100)
        var dec = Data([0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x05, UInt8(a.count)]); dec += a
        var es = Data([0, 0, 0, 0x04, UInt8(dec.count)]); es += dec; es += Data([0x06, 1, 2])
        return Data([0x03, UInt8(es.count)]) + es
    }
    private static func opusFrames(_ toc: UInt8, _ d: Data) -> Int {
        let c = Int(toc >> 3)
        let one = c < 12 ? [480, 960, 1920, 2880][c % 4] : c < 16 ? [480, 960][c % 2] : [120, 240, 480, 960][c % 4]
        switch toc & 3 { case 0: return one; case 1, 2: return one * 2; default: return one * Int((d.dropFirst().first ?? 1) & 63) }
    }

    /// Relógio contínuo; só salta quando o arquivo realmente tem um buraco.
    private func stamp(_ pts: Double, _ frames: Int) -> CMTime {
        let ts = CMTimeScale(rate), want = CMTime(seconds: pts + shift, preferredTimescale: ts)
        var at = clock ?? want
        if abs(CMTimeSubtract(want, at).seconds) > 0.08 { at = want }
        clock = CMTimeAdd(at, CMTime(value: CMTimeValue(frames), timescale: ts))
        return at
    }

    func next() throws -> CMSampleBuffer? {
        guard let converter, let input, let pcm else {
            // direto: junta alguns pacotes por vez
            guard i < track.samples.count, let format else { return nil }
            let first = track.samples[i]
            var data = Data(), desc: [AudioStreamPacketDescription] = []
            while i < track.samples.count, desc.count < 16 {
                guard let d = file.data(track, track.samples[i]) else { throw CocoaError(.fileReadCorruptFile) }
                desc.append(AudioStreamPacketDescription(mStartOffset: Int64(data.count), mVariableFramesInPacket: 0, mDataByteSize: UInt32(d.count)))
                data += d; i += 1
            }
            let block = try MatroskaRemux.block(data)
            var out: CMSampleBuffer?
            let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: desc.count, presentationTimeStamp: stamp(first.pts, desc.count * perPacket), packetDescriptions: desc, sampleBufferOut: &out)
            guard st == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
            return out
        }
        while i < track.samples.count {
            let s = track.samples[i]
            i += 1
            guard let d = file.data(track, s), !d.isEmpty else { continue }
            let source: AVAudioBuffer, frames: Int
            if input.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM {
                frames = d.count / Int(input.streamDescription.pointee.mBytesPerFrame)
                guard frames > 0, let b = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(frames)) else { continue }
                b.frameLength = AVAudioFrameCount(frames)
                if let p = b.mutableAudioBufferList.pointee.mBuffers.mData { d.copyBytes(to: p.assumingMemoryBound(to: UInt8.self), count: min(d.count, Int(b.mutableAudioBufferList.pointee.mBuffers.mDataByteSize))) }
                source = b
            } else {
                let b = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: d.count)
                d.copyBytes(to: b.data.assumingMemoryBound(to: UInt8.self), count: d.count)
                b.byteLength = UInt32(d.count); b.packetCount = 1
                b.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(d.count))
                source = b; frames = perPacket
            }
            guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(max(frames, 5760) + 64)) else { continue }
            var given = false, err: NSError?
            let st = converter.convert(to: out, error: &err) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData
                return source
            }
            if st == .error { if i < 4 { continue }; throw err ?? NSError(domain: "MediaCompat", code: 1) }
            var n = Int(out.frameLength), drop = 0
            if skip > 0 { drop = min(skip, n); skip -= drop; n -= drop }
            guard n > 0, let base = out.floatChannelData?[0], let format else { continue }
            let ch = Int(pcm.channelCount)
            let block = try MatroskaRemux.block(Data(bytes: base + drop * ch, count: n * ch * 4))
            var buf: CMSampleBuffer?
            let r = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n, presentationTimeStamp: stamp(s.pts, n), packetDescriptions: nil, sampleBufferOut: &buf)
            guard r == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(r)) }
            return buf
        }
        return nil
    }
}
