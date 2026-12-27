import Accelerate
import Foundation

struct DetectedChord: Equatable { var start: Double; var end: Double; var name: String }

/// Cromagrama + modelos de acordes + Viterbi (chord-engine.js).
enum ChordDetector {
    private struct Template { let name: String, root: Int, v: [Float], w: Float, triad: Bool }
    private static let templates: [Template] = {
        let kinds: [(String, [Int], Float)] = [("", [0, 4, 7], 1), ("m", [0, 3, 7], 1), ("7", [0, 4, 7, 10], 0.92), ("m7", [0, 3, 7, 10], 0.92), ("7M", [0, 4, 7, 11], 0.9), ("sus4", [0, 5, 7], 0.85), ("dim", [0, 3, 6], 0.8)]
        var list: [Template] = []
        for r in 0..<12 {
            for (suffix, iv, w) in kinds {
                var v = [Float](repeating: 0, count: 12)
                for i in iv { v[(r + i) % 12] = i == 0 ? 1.2 : 1 }
                list.append(Template(name: ChordTheory.sharp[r] + suffix, root: r, v: unit(v), w: w, triad: suffix.isEmpty || suffix == "m"))
            }
        }
        return list
    }()
    private static func unit(_ v: [Float]) -> [Float] {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }
    private static func dot(_ a: [Float], _ b: [Float]) -> Float { vDSP.dot(a, b) }

    static func detect(_ pcm: [Float], rate: Double, hop: Double = 0.25, progress: (Double) -> Void = { _ in }) throws -> (chords: [DetectedChord], key: String) {
        let N = rate >= 16000 ? 8192 : 4096, step = Int((hop * rate).rounded())
        guard pcm.count >= N else { return ([], "") }
        let fft = MusicFFT(N), re = MusicFloats(N / 2 + 1), im = MusicFloats(N / 2 + 1), buf = MusicFloats(N)
        let win = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: N, isHalfWindow: false)
        var pc = [Int](repeating: -1, count: N / 2), weight = [Float](repeating: 0, count: N / 2)
        for k in 1..<(N / 2) {
            let f = Double(k) * rate / Double(N)
            if f < 60 || f > 2000 { continue }
            let midi = 69 + 12 * log2(f / 440), near = midi.rounded()
            if abs(midi - near) > 0.35 { continue }
            pc[k] = ((Int(near) % 12) + 12) % 12
            weight[k] = f < 250 ? 1.3 : 1
        }
        var chroma: [[Float]] = [], energy: [Float] = [], s = 0
        while s + N <= pcm.count {
            if chroma.count % 64 == 0 { try Task.checkCancellation(); progress(Double(s) / Double(pcm.count)) }
            var e: Float = 0
            pcm.withUnsafeBufferPointer { p in win.withUnsafeBufferPointer { w in vDSP_vmul(p.baseAddress! + s, 1, w.baseAddress!, 1, buf.p, 1, vDSP_Length(N)) } }
            vDSP_svesq(buf.p, 1, &e, vDSP_Length(N))
            var c = [Float](repeating: 0, count: 12)
            if e > 1e-6 {
                fft.forward(buf.p, re: re.p, im: im.p)
                for k in 1..<(N / 2) where pc[k] >= 0 { c[pc[k]] += (re.p[k] * re.p[k] + im.p[k] * im.p[k]).squareRoot().squareRoot() * weight[k] }
            }
            chroma.append(unit(c)); energy.append(e)
            s += step
        }
        let W = max(1, Int((0.5 / hop).rounded())), F = chroma.count
        let sm: [[Float]] = (0..<F).map { i in
            var c = [Float](repeating: 0, count: 12)
            for j in max(0, i - W)...min(F - 1, i + W) { for k in 0..<12 { c[k] += chroma[j][k] } }
            return unit(c)
        }
        // Tom provável (perfis de Krumhansl), com desempate maior/relativa pela abertura e pelo fim.
        let major: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88], minor: [Float] = [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        var total = [Float](repeating: 0, count: 12)
        for c in sm { for k in 0..<12 { total[k] += c[k] } }
        var root = 0, isMinor = false, best = -Float.infinity
        for r in 0..<12 {
            for (profile, m) in [(major, false), (minor, true)] {
                var v: Float = 0
                for k in 0..<12 { v += total[(r + k) % 12] * profile[k] }
                if v > best { best = v; root = r; isMinor = m }
            }
        }
        let relative = isMinor ? (root + 3) % 12 : (root + 9) % 12
        let relName = ChordTheory.sharp[relative] + (isMinor ? "" : "m"), own = ChordTheory.sharp[root] + (isMinor ? "m" : "")
        func triad(_ i: Int) -> String { templates.filter(\.triad).max { dot(sm[i], $0.v) < dot(sm[i], $1.v) }?.name ?? "" }
        let opening = triad(min(F - 1, 4)), closing = triad(max(0, F - 5))
        if opening == relName || closing == relName, opening != own { root = relative; isMinor.toggle() }
        let scale = (isMinor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]).map { (root + $0) % 12 }

        // Viterbi: trocar de acorde custa; ficar é barato.
        let S = templates.count
        var prev = [Float](repeating: 0, count: S), back: [[Int]] = []
        for i in 0..<F {
            let top = prev.indices.max { prev[$0] < prev[$1] } ?? 0, jump = prev[top] - 0.18
            var cur = [Float](repeating: 0, count: S), from = [Int](repeating: 0, count: S)
            for j in 0..<S {
                let t = templates[j], obs = dot(sm[i], t.v) * t.w + (scale.contains(t.root) ? 0.04 : 0)
                if prev[j] >= jump { cur[j] = prev[j] + obs; from[j] = j } else { cur[j] = jump + obs; from[j] = top }
            }
            back.append(from); prev = cur
        }
        var state = prev.indices.max { prev[$0] < prev[$1] } ?? 0, path = [Int](repeating: 0, count: F)
        for i in stride(from: F - 1, through: 0, by: -1) { path[i] = state; state = back[i][state] }
        var runs: [DetectedChord] = []
        for i in 0..<F {
            let name = energy[i] < 1e-4 ? "N" : templates[path[i]].name, t = Double(i) * hop
            if runs.last?.name == name { runs[runs.count - 1].end = t + hop } else { runs.append(DetectedChord(start: t, end: t + hop, name: name)) }
        }
        var merged: [DetectedChord] = []
        for c in runs {
            if let l = merged.last, c.end - c.start < 0.6 || c.name == l.name { merged[merged.count - 1].end = c.end } else { merged.append(c) }
        }
        progress(1)
        return (merged.filter { $0.name != "N" }, ChordTheory.sharp[root] + (isMinor ? "m" : ""))
    }

    private static func dedupe(_ l: [String]) -> [String] { l.enumerated().filter { $0.offset == 0 || l[$0.offset - 1] != $0.element }.map(\.element) }

    /// Acordes sobre as palavras da letra sincronizada; sem letra, a progressão em linhas de quatro.
    static func sheet(_ chords: [DetectedChord], lines: [LyricLine], title: String, key: String) -> String {
        let head = [title, key.isEmpty ? "" : "Tom: " + key].filter { !$0.isEmpty }.joined(separator: "\n")
        var body: [String] = []
        func within(_ a: Double, _ b: Double) -> [DetectedChord] { chords.filter { $0.start < b && $0.end > a } }
        if lines.isEmpty {
            for i in stride(from: 0, to: chords.count, by: 4) {
                body.append(chords[i..<min(chords.count, i + 4)].map { $0.name.padding(toLength: max(6, $0.name.count + 1), withPad: " ", startingAt: 0) }.joined().trimmingCharacters(in: .whitespaces))
            }
        } else {
            if lines[0].time > 1.5 {
                let intro = dedupe(within(0, lines[0].time - 0.3).map(\.name))
                if !intro.isEmpty { body += ["[Intro] " + intro.joined(separator: "  "), ""] }
            }
            for (i, l) in lines.enumerated() {
                let end = i + 1 < lines.count ? lines[i + 1].time : l.time + 6, text = Array(l.text)
                if l.text.trimmingCharacters(in: .whitespaces).isEmpty { body.append(""); continue }
                let sung = min(end, l.time + max(2.5, Double(text.count) * 0.11 + 1.2))
                let words = text.indices.filter { !text[$0].isWhitespace && ($0 == 0 || text[$0 - 1].isWhitespace) }
                var line = "", last = -2
                for c in within(l.time - 0.25, sung) {
                    let rel = max(0, min(1, (max(c.start, l.time) - l.time) / max(0.5, sung - l.time)))
                    var pos = Int((rel * Double(max(0, text.count - 1))).rounded())
                    if let w = words.min(by: { abs($0 - pos) < abs($1 - pos) }) { pos = w }
                    if pos <= last { pos = last + 1 }
                    if line.count > pos { pos = line.count + 1 }
                    line = line.padding(toLength: pos, withPad: " ", startingAt: 0) + c.name
                    last = pos + c.name.count
                }
                if !line.isEmpty { body.append(line) }
                body.append(l.text)
                let gap = within(sung, end).map(\.name)
                if end - sung > 4, gap.count > 1 { body += ["", dedupe(gap).joined(separator: "  "), ""] }
            }
        }
        return ChordTheory.tidy((head.isEmpty ? "" : head + "\n\n") + body.joined(separator: "\n"))
    }
}
