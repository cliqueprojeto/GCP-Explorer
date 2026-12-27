import CommonCrypto
import Foundation

struct NetSegment: Codable, Hashable {
    var url: URL
    var range: String?
    var duration: Double = 0
    var key: URL?
    var iv: Data?
    /// Trecho após EXT-X-DISCONTINUITY: os relógios recomeçam.
    var group = 0
    /// Cabeçalho fMP4 (EXT-X-MAP / Initialization).
    var isInit = false
}
struct NetStream: Codable, Hashable {
    var segments: [NetSegment] = []
    var duration: Double { segments.reduce(0) { $0 + $1.duration } }
}

/// Listas HLS (RFC 8216). DRM não é tratado: o app recusa com aviso.
enum NetHLS {
    struct Master { var sources: [NetSource] = []; var subtitles: [NetSubtitle] = [] }
    static var drmError: NetError { .text("O conteúdo é protegido por DRM e não pode ser baixado.") }

    static func isMaster(_ text: String) -> Bool { text.contains("#EXT-X-STREAM-INF") }

    static func attributes(_ line: String) -> [String: String] {
        var out: [String: String] = [:], key = "", value = "", inKey = true, quoted = false
        guard let colon = line.firstIndex(of: ":") else { return out }
        func store() { if !key.isEmpty { out[key.trimmingCharacters(in: .whitespaces)] = value }; key = ""; value = ""; inKey = true }
        for c in line[line.index(after: colon)...] {
            if inKey { if c == "=" { inKey = false } else if c != "," { key.append(c) } }
            else if c == "\"" { quoted.toggle() }
            else if c == ",", !quoted { store() }
            else { value.append(c) }
        }
        store()
        return out
    }
    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func resolve(_ s: String, _ base: URL) throws -> URL {
        guard let u = URL(string: s, relativeTo: base)?.absoluteURL else { throw NetError.text("Link inválido.") }
        try NetHTTP.check(u)
        return u
    }
    private static func isDRM(_ a: [String: String]) -> Bool {
        let method = a["METHOD"] ?? "NONE", format = a["KEYFORMAT"] ?? "identity"
        if method == "NONE" { return false }
        if method != "AES-128" || format != "identity" { return true }
        let scheme = (a["URI"] ?? "").split(separator: ":").first.map(String.init)?.lowercased() ?? ""
        return ["skd", "data"].contains(scheme)
    }

    static func master(_ text: String, base: URL) throws -> Master {
        var out = Master()
        var audio: [String: [[String: String]]] = [:]
        let all = lines(text)
        if all.contains(where: { $0.hasPrefix("#EXT-X-SESSION-KEY") && isDRM(attributes($0)) }) { throw drmError }
        for l in all where l.hasPrefix("#EXT-X-MEDIA:") {
            let a = attributes(l)
            if a["TYPE"] == "AUDIO" { audio[a["GROUP-ID"] ?? "", default: []].append(a) }
            if a["TYPE"] == "SUBTITLES", let u = a["URI"], let url = try? resolve(u, base) {
                let sub = NetSubtitle(url: url, language: a["LANGUAGE"] ?? a["NAME"] ?? "und", name: a["NAME"] ?? "", isPlaylist: true)
                if !out.subtitles.contains(where: { $0.url == url }) { out.subtitles.append(sub) }
            }
        }
        for (i, l) in all.enumerated() where l.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let next = all[(i + 1)...].first(where: { !$0.hasPrefix("#") }) else { continue }
            let a = attributes(l), codecs = (a["CODECS"] ?? "").lowercased()
            let height = Int(a["RESOLUTION"]?.lowercased().split(separator: "x").last ?? "") ?? 0
            let video = height > 0 || codecs.isEmpty || ["avc", "hvc", "hev", "dvh", "av01", "vp0"].contains { codecs.contains($0) }
            var s = NetSource(url: try resolve(next, base), kind: .hls, ext: video ? "mp4" : "m4a", height: height)
            s.bitrate = Int(a["AVERAGE-BANDWIDTH"] ?? a["BANDWIDTH"] ?? "") ?? 0
            s.hasVideo = video
            s.label = codecs
            if let g = a["AUDIO"], let list = audio[g] {
                let chosen = list.first { $0["DEFAULT"] == "YES" } ?? list.first
                if let u = chosen?["URI"] { s.audioURL = try resolve(u, base) }
            }
            out.sources.append(s)
        }
        let open = out.sources.filter { !$0.label.contains("av01") && !$0.label.contains("vp0") }
        if !open.isEmpty { out.sources = open }
        for list in audio.values { for a in list {
            guard let u = a["URI"], let url = try? resolve(u, base), !out.sources.contains(where: { $0.url == url }) else { continue }
            var s = NetSource(url: url, kind: .hls, ext: "m4a", hasVideo: false)
            s.bitrate = a["DEFAULT"] == "YES" ? 2 : 1
            s.label = a["NAME"] ?? a["LANGUAGE"] ?? ""
            out.sources.append(s)
        } }
        return out
    }

    static func media(_ text: String, base: URL) throws -> NetStream {
        var out = NetStream(), duration = 0.0, sequence = 0, group = 0
        var key: URL?, iv: Data?, range: String?, cursor: [URL: Int] = [:], lastMap: String?
        func parse(_ spec: String, _ url: URL) -> String? {
            let p = spec.split(separator: "@").compactMap { Int($0) }
            guard let n = p.first, n > 0 else { return nil }
            let start = p.count > 1 ? p[1] : cursor[url] ?? 0
            cursor[url] = start + n
            return "\(start)-\(start + n - 1)"
        }
        guard text.contains("#EXT-X-ENDLIST") else { throw NetError.text("Transmissão ao vivo: só dá para baixar depois que ela terminar.") }
        for l in lines(text) {
            if l.hasPrefix("#EXTINF:") { duration = Double(l.dropFirst(8).split(separator: ",").first ?? "") ?? 0 }
            else if l.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") { sequence = Int(l.dropFirst(22)) ?? 0 }
            else if l.hasPrefix("#EXT-X-DISCONTINUITY"), !l.contains("SEQUENCE") { group += 1; lastMap = nil }
            else if l.hasPrefix("#EXT-X-BYTERANGE:") { range = String(l.dropFirst(17)) }
            else if l.hasPrefix("#EXT-X-KEY:") {
                let a = attributes(l)
                if isDRM(a) { throw drmError }
                if a["METHOD"] == "NONE" { key = nil; iv = nil }
                else {
                    key = try resolve(a["URI"] ?? "", base)
                    iv = a["IV"].flatMap(hex)
                }
            } else if l.hasPrefix("#EXT-X-MAP:") {
                let a = attributes(l)
                let url = try resolve(a["URI"] ?? "", base), r = a["BYTERANGE"].flatMap { parse($0, url) }
                let id = url.absoluteString + (r ?? "")
                // O mesmo cabeçalho repetido não entra de novo no arquivo.
                if id != lastMap { out.segments.append(NetSegment(url: url, range: r, key: iv == nil ? nil : key, iv: iv, group: group, isInit: true)); lastMap = id }
            } else if !l.hasPrefix("#") {
                let url = try resolve(l, base)
                var s = NetSegment(url: url, range: range.flatMap { parse($0, url) }, duration: duration, key: key, iv: iv, group: group)
                if key != nil, iv == nil {
                    var n = Data(count: 8)
                    n.append(contentsOf: withUnsafeBytes(of: UInt64(sequence).bigEndian, Array.init))
                    s.iv = n
                }
                out.segments.append(s)
                sequence += 1; range = nil; duration = 0
            }
        }
        guard !out.segments.isEmpty else { throw NetError.text("A lista de reprodução está vazia.") }
        return out
    }
    private static func hex(_ s: String) -> Data? {
        var h = s.lowercased()
        if h.hasPrefix("0x") { h.removeFirst(2) }
        h = String(repeating: "0", count: max(0, 32 - h.count)) + h
        var d = Data(), i = h.startIndex
        while i < h.endIndex, let j = h.index(i, offsetBy: 2, limitedBy: h.endIndex) {
            guard let b = UInt8(h[i..<j], radix: 16) else { return nil }
            d.append(b); i = j
        }
        return d.count == 16 ? d : nil
    }

    static func decrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { throw NetError.text("Chave da transmissão inválida.") }
        var out = Data(count: data.count + kCCBlockSizeAES128), n = 0
        let size = out.count
        let status = out.withUnsafeMutableBytes { o in data.withUnsafeBytes { d in key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), k.baseAddress, key.count, v.baseAddress, d.baseAddress, data.count, o.baseAddress, size, &n)
        } } } }
        guard status == kCCSuccess else { throw NetError.text("Não foi possível abrir um trecho da transmissão.") }
        return out.prefix(n)
    }
}

/// DASH simples: um período, sem proteção, segmentos por modelo, lista ou arquivo único.
final class NetDASH: NSObject, XMLParserDelegate {
    struct Rep {
        var id = "", mime = "", codecs = "", height = 0, bandwidth = 0, base = ""
        var template: [String: String] = [:]
        var timeline: [(t: Int?, d: Int, r: Int)] = []
        var list: [(String, String?)] = []
        var listInit: (String, String?)?
        var isVideo: Bool { mime.hasPrefix("video") || height > 0 }
        var isAudio: Bool { mime.hasPrefix("audio") }
        var isText: Bool { mime.hasPrefix("text") || mime.contains("ttml") }
        var lang = "", ownFile = false
    }
    private(set) var reps: [Rep] = []
    private var protected = false, dynamic = false, periods = 0
    private(set) var duration = 0.0
    private var manifest: URL?
    private var bases = ["", "", ""]   // MPD, Period, AdaptationSet
    private var set = Rep(), rep: Rep?, text = "", path: [String] = []

    static func parse(_ data: Data, manifest: URL) throws -> NetDASH {
        let d = NetDASH(), p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.delegate = d
        d.manifest = manifest
        guard p.parse() else { throw NetError.text("Não foi possível analisar este link.") }
        if d.protected { throw NetHLS.drmError }
        if d.dynamic { throw NetError.text("Transmissão ao vivo: só dá para baixar depois que ela terminar.") }
        if d.periods > 1 { throw NetError.text("Esta transmissão DASH tem vários períodos, formato que o app não junta.") }
        return d
    }
    func sources(_ manifest: URL) -> [NetSource] {
        let usable = reps.filter { $0.mime.contains("mp4") && !$0.codecs.contains("av01") && !$0.codecs.hasPrefix("vp") }
        let audio = usable.filter(\.isAudio).max { $0.bandwidth < $1.bandwidth }
        var out: [NetSource] = usable.filter(\.isVideo).map { r in
            var s = NetSource(url: manifest, kind: .dash, ext: "mp4", height: r.height, bitrate: r.bandwidth + (audio?.bandwidth ?? 0))
            s.videoRep = r.id; s.audioRep = audio?.id; s.hasAudio = audio != nil || r.codecs.contains("mp4a")
            return s
        }
        out += usable.filter(\.isAudio).map { r in
            var s = NetSource(url: manifest, kind: .dash, ext: "m4a", bitrate: r.bandwidth, hasVideo: false)
            s.audioRep = r.id; s.label = r.lang
            return s
        }
        return out
    }
    func subtitles(_ manifest: URL) -> [NetSubtitle] {
        reps.filter { $0.mime == "text/vtt" && $0.template.isEmpty && $0.ownFile }.compactMap { r in
            URL(string: r.base, relativeTo: manifest).map { NetSubtitle(url: $0.absoluteURL, language: r.lang.isEmpty ? "und" : r.lang) }
        }
    }

    func stream(_ id: String, manifest: URL) async throws -> NetStream {
        guard let r = reps.first(where: { $0.id == id }) else { throw NetError.text("Esta versão não está mais disponível. Analise o link de novo.") }
        let base = URL(string: r.base, relativeTo: manifest)?.absoluteURL ?? manifest
        func seg(_ name: String, _ range: String? = nil, _ d: Double = 0) throws -> NetSegment {
            guard let u = name.isEmpty ? base : URL(string: name, relativeTo: base)?.absoluteURL else { throw NetError.text("Link inválido.") }
            try NetHTTP.check(u)
            return NetSegment(url: u, range: range, duration: d)
        }
        var out = NetStream()
        if let media = r.template["media"] {
            let scale = Double(r.template["timescale"] ?? "") ?? 1, start = Int(r.template["startNumber"] ?? "") ?? 1
            if let i = r.template["initialization"] { var s = try seg(Self.fill(i, r, 0, 0)); s.isInit = true; out.segments.append(s) }
            var n = start, t = 0
            func add(_ d: Int) throws { out.segments.append(try seg(Self.fill(media, r, n, t), nil, Double(d) / scale)); n += 1; t += d }
            if !r.timeline.isEmpty {
                for (i, s) in r.timeline.enumerated() {
                    if let v = s.t { t = v }
                    var count = s.r
                    if count < 0, s.d > 0 {
                        let end = i + 1 < r.timeline.count ? r.timeline[i + 1].t ?? t : Int(duration * scale)
                        count = max(0, Int((Double(end - t) / Double(s.d)).rounded(.up)) - 1)
                    }
                    for _ in 0...min(count, 200_000) { try add(s.d) }
                }
            } else if let d = Int(r.template["duration"] ?? ""), d > 0, duration > 0 {
                for _ in 0..<min(200_000, Int((duration * scale / Double(d)).rounded(.up))) { try add(d) }
            } else { throw NetError.text("Não foi possível ler os trechos desta transmissão DASH.") }
        } else if !r.list.isEmpty {
            if let i = r.listInit { var s = try seg(i.0, i.1); s.isInit = true; out.segments.append(s) }
            for (u, range) in r.list { out.segments.append(try seg(u, range, duration / Double(r.list.count))) }
        } else {
            // Arquivo único: baixado em partes para mostrar progresso e poder continuar.
            let head = try await NetHTTP.probe(base)
            let part = 4 << 20
            if head.ranges, head.size > part {
                let total = Int(head.size)
                for from in stride(from: 0, to: total, by: part) {
                    out.segments.append(try seg("", "\(from)-\(min(total, from + part) - 1)", duration * Double(min(part, total - from)) / Double(total)))
                }
            } else { out.segments = [NetSegment(url: base, duration: duration)] }
        }
        return out
    }
    static func fill(_ s: String, _ r: Rep, _ number: Int, _ time: Int) -> String {
        var out = s.replacingOccurrences(of: "$RepresentationID$", with: r.id).replacingOccurrences(of: "$Bandwidth$", with: String(r.bandwidth))
        for (name, value) in [("Number", number), ("Time", time)] {
            out = out.replacingOccurrences(of: "$\(name)$", with: String(value))
            while let m = out.range(of: "\\$\(name)%0(\\d+)d\\$", options: .regularExpression) {
                let width = Int(out[m].filter(\.isNumber).drop { $0 == "0" }) ?? 1
                let v = String(value)
                out.replaceSubrange(m, with: String(repeating: "0", count: max(0, width - v.count)) + v)
            }
        }
        return out.replacingOccurrences(of: "$$", with: "$")
    }
    static func isoDuration(_ s: String) -> Double {
        var total = 0.0, number = "", time = false
        for c in s {
            if c.isNumber || c == "." { number.append(c); continue }
            let v = Double(number) ?? 0
            switch c {
            case "T": time = true
            case "D": total += v * 86400
            case "H": total += v * 3600
            case "M": total += time ? v * 60 : 0
            case "S": total += v
            default: break
            }
            number = ""
        }
        return total
    }

    private func edit(_ change: (inout Rep) -> Void) { if rep != nil { change(&rep!) } else { change(&set) } }

    func parser(_: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        path.append(name); text = ""
        switch name {
        case "MPD": dynamic = a["type"] == "dynamic"; duration = Self.isoDuration(a["mediaPresentationDuration"] ?? "")
        case "Period": periods += 1; bases[1] = ""; bases[2] = ""
        case "AdaptationSet":
            set = Rep(); bases[2] = ""
            set.mime = a["mimeType"] ?? a["contentType"] ?? ""; set.codecs = a["codecs"] ?? ""
            set.height = Int(a["height"] ?? "") ?? 0; set.lang = a["lang"] ?? ""
        case "Representation":
            var r = set
            r.id = a["id"] ?? "\(reps.count)"
            r.mime = a["mimeType"] ?? r.mime; r.codecs = a["codecs"] ?? r.codecs
            r.height = Int(a["height"] ?? "") ?? r.height; r.bandwidth = Int(a["bandwidth"] ?? "") ?? 0
            rep = r
        case "SegmentTemplate": edit { $0.template.merge(a) { $1 }; }
        case "SegmentTimeline": edit { $0.timeline = [] }
        case "S": edit { $0.timeline.append((a["t"].flatMap { Int($0) }, Int(a["d"] ?? "") ?? 0, Int(a["r"] ?? "") ?? 0)) }
        case "Initialization": edit { $0.listInit = (a["sourceURL"] ?? "", a["range"]) }
        case "SegmentURL": edit { $0.list.append((a["media"] ?? "", a["mediaRange"])) }
        case "ContentProtection": protected = true
        default: break
        }
    }
    func parser(_: XMLParser, foundCharacters s: String) { text += s }
    func parser(_: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        path.removeLast()
        if name == "BaseURL" {
            let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch path.last {
            case "MPD": bases[0] = v
            case "Period": bases[1] = v
            case "AdaptationSet": bases[2] = v
            default: rep?.base = v
            }
        } else if name == "Representation", var r = rep {
            r.ownFile = !r.base.isEmpty
            var chain = manifest
            for b in bases + [r.base] where !b.isEmpty { chain = URL(string: b, relativeTo: chain)?.absoluteURL }
            r.base = chain?.absoluteString ?? ""
            reps.append(r); rep = nil
        }
        text = ""
    }
}

/// Baixa os trechos em paralelo, guardando cada um: pausar e continuar não repete o que já veio.
enum NetStreamFetch {
    static func run(_ stream: NetStream, into dir: URL, parallel: Int = 5, progress: @escaping @Sendable (_ bytes: Int64, _ finished: Bool) -> Void) async throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let keys = NetKeyCache()
        let files = stream.segments.indices.map { dir.appendingPathComponent(String(format: "%06d.seg", $0)) }
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            var next = 0
            func add() {
                guard next < files.count else { return }
                let s = stream.segments[next], file = files[next]
                next += 1
                tasks.addTask {
                    if let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64 { progress(size, true); return }
                    var data = try await NetHTTP.data(s.url, range: s.range)
                    if let k = s.key, let iv = s.iv { data = try NetHLS.decrypt(data, key: try await keys.get(k), iv: iv) }
                    try data.write(to: file, options: .atomic)
                    progress(Int64(data.count), true)
                }
            }
            for _ in 0..<parallel { add() }
            while try await tasks.next() != nil { add() }
        }
        return files
    }
    static func join(_ files: [URL], to out: URL, transform: (Data) -> Data = { $0 }) throws {
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let h = try FileHandle(forWritingTo: out)
        defer { try? h.close() }
        for f in files {
            try Task.checkCancellation()
            try autoreleasepool { try h.write(contentsOf: transform(try Data(contentsOf: f, options: .mappedIfSafe))) }
        }
    }
}
private actor NetKeyCache {
    private var keys: [URL: Data] = [:]
    func get(_ url: URL) async throws -> Data {
        if let k = keys[url] { return k }
        let k = try await NetHTTP.data(url, max: 4096)
        keys[url] = k
        return k
    }
}
