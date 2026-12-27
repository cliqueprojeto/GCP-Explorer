import Foundation

struct LyricLine: Equatable, Identifiable { var time: Double; var text: String; var id: Int = 0 }

enum LyricText {
    private static let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let word = try! NSRegularExpression(pattern: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#)

    static func isSynced(_ s: String) -> Bool { stamp.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    static func parse(_ text: String) -> [LyricLine] {
        var out: [LyricLine] = [], offset = 0.0
        for raw in ChordTheory.lines(text) {
            if let r = raw.range(of: #"^\[offset:\s*([+-]?\d+)\s*\]"#, options: .regularExpression) {
                offset = (Double(raw[r].filter { "+-0123456789".contains($0) }.replacingOccurrences(of: "+", with: "")) ?? 0) / 1000
                continue
            }
            let all = NSRange(raw.startIndex..., in: raw)
            let ms = stamp.matches(in: raw, range: all)
            guard !ms.isEmpty else { continue }
            var words = stamp.stringByReplacingMatches(in: raw, range: all, withTemplate: "")
            words = word.stringByReplacingMatches(in: words, range: NSRange(words.startIndex..., in: words), withTemplate: "").trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { continue }
            for m in ms {
                func n(_ i: Int) -> String { Range(m.range(at: i), in: raw).map { String(raw[$0]) } ?? "" }
                let ms3 = n(3).isEmpty ? "0" : n(3)
                let mins: Double = Double(n(1)) ?? 0, secs: Double = Double(n(2)) ?? 0, frac: Double = Double("0." + ms3) ?? 0
                let t: Double = mins * 60 + secs + frac
                out.append(LyricLine(time: max(0, t - offset), text: words))
            }
        }
        out = out.enumerated().sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }.map(\.element)
        for i in out.indices { out[i].id = i }
        return out
    }
    static func tag(_ t: Double) -> String {
        let c = Int((max(0, t) * 100).rounded())
        return String(format: "[%02d:%02d.%02d]", c / 6000, c / 100 % 60, c % 100)
    }
    static func lrc(_ lines: [LyricLine], title: String = "", artist: String = "", shift: Double = 0) -> String {
        var out: [String] = []
        if !title.isEmpty { out.append("[ti:\(title)]") }
        if !artist.isEmpty { out.append("[ar:\(artist)]") }
        return (out + lines.map { tag($0.time + shift) + $0.text }).joined(separator: "\n") + "\n"
    }
    /// Verso em curso em `t` (−1 antes do primeiro).
    static func index(_ lines: [LyricLine], at t: Double) -> Int {
        var lo = 0, hi = lines.count
        while lo < hi { let m = (lo + hi) / 2; if lines[m].time <= t + 0.15 { lo = m + 1 } else { hi = m } }
        return lo - 1
    }
}
