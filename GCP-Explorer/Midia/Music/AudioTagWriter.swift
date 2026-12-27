import AVFoundation
import Foundation

/// Campos a gravar: ausente = manter, "" = apagar.
struct AudioTagPatch: Equatable {
    enum Field: String, CaseIterable { case title, artist, albumArtist, album, year, genre, track, disc, composer, comment }
    enum Cover: Equatable { case keep, remove, set(Data) }
    /// `track`/`disc` aceitam "3" ou "3/12".
    var fields: [Field: String] = [:]
    var cover: Cover = .keep
    var isEmpty: Bool { fields.isEmpty && cover == .keep }
}

enum AudioTagWriteError: LocalizedError {
    case format(String), damaged, verify, tooBig
    var errorDescription: String? {
        switch self {
        case .format(let e): L("A gravação de tags dentro do arquivo não é possível em {0}.", e.uppercased())
        case .damaged: L("O arquivo tem uma estrutura que não pode ser alterada com segurança.")
        case .verify: L("A cópia com as tags novas não passou na conferência; o arquivo não foi alterado.")
        case .tooBig: L("A capa é grande demais para este formato.")
        }
    }
}

/// Port de tag-writer.js (MP3 e FLAC), mais M4A. O áudio nunca é recomprimido.
enum AudioTagWriter {
    static func canWrite(_ ext: String) -> Bool { ["mp3", "flac", "m4a", "m4b"].contains(ext.lowercased()) }

    /// Grava numa cópia ao lado, confere (abre, mesma duração, tags certas) e só então troca.
    static func write(_ patch: AudioTagPatch, to url: URL) throws {
        let src = try Data(contentsOf: url, options: .mappedIfSafe)
        let out = try apply(patch, to: src, ext: url.pathExtension)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tag-" + UUID().uuidString).appendingPathExtension(url.pathExtension)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try out.write(to: tmp)
        try verify(tmp, against: url, patch: patch)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    static func apply(_ patch: AudioTagPatch, to d: Data, ext: String) throws -> Data {
        if d.tagText(0, 4) == "fLaC" { return try flac(d, patch) }
        if d.tagText(4, 4) == "ftyp" { return try mp4(d, patch) }
        if ext.lowercased() == "mp3" { return try mp3(d, patch) }
        throw AudioTagWriteError.format(ext)
    }

    private static func verify(_ new: URL, against old: URL, patch: AudioTagPatch) throws {
        guard let a = try? AVAudioFile(forReading: old), let b = try? AVAudioFile(forReading: new),
              a.length == b.length, a.processingFormat == b.processingFormat else { throw AudioTagWriteError.verify }
        // Primeiro e último trechos decodificados têm de ser idênticos.
        for at in [0, max(0, a.length - 8192)] {
            guard let x = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 4096), let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 4096) else { throw AudioTagWriteError.verify }
            a.framePosition = at; b.framePosition = at
            guard a.length > at else { continue }
            try a.read(into: x); try b.read(into: y)
            guard x.frameLength == y.frameLength, let p = x.floatChannelData, let q = y.floatChannelData,
                  memcmp(p[0], q[0], Int(x.frameLength) * 4) == 0 else { throw AudioTagWriteError.verify }
        }
        let t = AudioTagReader.parse(try Data(contentsOf: new, options: .mappedIfSafe))
        for (k, v) in patch.fields {
            let got: String
            switch k {
            case .title: got = t.title
            case .artist: got = t.artist
            case .album: got = t.album
            case .albumArtist: got = t.albumArtist
            case .genre: got = t.genre
            case .composer: got = t.composer
            case .comment, .year, .track, .disc: continue
            }
            if got != v.trimmingCharacters(in: .whitespacesAndNewlines) { throw AudioTagWriteError.verify }
        }
        switch patch.cover {
        case .set(let c): if t.cover != c { throw AudioTagWriteError.verify }
        case .remove: if t.cover != nil { throw AudioTagWriteError.verify }
        case .keep: break
        }
    }

    private static func be32(_ n: Int) -> Data { Data([UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)]) }
    private static func le32(_ n: Int) -> Data { Data(be32(n).reversed()) }
    private static func isPNG(_ d: Data) -> Bool { d.starts(with: [0x89, 0x50]) }

    // MARK: MP3 (ID3v2.3)

    private static let id3: [(AudioTagPatch.Field, String)] = [(.title, "TIT2"), (.artist, "TPE1"), (.albumArtist, "TPE2"), (.album, "TALB"), (.year, "TYER"), (.genre, "TCON"), (.track, "TRCK"), (.disc, "TPOS"), (.composer, "TCOM")]
    private static func utf16(_ s: String) -> Data { Data([0xff, 0xfe]) + (s.data(using: .utf16LittleEndian) ?? Data()) }
    private static func frame(_ id: String, _ body: Data, _ flags: [UInt8] = [0, 0]) -> Data { Data(id.utf8) + be32(body.count) + Data(flags) + body }

    static func mp3(_ d: Data, _ patch: AudioTagPatch) throws -> Data {
        var drop = Set(id3.filter { patch.fields[$0.0] != nil }.map(\.1)), kept = Data(), end = 0
        if patch.fields[.comment] != nil { drop.insert("COMM") }
        if patch.cover != .keep { drop.insert("APIC") }
        if drop.contains("TYER") { drop.formUnion(["TDRC", "TDAT"]) }
        if d.tagText(0, 3) == "ID3" {
            let ver = d[3], flags = d[5], size = AudioTagReader.syncsafe(d, 6)
            end = 10 + size + (flags & 0x10 != 0 ? 10 : 0)
            guard end <= d.count else { throw AudioTagWriteError.damaged }
            if ver < 3 || flags & 0x80 != 0 {
                // Tag antiga ou dessincronizada: relê os campos conhecidos e regrava em 2.3.
                var t = AudioFileTags(); _ = AudioTagReader.id3(d, 0, &t)
                kept = known(t, except: drop)
            } else {
                var p = 10
                if flags & 0x40 != 0 { p += ver == 4 ? AudioTagReader.syncsafe(d, p) : Int(d.musicBE32(p)) + 4 }
                while p + 10 <= 10 + size, d[p] != 0 {
                    let id = d.tagText(p, 4), n = ver == 4 ? AudioTagReader.syncsafe(d, p + 4) : Int(d.musicBE32(p + 4))
                    guard id.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }), n > 0, p + 10 + n <= 10 + size else { break }
                    var body = d.subdata(in: (p + 10)..<(p + 10 + n)), fl = [d[p + 8], d[p + 9]], use = !drop.contains(id)
                    if ver == 4 {
                        // 2.4 → 2.3: sem indicador de tamanho; texto UTF-8 vira UTF-16; data completa vira ano.
                        if fl[1] & 0b1110 != 0 { use = false }
                        if fl[1] & 1 != 0, body.count > 4 { body = body.subdata(in: 4..<body.count) }
                        fl = [0, 0]
                        if id == "TDRC" {
                            if use { var t = AudioFileTags(); _ = AudioTagReader.id3(d, 0, &t); if !t.year.isEmpty { kept += frame("TYER", Data([1]) + utf16(t.year)) } }
                            use = false
                        } else if use, body.count > 1, body[0] >= 2, id.hasPrefix("T") || id == "COMM" || id == "USLT" {
                            let enc: String.Encoding = body[0] == 2 ? .utf16BigEndian : .utf8, lang = id.hasPrefix("T") ? 0 : 3
                            let raw = body.subdata(in: min(body.count, 1 + lang)..<body.count)
                            let parts = (String(data: raw, encoding: enc) ?? "").components(separatedBy: "\0")
                            var b = Data([1]) + body.subdata(in: 1..<min(body.count, 1 + lang))
                            for (i, s) in parts.enumerated() { if i > 0 { b += Data([0, 0]) }; b += utf16(s) }
                            body = b
                        } else if use, body.count > 1, body[0] == 3, id == "APIC" { body[0] = 0 }
                    }
                    if use { kept += frame(id, body, fl) }
                    p += 10 + n
                }
            }
        }
        var out = kept
        for (k, id) in id3 { if let v = patch.fields[k], !v.isEmpty { out += frame(id, Data([1]) + utf16(v)) } }
        if let c = patch.fields[.comment], !c.isEmpty { out += frame("COMM", Data([1]) + Data("por".utf8) + utf16("") + Data([0, 0]) + utf16(c)) }
        if case .set(let img) = patch.cover { out += frame("APIC", Data([0]) + Data((isPNG(img) ? "image/png" : "image/jpeg").utf8) + Data([0, 3, 0]) + img) }
        out += Data(count: 1024)
        guard out.count < 1 << 28 else { throw AudioTagWriteError.tooBig }
        let n = out.count
        var audio = d.subdata(in: end..<d.count)
        if audio.count > 128, audio.tagText(audio.count - 128, 3) == "TAG" { audio.removeLast(128) }
        return Data("ID3".utf8) + Data([3, 0, 0, UInt8(n >> 21 & 127), UInt8(n >> 14 & 127), UInt8(n >> 7 & 127), UInt8(n & 127)]) + out + audio
    }
    private static func known(_ t: AudioFileTags, except drop: Set<String>) -> Data {
        var out = Data()
        let vals: [(String, String)] = [("TIT2", t.title), ("TPE1", t.artist), ("TPE2", t.albumArtist), ("TALB", t.album), ("TYER", t.year), ("TCON", t.genre),
                                        ("TRCK", t.trackTotal.isEmpty ? t.track : t.track + "/" + t.trackTotal), ("TPOS", t.discTotal.isEmpty ? t.disc : t.disc + "/" + t.discTotal), ("TCOM", t.composer)]
        for (id, v) in vals where !v.isEmpty && !drop.contains(id) { out += frame(id, Data([1]) + utf16(v)) }
        if !t.comment.isEmpty, !drop.contains("COMM") { out += frame("COMM", Data([1]) + Data("por".utf8) + utf16("") + Data([0, 0]) + utf16(t.comment)) }
        if !t.lyrics.isEmpty { out += frame("USLT", Data([1]) + Data("por".utf8) + utf16("") + Data([0, 0]) + utf16(t.lyrics)) }
        if let c = t.cover, !drop.contains("APIC") { out += frame("APIC", Data([0]) + Data((isPNG(c) ? "image/png" : "image/jpeg").utf8) + Data([0, 3, 0]) + c) }
        for (k, v) in [("replaygain_track_gain", t.rg.track), ("replaygain_album_gain", t.rg.album), ("replaygain_track_peak", t.rg.trackPeak), ("replaygain_album_peak", t.rg.albumPeak)] {
            if let v { out += frame("TXXX", Data([1]) + utf16(k) + Data([0, 0]) + utf16(k.hasSuffix("gain") ? "\(v) dB" : "\(v)")) }
        }
        return out
    }

    // MARK: FLAC

    private static let vorbis: [(AudioTagPatch.Field, String)] = [(.title, "TITLE"), (.artist, "ARTIST"), (.albumArtist, "ALBUMARTIST"), (.album, "ALBUM"), (.year, "DATE"), (.genre, "GENRE"), (.composer, "COMPOSER"), (.comment, "COMMENT")]

    static func flac(_ d: Data, _ patch: AudioTagPatch) throws -> Data {
        var blocks: [(UInt8, Data)] = [], p = 4, last = false
        while !last {
            guard p + 4 <= d.count else { throw AudioTagWriteError.damaged }
            last = d[p] & 0x80 != 0
            let len = Int(d[p + 1]) << 16 | Int(d[p + 2]) << 8 | Int(d[p + 3])
            guard p + 4 + len <= d.count else { throw AudioTagWriteError.damaged }
            blocks.append((d[p] & 0x7f, d.subdata(in: (p + 4)..<(p + 4 + len))))
            p += 4 + len
        }
        guard blocks.first?.0 == 0 else { throw AudioTagWriteError.damaged }
        var vendor = Data("GCP Explorer".utf8), list: [Data] = []
        if let vb = blocks.first(where: { $0.0 == 4 })?.1 {
            let vl = Int(vb.musicLE32(0))
            guard 8 + vl <= vb.count else { throw AudioTagWriteError.damaged }
            vendor = vb.subdata(in: 4..<(4 + vl))
            var q = 8 + vl
            for _ in 0..<Int(vb.musicLE32(4 + vl)) {
                let n = Int(vb.musicLE32(q))
                guard q + 4 + n <= vb.count else { break }
                list.append(vb.subdata(in: (q + 4)..<(q + 4 + n))); q += 4 + n
            }
        }
        var drop = Set(vorbis.filter { patch.fields[$0.0] != nil }.map(\.1))
        if patch.fields[.year] != nil { drop.insert("YEAR") }
        if patch.fields[.track] != nil { drop.formUnion(["TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS"]) }
        if patch.fields[.disc] != nil { drop.formUnion(["DISCNUMBER", "DISCTOTAL", "TOTALDISCS"]) }
        if patch.fields[.albumArtist] != nil { drop.formUnion(["ALBUM ARTIST", "ALBUM_ARTIST"]) }
        if patch.fields[.comment] != nil { drop.insert("DESCRIPTION") }
        if patch.cover != .keep { drop.insert("METADATA_BLOCK_PICTURE") }
        list.removeAll { c in drop.contains(String(decoding: c.prefix { $0 != 0x3d }, as: UTF8.self).uppercased()) }
        for (k, key) in vorbis { if let v = patch.fields[k], !v.isEmpty { list.append(Data("\(key)=\(v)".utf8)) } }
        for (k, num, tot) in [(AudioTagPatch.Field.track, "TRACKNUMBER", "TRACKTOTAL"), (.disc, "DISCNUMBER", "DISCTOTAL")] {
            guard let v = patch.fields[k], !v.isEmpty else { continue }
            let s = v.split(separator: "/", omittingEmptySubsequences: false)
            list.append(Data("\(num)=\(s[0])".utf8))
            if s.count > 1, !s[1].isEmpty { list.append(Data("\(tot)=\(s[1])".utf8)) }
        }
        var vb = le32(vendor.count) + vendor + le32(list.count)
        for c in list { vb += le32(c.count) + c }
        var out = blocks.filter { $0.0 != 4 && $0.0 != 1 && !($0.0 == 6 && patch.cover != .keep) }
        out.insert((4, vb), at: 1)
        if case .set(let img) = patch.cover {
            let mime = Data((isPNG(img) ? "image/png" : "image/jpeg").utf8)
            let (w, h) = isPNG(img) && img.count > 24 ? (Int(img.musicBE32(16)), Int(img.musicBE32(20))) : (0, 0)
            var pic = be32(3) + be32(mime.count) + mime + be32(0)
            pic += be32(w) + be32(h) + be32(24) + be32(0) + be32(img.count) + img
            out.append((6, pic))
        }
        out.append((1, Data(count: 4096)))
        var file = Data("fLaC".utf8)
        for (i, b) in out.enumerated() {
            guard b.1.count < 1 << 24 else { throw AudioTagWriteError.tooBig }
            file += Data([(i == out.count - 1 ? 0x80 : 0) | b.0]) + be32(b.1.count).dropFirst() + b.1
        }
        return file + d.subdata(in: p..<d.count)
    }

    // MARK: M4A

    private struct Atom { let type: String; let start: Int; let header: Int; let size: Int; var body: Range<Int> { (start + header)..<(start + size) } }
    private static func atoms(_ d: Data, _ r: Range<Int>) throws -> [Atom] {
        var out: [Atom] = [], p = r.lowerBound
        while p + 8 <= r.upperBound {
            var size = Int(d.musicBE32(p)), h = 8
            if size == 1 { size = Int(d.musicBE32(p + 8)) << 32 | Int(d.musicBE32(p + 12)); h = 16 }
            if size == 0 { size = r.upperBound - p }
            guard size >= h, p + size <= r.upperBound else { throw AudioTagWriteError.damaged }
            out.append(Atom(type: d.tagText(p + 4, 4), start: p, header: h, size: size))
            p += size
        }
        return out
    }
    private static func atom(_ type: String, _ body: Data) -> Data { be32(body.count + 8) + (type.data(using: .isoLatin1) ?? Data()) + body }
    private static func raw(_ d: Data, _ a: Atom) -> Data { d.subdata(in: a.start..<(a.start + a.size)) }

    static func mp4(_ d: Data, _ patch: AudioTagPatch) throws -> Data {
        let top = try atoms(d, 0..<d.count)
        guard let moov = top.first(where: { $0.type == "moov" }), !top.contains(where: { $0.type == "moof" }) else { throw AudioTagWriteError.damaged }
        let names: [(AudioTagPatch.Field, String)] = [(.title, "\u{a9}nam"), (.artist, "\u{a9}ART"), (.albumArtist, "aART"), (.album, "\u{a9}alb"), (.year, "\u{a9}day"), (.genre, "\u{a9}gen"), (.composer, "\u{a9}wrt"), (.comment, "\u{a9}cmt")]
        var drop = Set(names.filter { patch.fields[$0.0] != nil }.map(\.1))
        if patch.fields[.genre] != nil { drop.insert("gnre") }
        if patch.fields[.track] != nil { drop.insert("trkn") }
        if patch.fields[.disc] != nil { drop.insert("disk") }
        if patch.cover != .keep { drop.insert("covr") }

        func item(_ type: String, _ kind: Int, _ v: Data) -> Data { atom(type, atom("data", be32(kind) + be32(0) + v)) }
        func pair(_ v: String) -> (UInt16, UInt16) {
            let s = v.split(separator: "/", omittingEmptySubsequences: false).map { UInt16($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            return (s.first ?? 0, s.count > 1 ? s[1] : 0)
        }
        var fresh = Data()
        for (k, type) in names { if let v = patch.fields[k], !v.isEmpty { fresh += item(type, 1, Data(v.utf8)) } }
        for (k, type) in [(AudioTagPatch.Field.track, "trkn"), (.disc, "disk")] {
            guard let v = patch.fields[k] else { continue }
            let (a, b) = pair(v)
            if a > 0 { fresh += item(type, 0, Data([0, 0, UInt8(a >> 8), UInt8(a & 255), UInt8(b >> 8), UInt8(b & 255)]) + (type == "trkn" ? Data([0, 0]) : Data())) }
        }
        if case .set(let img) = patch.cover { fresh += item("covr", isPNG(img) ? 14 : 13, img) }

        // Reconstrói moov/udta/meta/ilst, mantendo todo o resto.
        let moovKids = try atoms(d, moov.body)
        let udta = moovKids.first { $0.type == "udta" }
        let udtaKids = try udta.map { try atoms(d, trim(d, $0.body)) } ?? []
        var ilst = Data(), metaRest = Data()
        let hdlr = atom("hdlr", be32(0) + be32(0) + Data("mdirappl".utf8) + be32(0) + be32(0) + Data([0]))
        if let meta = udtaKids.first(where: { $0.type == "meta" }) {
            let full = d.tagText(meta.body.lowerBound + 4, 4) != "hdlr"
            for a in try atoms(d, (meta.body.lowerBound + (full ? 4 : 0))..<meta.body.upperBound) {
                if a.type == "ilst" { for i in try atoms(d, a.body) where !drop.contains(i.type) { ilst += raw(d, i) } }
                else if a.type != "free" { metaRest += raw(d, a) }
            }
        }
        if metaRest.isEmpty { metaRest = hdlr }
        let newMeta = atom("meta", be32(0) + metaRest + atom("ilst", ilst + fresh))
        var newUdta = Data()
        for a in udtaKids where a.type != "meta" { newUdta += raw(d, a) }
        newUdta = atom("udta", newUdta + newMeta)

        func build(_ delta: Int) throws -> Data {
            var body = Data()
            for a in moovKids where a.type != "udta" { body += a.type == "trak" ? try shift(d, a, after: moov.start, by: delta) : raw(d, a) }
            return atom("moov", body + newUdta)
        }
        var made = try build(0)
        let delta = made.count - moov.size
        if delta != 0 { made = try build(delta) }
        return d.subdata(in: 0..<moov.start) + made + d.subdata(in: (moov.start + moov.size)..<d.count)
    }
    /// udta do QuickTime pode terminar com 4 bytes zero.
    private static func trim(_ d: Data, _ r: Range<Int>) -> Range<Int> {
        (try? atoms(d, r)) != nil ? r : r.lowerBound..<max(r.lowerBound, r.upperBound - 4)
    }
    /// Corrige stco/co64 para blocos de áudio que ficam depois do moov.
    private static func shift(_ d: Data, _ a: Atom, after: Int, by delta: Int) throws -> Data {
        if ["trak", "mdia", "minf", "stbl"].contains(a.type) {
            var body = Data()
            for k in try atoms(d, a.body) { body += try shift(d, k, after: after, by: delta) }
            return atom(a.type, body)
        }
        var out = raw(d, a)
        guard delta != 0, a.type == "stco" || a.type == "co64" else { return out }
        let wide = a.type == "co64", n = Int(out.musicBE32(a.header + 4))
        guard a.header + 8 + n * (wide ? 8 : 4) <= out.count else { throw AudioTagWriteError.damaged }
        for i in 0..<n {
            let p = a.header + 8 + i * (wide ? 8 : 4)
            let old = wide ? Int(out.musicBE32(p)) << 32 | Int(out.musicBE32(p + 4)) : Int(out.musicBE32(p))
            guard old > after else { continue }
            let v = old + delta
            if wide { out.replaceSubrange(p..<(p + 8), with: be32(v >> 32) + be32(v & 0xffffffff)) }
            else { guard v < 1 << 32 else { throw AudioTagWriteError.damaged }; out.replaceSubrange(p..<(p + 4), with: be32(v)) }
        }
        return out
    }
}
