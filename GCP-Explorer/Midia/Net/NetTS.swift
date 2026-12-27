import AVFoundation
import Foundation

/// MPEG-TS → faixas que o AVFoundation abre (o sistema só lê TS por HLS). Sem recompressão:
/// o vídeo H.264/HEVC vai para um MP4 e o áudio AAC/MP3/AC-3 fica no formato próprio.
final class NetTS {
    struct Result { var video: URL?; var audio: URL?; var videoStart = 0.0; var audioStart = 0.0; var base = 0.0 }

    private struct PES { var data = Data(); var pts: Int64?; var dts: Int64? }
    private struct Unit { var data: Data; var pts: Int64; var dts: Int64; var key: Bool; var format: CMFormatDescription }

    private let dir: URL
    private let wantVideo: Bool
    private var pmt = -1, videoPID = -1, audioPID = -1, videoType: UInt8 = 0, audioType: UInt8 = 0
    private var video = PES(), audio = PES()
    private var last: [Int: Int64] = [:]          // desfaz a volta do contador de 33 bits
    private var writer: AVAssetWriter?, input: AVAssetWriterInput?
    private var pending: Unit?, format: CMFormatDescription?, sets: [Data] = []
    private var audioFile: FileHandle?, audioURL: URL?, videoURL: URL?
    private var groupStart: Int64?, shift: Int64 = 0, groupBase = 0.0
    private var firstVideo: Int64?, firstAudio: Int64?, base: Int64?
    private let lead: Int64 = 900_000             // 10 s: B-frames nunca ficam com tempo negativo

    private init(_ dir: URL, wantVideo: Bool) { self.dir = dir; self.wantVideo = wantVideo }

    /// `files` são os segmentos na ordem; `groups` marca as descontinuidades e `starts` o início de cada grupo.
    static func demux(_ files: [(URL, Int)], starts: [Int: Double], wantVideo: Bool, dir: URL, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Result {
        let ts = NetTS(dir, wantVideo: wantVideo)
        do {
            var group = files.first?.1 ?? 0
            for (i, f) in files.enumerated() {
                try Task.checkCancellation()
                if f.1 != group { try ts.endGroup(); group = f.1; ts.groupBase = starts[group] ?? ts.groupBase }
                try autoreleasepool { try ts.feed(try Data(contentsOf: f.0, options: .mappedIfSafe)) }
                while ts.input?.isReadyForMoreMediaData == false, ts.writer?.status == .writing { try await Task.sleep(for: .milliseconds(5)) }
                progress(Double(i + 1) / Double(files.count))
            }
            try ts.endGroup()
            return try await ts.finish()
        } catch {
            ts.writer?.cancelWriting()
            try? ts.audioFile?.close()
            throw error
        }
    }

    private func feed(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            var o = 0
            while o < b.count, b[o] != 0x47 { o += 1 }
            while o + 188 <= b.count {
                guard b[o] == 0x47 else { o += 1; continue }
                try packet(UnsafeBufferPointer(rebasing: b[o..<o + 188]))
                o += 188
            }
        }
    }

    private func packet(_ p: UnsafeBufferPointer<UInt8>) throws {
        let start = p[1] & 0x40 != 0, pid = Int(p[1] & 0x1F) << 8 | Int(p[2]), control = p[3] >> 4 & 3
        if p[3] & 0xC0 != 0, pid == videoPID || pid == audioPID { throw NetHLS.drmError }
        guard control & 1 != 0 else { return }
        var o = 4
        if control & 2 != 0 { o += 1 + Int(p[4]) }
        guard o < 188 else { return }
        if pid == 0 || pid == pmt {
            guard start else { return }
            o += 1 + Int(p[o])
            guard o + 12 < 188 else { return }
            let end = min(188, o + 3 + (Int(p[o + 1] & 0x0F) << 8 | Int(p[o + 2])) - 4)
            if pid == 0 {
                var i = o + 8
                while i + 4 <= end {
                    if Int(p[i]) << 8 | Int(p[i + 1]) != 0 { pmt = Int(p[i + 2] & 0x1F) << 8 | Int(p[i + 3]); return }
                    i += 4
                }
            } else { try readPMT(p, o, end) }
        } else if pid == videoPID, wantVideo {
            if start { try flushVideo(); video = PES() }
            append(p, o, start, &video, pid)
        } else if pid == audioPID {
            if start { try flushAudio(); audio = PES() }
            append(p, o, start, &audio, pid)
        }
    }
    private func readPMT(_ p: UnsafeBufferPointer<UInt8>, _ o: Int, _ end: Int) throws {
        var i = o + 12 + (Int(p[o + 10] & 0x0F) << 8 | Int(p[o + 11])), v = -1, a = -1
        while i + 5 <= end {
            let type = p[i], pid = Int(p[i + 1] & 0x1F) << 8 | Int(p[i + 2])
            switch type {
            case 0x1B, 0x24: if v < 0 { v = pid; videoType = type }
            case 0x0F, 0x03, 0x04, 0x81, 0x87: if a < 0 { a = pid; audioType = type }
            case 0xDB, 0xCF, 0xC1, 0xC2: throw NetHLS.drmError
            default: break
            }
            i += 5 + (Int(p[i + 3] & 0x0F) << 8 | Int(p[i + 4]))
        }
        videoPID = v; audioPID = a
    }
    private func append(_ p: UnsafeBufferPointer<UInt8>, _ from: Int, _ start: Bool, _ pes: inout PES, _ pid: Int) {
        var o = from
        if start {
            guard o + 9 <= 188, p[o] == 0, p[o + 1] == 0, p[o + 2] == 1 else { return }
            let flags = p[o + 7] >> 6, length = Int(p[o + 8])
            func stamp(_ i: Int) -> Int64? {
                guard i + 5 <= 188 else { return nil }
                let hi = Int64(p[i] >> 1 & 7) << 30
                let mid = Int64(p[i + 1]) << 22 | Int64(p[i + 2] >> 1) << 15
                return hi | mid | Int64(p[i + 3]) << 7 | Int64(p[i + 4] >> 1)
            }
            if flags & 2 != 0, let s = stamp(o + 9) {
                let pts = unwrap(s, pid)
                pes.pts = pts
                pes.dts = flags == 3 ? stamp(o + 14).map { d in pts - (s - d + (s < d ? 1 << 33 : 0)) } : pts
            }
            o += 9 + length
        }
        if o < 188, let base = p.baseAddress { pes.data.append(base + o, count: 188 - o) }
    }
    private func unwrap(_ v: Int64, _ pid: Int) -> Int64 {
        let wrap: Int64 = 1 << 33
        var x = v
        if let l = last[pid] ?? last.values.first {
            x += (l - v + wrap / 2) / wrap * wrap
            if x - l > wrap / 2 { x -= wrap } else if l - x > wrap / 2 { x += wrap }
        }
        last[pid] = x
        return x
    }

    /// Tempo contínuo: cada grupo começa onde a lista diz que ele começa.
    private func map(_ t: Int64) -> Int64 {
        if groupStart == nil {
            groupStart = t
            if base == nil { base = t }
            shift = Int64(groupBase * 90_000) - t
        }
        return t + shift
    }

    private func flushAudio() throws {
        guard !audio.data.isEmpty else { return }
        if let pts = audio.pts { let t = map(pts); if firstAudio == nil { firstAudio = t } }
        if audioFile == nil {
            let ext = audioType == 0x0F ? "aac" : audioType == 0x81 ? "ac3" : audioType == 0x87 ? "eac3" : "mp3"
            let url = dir.appendingPathComponent("audio." + ext)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            audioFile = try FileHandle(forWritingTo: url); audioURL = url
        }
        try audioFile?.write(contentsOf: audio.data)
        audio.data = Data()
    }

    private func flushVideo() throws {
        guard !video.data.isEmpty, let pts = video.pts else { return }
        let hevc = videoType == 0x24
        var sample = Data(capacity: video.data.count + 64), key = false, found: [Data] = []
        video.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            for r in Self.units(b) {
                guard let first = b.baseAddress else { return }
                let type = hevc ? b[r.lowerBound] >> 1 & 0x3F : b[r.lowerBound] & 0x1F
                if hevc ? (32...34).contains(type) : type == 7 || type == 8 { found.append(Data(bytes: first + r.lowerBound, count: r.count)); continue }
                if hevc ? type == 35 : type == 9 { continue }
                if hevc ? (16...21).contains(type) : type == 5 { key = true }
                withUnsafeBytes(of: UInt32(r.count).bigEndian) { sample.append(contentsOf: $0) }
                sample.append(first + r.lowerBound, count: r.count)
            }
        }
        video.data = Data()
        if !found.isEmpty, found != sets { sets = found; format = try Self.describe(found, hevc: hevc) ?? format }
        guard let format, !sample.isEmpty else { return }
        let time = map(pts), decode = map(video.dts ?? pts)
        if firstVideo == nil {
            // Começar fora de um quadro-chave só mostraria imagem quebrada.
            guard key else { return }
            firstVideo = time
        }
        let unit = Unit(data: sample, pts: time, dts: decode, key: key, format: format)
        if let p = pending { try write(p, duration: max(1, unit.dts - p.dts)) }
        pending = unit
    }
    private static func units(_ b: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = -1, i = 0
        let n = b.count
        func close(_ end: Int) {
            guard start >= 0 else { return }
            var e = end
            while e > start, b[e - 1] == 0 { e -= 1 }
            if e > start { out.append(start..<e) }
        }
        while i + 2 < n {
            if b[i + 2] > 1 { i += 3; continue }
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 { close(i); start = i + 3; i += 3 } else { i += 1 }
        }
        close(n)
        return out
    }
    private static func describe(_ sets: [Data], hevc: Bool) throws -> CMFormatDescription? {
        guard sets.count >= (hevc ? 3 : 2) else { return nil }
        let copies = sets.map { [UInt8]($0) }
        let pointers = copies.map { c -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: c.count)
            p.initialize(from: c, count: c.count)
            return p
        }
        defer { pointers.forEach { $0.deallocate() } }
        let sizes = copies.map(\.count), table = pointers.map { UnsafePointer($0) }
        var out: CMFormatDescription?
        let status = hevc
            ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: table.count, parameterSetPointers: table, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &out)
            : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: table.count, parameterSetPointers: table, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &out)
        return status == noErr ? out : nil
    }

    private func write(_ u: Unit, duration: Int64) throws {
        if writer == nil {
            let url = dir.appendingPathComponent("video.mp4")
            try? FileManager.default.removeItem(at: url)
            let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: u.format)
            i.expectsMediaDataInRealTime = false
            i.mediaTimeScale = 90_000
            guard w.canAdd(i) else { throw Self.failure }
            w.add(i)
            guard w.startWriting() else { throw w.error ?? Self.failure }
            w.startSession(atSourceTime: CMTime(value: lead + (firstVideo ?? 0), timescale: 90_000))
            writer = w; input = i; videoURL = url
        }
        guard let writer, let input else { return }
        var block: CMBlockBuffer?
        let count = u.data.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              u.data.withUnsafeBytes({ raw in raw.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0, dataLength: count) } ?? -1 }) == noErr
        else { throw Self.failure }
        var timing = CMSampleTimingInfo(duration: CMTime(value: duration, timescale: 90_000), presentationTimeStamp: CMTime(value: u.pts + lead, timescale: 90_000), decodeTimeStamp: CMTime(value: u.dts + lead, timescale: 90_000))
        var size = count, sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: u.format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { throw Self.failure }
        if !u.key, let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            list.first?[kCMSampleAttachmentKey_NotSync as String] = true
        }
        var waited = 0
        while !input.isReadyForMoreMediaData, writer.status == .writing, waited < 5000 { usleep(2000); waited += 1 }
        guard input.append(sample) else { throw writer.error ?? Self.failure }
    }
    private static var failure: NetError { .text("O sistema não conseguiu juntar esta transmissão em MP4.") }

    private func endGroup() throws {
        try flushVideo(); try flushAudio()
        if let p = pending { try write(p, duration: 3000); pending = nil }
        groupStart = nil; last = [:]; video = PES(); audio = PES()
    }
    private func finish() async throws -> Result {
        try audioFile?.close()
        if let writer, let input {
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? Self.failure }
        }
        guard videoURL != nil || audioURL != nil else { throw NetError.text("Nenhuma faixa de áudio ou vídeo compatível nesta transmissão.") }
        return Result(video: videoURL, audio: audioURL, videoStart: Double(firstVideo ?? 0) / 90_000, audioStart: Double(firstAudio ?? 0) / 90_000, base: Double(base ?? 0) / 90_000)
    }
}
