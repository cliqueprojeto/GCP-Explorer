import AVFoundation
import Foundation

struct AudioTech: Codable, Equatable, Hashable {
    var codec = ""
    var lossless = false
    var sampleRate = 0.0
    var bitDepth = 0
    var channels = 0
    var bitrate = 0
    var duration = 0.0
}

struct AudioReplayGain: Codable, Equatable, Hashable {
    var track: Double?, album: Double?, trackPeak: Double?, albumPeak: Double?
    /// Fator linear para o modo escolhido, limitado pelo pico.
    func factor(album useAlbum: Bool) -> Float {
        guard let db = useAlbum ? (album ?? track) : (track ?? album), db.isFinite else { return 1 }
        var g = pow(10, db / 20)
        if let p = useAlbum ? (albumPeak ?? trackPeak) : (trackPeak ?? albumPeak), p > 0 { g = min(g, 1 / p) }
        return Float(g)
    }
}

/// Tags lidas do arquivo, sem interpretação.
struct AudioFileTags: Equatable {
    var title = "", artist = "", album = "", albumArtist = "", genre = "", year = "", track = "", trackTotal = "", disc = "", discTotal = ""
    var composer = "", comment = "", lyrics = ""
    var rg = AudioReplayGain()
    var tech: AudioTech?
    var cover: Data?

    fileprivate mutating func set(_ k: WritableKeyPath<AudioFileTags, String>, _ v: String) {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        if self[keyPath: k].isEmpty { self[keyPath: k] = t }
    }
    fileprivate mutating func setRG(_ key: String, _ value: String) {
        let n = value.replacingOccurrences(of: ",", with: ".").prefix { "+-.0123456789 ".contains($0) }.trimmingCharacters(in: .whitespaces)
        guard let v = Double(n.hasPrefix("+") ? String(n.dropFirst()) : n) else { return }
        switch key.lowercased() {
        case "replaygain_track_gain": rg.track = v
        case "replaygain_album_gain": rg.album = v
        case "replaygain_track_peak": rg.trackPeak = v
        case "replaygain_album_peak": rg.albumPeak = v
        default: break
        }
    }
}

/// Port de audio-meta.js: ID3v2.2–2.4, FLAC, MP4/M4A, WAV, Ogg. O resto usa o AVFoundation.
enum AudioTagReader {
    static let genres = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise", "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock"]

    static func read(_ url: URL) async -> AudioFileTags {
        var t = AudioFileTags()
        if let d = try? Data(contentsOf: url, options: .mappedIfSafe) { t = parse(d) }
        if t.tech == nil { t = await fallback(url, t) }
        if var tech = t.tech, tech.duration <= 0, let f = try? MusicDecoder.open(url) {
            tech.duration = Double(f.length) / f.sampleRate; t.tech = tech
        }
        return t
    }

    static func parse(_ d: Data) -> AudioFileTags {
        var t = AudioFileTags()
        let size = d.count
        guard size > 12 else { return t }
        if d.tagText(0, 4) == "fLaC" { flac(d, 0, &t) }
        else if d.tagText(4, 4) == "ftyp" { mp4(d, 0, size, 0, &t) }
        else if d.tagText(0, 4) == "RIFF", d.tagText(8, 4) == "WAVE" { wav(d, &t) }
        else if d.tagText(0, 4) == "OggS" { ogg(d, &t) }
        else if d.tagText(0, 4) == "FORM" { aiff(d, &t) }
        else {
            var start = 0
            if d.tagText(0, 3) == "ID3" { start = id3(d, 0, &t) }
            if d.tagText(start, 4) == "fLaC" { flac(d, start, &t) }
            else if !(start == 0 && d[0] == 0xff && d[1] & 0xf6 == 0xf0) { t.tech = mp3(d, start) }
        }
        if var tech = t.tech, tech.bitrate == 0, tech.duration > 0 { tech.bitrate = Int((Double(size) * 8 / tech.duration / 1000).rounded()); t.tech = tech }
        if t.track.contains("/") { let p = t.track.split(separator: "/", omittingEmptySubsequences: false); t.track = String(p[0]); if t.trackTotal.isEmpty { t.trackTotal = String(p[1]) } }
        if t.disc.contains("/") { let p = t.disc.split(separator: "/", omittingEmptySubsequences: false); t.disc = String(p[0]); if t.discTotal.isEmpty { t.discTotal = String(p[1]) } }
        return t
    }

    private static func fallback(_ url: URL, _ base: AudioFileTags) async -> AudioFileTags {
        var t = base
        let asset = AVURLAsset(url: url)
        if let items = try? await asset.load(.commonMetadata) {
            for i in items {
                guard let key = i.commonKey else { continue }
                if key == .commonKeyArtwork { if t.cover == nil { t.cover = try? await i.load(.dataValue) }; continue }
                guard let v = try? await i.load(.stringValue) else { continue }
                switch key {
                case .commonKeyTitle: t.set(\.title, v)
                case .commonKeyArtist: t.set(\.artist, v)
                case .commonKeyAlbumName: t.set(\.album, v)
                case .commonKeyCreationDate: t.set(\.year, String(v.prefix(4)))
                case .commonKeyType: t.set(\.genre, v)
                default: break
                }
            }
        }
        if let f = try? AVAudioFile(forReading: url) {
            let ext = url.pathExtension.uppercased(), s = f.fileFormat.streamDescription.pointee
            let pcm = s.mFormatID == kAudioFormatLinearPCM
            t.tech = AudioTech(codec: pcm ? "PCM" : s.mFormatID == kAudioFormatAppleLossless ? "ALAC" : ext, lossless: pcm || s.mFormatID == kAudioFormatAppleLossless,
                               sampleRate: s.mSampleRate, bitDepth: pcm ? Int(s.mBitsPerChannel) : 0, channels: Int(s.mChannelsPerFrame), duration: Double(f.length) / f.processingFormat.sampleRate)
            if var tech = t.tech, tech.duration > 0, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize { tech.bitrate = Int(Double(size) * 8 / tech.duration / 1000); t.tech = tech }
        }
        return t
    }

    // MARK: ID3

    static func syncsafe(_ d: Data, _ o: Int) -> Int {
        guard o + 4 <= d.count else { return 0 }
        return Int(d[o] & 127) << 21 | Int(d[o + 1] & 127) << 14 | Int(d[o + 2] & 127) << 7 | Int(d[o + 3] & 127)
    }
    private static func text(_ b: Data, _ enc: UInt8) -> String {
        switch enc {
        case 0:
            // Muitos arquivos marcam Latin-1 mas gravam UTF-8.
            if b.contains(where: { $0 >= 0x80 }), let s = String(data: b, encoding: .utf8) { return s }
            return String(data: b, encoding: .isoLatin1) ?? ""
        case 1: return String(data: b, encoding: b.starts(with: [0xff, 0xfe]) || b.starts(with: [0xfe, 0xff]) ? .utf16 : .utf16LittleEndian) ?? ""
        case 2: return String(data: b, encoding: .utf16BigEndian) ?? ""
        default: return String(decoding: b, as: UTF8.self)
        }
    }
    /// Separa em NUL (duplo em UTF-16): devolve o que vem antes e o resto.
    private static func cut(_ b: Data, _ enc: UInt8) -> (Data, Data) {
        let a = Data(b)
        if enc == 1 || enc == 2 {
            var i = 0
            while i + 1 < a.count { if a[i] == 0 && a[i + 1] == 0 { return (a.subdata(in: 0..<i), a.subdata(in: (i + 2)..<a.count)) }; i += 2 }
            return (a, Data())
        }
        guard let i = a.firstIndex(of: 0) else { return (a, Data()) }
        return (a.subdata(in: 0..<i), a.subdata(in: (i + 1)..<a.count))
    }
    static func cleanGenre(_ g: String) -> String {
        let v = g.trimmingCharacters(in: .whitespaces)
        var num = v, rest = ""
        if v.hasPrefix("("), let e = v.firstIndex(of: ")") { num = String(v[v.index(after: v.startIndex)..<e]); rest = String(v[v.index(after: e)...]).trimmingCharacters(in: .whitespaces) }
        guard let n = Int(num) else { return v }
        return rest.isEmpty ? (genres.indices.contains(n) ? genres[n] : v) : rest
    }

    private static let id3Map: [String: WritableKeyPath<AudioFileTags, String>] = [
        "TIT2": \.title, "TPE1": \.artist, "TALB": \.album, "TPE2": \.albumArtist, "TYER": \.year, "TDRC": \.year, "TCON": \.genre, "TRCK": \.track, "TPOS": \.disc, "TCOM": \.composer,
        "TT2": \.title, "TP1": \.artist, "TAL": \.album, "TP2": \.albumArtist, "TYE": \.year, "TCO": \.genre, "TRK": \.track, "TPA": \.disc, "TCM": \.composer]

    /// Devolve onde a tag termina.
    static func id3(_ d: Data, _ base: Int, _ t: inout AudioFileTags) -> Int {
        guard base + 10 <= d.count, d.tagText(base, 3) == "ID3" else { return base }
        let ver = d[base + 3], flags = d[base + 5], size = syncsafe(d, base + 6)
        let end = min(d.count, base + 10 + size), after = base + 10 + size + (flags & 0x10 != 0 ? 10 : 0)
        var body = d.subdata(in: (base + 10)..<end)
        if flags & 0x80 != 0 && ver < 4 { body = unsync(body) }
        var p = 0
        if flags & 0x40 != 0 { p = ver == 4 ? syncsafe(body, 0) : Int(body.musicBE32(0)) + 4 }
        let idLen = ver == 2 ? 3 : 4, hdr = ver == 2 ? 6 : 10
        while p >= 0, p + hdr < body.count, body[p] != 0 {
            let id = body.tagText(p, idLen)
            let n = ver == 2 ? Int(body[p + 3]) << 16 | Int(body[p + 4]) << 8 | Int(body[p + 5]) : ver == 4 ? syncsafe(body, p + 4) : Int(body.musicBE32(p + 4))
            guard n > 0, p + hdr + n <= body.count else { break }
            var f = body.subdata(in: (p + hdr)..<(p + hdr + n))
            if ver == 4 {
                let ff = body[p + 9]
                if ff & 1 != 0, f.count > 4 { f = f.subdata(in: 4..<f.count) }
                if ff & 2 != 0 || flags & 0x80 != 0 { f = unsync(f) }
            }
            frame(id, f, &t)
            p += hdr + n
        }
        return min(after, d.count)
    }
    private static func unsync(_ d: Data) -> Data {
        var out = Data(capacity: d.count), last: UInt8 = 0
        for b in d { if last == 0xff && b == 0 { last = 0; continue }; out.append(b); last = b }
        return out
    }
    private static func frame(_ id: String, _ f: Data, _ t: inout AudioFileTags) {
        guard f.count > 1 else { return }
        let enc = f[0], rest = f.subdata(in: 1..<f.count)
        if let key = id3Map[id] {
            var v = text(rest, enc).split(separator: "\0").map(String.init).joined(separator: "; ")
            if key == \AudioFileTags.year { v = String(v.prefix(4)) }
            if key == \AudioFileTags.genre { v = v.components(separatedBy: "; ").map(cleanGenre).joined(separator: "; ") }
            t.set(key, v)
        } else if id == "TXXX" || id == "TXX" {
            let (a, b) = cut(rest, enc)
            let desc = text(a, enc).trimmingCharacters(in: .controlCharacters).lowercased(), v = text(b, enc)
            t.setRG(desc, v.trimmingCharacters(in: .controlCharacters))
            if desc == "album artist" || desc == "albumartist" { t.set(\.albumArtist, v) }
        } else if (id == "COMM" || id == "COM" || id == "USLT" || id == "ULT"), rest.count > 3 {
            let (desc, b) = cut(rest.subdata(in: 3..<rest.count), enc)
            let v = text(b, enc)
            if id.hasPrefix("C") { if !text(desc, enc).lowercased().hasPrefix("itun") { t.set(\.comment, v) } } else if t.lyrics.isEmpty { t.lyrics = v.trimmingCharacters(in: .controlCharacters.union(.whitespaces)) }
        } else if (id == "APIC" || id == "PIC"), t.cover == nil, rest.count > 16 {
            var b: Data
            if id == "PIC" { b = rest.subdata(in: 4..<rest.count) } else { let (_, r) = cut(rest, 0); guard r.count > 1 else { return }; b = r.subdata(in: 1..<r.count) }
            (_, b) = cut(b, enc)
            if b.count > 32 { t.cover = b }
        }
    }

    // MARK: FLAC / Vorbis

    static func flac(_ d: Data, _ base: Int, _ t: inout AudioFileTags) {
        var p = base + 4
        while p + 4 <= d.count {
            let last = d[p] & 0x80 != 0, type = d[p] & 0x7f, len = Int(d[p + 1]) << 16 | Int(d[p + 2]) << 8 | Int(d[p + 3])
            p += 4
            guard p + len <= d.count else { return }
            if type == 0, len >= 18 {
                let sr = Int(d[p + 10]) << 12 | Int(d[p + 11]) << 4 | Int(d[p + 12]) >> 4
                let bits = (Int(d[p + 12] & 1) << 4 | Int(d[p + 13]) >> 4) + 1
                let total = Double(d[p + 13] & 15) * 4294967296 + Double(d.musicBE32(p + 14))
                t.tech = AudioTech(codec: "FLAC", lossless: true, sampleRate: Double(sr), bitDepth: bits, channels: Int(d[p + 12] >> 1 & 7) + 1, duration: sr > 0 ? total / Double(sr) : 0)
            } else if type == 4 { vorbis(d.subdata(in: p..<(p + len)), &t) }
            else if type == 6, t.cover == nil { t.cover = picture(d.subdata(in: p..<(p + len))) }
            p += len
            if last { return }
        }
    }
    static func picture(_ b: Data) -> Data? {
        var p = 4
        let m = Int(b.musicBE32(p)); p += 4 + m
        guard p + 4 <= b.count else { return nil }
        p += 4 + Int(b.musicBE32(p)) + 16
        guard p + 4 <= b.count else { return nil }
        let n = Int(b.musicBE32(p)); p += 4
        return n > 32 && p + n <= b.count ? b.subdata(in: p..<(p + n)) : nil
    }
    private static let vorbisMap: [String: WritableKeyPath<AudioFileTags, String>] = [
        "title": \.title, "artist": \.artist, "album": \.album, "albumartist": \.albumArtist, "album artist": \.albumArtist, "album_artist": \.albumArtist, "genre": \.genre,
        "tracknumber": \.track, "discnumber": \.disc, "composer": \.composer, "comment": \.comment, "description": \.comment, "lyrics": \.lyrics, "unsyncedlyrics": \.lyrics,
        "totaltracks": \.trackTotal, "tracktotal": \.trackTotal, "totaldiscs": \.discTotal, "disctotal": \.discTotal]
    static func vorbis(_ b: Data, _ t: inout AudioFileTags) {
        var p = 4 + Int(b.musicLE32(0))
        guard p + 4 <= b.count else { return }
        let n = Int(b.musicLE32(p)); p += 4
        for _ in 0..<n {
            guard p + 4 <= b.count else { return }
            let len = Int(b.musicLE32(p)); p += 4
            guard p + len <= b.count else { return }
            let s = String(decoding: b[p..<(p + len)], as: UTF8.self); p += len
            guard let eq = s.firstIndex(of: "=") else { continue }
            let k = s[..<eq].lowercased(), v = String(s[s.index(after: eq)...])
            if k == "date" || k == "year" { t.set(\.year, String(v.prefix(4))) }
            else if k == "artist" || k == "genre", let key = vorbisMap[k], !t[keyPath: key].isEmpty, !v.isEmpty { t[keyPath: key] += "; " + v }
            else if k.hasPrefix("replaygain_") { t.setRG(k, v) }
            else if k == "r128_track_gain", let g = Double(v) { t.rg.track = g / 256 + 5 }
            else if k == "r128_album_gain", let g = Double(v) { t.rg.album = g / 256 + 5 }
            else if k == "metadata_block_picture", t.cover == nil { t.cover = Data(base64Encoded: v, options: .ignoreUnknownCharacters).flatMap(picture) }
            else if let key = vorbisMap[k] { t.set(key, v) }
        }
    }

    private static func ogg(_ d: Data, _ t: inout AudioFileTags) {
        // Junta os dois primeiros pacotes (cabeçalho e comentários), mesmo em várias páginas.
        var packets: [Data] = [], cur = Data(), p = 0
        while p + 27 <= d.count, d.tagText(p, 4) == "OggS", packets.count < 2 {
            let segs = Int(d[p + 26]); var body = p + 27 + segs
            guard body <= d.count else { break }
            for i in 0..<segs where packets.count < 2 {
                let len = Int(d[p + 27 + i])
                guard body + len <= d.count else { break }
                cur.append(d.subdata(in: body..<(body + len))); body += len
                if len < 255 { packets.append(cur); cur = Data() }
            }
            p = p + 27 + segs + (0..<segs).reduce(0) { $0 + Int(d[p + 27 + $1]) }
        }
        guard let h = packets.first, h.count >= 16 else { return }
        var last: Int64 = 0
        var q = max(0, d.count - 65_536)
        while q + 14 <= d.count {
            guard let r = d.range(of: Data("OggS".utf8), in: q..<d.count) else { break }
            if r.lowerBound + 14 <= d.count { last = Int64(bitPattern: UInt64(d.musicLE32(r.lowerBound + 6)) | UInt64(d.musicLE32(r.lowerBound + 10)) << 32) }
            q = r.upperBound
        }
        if h.tagText(0, 8) == "OpusHead" {
            let skip = Double(Int(h[10]) | Int(h[11]) << 8)
            t.tech = AudioTech(codec: "Opus", sampleRate: 48000, channels: Int(h[9]), duration: max(0, Double(last) - skip) / 48000)
            if packets.count > 1, packets[1].count > 16 { vorbis(packets[1].subdata(in: 8..<packets[1].count), &t) }
        } else if h.tagText(1, 6) == "vorbis" {
            let sr = Double(h.musicLE32(12))
            t.tech = AudioTech(codec: "Vorbis", sampleRate: sr, channels: Int(h[11]), duration: sr > 0 ? max(0, Double(last)) / sr : 0)
            if packets.count > 1, packets[1].count > 15 { vorbis(packets[1].subdata(in: 7..<packets[1].count), &t) }
        }
    }

    // MARK: MP4

    private static let ilst: [String: WritableKeyPath<AudioFileTags, String>] = [
        "\u{a9}nam": \.title, "\u{a9}ART": \.artist, "\u{a9}alb": \.album, "aART": \.albumArtist, "\u{a9}day": \.year, "\u{a9}gen": \.genre, "\u{a9}wrt": \.composer, "\u{a9}cmt": \.comment, "\u{a9}lyr": \.lyrics]

    static func mp4(_ d: Data, _ start: Int, _ end: Int, _ depth: Int, _ t: inout AudioFileTags) {
        var p = start
        while p + 8 <= end, depth < 12 {
            var size = Int(d.musicBE32(p)), hdr = 8
            let type = d.tagText(p + 4, 4)
            if size == 1, p + 16 <= end { size = Int(d.musicBE32(p + 8)) << 32 | Int(d.musicBE32(p + 12)); hdr = 16 }
            if size == 0 { size = end - p }
            guard size >= hdr else { return }
            let b = p + hdr, stop = min(end, p + size)
            switch type {
            case "moov", "udta", "trak", "mdia", "minf", "stbl", "ilst": mp4(d, b, stop, depth + 1, &t)
            case "meta": mp4(d, d.tagText(b + 4, 4) == "hdlr" ? b : b + 4, stop, depth + 1, &t)
            case "mdhd" where b + 24 <= stop:
                let v1 = d[b] == 1, ts = Double(d.musicBE32(b + (v1 ? 20 : 12)))
                let du = v1 ? Double(d.musicBE32(b + 24)) * 4294967296 + Double(d.musicBE32(b + 28)) : Double(d.musicBE32(b + 16))
                var tech = t.tech ?? AudioTech()
                if ts > 0, tech.duration == 0 { tech.duration = du / ts }
                t.tech = tech
            case "stsd" where b + 52 <= stop:
                let e = b + 8, f = d.tagText(e + 4, 4)
                guard ["alac", "mp4a", "fLaC", "Opus", "ac-3", "ec-3"].contains(f) else { break }
                var tech = t.tech ?? AudioTech()
                tech.codec = ["alac": "ALAC", "mp4a": "AAC", "fLaC": "FLAC", "ac-3": "AC-3", "ec-3": "E-AC-3"][f] ?? f
                tech.lossless = f == "alac" || f == "fLaC"
                tech.channels = Int(d[e + 24]) << 8 | Int(d[e + 25])
                tech.bitDepth = tech.lossless ? Int(d[e + 26]) << 8 | Int(d[e + 27]) : 0
                tech.sampleRate = Double(d.musicBE32(e + 32) >> 16)
                if f == "alac", d.tagText(e + 40, 4) == "alac", e + 72 <= stop { tech.bitDepth = Int(d[e + 53]); tech.sampleRate = Double(d.musicBE32(e + 68)) }
                t.tech = tech
            default:
                if depth > 0, ilst[type] != nil || ["trkn", "disk", "covr", "gnre", "----"].contains(type) { ilstItem(d, type, b, stop, &t) }
            }
            p += size
        }
    }
    private static func ilstItem(_ d: Data, _ type: String, _ start: Int, _ stop: Int, _ t: inout AudioFileTags) {
        var q = start, name = ""
        while q + 12 <= stop {
            let n = Int(d.musicBE32(q)), k = d.tagText(q + 4, 4)
            guard n >= 12, q + n <= stop else { return }
            if k == "name" { name = String(decoding: d[(q + 12)..<(q + n)], as: UTF8.self) }
            else if k == "data", n > 16 {
                let v = d.subdata(in: (q + 16)..<(q + n)), s = String(decoding: v, as: UTF8.self)
                if type == "covr" { if t.cover == nil { t.cover = v } }
                else if type == "trkn" || type == "disk", v.count >= 6 {
                    let a = Int(v[2]) << 8 | Int(v[3]), b = Int(v[4]) << 8 | Int(v[5])
                    if a > 0 { t.set(type == "trkn" ? \.track : \.disc, String(a)) }
                    if b > 0 { t.set(type == "trkn" ? \.trackTotal : \.discTotal, String(b)) }
                } else if type == "gnre", v.count >= 2 { let g = Int(v[0]) << 8 | Int(v[1]) - 1; if genres.indices.contains(g) { t.set(\.genre, genres[g]) } }
                else if type == "----" { t.setRG(name, s) }
                else if let key = ilst[type] { t.set(key, key == \AudioFileTags.year ? String(s.prefix(4)) : s) }
            }
            q += n
        }
    }

    // MARK: WAV / AIFF / MP3

    private static func wav(_ d: Data, _ t: inout AudioFileTags) {
        var p = 12, rate = 0.0
        while p + 8 <= d.count {
            let id = d.tagText(p, 4), size = Int(d.musicLE32(p + 4)), b = p + 8
            if id == "fmt ", b + 16 <= d.count {
                let l = d.musicLE32(b), m = d.musicLE32(b + 12)
                t.tech = AudioTech(codec: "PCM", lossless: true, sampleRate: Double(d.musicLE32(b + 4)), bitDepth: Int(m >> 16), channels: Int(l >> 16))
                rate = Double(d.musicLE32(b + 8))
            } else if id == "data", rate > 0 { t.tech?.duration = Double(min(size, d.count - b)) / rate }
            else if id.lowercased() == "id3 ", b + size <= d.count { _ = id3(d.subdata(in: b..<(b + size)), 0, &t) }
            else if id == "LIST", d.tagText(b, 4) == "INFO" {
                let map: [String: WritableKeyPath<AudioFileTags, String>] = ["INAM": \.title, "IART": \.artist, "IPRD": \.album, "ICRD": \.year, "IGNR": \.genre, "ITRK": \.track, "IPRT": \.track, "ICMT": \.comment]
                var q = b + 4
                while q + 8 <= min(d.count, b + size) {
                    let n = Int(d.musicLE32(q + 4))
                    guard q + 8 + n <= d.count else { break }
                    if let k = map[d.tagText(q, 4)] { let s = text(d.subdata(in: (q + 8)..<(q + 8 + n)), 0); t.set(k, k == \AudioFileTags.year ? String(s.prefix(4)) : s) }
                    q += 8 + n + (n & 1)
                }
            }
            p = b + size + (size & 1)
        }
    }
    private static func aiff(_ d: Data, _ t: inout AudioFileTags) {
        var p = 12
        while p + 8 <= d.count {
            let id = d.tagText(p, 4), size = Int(d.musicBE32(p + 4)), b = p + 8
            if id == "COMM", b + 18 <= d.count {
                let exp = Int(d[b + 8]) << 8 | Int(d[b + 9]), mant = Double(d.musicBE32(b + 10))
                let sr = mant * pow(2, Double(exp - 16383 - 31)), frames = Double(d.musicBE32(b + 2))
                t.tech = AudioTech(codec: "PCM", lossless: true, sampleRate: sr, bitDepth: Int(d[b + 6]) << 8 | Int(d[b + 7]), channels: Int(d[b]) << 8 | Int(d[b + 1]), duration: sr > 0 ? frames / sr : 0)
            } else if id == "ID3 ", b + size <= d.count { _ = id3(d.subdata(in: b..<(b + size)), 0, &t) }
            else if id == "NAME", b + size <= d.count { t.set(\.title, text(d.subdata(in: b..<(b + size)), 0)) }
            else if id == "AUTH", b + size <= d.count { t.set(\.artist, text(d.subdata(in: b..<(b + size)), 0)) }
            p = b + size + (size & 1)
        }
    }
    static func mp3(_ d: Data, _ start: Int) -> AudioTech? {
        let v1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320], v2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let rates = [[44100.0, 48000, 32000], [22050, 24000, 16000], [11025, 12000, 8000]]
        func header(_ i: Int) -> (first: Bool, sr: Double, br: Int, mono: Bool, size: Int)? {
            guard i + 4 <= d.count, d[i] == 0xff, d[i + 1] & 0xe0 == 0xe0 else { return nil }
            let ver = d[i + 1] >> 3 & 3, layer = d[i + 1] >> 1 & 3, bi = Int(d[i + 2] >> 4), si = Int(d[i + 2] >> 2 & 3)
            guard ver != 1, layer == 1, bi > 0, bi < 15, si < 3 else { return nil }
            let first = ver == 3, sr = rates[first ? 0 : ver == 2 ? 1 : 2][si], br = first ? v1[bi] : v2[bi]
            return (first, sr, br, d[i + 3] >> 6 == 3, Int(Double(first ? 144 : 72) * Double(br) * 1000 / sr) + Int(d[i + 2] >> 1 & 1))
        }
        var i = start
        while i + 4 < d.count, i < start + 65536 {
            // Dois quadros seguidos: evita sincronia falsa.
            guard let h = header(i), i + h.size + 4 > d.count || header(i + h.size) != nil else { i += 1; continue }
            let x = i + 4 + (h.first ? (h.mono ? 17 : 32) : (h.mono ? 9 : 17)), tag = d.tagText(x, 4), body = Double(d.count - i)
            var duration = 0.0, br = h.br
            var frames = 0.0
            if tag == "Xing" || tag == "Info", d.musicBE32(x + 4) & 1 == 1 { frames = Double(d.musicBE32(x + 8)) }
            else if d.tagText(i + 36, 4) == "VBRI" { frames = Double(d.musicBE32(i + 50)) }
            if frames > 0 { duration = frames * (h.first ? 1152 : 576) / h.sr; br = Int((body * 8 / duration / 1000).rounded()) }
            if duration == 0 { duration = body * 8 / (Double(br) * 1000) }
            return AudioTech(codec: "MP3", sampleRate: h.sr, channels: h.mono ? 1 : 2, bitrate: br, duration: duration)
        }
        return nil
    }
}

extension Data {
    /// Bytes como texto Latin-1; "" fora dos limites.
    func tagText(_ o: Int, _ n: Int) -> String {
        guard o >= 0, n >= 0, o + n <= count else { return "" }
        return String(self[(startIndex + o)..<(startIndex + o + n)].map { Character(UnicodeScalar($0)) })
    }
}
