import AVFoundation
import Foundation

enum NetError: LocalizedError, Equatable {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }

    static func text(_ key: String) -> NetError { .message(L(key)) }

    /// Mensagem clara para falhas de rede comuns.
    static func describe(_ error: Error) -> String {
        guard let e = error as? URLError else { return error.localizedDescription }
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return L("Falha de conexão. Verifique a internet e tente de novo.")
        case .appTransportSecurityRequiresSecureConnection:
            return L("Este site só responde sem criptografia (HTTP) e o sistema bloqueou a conexão.")
        default: return e.localizedDescription
        }
    }
    static func status(_ code: Int) -> NetError {
        switch code {
        case 401, 402: return .text("O conteúdo exige login, idade confirmada ou é privado.")
        case 403: return .text("O site recusou o acesso (403).")
        case 404, 410: return .message(L("O conteúdo não existe mais neste endereço ({0}).", code))
        case 429: return .text("O site limitou as requisições. Aguarde alguns minutos e tente de novo.")
        default: return .message(L("O site recusou o acesso ({0}).", code))
        }
    }
}

enum NetSourceKind: String, Codable { case direct, hls, dash }

/// Uma versão baixável de uma mídia (resolução, formato).
struct NetSource: Codable, Hashable, Identifiable {
    var id = UUID()
    var url: URL
    var kind: NetSourceKind = .direct
    var ext = ""
    var height = 0
    var bitrate = 0
    var size: Int64 = 0
    var hasVideo = true
    var hasAudio = true
    var label = ""
    /// HLS: lista de áudio separada. DASH: identificadores das representações.
    var audioURL: URL?
    var videoRep: String?
    var audioRep: String?
}

struct NetSubtitle: Codable, Hashable, Identifiable {
    var url: URL
    var language: String
    var name: String = ""
    /// Lista HLS de segmentos WebVTT, em vez de um arquivo único.
    var isPlaylist = false
    var id: String { language + "|" + url.absoluteString }
    var label: String { name.isEmpty ? language : name }
}

struct NetTags: Codable, Hashable {
    var artist: String?
    var album: String?
    var track: Int?
    var year: Int?
}

struct NetEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var url: URL
    var duration: Double = 0
    var thumbnail: URL?
    var detail = ""
    /// Vazio: o endereço precisa ser analisado antes de baixar.
    var sources: [NetSource] = []
    var subtitles: [NetSubtitle] = []
    var tags = NetTags()
}

struct NetLinkInfo: Codable, Hashable {
    var title: String
    var uploader = ""
    var thumbnail: URL?
    var duration: Double = 0
    var url: URL
    var sources: [NetSource] = []
    var subtitles: [NetSubtitle] = []
    var entries: [NetEntry] = []
    var tags = NetTags()
    var audioDetail = ""

    var isPlaylist: Bool { !entries.isEmpty }
    var hasVideo: Bool { sources.contains(where: \.hasVideo) }
    var heights: [Int] { Array(Set(sources.filter(\.hasVideo).map(\.height).filter { $0 > 0 })).sorted(by: >) }
    /// Formatos em que o vídeo é publicado (HLS e DASH viram MP4).
    var videoFormats: [String] {
        var seen: [String] = []
        for s in sources where s.hasVideo {
            let e = s.kind == .direct ? s.ext : "mp4"
            if !e.isEmpty, !seen.contains(e) { seen.append(e) }
        }
        return seen.sorted { NetMedia.rank($0) < NetMedia.rank($1) }
    }

    init(title: String, url: URL) { self.title = title; self.url = url }
    init(entry e: NetEntry, uploader: String) {
        title = e.title; url = e.url; self.uploader = uploader
        thumbnail = e.thumbnail; duration = e.duration; sources = e.sources; subtitles = e.subtitles; tags = e.tags
    }
}

struct NetOptions: Codable, Hashable {
    enum Mode: String, Codable { case video, audio }
    var mode: Mode = .video
    /// 0 = melhor.
    var height = 1080
    var videoFormat = "mp4"
    /// best | m4a | flac | wav | mp3 (mp3 só quando a fonte já publica)
    var audioFormat = "best"
    var embedSubtitles = true

    func pick(_ sources: [NetSource]) -> NetSource? {
        if mode == .audio {
            let audio = sources.filter { !$0.hasVideo && $0.hasAudio }
            if !audio.isEmpty {
                if audioFormat != "best", let same = audio.filter({ $0.ext == audioFormat }).max(by: Self.lighter) { return same }
                let lossless = audio.filter { ["flac", "wav", "aiff", "aif"].contains($0.ext) }
                if let s = lossless.min(by: { NetMedia.rank($0.ext) < NetMedia.rank($1.ext) }) { return s }
                let playable = audio.filter { NetMedia.playable($0.ext) || $0.kind != .direct }
                return (playable.isEmpty ? audio : playable).max(by: Self.lighter)
            }
            // Sem faixa só de áudio: o menor vídeo que o sistema consegue abrir.
            let video = sources.filter(\.hasAudio)
            let open = video.filter { $0.kind != .direct || NetMedia.playable($0.ext) }
            return (open.isEmpty ? video : open).max(by: Self.lighter)
        }
        let video = sources.filter(\.hasVideo)
        guard !video.isEmpty else { return nil }
        let format = video.filter { ($0.kind == .direct ? $0.ext : "mp4") == videoFormat }
        let playable = video.filter { $0.kind != .direct || NetMedia.playable($0.ext) }
        let pool = !format.isEmpty ? format : (playable.isEmpty ? video : playable)
        let within = height > 0 ? pool.filter { $0.height <= height } : pool
        if within.isEmpty { return pool.min { $0.height < $1.height } }
        return within.max { ($0.height, $0.bitrate, $0.size) < ($1.height, $1.bitrate, $1.size) }
    }
    private static func lighter(_ a: NetSource, _ b: NetSource) -> Bool { (a.bitrate, a.size) < (b.bitrate, b.size) }
}

enum NetMedia {
    static let playlistExt: Set<String> = ["m3u8", "m3u", "mpd"]
    static let mimeExt: [String: String] = [
        "audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/m4a": "m4a", "audio/aac": "aac", "audio/aacp": "aac",
        "audio/flac": "flac", "audio/x-flac": "flac", "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/vnd.wave": "wav",
        "audio/ogg": "ogg", "application/ogg": "ogg", "audio/opus": "opus", "audio/webm": "webm", "audio/aiff": "aiff", "audio/x-aiff": "aiff",
        "video/mp4": "mp4", "video/x-m4v": "m4v", "video/quicktime": "mov", "video/webm": "webm", "video/x-matroska": "mkv", "video/ogg": "ogv",
        "video/mp2t": "ts", "video/3gpp": "3gp", "video/mpeg": "mpg", "video/x-msvideo": "avi",
    ]
    static func isAudio(_ ext: String) -> Bool { MediaKind.audioExt.contains(ext) }
    static func isVideo(_ ext: String) -> Bool { MediaKind.videoExt.contains(ext) }
    static func isMedia(_ ext: String) -> Bool { isAudio(ext) || isVideo(ext) }
    /// Formatos que o AVFoundation do iPadOS 17 abre.
    static func playable(_ ext: String) -> Bool { order.contains(ext) }
    private static let order = ["mp4", "m4v", "mov", "3gp", "flac", "wav", "aiff", "aif", "m4a", "m4b", "mp3", "aac", "caf", "ac3"]
    static func rank(_ ext: String) -> Int { order.firstIndex(of: ext) ?? 99 }

    /// Tipo real pelos primeiros bytes.
    static func sniff(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(64))
        func has(_ s: String, _ at: Int = 0) -> Bool {
            let u = Array(s.utf8)
            return b.count >= at + u.count && Array(b[at..<at + u.count]) == u
        }
        if has("ID3") { return "mp3" }
        if has("fLaC") { return "flac" }
        if has("OggS") { return "ogg" }
        if has("RIFF"), has("WAVE", 8) { return "wav" }
        if has("RIFF"), has("AVI ", 8) { return "avi" }
        if has("FORM"), has("AIF", 8) { return "aiff" }
        if has("ftyp", 4) { return has("M4A", 8) || has("M4B", 8) ? "m4a" : has("qt", 8) ? "mov" : "mp4" }
        if b.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "webm" }
        if b.count > 1, b[0] == 0xFF, b[1] & 0xF6 == 0xF0 { return "aac" }
        if b.count > 1, b[0] == 0xFF, b[1] & 0xE0 == 0xE0 { return "mp3" }
        if d.count > 188, d[d.startIndex] == 0x47, d[d.startIndex + 188] == 0x47 { return "ts" }
        return nil
    }

    static func cleanName(_ s: String) -> String {
        var out = s.components(separatedBy: .controlCharacters).joined()
        out = out.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "_")
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return out.isEmpty ? "midia" : String(out.prefix(150))
    }
    static func stem(_ name: String) -> String {
        let n = name as NSString
        return isMedia(n.pathExtension.lowercased()) || playlistExt.contains(n.pathExtension.lowercased()) ? n.deletingPathExtension : name
    }
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static func clock(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "" }
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    /// "1:02:03", "62:03", "3723" ou "3723.5".
    static func seconds(_ s: String?) -> Double {
        guard let s else { return 0 }
        return s.split(separator: ":").reduce(0) { $0 * 60 + (Double($1.trimmingCharacters(in: .whitespaces)) ?? 0) }
    }
}

struct NetReply {
    var url: URL
    var status: Int
    var mime: String
    var size: Int64
    var filename: String?
    var ranges: Bool
    var data: Data
    var text: String { String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "" }
}

enum NetHTTP {
    static let agent = "GCP-Explorer/2.0 (iOS; AppleWebKit compatible)"
    /// Só os testes liberam endereços locais.
    static var allowLocal = false

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": agent, "Accept-Language": "pt-BR,pt;q=0.9,en;q=0.8"]
        c.httpMaximumConnectionsPerHost = 6
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h == "::1" || h == "::" { return true }
        if h.contains(":") { return h.hasPrefix("fe80") || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("::ffff:") }
        let p = h.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return h.allSatisfy(\.isNumber) }
        return p[0] == 0 || p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254) || (p[0] == 172 && (16...31).contains(p[1]))
    }

    static func validate(_ raw: String) throws -> URL {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Texto compartilhado costuma trazer o título antes do link.
        if value.contains(where: \.isWhitespace), let r = value.range(of: "https?://\\S+", options: [.regularExpression, .caseInsensitive]) { value = String(value[r]) }
        if value.lowercased().hasPrefix("feed:") { value = "https:" + value.dropFirst(5).replacingOccurrences(of: "https:", with: "") }
        if value.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) == nil, value.contains(".") { value = "https://" + value }
        guard !value.isEmpty, value.count <= 4096, let url = URL(string: value) else { throw NetError.text("Link inválido.") }
        try check(url)
        return url
    }
    static func check(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { throw NetError.text("Use um link HTTPS válido.") }
        guard url.user == nil, url.password == nil else { throw NetError.text("Links com usuário e senha não são aceitos.") }
        if !allowLocal, isLocal(host) { throw NetError.text("Endereços de rede local não são aceitos.") }
    }

    static func request(_ url: URL, range: String? = nil) -> URLRequest {
        var r = URLRequest(url: url)
        if let range { r.setValue("bytes=" + range, forHTTPHeaderField: "Range"); r.setValue("identity", forHTTPHeaderField: "Accept-Encoding") }
        return r
    }

    /// Lê só o começo do endereço (o servidor pode ignorar Range), sem baixar o arquivo todo.
    static func probe(_ url: URL, limit: Int = 1024, pageLimit: Int = 6 << 20) async throws -> NetReply {
        try check(url)
        do { return try await probeOnce(url, limit: limit, pageLimit: pageLimit) }
        catch let e as URLError where e.code == .appTransportSecurityRequiresSecureConnection {
            guard let safe = secure(url) else { throw e }
            return try await probeOnce(safe, limit: limit, pageLimit: pageLimit)
        }
    }
    static func secure(_ url: URL) -> URL? {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: true)
        guard c?.scheme == "http" else { return nil }
        c?.scheme = "https"
        return c?.url
    }
    private static func probeOnce(_ url: URL, limit: Int, pageLimit: Int) async throws -> NetReply {
        let (bytes, response) = try await session.bytes(for: request(url, range: "0-\(limit - 1)"))
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw NetError.text("Não foi possível analisar este link.") }
        if http.statusCode == 416 { return try await whole(url, pageLimit) }
        guard (200..<300).contains(http.statusCode) else { throw NetError.status(http.statusCode) }
        let mime = (http.mimeType ?? "").lowercased()
        let disposition = http.value(forHTTPHeaderField: "Content-Disposition")
        var size = http.expectedContentLength
        var ranges = false
        if http.statusCode == 206 {
            ranges = true
            size = (http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last).flatMap { Int64($0) } ?? -1
        }
        var data = Data()
        var it = bytes.makeAsyncIterator()
        while data.count < limit, let b = try await it.next() { data.append(b) }
        let final = http.url ?? url
        try check(final)
        let textual = mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml") || mime.contains("mpegurl") || mime.contains("dash")
            || (NetMedia.sniff(data) == nil && looksTextual(data))
        if textual, size < 0 || size > Int64(data.count) || http.statusCode == 200 {
            if ranges { bytes.task.cancel(); return try await whole(final, pageLimit) }
            while data.count < pageLimit, let b = try await it.next() { data.append(b) }
        }
        return NetReply(url: final, status: http.statusCode, mime: mime, size: max(0, size), filename: disposition.flatMap(filename), ranges: ranges, data: data)
    }
    private static func whole(_ url: URL, _ limit: Int) async throws -> NetReply {
        let (bytes, response) = try await session.bytes(for: request(url))
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw NetError.text("Não foi possível analisar este link.") }
        guard (200..<300).contains(http.statusCode) else { throw NetError.status(http.statusCode) }
        var data = Data()
        for try await b in bytes { data.append(b); if data.count >= limit { break } }
        return NetReply(url: http.url ?? url, status: http.statusCode, mime: (http.mimeType ?? "").lowercased(), size: max(0, http.expectedContentLength),
                        filename: http.value(forHTTPHeaderField: "Content-Disposition").flatMap(filename), ranges: false, data: data)
    }
    private static func looksTextual(_ d: Data) -> Bool {
        guard !d.isEmpty else { return false }
        return !d.prefix(256).contains { $0 < 9 || ($0 > 13 && $0 < 32) }
    }

    /// Arquivo pequeno inteiro (listas, legendas, chaves, segmentos), com novas tentativas.
    static func data(_ url: URL, range: String? = nil, tries: Int = 3, max limit: Int = 256 << 20) async throws -> Data {
        try check(url)
        var target = url, attempt = 0, lastCode = 0
        while true {
            try Task.checkCancellation()
            do {
                let (d, r) = try await session.data(for: request(target, range: range))
                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                lastCode = code
                guard (200..<300).contains(code) else { throw NetError.status(code) }
                guard d.count <= limit else { throw NetError.text("Resposta grande demais.") }
                if let range, code == 200 { return try cut(d, range) }
                let expected = r.expectedContentLength
                if expected > 0, (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding") == nil, Int64(d.count) < expected { throw URLError(.networkConnectionLost) }
                return d
            } catch let e as URLError {
                if e.code == .cancelled { throw CancellationError() }
                if e.code == .appTransportSecurityRequiresSecureConnection, let s = secure(target) { target = s; continue }
                attempt += 1
                if attempt >= tries { throw e }
            } catch let e as NetError {
                attempt += 1
                // 4xx não melhora repetindo.
                if attempt >= tries || lastCode < 500 { throw e }
            }
            try await Task.sleep(for: .milliseconds(400 * (1 << attempt)))
        }
    }
    private static func cut(_ d: Data, _ range: String) throws -> Data {
        let p = range.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, p[0] <= p[1], p[0] < d.count else { throw NetError.text("O servidor não aceitou baixar por partes.") }
        return d.subdata(in: p[0]..<min(d.count, p[1] + 1))
    }

    static func json(_ url: URL) async throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: await data(url, max: 32 << 20)) as? [String: Any] else { throw NetError.text("Não foi possível analisar este link.") }
        return o
    }

    static func filename(_ disposition: String) -> String? {
        if let r = disposition.range(of: "filename\\*=[^']*'[^']*'([^;]+)", options: [.regularExpression, .caseInsensitive]) {
            let raw = String(disposition[r]).components(separatedBy: "'").last ?? ""
            if let n = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).removingPercentEncoding, !n.isEmpty { return n }
        }
        guard let r = disposition.range(of: "filename=(\"[^\"]*\"|[^;]+)", options: [.regularExpression, .caseInsensitive]) else { return nil }
        var n = String(disposition[r].dropFirst(9)).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        // Cabeçalhos chegam como Latin-1; muitos servidores mandam UTF-8 cru.
        if let d = n.data(using: .isoLatin1), let u = String(data: d, encoding: .utf8) { n = u }
        return n.isEmpty ? nil : (n.removingPercentEncoding ?? n)
    }
}

/// Leitura mínima de HTML: etiquetas e atributos, sem executar scripts.
enum NetHTML {
    struct Tag { var name: String; var closing: Bool; var attrs: [String: String]; var range: NSRange }

    private static let tagRE = try? NSRegularExpression(pattern: "<(/?)(video|audio|source|track|meta|link|a|iframe)\\b((?:[^>\"']|\"[^\"]*\"|'[^']*')*+)>", options: [.caseInsensitive])
    private static let attrRE = try? NSRegularExpression(pattern: "([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+)))?")

    static func tags(_ html: String) -> [Tag] {
        let ns = html as NSString
        let found = tagRE?.matches(in: html, range: NSRange(location: 0, length: ns.length)) ?? []
        return found.map { m in
            var attrs: [String: String] = [:]
            let body = ns.substring(with: m.range(at: 3)) as NSString
            for a in attrRE?.matches(in: body as String, range: NSRange(location: 0, length: body.length)) ?? [] {
                var value = ""
                for g in 2...4 where a.range(at: g).location != NSNotFound { value = body.substring(with: a.range(at: g)) }
                attrs[body.substring(with: a.range(at: 1)).lowercased()] = decode(value)
            }
            return Tag(name: ns.substring(with: m.range(at: 2)).lowercased(), closing: m.range(at: 1).length > 0, attrs: attrs, range: m.range)
        }
    }
    static func title(_ html: String) -> String? {
        guard let r = html.range(of: "<title[^>]*>[\\s\\S]*?</title>", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let t = strip(String(html[r]))
        return t.isEmpty ? nil : t
    }
    static func strip(_ s: String) -> String {
        decode(s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func jsonLD(_ html: String) -> [Any] {
        guard let re = try? NSRegularExpression(pattern: "<script[^>]*application/ld\\+json[^>]*>([\\s\\S]*?)</script>", options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap {
            try? JSONSerialization.jsonObject(with: Data(ns.substring(with: $0.range(at: 1)).utf8))
        }
    }
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (k, v) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] { out = out.replacingOccurrences(of: k, with: v) }
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            for m in re.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length)).reversed() {
                let ns = out as NSString
                if let v = UInt32(ns.substring(with: m.range(at: 2)), radix: m.range(at: 1).length > 0 ? 16 : 10), let u = Unicode.Scalar(v) {
                    out = ns.replacingCharacters(in: m.range, with: String(u))
                }
            }
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }
}

enum NetDisk {
    static func free(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
    }
}
