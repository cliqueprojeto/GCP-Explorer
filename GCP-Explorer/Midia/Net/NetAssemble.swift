import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct NetPlan: Codable { var video: NetStream?; var audio: NetStream? }

/// Baixa e monta transmissões segmentadas (HLS e DASH) num arquivo comum.
enum NetAssemble {
    typealias Progress = @Sendable (_ bytes: Int64, _ fraction: Double) -> Void

    static func plan(_ source: NetSource, options: NetOptions) async throws -> NetPlan {
        let data = try await NetHTTP.data(source.url, max: 64 << 20)
        if source.kind == .dash {
            let d = try NetDASH.parse(data, manifest: source.url)
            var s = source
            if s.videoRep == nil, s.audioRep == nil {
                guard let best = options.pick(d.sources(source.url)) else { throw NetError.text("Nenhuma faixa de áudio ou vídeo compatível nesta transmissão.") }
                s = best
            }
            var p = NetPlan()
            if options.mode == .video || s.audioRep == nil, let v = s.videoRep { p.video = try await d.stream(v, manifest: source.url) }
            if let a = s.audioRep { p.audio = try await d.stream(a, manifest: source.url) }
            return p
        }
        let text = String(decoding: data, as: UTF8.self)
        if NetHLS.isMaster(text) {
            guard let best = options.pick(try NetHLS.master(text, base: source.url).sources) else { throw NetError.text("A lista de reprodução está vazia.") }
            return try await plan(best, options: options)
        }
        var p = NetPlan()
        let main = try NetHLS.media(text, base: source.url)
        if !source.hasVideo { p.audio = main; return p }
        if let a = source.audioURL { p.audio = try NetHLS.media(String(decoding: try await NetHTTP.data(a, max: 64 << 20), as: UTF8.self), base: a) }
        if options.mode == .video || p.audio == nil { p.video = main }
        return p
    }

    struct Tracks { var video: [(URL, Double)] = []; var audio: [(URL, Double)] = []; var base = 0.0; var transport = false }

    static func fetch(_ plan: NetPlan, wantVideo: Bool, dir: URL, progress: @escaping Progress) async throws -> Tracks {
        let count = (plan.video?.segments.count ?? 0) + (plan.audio?.segments.count ?? 0)
        let meter = NetMeter(count: count, report: progress)
        var out = Tracks()
        if let v = plan.video {
            let files = try await NetStreamFetch.run(v, into: dir.appendingPathComponent("v")) { n, _ in meter.add(n) }
            let r = try await assemble(v, files, wantVideo: wantVideo, dir: dir, name: "v")
            out.video = r.video; out.base = r.base; out.transport = r.transport
            if plan.audio == nil { out.audio = r.audio }
        }
        if let a = plan.audio {
            let files = try await NetStreamFetch.run(a, into: dir.appendingPathComponent("a")) { n, _ in meter.add(n) }
            let r = try await assemble(a, files, wantVideo: false, dir: dir, name: "a")
            out.audio = r.audio.isEmpty ? r.video : r.audio
            // Relógios TS separados: mantém a diferença real entre som e imagem.
            let gap = r.base - out.base
            if plan.video != nil, out.transport, r.transport, abs(gap) < 5 { out.audio = out.audio.map { ($0.0, $0.1 + gap) } }
            if plan.video == nil { out.base = r.base }
        }
        return out
    }

    private static func assemble(_ stream: NetStream, _ files: [URL], wantVideo: Bool, dir: URL, name: String) async throws -> Tracks {
        guard let firstMedia = stream.segments.firstIndex(where: { !$0.isInit }) else { throw NetError.text("A lista de reprodução está vazia.") }
        var starts: [Int: Double] = [:], clock = 0.0
        for s in stream.segments { if starts[s.group] == nil { starts[s.group] = clock }; clock += s.duration }
        let head = try Data(contentsOf: files[firstMedia], options: .mappedIfSafe)
        let work = dir.appendingPathComponent("join-" + name)
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var out = Tracks()
        if NetMedia.sniff(head) == "ts" || (head.first == 0x47 && head.count == 188) {
            let r = try await NetTS.demux(zip(files, stream.segments).map { ($0, $1.group) }, starts: starts, wantVideo: wantVideo, dir: work)
            if let v = r.video { out.video = [(v, r.videoStart)] }
            if let a = r.audio { out.audio = [(a, r.audioStart)] }
            out.base = r.base; out.transport = true
            return out
        }
        let bare = stripID3(head)
        if let ext = NetMedia.sniff(bare), ["aac", "mp3", "ac3"].contains(ext) {
            let url = work.appendingPathComponent("audio." + ext)
            try NetStreamFetch.join(files, to: url, transform: stripID3)
            out.audio = [(url, 0)]
            return out
        }
        guard isMP4(head) || stream.segments.contains(where: \.isInit) else { throw NetError.text("Formato de transmissão não reconhecido.") }
        // fMP4: cabeçalho + trechos já formam um arquivo. Cada descontinuidade vira um arquivo.
        var header: URL?, groups: [(Int, [URL])] = []
        for (s, f) in zip(stream.segments, files) {
            if groups.last?.0 != s.group { groups.append((s.group, s.isInit ? [] : [header].compactMap { $0 })) }
            if s.isInit { header = f }
            groups[groups.count - 1].1.append(f)
        }
        for (g, list) in groups where list.count > 0 {
            let url = work.appendingPathComponent("\(g).mp4")
            try NetStreamFetch.join(list, to: url)
            out.video.append((url, starts[g] ?? 0))
        }
        if let h = header, let start = try decodeStart(Data(contentsOf: h, options: .mappedIfSafe), head) { out.base = start }
        return out
    }
    /// Relógio do primeiro trecho fMP4 (tfdt ÷ escala do mdhd), usado para alinhar as legendas.
    private static func decodeStart(_ header: Data, _ media: Data) throws -> Double? {
        func number(_ d: Data, _ at: Int, _ size: Int) -> Double? {
            guard at >= d.startIndex, at + size <= d.endIndex else { return nil }
            return d[at..<at + size].reduce(0.0) { $0 * 256 + Double($1) }
        }
        guard let m = header.range(of: Data("mdhd".utf8))?.upperBound, let t = media.range(of: Data("tfdt".utf8))?.upperBound, m < header.endIndex, t < media.endIndex,
              let scale = number(header, m + (header[m] == 1 ? 20 : 12), 4), scale > 0, let time = number(media, t + 4, media[t] == 1 ? 8 : 4) else { return nil }
        return time / scale
    }
    private static func isMP4(_ d: Data) -> Bool {
        guard d.count > 8 else { return false }
        return ["ftyp", "styp", "moof", "sidx", "moov", "emsg", "prft"].contains(String(decoding: d[(d.startIndex + 4)..<(d.startIndex + 8)], as: UTF8.self))
    }
    static func stripID3(_ data: Data) -> Data {
        var d = data
        while d.count > 10, d.prefix(3) == Data("ID3".utf8) {
            let b = [UInt8](d.prefix(10))
            let n = 10 + (Int(b[6]) << 21 | Int(b[7]) << 14 | Int(b[8]) << 7 | Int(b[9]))
            guard n < d.count else { return Data() }
            d = d.subdata(in: (d.startIndex + n)..<d.endIndex)
        }
        return d
    }

    /// Capa em JPEG pequeno, seja qual for o formato publicado.
    static func artwork(_ url: URL?) async -> Data? {
        guard let url, let raw = try? await NetHTTP.data(url, tries: 2, max: 15 << 20), let src = CGImageSourceCreateWithData(raw as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1000, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
}

private final class NetMeter: @unchecked Sendable {
    private let lock = NSLock(), count: Int, report: NetAssemble.Progress
    private var bytes: Int64 = 0, done = 0
    init(count: Int, report: @escaping NetAssemble.Progress) { self.count = max(1, count); self.report = report }
    func add(_ n: Int64) {
        lock.lock(); bytes += n; done += 1
        let b = bytes, f = Double(done) / Double(count)
        lock.unlock()
        report(b, f)
    }
}
