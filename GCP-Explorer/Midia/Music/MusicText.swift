import Foundation

/// Textos, nomes de arquivo e correspondência de faixas (audio-meta.js e tag-editor.js).
enum MusicText {
    static func norm(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        t = t.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
        let out = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Título todo entre parênteses: não pode virar vazio.
        return out.isEmpty && (s.contains("(") || s.contains("[")) ? s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces) : out
    }
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = norm(a), y = norm(b)
        if x.isEmpty || y.isEmpty { return 0 }
        if x == y { return 1 }
        if x.contains(y) || y.contains(x) { return 0.85 }
        let A = Set(x.split(separator: " ")), B = Set(y.split(separator: " "))
        return Double(A.intersection(B).count) / Double(max(A.count, B.count))
    }
    private static func overlap(_ a: String, _ b: String) -> Double {
        let A = Set(norm(a).split(separator: " ").filter { $0.count > 1 }), B = Set(norm(b).split(separator: " ").filter { $0.count > 1 })
        return A.isEmpty || B.isEmpty ? 0 : Double(A.intersection(B).count) / Double(max(A.count, B.count))
    }

    struct Song { var title: String; var artist: String; var duration: Double = 0 }
    /// 0…100; artista diferente rejeita.
    static func score(_ local: Song, _ cand: Song) -> Int {
        let a = norm(local.title), b = norm(cand.title)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let title = a == b ? 55 : a.contains(b) || b.contains(a) ? 44 : Int((overlap(a, b) * 45).rounded())
        guard title >= 20 else { return 0 }
        let x = norm(local.artist), y = norm(cand.artist)
        var artist = 10
        if !x.isEmpty {
            if x == y { artist = 35 } else if !y.isEmpty, x.contains(y) || y.contains(x) { artist = 28 }
            else { let o = overlap(x, y); if o < 0.34 { return 0 }; artist = Int((o * 30).rounded()) }
        }
        var dur = 0
        if local.duration > 10, cand.duration > 10 {
            let d = abs(local.duration - cand.duration)
            dur = d <= 4 ? 10 : d <= 10 ? 6 : d > 35 ? -18 : 0
        }
        return max(0, title + artist + dur)
    }

    // MARK: Limpeza

    private static let small: Set<String> = ["a", "o", "as", "os", "e", "de", "da", "do", "das", "dos", "em", "no", "na", "nos", "nas", "um", "uma", "por", "pra", "para", "com", "the", "of", "and", "in", "on", "at", "to", "for", "el", "la", "los", "las", "y", "del", "en"]
    private static let caps: Set<String> = ["ii", "iii", "iv", "vi", "vii", "viii", "ix", "xi", "dj", "mc", "tv", "usa", "uk"]
    static func titleCase(_ s: String) -> String {
        var out = "", word = ""
        func flush() {
            guard !word.isEmpty else { return }
            if small.contains(word), !out.isEmpty { out += word } else if caps.contains(word) { out += word.uppercased() } else { out += word.prefix(1).uppercased() + word.dropFirst() }
            word = ""
        }
        for c in s.lowercased() { if c.isLetter || c.isNumber || ((c == "'" || c == "’") && !word.isEmpty) { word.append(c) } else { flush(); out.append(c) } }
        flush()
        return out
    }
    private static let mojibake = #"Ã[\u0080-\u00bf¡-ÿ]|â€|Â[\u00a0-\u00bf]"#
    static func isMojibake(_ s: String) -> Bool { s.range(of: mojibake, options: .regularExpression) != nil }
    static func fixMojibake(_ s: String) -> String {
        guard isMojibake(s) else { return s }
        for enc in [String.Encoding.windowsCP1252, .isoLatin1] {
            if let d = s.data(using: enc), let t = String(data: d, encoding: .utf8) { return t }
        }
        return s
    }
    private static let junk = #"(?i)\s*([(\[]\s*(official\s*(music\s*)?video|video\s*oficial|clipe\s*oficial|official\s*audio|[áa]udio\s*oficial|lyrics?|letra|hd|hq|4k|1080p|720p|visualizer|legendado|ao\s*vivo\s*oficial)\s*[)\]])|\s*[-|–]\s*(www\.)?[a-z0-9-]+\.(com|net|org|br|me|info)(\.br)?\b.*$|\s*(www\.)\S+"#
    static func hasJunk(_ s: String) -> Bool { s.range(of: junk, options: .regularExpression) != nil }
    static func stripJunk(_ s: String) -> String {
        s.replacingOccurrences(of: junk, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"^[\s\-_.]+|[\s\-_.]+$"#, with: "", options: .regularExpression)
    }
    static func badCase(_ s: String) -> Bool {
        let l = s.filter { $0.isLetter }
        return l.count > 3 && l.lowercased() != l.uppercased() && (l == l.uppercased() || l == l.lowercased())
    }

    // MARK: Nomes de arquivo

    static func split(genres s: String) -> [String] { s.split(whereSeparator: { ";/,".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    /// "{track} - {artist} - {title}" aplicado ao nome.
    static func parseFilename(_ name: String, pattern: String) -> [String: String] {
        let stem = (name as NSString).deletingPathExtension
        var keys: [String] = [], re = "", rest = Substring(pattern)
        while let o = rest.firstIndex(of: "{"), let c = rest[o...].firstIndex(of: "}") {
            re += NSRegularExpression.escapedPattern(for: String(rest[..<o]))
            let k = rest[rest.index(after: o)..<c].lowercased()
            keys.append(k)
            re += ["track", "disc", "year"].contains(k) ? #"(\d{1,4})"# : "(.+?)"
            rest = rest[rest.index(after: c)...]
        }
        re += NSRegularExpression.escapedPattern(for: String(rest))
        guard let r = try? NSRegularExpression(pattern: #"^\s*"# + re + #"\s*$"#, options: .caseInsensitive),
              let m = r.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)) else { return [:] }
        var out: [String: String] = [:]
        for (i, k) in keys.enumerated() {
            guard let g = Range(m.range(at: i + 1), in: stem) else { continue }
            let v = stem[g].replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
            out[k] = k == "track" || k == "disc" ? String(Int(v) ?? 0) : v
        }
        return out
    }
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"[<>:"\\|?*/\x00-\x1f]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    /// Nome a partir das tags; vazio se nada sobrar.
    static func renderName(_ pattern: String, _ v: [String: String]) -> String {
        var s = pattern
        for (k, x) in v { s = s.replacingOccurrences(of: "{\(k)}", with: clean(x), options: .caseInsensitive) }
        s = s.replacingOccurrences(of: #"\{\w*\}"#, with: "", options: .regularExpression)
        s = clean(s.replacingOccurrences(of: "/", with: " - "))
        s = s.replacingOccurrences(of: #"(\s*-\s*){2,}"#, with: " - ", options: .regularExpression)
        return s.replacingOccurrences(of: #"^[\s\-–_.]+|[\s\-–_.]+$"#, with: "", options: .regularExpression)
    }
    /// Artista, álbum e ano pelo nome da pasta.
    static func guess(folders: [String]) -> (artist: String, album: String, year: String) {
        var p = folders
        while let l = p.last, l.range(of: #"^(?i)(cd|disc|disco|disk)\s*\d+$"#, options: .regularExpression) != nil { p.removeLast() }
        guard var name = p.popLast() else { return ("", "", "") }
        let year = name.range(of: #"(?<!\d)(19|20)\d{2}(?!\d)"#, options: .regularExpression).map { String(name[$0]) } ?? ""
        for r in [#"[(\[]\s*(19|20)\d{2}\s*[)\]]"#, #"^\s*(19|20)\d{2}\s*[-–.]\s*"#, #"(?i)\s*[(\[][^)\]]*(flac|mp3|320|24bit|web|cd|remaster)[^)\]]*[)\]]"#] {
            name = name.replacingOccurrences(of: r, with: "", options: .regularExpression)
        }
        name = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        if let r = name.range(of: #"\s+[-–]\s+"#, options: .regularExpression) { return (String(name[..<r.lowerBound]), String(name[r.upperBound...]), year) }
        let parent = p.last ?? ""
        let generic: Set<String> = ["music", "musicas", "músicas", "música", "downloads", "albums", "álbuns", "home", "users", "media", "áudio", "audio"]
        return (generic.contains(parent.lowercased()) ? "" : parent, name, year)
    }

    // MARK: Faixas locais × lançamento

    struct ReleaseTrack: Equatable { var disc: Int; var track: Int; var trackTotal: Int; var title: String; var artist: String; var duration: Double }
    struct LocalTrack { var title: String; var file: String; var track: Int; var disc: Int; var duration: Double }

    static func match(_ locals: [LocalTrack], _ remote: [ReleaseTrack]) -> [(index: Int, score: Int)?] {
        var pairs: [(i: Int, j: Int, s: Double)] = []
        for (i, l) in locals.enumerated() {
            let stem = (l.file as NSString).deletingPathExtension.replacingOccurrences(of: #"^\d+[\s.\-_]+"#, with: "", options: .regularExpression)
            for (j, r) in remote.enumerated() {
                var s = max(similarity(l.title, r.title), similarity(stem, r.title)) * 60
                if l.track > 0, l.track == r.track, max(1, l.disc) == max(1, r.disc) { s += 30 }
                if l.duration > 0, r.duration > 0 { let d = abs(l.duration - r.duration); s += d < 2 ? 20 : d < 6 ? 10 : d > 30 ? -25 : 0 }
                pairs.append((i, j, s))
            }
        }
        var L = Set<Int>(), R = Set<Int>(), out = [(index: Int, score: Int)?](repeating: nil, count: locals.count)
        for p in pairs.sorted(by: { $0.s > $1.s }) where p.s >= 38 && !L.contains(p.i) && !R.contains(p.j) {
            L.insert(p.i); R.insert(p.j); out[p.i] = (p.j, min(100, Int(p.s.rounded())))
        }
        return out
    }

    static func time(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let n = Int(s)
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }
    static func longTime(_ s: Double) -> String {
        if s < 600 { return time(s) }
        let h = Int(s) / 3600, m = Int(s) % 3600 / 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }

    static func parseM3U(_ text: String) -> [String] {
        ChordTheory.lines(text).compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
            if l.isEmpty || l.hasPrefix("#") || (l.contains("://") && !l.hasPrefix("file://")) { return nil }
            let p = l.replacingOccurrences(of: "file://", with: "").replacingOccurrences(of: "\\", with: "/")
            return p.removingPercentEncoding ?? p
        }
    }
}
