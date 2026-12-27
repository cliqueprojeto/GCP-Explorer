import Foundation

/// Reconhecimento, transposição e posições de acordes (audio-meta.js + chord-engine.js).
enum ChordTheory {
    static let sharp = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private static let flat = ["Db": "C#", "Eb": "D#", "Gb": "F#", "Ab": "G#", "Bb": "A#"]
    private static let core = #"[A-G](?:#|b)?(?:maj|min|mi|m|dim|aug|sus|add|º|°|ø|\+)?(?:\d{1,2}M?)?(?:(?:sus|add|maj)?(?:[#b+-]?\d{1,2})|M|\+)*(?:\((?:[#b+-]?\d{1,2}M?[,/ ]?)+\))?(?:\/[A-G](?:#|b)?)?"#
    private static let inLine = try! NSRegularExpression(pattern: #"(?<![\w#])("# + core + #")(?![\w#(])"#)
    private static let token = try! NSRegularExpression(pattern: "^" + core + "$")
    private static let note = try! NSRegularExpression(pattern: "[A-G](?:#|b)?")

    static func sharpName(_ n: String) -> String { flat[n] ?? n }
    static func pitchClass(_ n: String) -> Int? { sharp.firstIndex(of: sharpName(n)) }

    static func isChord(_ s: String) -> Bool { token.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    static func isChordLine(_ line: String) -> Bool {
        let tokens = line.split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return false }
        let hits = tokens.filter { isChord(String($0)) }.count
        return hits > 0 && Double(hits) / Double(tokens.count) >= 0.6
    }
    /// Acordes e onde aparecem numa linha.
    static func chords(in line: String) -> [(name: String, range: Range<String.Index>)] {
        inLine.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { m in
            Range(m.range(at: 1), in: line).map { (String(line[$0]), $0) }
        }
    }
    static func transpose(_ chord: String, _ semis: Int) -> String {
        guard semis != 0 else { return chord }
        var out = chord
        for m in note.matches(in: chord, range: NSRange(chord.startIndex..., in: chord)).reversed() {
            guard let r = Range(m.range, in: chord), let i = pitchClass(String(chord[r])), let o = Range(m.range, in: out) else { continue }
            out.replaceSubrange(o, with: sharp[((i + semis) % 12 + 12) % 12])
        }
        return out
    }
    static func lines(_ text: String) -> [String] { text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") }

    /// Mantém cada acorde na coluna original quando o nome muda de tamanho.
    static func transposeSheet(_ text: String, _ semis: Int) -> String {
        guard semis != 0 else { return text }
        return lines(text).map { line in
            guard isChordLine(line) else { return line }
            var out = "", last = line.startIndex
            for c in chords(in: line) {
                let gap = line[last..<c.range.lowerBound], column = line.distance(from: line.startIndex, to: c.range.lowerBound)
                if gap.allSatisfy({ $0 == " " }), !gap.isEmpty {
                    out += String(repeating: " ", count: max(out.isEmpty ? 0 : 1, column - out.count))
                } else { out += gap }
                out += transpose(c.name, semis)
                last = c.range.upperBound
            }
            return out + line[last...]
        }.joined(separator: "\n")
    }
    static func used(_ text: String) -> [String] {
        var out: [String] = []
        for l in lines(text) where isChordLine(l) { for c in chords(in: l) where !out.contains(c.name) { out.append(c.name) } }
        return out
    }
    static func simplify(_ name: String) -> String {
        var root = String(name.prefix(1)), rest = name.dropFirst()
        if let s = rest.first, s == "#" || s == "b" { root.append(s); rest = rest.dropFirst() }
        if rest.hasPrefix("m"), !rest.hasPrefix("maj") { root += "m" }
        if let slash = name.lastIndex(of: "/"), pitchClass(String(name[name.index(after: slash)...])) != nil { root += name[slash...] }
        return root
    }
    /// Tom provável: a linha "Tom: X" ou o primeiro acorde.
    static func key(of text: String) -> String {
        for l in lines(text).prefix(12) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.lowercased().hasPrefix("tom:") || t.lowercased().hasPrefix("key:") {
                let k = t.dropFirst(4).trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
                if isChord(k) { return k }
            }
        }
        return used(text).first ?? ""
    }
    static func score(_ text: String) -> Int {
        let l = lines(text)
        return l.filter(isChordLine).count * 100 + min(l.count, 200)
    }

    /// ChordPro ([Am] dentro da letra e diretivas {…}) vira cifra com acordes em cima da letra.
    static func importText(_ raw: String) -> String {
        let src = lines(raw)
        let inline = try! NSRegularExpression(pattern: #"\[("# + core + #")\]"#)
        func marks(_ l: String) -> [NSTextCheckingResult] { inline.matches(in: l, range: NSRange(l.startIndex..., in: l)) }
        let directive = src.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("{") && $0.contains("}") }
        guard directive || src.contains(where: { !marks($0).isEmpty }) else { return src.joined(separator: "\n") }
        var out: [String] = []
        for l in src {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") { continue }
            if t.hasPrefix("{"), t.hasSuffix("}") {
                let parts = t.dropFirst().dropLast().split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let v = parts.count > 1 ? parts[1] : ""
                switch parts.first?.lowercased() ?? "" {
                case "title", "t", "subtitle", "st", "artist": if !v.isEmpty { out.append(v) }
                case "key": out.append("Tom: " + v)
                case "comment", "c", "ci": if !v.isEmpty { out.append("[" + v + "]") }
                case "start_of_chorus", "soc": out.append("[" + (v.isEmpty ? "Refrão" : v) + "]")
                case "start_of_verse", "sov": if !v.isEmpty { out.append("[" + v + "]") }
                case "start_of_bridge", "sob": out.append("[" + (v.isEmpty ? "Ponte" : v) + "]")
                default: break
                }
                continue
            }
            let ms = marks(l)
            if ms.isEmpty { out.append(l); continue }
            var top = "", low = "", last = l.startIndex
            for m in ms {
                guard let r = Range(m.range, in: l), let n = Range(m.range(at: 1), in: l) else { continue }
                low += l[last..<r.lowerBound]
                if top.count > low.count - 1, !top.isEmpty { low += String(repeating: " ", count: top.count + 1 - low.count) }
                top += String(repeating: " ", count: max(0, low.count - top.count)) + l[n]
                last = r.upperBound
            }
            low += l[last...]
            out.append(top)
            if !low.trimmingCharacters(in: .whitespaces).isEmpty { out.append(low) }
        }
        return out.joined(separator: "\n")
    }
    static func tidy(_ text: String) -> String {
        var t = lines(text.replacingOccurrences(of: "\t", with: "    ")).map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }.joined(separator: "\n")
        while t.contains("\n\n\n") { t = t.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return t.trimmingCharacters(in: .newlines)
    }

    // MARK: Estrutura do acorde

    struct Structure { var root: Int; var bass: Int; var required: [Int]; var optional: [Int]; var all: Set<Int>; var power: Bool }

    static func parse(_ name: String) -> Structure? {
        let raw = name.trimmingCharacters(in: .whitespaces)
        var rootName = String(raw.prefix(1)), rest = String(raw.dropFirst())
        if let s = rest.first, s == "#" || s == "b" { rootName.append(s); rest.removeFirst() }
        guard let root = pitchClass(rootName) else { return nil }
        var bass = root
        if let slash = rest.lastIndex(of: "/"), let b = pitchClass(String(rest[rest.index(after: slash)...])) { bass = b; rest = String(rest[..<slash]) }
        var q = rest.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ").trimmingCharacters(in: .whitespaces)
        func take(_ p: String) -> Bool {
            guard let r = q.range(of: p, options: .regularExpression) else { return false }
            q.replaceSubrange(r, with: " "); return true
        }
        var third = 4, fifth = 7, seventh: Int?, ext = Set<Int>(), opt = Set<Int>()
        let power = take("^5$")
        if take("m7b5|ø") { third = 3; fifth = 6; seventh = 10 }
        if take("dim7|°7|º7") { third = 3; fifth = 6; seventh = 9 }
        if take("dim|°|º") { third = 3; fifth = 6 }
        if take(#"aug|\+(?!\d)"#) { fifth = 8 }
        if take(#"maj7|maj|7M|M7|7\+|Δ|M"#) { seventh = 11 }
        if take(#"^\s*(min|mi|m|-)(?!aj)"#) { third = 3 }
        while let r = q.range(of: "[#b+-](5|9|11|13)", options: .regularExpression) {
            let a = q[r], sign = a.first == "#" || a.first == "+" ? 1 : -1, deg = Int(a.dropFirst()) ?? 0
            switch deg { case 5: fifth = 7 + sign; case 9: ext.insert(14 + sign); case 11: ext.insert(17 + sign); default: ext.insert(21 + sign) }
            if deg != 5, seventh == nil { seventh = 10 }
            q.replaceSubrange(r, with: " ")
        }
        if take("sus2") { third = 2 } else if take(#"sus4?|^\s*4(?!\d)"#) { third = 5 }
        if take("add9|add2") { ext.insert(14) }
        if take("add11|add4") { ext.insert(17) }
        if take(#"6/9|69"#) { ext.formUnion([9, 14]) }
        if take("13") { seventh = seventh ?? 10; ext.insert(21); opt.insert(14) }
        if take("11") { seventh = seventh ?? 10; ext.insert(17); opt.insert(14) }
        if take("9") { if seventh == nil, !raw.contains("add") { seventh = 10 }; ext.insert(14) }
        if take("7") { seventh = seventh ?? 10 }
        if take("6") { ext.insert(9) }
        var iv = power ? [0, 7] : [0, third, fifth]
        if let seventh { iv.append(seventh) }
        iv += ext.sorted()
        var pcs: [Int] = []
        for x in iv { let p = (root + x) % 12; if !pcs.contains(p) { pcs.append(p) } }
        var optional = Set(opt.map { (root + $0) % 12 })
        if fifth == 7, iv.count >= 4 { optional.insert((root + 7) % 12) }
        if ext.contains(14), ext.contains(21) { optional.insert((root + 14) % 12) }
        return Structure(root: root, bass: bass, required: pcs.filter { !optional.contains($0) }, optional: Array(optional), all: Set(pcs + [bass]), power: power)
    }

    // MARK: Posições no braço

    static let guitar = [40, 45, 50, 55, 59, 64]
    static let ukulele = [67, 60, 64, 69]
    static let cavaquinho = [62, 67, 71, 74]

    private static let classics: [String: [Int]] = [
        "C": [-1, 3, 2, 0, 1, 0], "Cm": [-1, 3, 5, 5, 4, 3], "C7": [-1, 3, 2, 3, 1, 0], "C7M": [-1, 3, 2, 0, 0, 0], "Cmaj7": [-1, 3, 2, 0, 0, 0], "Cadd9": [-1, 3, 2, 0, 3, 0],
        "C#": [-1, 4, 6, 6, 6, 4], "C#m": [-1, 4, 6, 6, 5, 4], "C#m7": [-1, 4, 6, 4, 5, 4],
        "D": [-1, -1, 0, 2, 3, 2], "Dm": [-1, -1, 0, 2, 3, 1], "D7": [-1, -1, 0, 2, 1, 2], "Dm7": [-1, -1, 0, 2, 1, 1], "D7M": [-1, -1, 0, 2, 2, 2], "Dsus4": [-1, -1, 0, 2, 3, 3],
        "D#": [-1, 6, 8, 8, 8, 6], "D#m": [-1, 6, 8, 8, 7, 6],
        "E": [0, 2, 2, 1, 0, 0], "Em": [0, 2, 2, 0, 0, 0], "E7": [0, 2, 0, 1, 0, 0], "Em7": [0, 2, 2, 0, 3, 0], "E7M": [0, 2, 1, 1, 0, 0],
        "F": [1, 3, 3, 2, 1, 1], "Fm": [1, 3, 3, 1, 1, 1], "F7": [1, 3, 1, 2, 1, 1], "F7M": [-1, -1, 3, 2, 1, 0], "Fmaj7": [-1, -1, 3, 2, 1, 0],
        "F#": [2, 4, 4, 3, 2, 2], "F#m": [2, 4, 4, 2, 2, 2], "F#m7": [2, 4, 2, 2, 2, 2], "F#7": [2, 4, 2, 3, 2, 2],
        "G": [3, 2, 0, 0, 0, 3], "Gm": [3, 5, 5, 3, 3, 3], "G7": [3, 2, 0, 0, 0, 1], "G7M": [3, 2, 0, 0, 0, 2],
        "G#": [4, 6, 6, 5, 4, 4], "G#m": [4, 6, 6, 4, 4, 4], "G#m7": [4, 6, 4, 4, 4, 4],
        "A": [-1, 0, 2, 2, 2, 0], "Am": [-1, 0, 2, 2, 1, 0], "A7": [-1, 0, 2, 0, 2, 0], "Am7": [-1, 0, 2, 0, 1, 0], "A7M": [-1, 0, 2, 1, 2, 0], "Asus4": [-1, 0, 2, 2, 3, 0],
        "A#": [-1, 1, 3, 3, 3, 1], "A#m": [-1, 1, 3, 3, 2, 1],
        "B": [-1, 2, 4, 4, 4, 2], "Bm": [-1, 2, 4, 4, 3, 2], "B7": [-1, 2, 1, 2, 0, 2], "Bm7": [-1, 2, 4, 2, 3, 2],
    ]

    private static var cache: [String: [[Int]]] = [:]
    private static let cacheLock = NSLock()

    /// Até 12 posições: a clássica primeiro, depois as calculadas, da melhor para a pior.
    static func voicings(_ name: String, strings: [Int] = guitar, max limit: Int = 12) -> [[Int]] {
        let key = name + strings.map(String.init).joined(separator: ",")
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let c = cache[key] { return c }
        var list: [[Int]] = []
        if strings == guitar {
            var root = String(name.prefix(1)), rest = name.dropFirst()
            if let s = rest.first, s == "#" || s == "b" { root.append(s); rest = rest.dropFirst() }
            if let c = classics[sharpName(root) + rest] { list.append(c) }
        }
        for v in computed(name, strings) where list.count < limit && !list.contains(v) { list.append(v) }
        cache[key] = list
        return list
    }

    private static func computed(_ name: String, _ strings: [Int]) -> [[Int]] {
        guard let ch = parse(name) else { return [] }
        let need = strings.count < 6 ? 0 : 1 // instrumentos de 4 cordas aceitam inversões
        var out: [(frets: [Int], score: Double)] = [], seen = Set<[Int]>()
        func evaluate(_ fr: [Int]) {
            let notes = zip(strings, fr).compactMap { $1 < 0 ? nil : $0 + $1 }
            guard notes.count >= (ch.power ? 2 : 3), let first = fr.firstIndex(where: { $0 >= 0 }) else { return }
            let inner = fr[first...].filter { $0 < 0 }.count
            guard inner <= need else { return }
            if need == 1, notes[0] % 12 != ch.bass { return }
            let got = Set(notes.map { $0 % 12 })
            guard ch.required.allSatisfy(got.contains) else { return }
            let fretted = fr.filter { $0 > 0 }, lo = fretted.min() ?? 0, hi = fretted.max() ?? 0
            guard hi - lo <= 3 else { return }
            let atMin = fretted.filter { $0 == lo }.count
            let from = fr.firstIndex(of: lo) ?? 0
            let barre = lo > 0 && atMin >= 2 && fr[from...].allSatisfy { $0 < 0 || $0 >= lo }
            let fingers = barre ? fretted.count - atMin + 1 : fretted.count
            guard fingers <= 4, seen.insert(fr).inserted else { return }
            let missing = ch.optional.filter { !got.contains($0) }.count, opens = fr.filter { $0 == 0 }.count
            var s = Double(notes.count) * 2.2 - Double(inner) * 4 - Double(missing) * 1.2
            s -= Double(lo) * 0.8 + Double(fingers) * 0.6 + (barre ? 0.8 : 0) + Double(hi - lo)
            s += hi <= 3 ? Double(opens) * 0.5 : -Double(opens) * 1.2
            if first > 2 { s -= 2 }
            out.append((fr, s))
        }
        for pos in 0...12 {
            let options: [[Int]] = strings.map { open in
                var o = [-1]
                if ch.all.contains(open % 12) { o.append(0) }
                for f in max(1, pos)...(pos + 3) where ch.all.contains((open + f) % 12) { o.append(f) }
                return o
            }
            var cur = [Int](repeating: -1, count: strings.count)
            func rec(_ s: Int) {
                if s == strings.count { evaluate(cur); return }
                for f in options[s] { cur[s] = f; rec(s + 1) }
            }
            rec(0)
        }
        out.sort { $0.score != $1.score ? $0.score > $1.score : $0.frets.lexicographicallyPrecedes($1.frets) }
        func at(_ f: [Int]) -> Int { f.filter { $0 > 0 }.min() ?? 0 }
        // Primeiro espalha pelo braço (no máximo duas por região), depois completa com as restantes.
        var res: [[Int]] = [], rest: [[Int]] = []
        for v in out {
            if res.count < 12, res.filter({ abs(at($0) - at(v.frets)) <= 1 }).count < 2 { res.append(v.frets) } else { rest.append(v.frets) }
        }
        return Array((res + rest).prefix(12))
    }

    /// Casa da pestana, ou 0: três cordas na mesma casa, ou duas a partir da mais grave tocada.
    static func barre(_ frets: [Int]) -> Int {
        guard let lo = frets.filter({ $0 > 0 }).min(), let i0 = frets.firstIndex(of: lo) else { return 0 }
        let at = frets.filter { $0 == lo }.count, first = frets.firstIndex { $0 >= 0 }
        return (at >= 3 || (at >= 2 && i0 == first)) && frets[i0...].allSatisfy({ $0 < 0 || $0 >= lo }) ? lo : 0
    }
}
