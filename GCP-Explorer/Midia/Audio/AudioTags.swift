import AVFoundation
import Foundation

/// Tags e capa mantidas ao converter.
struct AudioTags: Sendable {
    var title, artist, album, albumArtist, genre, year, track: String?
    var cover: Data?
    var isEmpty: Bool { cover == nil && fields.isEmpty }
    var fields: [(vorbis: String, id3: String, value: String)] {
        let all: [(String, String, String?)] = [("TITLE", "TIT2", title), ("ARTIST", "TPE1", artist), ("ALBUM", "TALB", album), ("ALBUMARTIST", "TPE2", albumArtist), ("GENRE", "TCON", genre), ("DATE", "TYER", year), ("TRACKNUMBER", "TRCK", track)]
        return all.compactMap { a, b, v in v.flatMap { $0.isEmpty ? nil : (a, b, $0) } }
    }

    static func read(_ url: URL) async -> AudioTags {
        var t = AudioTags()
        if let head = try? FileHandle(forReadingFrom: url).read(upToCount: 4), head == Data("OggS".utf8) {
            var c: [String: String] = [:]
            if let r = try? AudioOggOpusReader(url) { c = r.comments; t.cover = r.cover }
            else if let r = try? AudioVorbisReader(url) { c = r.comments; t.cover = r.cover }
            t.title = c["TITLE"]; t.artist = c["ARTIST"]; t.album = c["ALBUM"]; t.albumArtist = c["ALBUMARTIST"]; t.genre = c["GENRE"]; t.year = c["DATE"]; t.track = c["TRACKNUMBER"]
            return t
        }
        let asset = AVURLAsset(url: url)
        guard let list = try? await asset.load(.metadata) else { return t }
        func text(_ ids: [AVMetadataIdentifier]) async -> String? {
            for id in ids {
                for m in AVMetadataItem.metadataItems(from: list, filteredByIdentifier: id) {
                    if let s = try? await m.load(.stringValue), !s.isEmpty { return s }
                }
            }
            return nil
        }
        t.title = await text([.commonIdentifierTitle, .id3MetadataTitleDescription, .iTunesMetadataSongName])
        t.artist = await text([.commonIdentifierArtist, .id3MetadataLeadPerformer, .iTunesMetadataArtist])
        t.album = await text([.commonIdentifierAlbumName, .id3MetadataAlbumTitle, .iTunesMetadataAlbum])
        t.albumArtist = await text([.id3MetadataBand, .iTunesMetadataAlbumArtist])
        t.genre = await text([.commonIdentifierType, .id3MetadataContentType, .iTunesMetadataUserGenre])
        t.year = await text([.id3MetadataYear, .id3MetadataRecordingTime, .iTunesMetadataReleaseDate, .commonIdentifierCreationDate]).map { String($0.prefix(4)) }
        t.track = await text([.id3MetadataTrackNumber])
        // FLAC e outros: AVFoundation entrega as chaves Vorbis sem identificador comum.
        for m in list {
            guard let k = (m.key as? String)?.uppercased(), let s = try? await m.load(.stringValue), !s.isEmpty else { continue }
            switch k {
            case "TITLE": t.title = t.title ?? s
            case "ARTIST": t.artist = t.artist ?? s
            case "ALBUM": t.album = t.album ?? s
            case "ALBUMARTIST": t.albumArtist = t.albumArtist ?? s
            case "GENRE": t.genre = t.genre ?? s
            case "DATE": t.year = t.year ?? String(s.prefix(4))
            case "TRACKNUMBER": t.track = t.track ?? s
            default: break
            }
        }
        for m in AVMetadataItem.metadataItems(from: list, filteredByIdentifier: .commonIdentifierArtwork) {
            if let d = try? await m.load(.dataValue), d.count > 100 { t.cover = d; break }
        }
        return t
    }

    private var coverMime: String { cover?.prefix(4) == Data([0x89, 0x50, 0x4e, 0x47]) ? "image/png" : "image/jpeg" }

    // MARK: ID3v2.3 (MP3, AIFF)

    func id3() -> Data {
        guard !isEmpty else { return Data() }
        func be32(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] }
        var frames = Data()
        func add(_ id: String, _ body: Data) { frames.append(Data(id.utf8)); frames.append(contentsOf: be32(body.count)); frames.append(contentsOf: [0, 0]); frames.append(body) }
        for f in fields { add(f.id3, Data([1, 0xff, 0xfe]) + (f.value.data(using: .utf16LittleEndian) ?? Data())) }
        if let cover { add("APIC", Data([0]) + Data(coverMime.utf8) + Data([0, 3, 0]) + cover) }
        let n = frames.count
        return Data("ID3".utf8) + Data([3, 0, 0, UInt8(n >> 21 & 127), UInt8(n >> 14 & 127), UInt8(n >> 7 & 127), UInt8(n & 127)]) + frames
    }

    // MARK: Comentários Vorbis (Opus, FLAC, Vorbis)

    func vorbisBlock(vendor: String, picture: Bool = true) -> Data {
        var d = Data()
        func put(_ x: Data) { withUnsafeBytes(of: UInt32(x.count).littleEndian) { d.append(contentsOf: $0) }; d.append(x) }
        put(Data(vendor.utf8))
        var list = fields.map { Data("\($0.vorbis)=\($0.value)".utf8) }
        if picture, let p = flacPicture() { list.append(Data("METADATA_BLOCK_PICTURE=\(p.base64EncodedString())".utf8)) }
        withUnsafeBytes(of: UInt32(list.count).littleEndian) { d.append(contentsOf: $0) }
        list.forEach(put)
        return d
    }
    func flacPicture() -> Data? {
        guard let cover else { return nil }
        var d = Data()
        func be(_ n: Int) { withUnsafeBytes(of: UInt32(n).bigEndian) { d.append(contentsOf: $0) } }
        let mime = Data(coverMime.utf8)
        be(3); be(mime.count); d.append(mime); be(0); be(0); be(0); be(24); be(0); be(cover.count); d.append(cover)
        return d
    }
    static func vorbisComments(_ data: Data) -> ([String: String], Data?) {
        let b = Data(data)
        var i = 0, out: [String: String] = [:], cover: Data?
        func u32() -> Int? {
            guard i + 4 <= b.count else { return nil }
            defer { i += 4 }
            return Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
        }
        guard let v = u32(), i + v <= b.count else { return (out, nil) }
        i += v
        guard let n = u32() else { return (out, nil) }
        for _ in 0..<min(n, 10000) {
            guard let l = u32(), i + l <= b.count else { break }
            let s = String(decoding: b[i..<(i + l)], as: UTF8.self)
            i += l
            guard let eq = s.firstIndex(of: "=") else { continue }
            let key = s[..<eq].uppercased(), value = String(s[s.index(after: eq)...])
            if key == "METADATA_BLOCK_PICTURE" {
                if cover == nil, let p = Data(base64Encoded: value) { cover = picture(p) }
            } else if out[key] == nil { out[key] = value }
        }
        return (out, cover)
    }
    private static func picture(_ p: Data) -> Data? {
        func be(_ i: Int) -> Int? { i + 4 <= p.count ? Int(p[i]) << 24 | Int(p[i + 1]) << 16 | Int(p[i + 2]) << 8 | Int(p[i + 3]) : nil }
        guard let mime = be(4), let desc = be(8 + mime) else { return nil }
        let at = 12 + mime + desc + 16
        guard let n = be(at), at + 4 + n <= p.count else { return nil }
        return Data(p[(at + 4)..<(at + 4 + n)])
    }

    // MARK: Gravação em arquivos prontos

    /// Insere comentário e capa logo depois do STREAMINFO de um FLAC.
    func embedFLAC(_ url: URL) throws {
        guard !isEmpty else { return }
        let d = try Data(contentsOf: url)
        guard d.prefix(4) == Data("fLaC".utf8) else { return }
        var i = 4, kept: [(UInt8, Data)] = [], last = false
        while !last, i + 4 <= d.count {
            last = d[i] & 0x80 != 0
            let kind = d[i] & 0x7f, n = Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
            guard i + 4 + n <= d.count else { return }
            if kind != 4, kind != 6, kind != 1 { kept.append((kind, Data(d[(i + 4)..<(i + 4 + n)]))) }
            i += 4 + n
        }
        kept.append((4, vorbisBlock(vendor: "GCP Explorer", picture: false)))
        if let p = flacPicture(), p.count < 1 << 24 { kept.append((6, p)) }
        var out = Data("fLaC".utf8)
        for (k, b) in kept.enumerated() {
            out.append(b.0 | (k == kept.count - 1 ? 0x80 : 0))
            out.append(contentsOf: [UInt8(b.1.count >> 16 & 255), UInt8(b.1.count >> 8 & 255), UInt8(b.1.count & 255)])
            out.append(b.1)
        }
        out.append(d[i...])
        try out.write(to: url, options: .atomic)
    }

    /// Tags do iTunes em M4A: cópia sem recodificar.
    func embedM4A(_ url: URL) async throws {
        guard !isEmpty else { return }
        let asset = AVURLAsset(url: url)
        guard let s = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return }
        func item(_ id: AVMetadataIdentifier, _ v: (any NSCopying & NSObjectProtocol)?) -> AVMetadataItem? {
            guard let v else { return nil }
            let m = AVMutableMetadataItem()
            m.identifier = id; m.value = v; m.extendedLanguageTag = "und"
            return m
        }
        var list = [item(.iTunesMetadataSongName, title as NSString?), item(.iTunesMetadataArtist, artist as NSString?), item(.iTunesMetadataAlbum, album as NSString?),
                    item(.iTunesMetadataAlbumArtist, albumArtist as NSString?), item(.iTunesMetadataUserGenre, genre as NSString?), item(.iTunesMetadataReleaseDate, year as NSString?)].compactMap { $0 }
        if let cover, let c = item(.iTunesMetadataCoverArt, cover as NSData) as? AVMutableMetadataItem {
            c.dataType = (coverMime == "image/png" ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
            list.append(c)
        }
        s.metadata = list
        let tmp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await AudioExportSession.run(s, to: tmp, as: .m4a, progress: nil)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}

/// AVAssetExportSession com progresso e cancelamento, em iOS 17 e 18+.
enum AudioExportSession {
    static func run(_ s: AVAssetExportSession, to url: URL, as type: AVFileType, progress: (@Sendable (Double) -> Void)?) async throws {
        s.outputURL = url; s.outputFileType = type
        nonisolated(unsafe) let session = s
        let watch = Task {
            while !Task.isCancelled { progress?(Double(session.progress)); try? await Task.sleep(for: .milliseconds(200)) }
        }
        defer { watch.cancel() }
        await withTaskCancellationHandler { await session.export() } onCancel: { session.cancelExport() }
        try Task.checkCancellation()
        guard s.status == .completed else { throw s.error ?? AudioStudioError.encode(url.lastPathComponent) }
    }
}
