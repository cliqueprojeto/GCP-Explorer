import Foundation
import Security

/// Serviços públicos usados pelo desktop: letras, tradução, dados de álbum e busca de cifras.
/// Só vão título, artista, álbum e o texto a traduzir.
enum MusicNet {
    static let agent = "GCP-Explorer/2.0"
    enum Failure: LocalizedError {
        case offline, refused(Int), bad, noChord
        var errorDescription: String? {
            switch self {
            case .offline: L("Sem conexão com a internet. O que já foi baixado continua disponível.")
            case .refused(let c): L("O site recusou o pedido (código {0}). Tente mais tarde.", c)
            case .bad: L("O serviço respondeu de um jeito inesperado. Tente mais tarde.")
            case .noChord: L("Esta página não traz a cifra em texto. Tente outro resultado ou cole a cifra.")
            }
        }
    }
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15; c.waitsForConnectivity = false; c.httpAdditionalHeaders = ["User-Agent": agent]
        return URLSession(configuration: c)
    }()
    static func data(_ url: URL, headers: [String: String] = [:], limit: Int = 12 << 20) async throws -> Data {
        var r = URLRequest(url: url)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        do {
            let (d, resp) = try await session.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw Failure.refused(code) }
            guard d.count <= limit else { throw Failure.bad }
            return d
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            if [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut, .dataNotAllowed, .dnsLookupFailed].contains(e.code) { throw Failure.offline }
            throw e
        }
    }
    static func url(_ base: String, _ q: [String: String]) throws -> URL {
        guard var c = URLComponents(string: base) else { throw Failure.bad }
        c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let u = c.url else { throw Failure.bad }
        return u
    }
    private static func json<T: Decodable>(_ t: T.Type, _ base: String, _ q: [String: String], headers: [String: String] = [:]) async throws -> T {
        let d = try await data(try url(base, q), headers: headers)
        do { return try JSONDecoder().decode(t, from: d) } catch { throw Failure.bad }
    }

    // MARK: Letras

    struct LyricHit: Identifiable, Equatable {
        let id: String, title: String, artist: String, album: String, duration: Double, synced: String, plain: String, score: Int
    }
    private struct LRHit: Decodable { let id: Int?, trackName: String?, artistName: String?, albumName: String?, duration: Double?, syncedLyrics: String?, plainLyrics: String? }
    static func lyrics(_ query: String, song: MusicText.Song) async throws -> [LyricHit] {
        var out: [LyricHit] = [], failure: Error?
        do {
            let hits = try await json([LRHit].self, "https://lrclib.net/api/search", ["q": query])
            out = hits.enumerated().compactMap { i, h in
                let s = h.syncedLyrics ?? "", p = h.plainLyrics ?? ""
                guard !s.isEmpty || !p.isEmpty else { return nil }
                let c = MusicText.Song(title: h.trackName ?? "", artist: h.artistName ?? "", duration: h.duration ?? 0)
                return LyricHit(id: "\(h.id ?? i)", title: c.title, artist: c.artist, album: h.albumName ?? "", duration: c.duration, synced: s, plain: p, score: MusicText.score(song, c))
            }
        } catch is CancellationError { throw CancellationError() } catch { failure = error }
        if out.isEmpty, !song.artist.isEmpty, !song.title.isEmpty {
            struct O: Decodable { let lyrics: String? }
            func seg(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
            if let o = try? await json(O.self, "https://api.lyrics.ovh/v1/\(seg(song.artist))/\(seg(song.title))", [:]), let t = o.lyrics, !t.isEmpty {
                out = [LyricHit(id: "ovh", title: song.title, artist: song.artist, album: "", duration: 0, synced: "", plain: t, score: 70)]
                failure = nil
            }
        }
        if out.isEmpty, let failure { throw failure }
        return out.enumerated().sorted { a, b in
            let x = a.element.score + (a.element.synced.isEmpty ? 0 : 8), y = b.element.score + (b.element.synced.isEmpty ? 0 : 8)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }

    // MARK: Tradução

    /// Traduz linha a linha, em blocos pequenos (limite do serviço gratuito).
    static func translate(_ lines: [String], to lang: String, progress: (Double) -> Void = { _ in }) async throws -> [String] {
        struct R: Decodable {
            struct D: Decodable { let translatedText: String? }
            let responseData: D?
        }
        var out = lines, i = 0
        while i < lines.count {
            try Task.checkCancellation()
            var chunk: [Int] = [], size = 0
            while i < lines.count, chunk.count < 8 {
                let n = lines[i].utf8.count
                if lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1; continue }
                if size + n > 440, !chunk.isEmpty { break }
                chunk.append(i); size += n + 1; i += 1
            }
            if chunk.isEmpty { break }
            func ask(_ t: String) async throws -> String {
                let r = try await json(R.self, "https://api.mymemory.translated.net/get", ["q": String(t.prefix(480)), "langpair": "autodetect|" + lang])
                guard let s = r.responseData?.translatedText, !s.isEmpty else { throw Failure.bad }
                let up = s.uppercased()
                if up.contains("MYMEMORY WARNING") || up.contains("QUERY LENGTH LIMIT") { throw TranslateLimit() }
                // Já está no idioma pedido: mantém o original.
                if up.contains("PLEASE SELECT TWO DISTINCT LANGUAGES") { return t }
                return s
            }
            let parts = ChordTheory.lines(try await ask(chunk.map { lines[$0] }.joined(separator: "\n")))
            if parts.count == chunk.count { for (k, p) in zip(chunk, parts) { out[k] = p.trimmingCharacters(in: .whitespaces) } }
            else { for k in chunk { out[k] = try await ask(lines[k]).replacingOccurrences(of: "\n", with: " ") } }
            progress(Double(i) / Double(lines.count))
        }
        return out
    }
    struct TranslateLimit: LocalizedError { var errorDescription: String? { L("O limite diário do serviço gratuito de tradução foi atingido. Tente de novo amanhã.") } }

    // MARK: Álbuns

    struct Release: Identifiable, Equatable {
        let id: String, source: String, title: String, artist: String, year: String, genre: String, count: Int, cover: String, detail: String
        var tracks: [MusicText.ReleaseTrack] = []
    }
    private struct ITunes: Decodable {
        struct R: Decodable {
            let wrapperType: String?, collectionId: Int?, collectionName: String?, artistName: String?, releaseDate: String?, primaryGenreName: String?, trackCount: Int?, artworkUrl100: String?, country: String?
            let trackName: String?, trackNumber: Int?, discNumber: Int?, trackTimeMillis: Double?
        }
        let results: [R]
    }
    static func big(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "100x100bb", with: "1200x1200bb") }

    /// Consulta as fontes em paralelo; uma fora do ar não derruba as outras.
    static func albums(_ query: String, artist: String, album: String) async throws -> [Release] {
        let jobs: [@Sendable () async throws -> [Release]] = [{ try await itunes(query, "BR") }, { try await itunes(query, "US") }, { try await deezer(query) }, { try await musicBrainz(query, artist, album) }, { try await discogs(query) }]
        var out: [Release] = [], failure: Error?, good = false
        await withTaskGroup(of: Result<[Release], Error>.self) { g in
            for j in jobs { g.addTask { do { return .success(try await j()) } catch { return .failure(error) } } }
            for await r in g { switch r { case .success(let l): out += l; good = true; case .failure(let e): failure = e } }
        }
        try Task.checkCancellation()
        if !good, let failure { throw failure }
        var seen = Set<String>()
        out = out.filter { seen.insert($0.source + $0.id).inserted }
        func rank(_ r: Release) -> Double {
            if artist.isEmpty && album.isEmpty { return MusicText.similarity(query, r.artist + " " + r.title) }
            return MusicText.similarity(album, r.title) * 0.6 + MusicText.similarity(artist, r.artist) * 0.4
        }
        return out.map { ($0, rank($0)) }.sorted { $0.1 > $1.1 }.prefix(60).map(\.0)
    }
    private static func itunes(_ q: String, _ c: String) async throws -> [Release] {
        try await json(ITunes.self, "https://itunes.apple.com/search", ["term": q, "entity": "album", "limit": "20", "country": c]).results.compactMap { r in
            guard let id = r.collectionId, let t = r.collectionName else { return nil }
            return Release(id: "\(id)", source: "iTunes", title: t, artist: r.artistName ?? "", year: String((r.releaseDate ?? "").prefix(4)), genre: r.primaryGenreName ?? "", count: r.trackCount ?? 0, cover: big(r.artworkUrl100), detail: c)
        }
    }
    private struct Deezer: Decodable {
        struct A: Decodable { let name: String? }
        struct D: Decodable { let id: Int, title: String?, artist: A?, cover_xl: String?, nb_tracks: Int? }
        let data: [D]?
    }
    private static func deezer(_ q: String) async throws -> [Release] {
        try await json(Deezer.self, "https://api.deezer.com/search/album", ["q": q, "limit": "20"]).data?.map { Release(id: "\($0.id)", source: "Deezer", title: $0.title ?? "", artist: $0.artist?.name ?? "", year: "", genre: "", count: $0.nb_tracks ?? 0, cover: $0.cover_xl ?? "", detail: "") } ?? []
    }
    private struct MBArtist: Decodable { let name: String?, joinphrase: String? }
    private struct MBSearch: Decodable {
        struct R: Decodable {
            let id: String, title: String?, date: String?, country: String?, artistCredit: [MBArtist]?, trackCount: Int?
            enum CodingKeys: String, CodingKey { case id, title, date, country, artistCredit = "artist-credit", trackCount = "track-count" }
        }
        let releases: [R]?
    }
    private static func credit(_ a: [MBArtist]?) -> String { (a ?? []).map { ($0.name ?? "") + ($0.joinphrase ?? "") }.joined() }
    private static func musicBrainz(_ q: String, _ artist: String, _ album: String) async throws -> [Release] {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: " ").replacingOccurrences(of: "\"", with: " ") }
        let lucene = album.isEmpty ? esc(q) : "release:\"\(esc(album))\"" + (artist.isEmpty ? "" : " AND artist:\"\(esc(artist))\"")
        return try await json(MBSearch.self, "https://musicbrainz.org/ws/2/release", ["query": lucene, "fmt": "json", "limit": "20"]).releases?.map {
            Release(id: $0.id, source: "MusicBrainz", title: $0.title ?? "", artist: credit($0.artistCredit), year: String(($0.date ?? "").prefix(4)), genre: "", count: $0.trackCount ?? 0,
                    cover: "https://coverartarchive.org/release/\($0.id)/front-500", detail: $0.country ?? "")
        } ?? []
    }

    static var discogsToken: String? {
        get {
            var out: CFTypeRef?
            let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "gcp.music.discogs", kSecReturnData: true]
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "gcp.music.discogs"]
            SecItemDelete(q as CFDictionary)
            guard let t = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
            var add = q; add[kSecValueData] = Data(t.utf8); add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
    private static func discogs(_ q: String) async throws -> [Release] {
        guard let token = discogsToken else { return [] }
        struct S: Decodable { struct R: Decodable { let id: Int, title: String?, year: String?, genre: [String]?, country: String?, format: [String]?, cover_image: String? }; let results: [R]? }
        return try await json(S.self, "https://api.discogs.com/database/search", ["q": q, "type": "release", "per_page": "20"], headers: ["Authorization": "Discogs token=" + token]).results?.map { r in
            let p = (r.title ?? "").components(separatedBy: " - ")
            return Release(id: "\(r.id)", source: "Discogs", title: p.dropFirst().joined(separator: " - "), artist: p.first ?? "", year: r.year ?? "", genre: r.genre?.first ?? "", count: 0, cover: r.cover_image ?? "",
                           detail: [r.country ?? "", (r.format ?? []).prefix(2).joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: " · "))
        } ?? []
    }

    static func details(_ r: Release) async throws -> Release {
        var tracks: [MusicText.ReleaseTrack] = [], year = r.year, genre = r.genre
        switch r.source {
        case "iTunes":
            let l = try await json(ITunes.self, "https://itunes.apple.com/lookup", ["id": r.id, "entity": "song", "country": r.detail.isEmpty ? "US" : r.detail, "limit": "200"]).results.filter { $0.wrapperType == "track" }
            tracks = l.map { .init(disc: $0.discNumber ?? 1, track: $0.trackNumber ?? 0, trackTotal: $0.trackCount ?? l.count, title: $0.trackName ?? "", artist: $0.artistName ?? "", duration: ($0.trackTimeMillis ?? 0) / 1000) }
        case "Deezer":
            struct A: Decodable {
                struct T: Decodable { let title: String?, duration: Double?, artist: Deezer.A? }
                struct L: Decodable { let data: [T]? }
                struct G: Decodable { struct N: Decodable { let name: String? }; let data: [N]? }
                let release_date: String?, tracks: L?, genres: G?
            }
            let a = try await json(A.self, "https://api.deezer.com/album/\(r.id)", [:]), l = a.tracks?.data ?? []
            year = String((a.release_date ?? "").prefix(4)); genre = a.genres?.data?.first?.name ?? ""
            tracks = l.enumerated().map { .init(disc: 1, track: $0 + 1, trackTotal: l.count, title: $1.title ?? "", artist: $1.artist?.name ?? "", duration: $1.duration ?? 0) }
        case "MusicBrainz":
            struct R: Decodable {
                struct T: Decodable {
                    let position: Int?, title: String?, length: Double?, artistCredit: [MBArtist]?
                    enum CodingKeys: String, CodingKey { case position, title, length, artistCredit = "artist-credit" }
                }
                struct M: Decodable { let position: Int?, tracks: [T]? }
                struct G: Decodable { let name: String?, count: Int? }
                let media: [M]?, genres: [G]?
            }
            let x = try await json(R.self, "https://musicbrainz.org/ws/2/release/\(r.id)", ["inc": "recordings artist-credits genres", "fmt": "json"])
            genre = x.genres?.max { ($0.count ?? 0) < ($1.count ?? 0) }?.name.map(MusicText.titleCase) ?? ""
            for m in x.media ?? [] { let l = m.tracks ?? []; tracks += l.map { .init(disc: m.position ?? 1, track: $0.position ?? 0, trackTotal: l.count, title: $0.title ?? "", artist: credit($0.artistCredit), duration: ($0.length ?? 0) / 1000) } }
        case "Discogs":
            struct R: Decodable { struct T: Decodable { let position: String?, title: String?, duration: String?, type_: String?, artists: [MBArtist]? }; let tracklist: [T]?, year: Int? }
            let x = try await json(R.self, "https://api.discogs.com/releases/\(r.id)", [:], headers: discogsToken.map { ["Authorization": "Discogs token=" + $0] } ?? [:])
            let l = (x.tracklist ?? []).filter { ($0.type_ ?? "track") == "track" }
            if let y = x.year, y > 0 { year = String(y) }
            tracks = l.enumerated().map { i, t in
                let p = (t.duration ?? "").split(separator: ":").compactMap { Double($0) }
                return .init(disc: 1, track: i + 1, trackTotal: l.count, title: t.title ?? "", artist: credit(t.artists), duration: p.reduce(0) { $0 * 60 + $1 })
            }
        default: break
        }
        var out = Release(id: r.id, source: r.source, title: r.title, artist: r.artist, year: year, genre: genre, count: tracks.count, cover: r.cover, detail: r.detail)
        out.tracks = tracks
        return out
    }
    static func image(_ s: String) async throws -> Data {
        guard let u = URL(string: s), u.scheme == "https" else { throw Failure.bad }
        return try await data(u)
    }
    /// Capa pela faixa ou álbum, só com correspondência confiável.
    static func cover(artist: String, album: String, title: String) async throws -> (data: Data, release: Release)? {
        let list = try await albums([artist, album.isEmpty ? title : album].joined(separator: " "), artist: artist, album: album)
        for r in list.prefix(6) where !r.cover.isEmpty && MusicText.similarity(artist, r.artist) >= 0.5 && (album.isEmpty || MusicText.similarity(album, r.title) >= 0.6) {
            if let d = try? await image(r.cover), d.count > 1000 { return (d, r) }
        }
        return nil
    }

    // MARK: Cifras

    struct ChordHit: Identifiable, Hashable { let id: String, title: String, site: String, url: URL }
    static func chords(_ query: String) async throws -> [ChordHit] {
        let q = query.lowercased().contains("cifra") ? query : query + " cifra"
        let html = String(decoding: try await data(try url("https://html.duckduckgo.com/html/", ["q": q, "kl": "br-pt"])), as: UTF8.self)
        let hits = parseSearch(html)
        if hits.isEmpty, html.lowercased().contains("anomaly") { throw Failure.refused(429) }
        return hits
    }
    static func parseSearch(_ html: String) -> [ChordHit] {
        guard let re = try? NSRegularExpression(pattern: #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#, options: [.dotMatchesLineSeparators]) else { return [] }
        var out: [ChordHit] = [], seen = Set<String>()
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let a = Range(m.range(at: 1), in: html), let b = Range(m.range(at: 2), in: html) else { continue }
            var link = String(html[a]).replacingOccurrences(of: "&amp;", with: "&")
            if link.hasPrefix("//") { link = "https:" + link }
            if let u = URLComponents(string: link), let t = u.queryItems?.first(where: { $0.name == "uddg" })?.value { link = t }
            guard let u = URL(string: link), u.scheme == "https" || u.scheme == "http", let host = u.host(), !host.contains("duckduckgo"), !host.contains("youtube"), seen.insert(link).inserted else { continue }
            out.append(ChordHit(id: link, title: plain(String(html[b])), site: host.replacingOccurrences(of: "www.", with: ""), url: u))
        }
        return out
    }
    static func chordPage(_ u: URL) async throws -> String {
        let d = try await data(u)
        let html = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
        guard let t = extractChords(html) else { throw Failure.noChord }
        return t
    }
    /// Melhor bloco <pre>; sem ele, o texto da página, se tiver linhas de acordes.
    static func extractChords(_ html: String) -> String? {
        var best = "", score = 0
        if let re = try? NSRegularExpression(pattern: "<pre[^>]*>(.*?)</pre>", options: [.dotMatchesLineSeparators, .caseInsensitive]) {
            for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let r = Range(m.range(at: 1), in: html) else { continue }
                let t = plain(String(html[r]), keepLines: true), s = ChordTheory.score(t)
                if ChordTheory.used(t).count >= 2, s > score { best = t; score = s }
            }
        }
        if best.isEmpty {
            let t = plain(html, keepLines: true), l = ChordTheory.lines(t)
            guard let a = l.firstIndex(where: ChordTheory.isChordLine), let b = l.lastIndex(where: ChordTheory.isChordLine), l.filter(ChordTheory.isChordLine).count >= 4 else { return nil }
            best = l[a...min(l.count - 1, b + 1)].joined(separator: "\n")
        }
        return ChordTheory.tidy(best)
    }
    static func plain(_ html: String, keepLines: Bool = false) -> String {
        var s = html.replacingOccurrences(of: "(?is)<(script|style|head|noscript)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        if keepLines { s = s.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</li>|</h\\d>", with: "\n", options: .regularExpression) }
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'")] { s = s.replacingOccurrences(of: a, with: b) }
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]{1,6});") {
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                guard let r = Range(m.range, in: s), let h = Range(m.range(at: 1), in: s), let n = Range(m.range(at: 2), in: s), let v = UInt32(s[n], radix: s[h].isEmpty ? 10 : 16), let u = UnicodeScalar(v) else { continue }
                s.replaceSubrange(r, with: String(Character(u)))
            }
        }
        return s.replacingOccurrences(of: "&amp;", with: "&")
    }
}
