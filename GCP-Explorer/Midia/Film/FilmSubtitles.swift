import Foundation
import Security

struct FilmCue: Equatable { var start, end: Double; var text: String }

/// Leitura de .srt, .vtt e .ass, legendas ao lado do vídeo e nomes de idioma.
enum FilmSubtitles {
    static let extensions: Set<String> = ["srt", "vtt", "ass", "ssa"]
    struct Sidecar: Identifiable, Equatable { let url: URL; let name, language: String; var id: URL { url } }

    static func load(_ url: URL) throws -> [FilmCue] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 8_388_608 else { throw FilmFailure.message(L("Não foi possível abrir a legenda")) }
        let cues = parse(text(try Data(contentsOf: url)))
        guard !cues.isEmpty else { throw FilmFailure.message(L("Não foi possível abrir a legenda")) }
        return cues
    }
    static func text(_ d: Data) -> String {
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]), let s = String(data: d, encoding: .utf16) { return s }
        // legendas antigas em Latin-1/Windows-1252
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1252) ?? String(data: d, encoding: .isoLatin1) ?? ""
    }
    static func parse(_ raw: String) -> [FilmCue] {
        let body = raw.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return (body.contains("[Events]") || body.contains("\nDialogue:") ? ass(body) : srtVtt(body)).sorted { $0.start < $1.start }
    }
    private static func seconds(_ s: String) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(p.count) else { return nil }
        var v = 0.0
        for x in p { guard let n = Double(x) else { return nil }; v = v * 60 + n }
        return v
    }
    private static func srtVtt(_ body: String) -> [FilmCue] {
        var out: [FilmCue] = [], now: FilmCue?, lines: [String] = []
        func close() {
            if var c = now { c.text = clean(lines.joined(separator: "\n")); if !c.text.isEmpty, c.end > c.start { out.append(c) } }
            now = nil; lines = []
        }
        for line in body.components(separatedBy: "\n") {
            if let r = line.range(of: "-->") {
                // sem linha em branco entre as falas: o número da próxima não é texto
                if now != nil, let l = lines.last, Int(l.trimmingCharacters(in: .whitespaces)) != nil, lines.count > 1 { lines.removeLast() }
                close()
                let tail = line[r.upperBound...].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
                if let a = seconds(String(line[..<r.lowerBound])), let b = seconds(tail) { now = FilmCue(start: a, end: b, text: "") }
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty { close() } else if now != nil { lines.append(line) }
        }
        close()
        return out
    }
    private static func ass(_ body: String) -> [FilmCue] {
        var format = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"], events = false, out: [FilmCue] = []
        for line in body.components(separatedBy: "\n") {
            if line.hasPrefix("[") { events = line.hasPrefix("[Events]"); continue }
            if events, line.hasPrefix("Format:") { format = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
            guard line.hasPrefix("Dialogue:") else { continue }
            let f = line.dropFirst(9).split(separator: ",", maxSplits: format.count - 1, omittingEmptySubsequences: false).map(String.init)
            guard f.count == format.count, let i = format.firstIndex(of: "start"), let j = format.firstIndex(of: "end"), let a = seconds(f[i]), let b = seconds(f[j]), let last = f.last else { continue }
            let t = assText(last)
            if !t.isEmpty { out.append(FilmCue(start: a, end: b, text: t)) }
        }
        return out
    }
    static func assText(_ s: String) -> String {
        // desenhos vetoriais ({\p1}) não são fala
        if s.range(of: #"\{[^}]*\\p[1-9]"#, options: .regularExpression) != nil { return "" }
        return clean(s.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " "))
    }
    private static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\{\\[^}]*\}|</?[a-zA-Z][^>]*>|<\d\d:[^>]*>"#, with: "", options: .regularExpression)
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func srt(_ cues: [FilmCue]) -> String {
        func f(_ t: Double) -> String { let ms = Int((max(0, t) * 1000).rounded()); return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000) }
        return cues.enumerated().map { "\($0.offset + 1)\n\(f($0.element.start)) --> \(f($0.element.end))\n\($0.element.text)\n" }.joined(separator: "\n")
    }
    /// Falas no instante t (com o ajuste de sincronia já descontado).
    static func current(_ cues: [FilmCue], at t: Double) -> String {
        var lo = 0, hi = cues.count
        while lo < hi { let m = (lo + hi) / 2; if cues[m].start <= t { lo = m + 1 } else { hi = m } }
        return cues[max(0, lo - 8)..<lo].filter { t < $0.end }.map(\.text).joined(separator: "\n")
    }

    // MARK: Idiomas e arquivos vizinhos

    static let languages: [(String, String)] = [("pt-br", "Português (BR)"), ("pt-pt", "Português (PT)"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("it", "Italiano"), ("de", "Deutsch")]
    static func label(_ code: String) -> String {
        guard !code.isEmpty, code != "und" else { return L("Idioma desconhecido") }
        if let l = languages.first(where: { $0.0 == code.lowercased() }) { return l.1 }
        return Locale(identifier: code).localizedString(forIdentifier: code)?.capitalized ?? code.uppercased()
    }
    static func guess(_ name: String) -> String {
        let map = ["pt": "pt", "por": "pt", "ptbr": "pt-br", "br": "pt-br", "pob": "pt-br", "portuguese": "pt", "portugues": "pt", "en": "en", "eng": "en", "english": "en", "es": "es", "spa": "es", "spanish": "es", "espanol": "es",
                   "fr": "fr", "fre": "fr", "fra": "fr", "it": "it", "ita": "it", "de": "de", "ger": "de", "deu": "de", "ja": "ja", "jpn": "ja"]
        let stem = (name as NSString).deletingPathExtension.lowercased()
        for p in stem.components(separatedBy: CharacterSet(charactersIn: ".-_ []()")).reversed() { if let l = map[p] { return l } }
        return ""
    }
    static var preferred: [String] {
        switch AppLanguage.locale.language.languageCode?.identifier { case "pt": ["pt-br", "pt-pt", "en"]; case "es": ["es", "en", "pt-br"]; default: ["en", "pt-br", "es"] }
    }
    static func siblings(of url: URL) -> [Sidecar] {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let files = (try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return files.filter { f in
            guard extensions.contains(f.pathExtension.lowercased()) else { return false }
            let b = f.deletingPathExtension().lastPathComponent.lowercased()
            return b == stem || [".", "_", " "].contains { b.hasPrefix(stem + $0) }
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(40).map { Sidecar(url: $0, name: $0.lastPathComponent, language: guess($0.lastPathComponent)) }
    }
    /// Legendas guardadas pelo app para um item da biblioteca.
    @MainActor static func folder(_ item: MediaItem, _ library: MediaLibrary) -> URL {
        library.dataFile("Subtitles").appendingPathComponent(item.id.uuidString, isDirectory: true)
    }
    static func stored(in folder: URL) -> [Sidecar] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.map { Sidecar(url: $0, name: $0.lastPathComponent, language: guess($0.lastPathComponent)) }
    }
    static func store(_ data: Data, name: String, in folder: URL) throws -> Sidecar {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = name.replacingOccurrences(of: "/", with: "-"), ext = (clean as NSString).pathExtension, stem = String((clean as NSString).deletingPathExtension.prefix(120))
        var url = folder.appendingPathComponent(stem).appendingPathExtension(ext), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(stem).\(n)").appendingPathExtension(ext); n += 1 }
        try data.write(to: url, options: .atomic)
        return Sidecar(url: url, name: url.lastPathComponent, language: guess(url.lastPathComponent))
    }
}

/// Busca na base OpenSubtitles pelo hash do arquivo ou pelo nome, com a chave gratuita do próprio usuário.
enum FilmSubtitleSearch {
    struct Query: Equatable { var title = "", season = 0, episode = 0 }
    struct Hit: Identifiable, Equatable {
        let id: Int
        let name, language, title: String
        let year, season, episode, downloads: Int
        let fps: Double
        let exact, hearing, machine: Bool
    }
    enum Failure: Error, Equatable { case noKey, badKey }

    static func parse(name: String) -> Query {
        let stem = (name as NSString).deletingPathExtension
        var q = Query()
        func groups(_ p: String) -> [String]? {
            guard let r = try? NSRegularExpression(pattern: p, options: .caseInsensitive), let m = r.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: stem).map { String(stem[$0]) } ?? "" }
        }
        if let g = groups(#"(?<![a-z0-9])S(\d{1,2})[ ._-]?E(\d{1,3})(?!\d)"#) ?? groups(#"(?<!\d)(\d{1,2})x(\d{2})(?!\d)"#) { q.season = Int(g[1]) ?? 0; q.episode = Int(g[2]) ?? 0 }
        let year = groups(#"(?<!\d)(19[3-9]\d|20[0-4]\d)(?![\dp])"#)?[1] ?? ""
        var t = stem.replacingOccurrences(of: #"[._]+"#, with: " ", options: .regularExpression)
        let cut = #"\b(S\d{1,2}[ ._-]?E\d{1,3}|\d{1,2}x\d{2}|19[3-9]\d|20[0-4]\d|2160p|1080p|720p|480p|4k|uhd|web[- ]?dl|webrip|bluray|brrip|hdrip|dvdrip|x26[45]|h ?26[45]|hevc|dual|dublado|legendado|nacional)\b"#
        if let r = t.range(of: cut, options: [.regularExpression, .caseInsensitive]), r.lowerBound > t.startIndex { t = String(t[..<r.lowerBound]) }
        t = t.replacingOccurrences(of: #"[\[(].*?[\])]|[\[(]"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        q.title = [t, year].filter { !$0.isEmpty }.joined(separator: " ")
        return q
    }
    /// 64 KB do início + 64 KB do fim + tamanho.
    static func hash(_ url: URL) throws -> String? {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        let size = try f.seekToEnd()
        guard size >= 131_072 else { return nil }
        var h = size
        for at in [0, size - 65536] {
            try f.seek(toOffset: at)
            guard let d = try f.read(upToCount: 65536), d.count == 65536 else { return nil }
            d.withUnsafeBytes { p in for i in stride(from: 0, to: 65536, by: 8) { h = h &+ UInt64(littleEndian: p.loadUnaligned(fromByteOffset: i, as: UInt64.self)) } }
        }
        return String(format: "%016llx", h)
    }

    private static func request(_ path: String, query: [URLQueryItem] = [], body: Data? = nil) throws -> URLRequest {
        guard let key = FilmKeychain.get("opensubtitles"), !key.isEmpty else { throw Failure.noKey }
        var c = URLComponents(string: "https://api.opensubtitles.com/api/v1/" + path)
        if !query.isEmpty { c?.queryItems = query }
        guard let url = c?.url else { throw URLError(.badURL) }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.setValue(key, forHTTPHeaderField: "Api-Key"); r.setValue(agent, forHTTPHeaderField: "User-Agent"); r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { r.httpMethod = "POST"; r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    private static var agent: String { "GCPFluidMidia v" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") }

    static func search(_ q: Query, languages: Set<String>, file: URL?) async throws -> [Hit] {
        var items = [URLQueryItem(name: "languages", value: languages.sorted().joined(separator: ","))]
        if let file, let h = try? hash(file) { items.append(URLQueryItem(name: "moviehash", value: h)) }
        if !q.title.isEmpty { items.append(URLQueryItem(name: "query", value: String(q.title.prefix(200)).lowercased())) }
        if q.season > 0 { items.append(URLQueryItem(name: "season_number", value: String(q.season))) }
        if q.episode > 0 { items.append(URLQueryItem(name: "episode_number", value: String(q.episode))) }
        let (d, r) = try await URLSession.shared.data(for: request("subtitles", query: items))
        try check(r)
        return try decode(d)
    }
    private static func check(_ r: URLResponse) throws {
        let s = (r as? HTTPURLResponse)?.statusCode ?? 0
        if s == 401 || s == 403 { throw Failure.badKey }
        guard (200..<300).contains(s) else { throw FilmFailure.message("HTTP \(s)") }
    }
    static func decode(_ d: Data) throws -> [Hit] {
        struct Reply: Decodable {
            struct Row: Decodable { let attributes: Attributes }
            struct File: Decodable { let file_id: Int?; let file_name: String? }
            struct Feature: Decodable { let title: String?; let year, season_number, episode_number: Int? }
            struct Attributes: Decodable {
                let files: [File]?; let feature_details: Feature?
                let release, language: String?; let download_count: Int?; let fps: Double?
                let hearing_impaired, machine_translated, ai_translated, moviehash_match: Bool?
            }
            let data: [Row]
        }
        let hits = try JSONDecoder().decode(Reply.self, from: d).data.compactMap { row -> Hit? in
            let a = row.attributes
            guard let f = a.files?.first, let id = f.file_id else { return nil }
            let release = a.release ?? ""
            return Hit(id: id, name: release.isEmpty ? f.file_name ?? "" : release, language: a.language ?? "", title: a.feature_details?.title ?? "", year: a.feature_details?.year ?? 0,
                       season: a.feature_details?.season_number ?? 0, episode: a.feature_details?.episode_number ?? 0, downloads: a.download_count ?? 0, fps: a.fps ?? 0,
                       exact: a.moviehash_match ?? false, hearing: a.hearing_impaired ?? false, machine: (a.machine_translated ?? false) || (a.ai_translated ?? false))
        }
        return hits.sorted { $0.exact != $1.exact ? $0.exact : $0.downloads > $1.downloads }
    }
    static func download(_ hit: Hit) async throws -> Data {
        struct Reply: Decodable { let link: URL?; let message: String? }
        let body = try JSONSerialization.data(withJSONObject: ["file_id": hit.id, "sub_format": "srt"])
        let (d, r) = try await URLSession.shared.data(for: request("download", body: body))
        let reply = try? JSONDecoder().decode(Reply.self, from: d)
        guard let link = reply?.link, link.scheme == "https" else {
            try check(r)
            throw FilmFailure.message(reply?.message ?? L("Não foi possível baixar a legenda {0}", ""))
        }
        var q = URLRequest(url: link, timeoutInterval: 30)
        q.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (file, fr) = try await URLSession.shared.data(for: q)
        guard (fr as? HTTPURLResponse)?.statusCode == 200, file.count < 8_388_608, !FilmSubtitles.parse(FilmSubtitles.text(file)).isEmpty else { throw FilmFailure.message(L("Não foi possível abrir a legenda")) }
        return file
    }
}

enum FilmKeychain {
    private static func base(_ name: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "GCPFluidMidia.keys", kSecAttrAccount: name] }
    static func get(_ name: String) -> String? {
        var q = base(name), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ value: String, for name: String) throws {
        SecItemDelete(base(name) as CFDictionary)
        guard !value.isEmpty else { return }
        var q = base(name)
        q[kSecValueData] = Data(value.utf8); q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
    }
}
