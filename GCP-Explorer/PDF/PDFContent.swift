import CoreText
import Foundation
import UIKit

/// Fonte de um PDF: como ler, medir e escrever cada caractere.
final class PDFFontInfo {
    typealias Obj = PDFRaw.Obj
    let name: String, weight: Int?, wide: Bool, bold: Bool, italic: Bool, serif: Bool, mono: Bool, subset: Bool
    private(set) var text: [Int: String] = [:]
    private var widths: [Int: Double] = [:], missing = 0.0, unit = 0.001
    /// Códigos vistos na página: certamente têm desenho na fonte embutida.
    var seen: Set<Int> = []
    private var back: [String: Int] = [:]

    /// Nome para mostrar a quem edita.
    var title: String {
        let low = name.lowercased(); if low.hasPrefix(".sf") || low.hasPrefix("sfui") || low.hasPrefix("sfpro") || name.isEmpty { return L("Sistema") }
        return name.replacingOccurrences(of: "_.*$", with: "", options: .regularExpression).replacingOccurrences(of: "(PSMT|PS|MT)(?=$|-)", with: "", options: .regularExpression).replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).replacingOccurrences(of: "[-,]", with: " ", options: .regularExpression)
    }

    init(_ d: [String: Obj], _ raw: PDFRaw) {
        let full = (raw.resolve(d["BaseFont"])?.name ?? "").replacingOccurrences(of: "#20", with: " "), cut = full.range(of: "^[A-Z]{6}\\+", options: .regularExpression)
        subset = cut != nil; name = cut.map { String(full[$0.upperBound...]) } ?? full
        let kind = raw.resolve(d["Subtype"])?.name ?? ""; wide = kind == "Type0"
        // Fontes variáveis guardam o peso no nome, em hexadecimal 16.16 (wght24E0000 = 590).
        let title = name, axis = title.range(of: "wght[0-9A-Fa-f]{5,}", options: .regularExpression).flatMap { Int(title[$0].dropFirst(4), radix: 16) }.map { $0 >> 16 }; weight = axis
        let kid = wide ? raw.resolve(raw.resolve(d["DescendantFonts"])?.array?.first)?.dict : nil
        let desc = raw.resolve((kid ?? d)["FontDescriptor"])?.dict ?? [:], flags = raw.resolve(desc["Flags"])?.int ?? 0, low = name.lowercased()
        bold = ["bold", "black", "heavy", "semibold"].contains { low.contains($0) } || flags & (1 << 18) != 0 || (raw.resolve(desc["StemV"])?.double ?? 0) > 140 || (axis ?? 0) >= 560
        italic = low.contains("italic") || low.contains("oblique") || flags & 64 != 0 || abs(raw.resolve(desc["ItalicAngle"])?.double ?? 0) > 2
        mono = flags & 1 != 0 || low.contains("courier") || low.contains("mono") || low.contains("consol")
        serif = flags & 2 != 0 || ["times", "georgia", "garamond", "cambria", "palatino", "book", "roman", "minion", "cmr"].contains { low.contains($0) }
        if wide {
            missing = raw.resolve(kid?["DW"])?.double ?? 1000
            var w = raw.resolve(kid?["W"])?.array ?? [], i = 0; w = w.map { raw.resolve($0) ?? .null }
            while i + 1 < w.count, let a = w[i].int {
                if let l = w[i + 1].array { for (k, v) in l.enumerated() { if let v = raw.resolve(v)?.double { widths[a + k] = v } }; i += 2 }
                else if i + 2 < w.count, let b = w[i + 1].int, let v = w[i + 2].double { if b >= a, b - a < 70000 { for k in a...b { widths[k] = v } }; i += 3 } else { break }
            }
        } else {
            missing = raw.resolve(desc["MissingWidth"])?.double ?? 0
            let first = raw.resolve(d["FirstChar"])?.int ?? 0; for (k, v) in (raw.resolve(d["Widths"])?.array ?? []).enumerated() { if let v = raw.resolve(v)?.double { widths[first + k] = v } }
            if kind == "Type3", let m = raw.resolve(d["FontMatrix"])?.array?.first.flatMap({ raw.resolve($0)?.double }) { unit = abs(m) }
            encoding(raw.resolve(d["Encoding"]), raw, symbolic: flags & 4 != 0 && kind == "TrueType")
        }
        if case .ref(let n, _)? = d["ToUnicode"], let b = raw.content(n) { unicode(b) }
        if !wide, widths.isEmpty {
            let f = CTFontCreateWithName((Self.standard(name) ?? "Helvetica") as CFString, 1000, nil)
            for (c, t) in text { var u = Array(t.utf16), g = [CGGlyph](repeating: 0, count: u.count); if CTFontGetGlyphsForCharacters(f, &u, &g, u.count) { widths[c] = CTFontGetAdvancesForGlyphs(f, .horizontal, g, nil, g.count) } }
        }
        for (c, t) in text.sorted(by: { $0.key > $1.key }) where !t.isEmpty { back[t] = c }
    }
    private static func standard(_ n: String) -> String? {
        let l = n.lowercased(), b = l.contains("bold"), i = l.contains("italic") || l.contains("oblique")
        if l.contains("courier") { return b ? i ? "Courier-BoldOblique" : "Courier-Bold" : i ? "Courier-Oblique" : "Courier" }
        if l.contains("times") { return b ? i ? "TimesNewRomanPS-BoldItalicMT" : "TimesNewRomanPS-BoldMT" : i ? "TimesNewRomanPS-ItalicMT" : "TimesNewRomanPSMT" }
        return b ? i ? "Helvetica-BoldOblique" : "Helvetica-Bold" : i ? "Helvetica-Oblique" : "Helvetica"
    }
    func width(_ c: Int) -> Double { (widths[c] ?? missing) * unit }
    func codes(_ b: [UInt8]) -> [Int] { wide ? stride(from: 0, to: b.count - 1, by: 2).map { Int(b[$0]) << 8 | Int(b[$0 + 1]) } : b.map(Int.init) }
    func bytes(_ c: Int) -> [UInt8] { wide ? [UInt8(c >> 8 & 255), UInt8(c & 255)] : [UInt8(c & 255)] }
    /// Código que desenha este caractere na fonte original, se ela o tiver.
    func code(_ ch: Character) -> Int? {
        let s = String(ch).precomposedStringWithCanonicalMapping
        guard let c = back[s] ?? (s == "\u{a0}" ? back[" "] : s == " " ? back["\u{a0}"] : nil) else { return nil }
        // Fonte reduzida: só vale o que comprovadamente está nela.
        if subset, !seen.contains(c), wide || (widths[c] ?? 0) <= 0 || !listed.contains(c) { return seen.first { text[$0] == s } }
        return c
    }
    private var listed: Set<Int> = []

    private func encoding(_ e: Obj?, _ raw: PDFRaw, symbolic: Bool) {
        let base = e?.name ?? raw.resolve(e?.dict?["BaseEncoding"])?.name
        for c in 32...255 {
            let enc: String.Encoding? = base == "MacRomanEncoding" ? .macOSRoman : base == "WinAnsiEncoding" || symbolic ? .windowsCP1252 : nil
            if let enc { text[c] = String(data: Data([UInt8(c)]), encoding: enc) } else { text[c] = Self.plain[c] ?? (c < 127 ? String(UnicodeScalar(UInt8(c))) : nil) }
        }
        var at = 0; for o in raw.resolve(e?.dict?["Differences"])?.array ?? [] { if let n = o.int { at = n } else if let n = o.name { text[at] = Self.glyph(n) ?? ""; at += 1 } }
    }
    private func unicode(_ b: [UInt8]) {
        var x = PDFOps(b)
        func str(_ o: Obj) -> String? { guard let b = o.bytes else { return nil }; if b.count == 1 { return String(UnicodeScalar(b[0])) }; return String(decoding: stride(from: 0, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }, as: UTF16.self) }
        func num(_ o: Obj) -> Int? { o.bytes.map { $0.reduce(0) { $0 << 8 | Int($1) } } }
        while let o = x.next() {
            switch o.op {
            case "endbfchar": for i in stride(from: 0, to: o.args.count - 1, by: 2) { if let c = num(o.args[i]), let s = str(o.args[i + 1]) { text[c] = s; listed.insert(c) } }
            case "endbfrange":
                for i in stride(from: 0, to: o.args.count - 2, by: 3) {
                    guard let a = num(o.args[i]), let z = num(o.args[i + 1]), z >= a, z - a < 65536 else { continue }
                    if let l = o.args[i + 2].array { for (k, v) in l.enumerated() where a + k <= z { if let s = str(v) { text[a + k] = s; listed.insert(a + k) } } }
                    else if let s = str(o.args[i + 2]), let last = s.unicodeScalars.last { let head = String(s.unicodeScalars.dropLast()); for c in a...z { if let u = UnicodeScalar(last.value + UInt32(c - a)) { text[c] = head + String(u); listed.insert(c) } } }
                }
            default: break
            }
        }
        for (c, s) in text where s == "\u{0}" { text[c] = "" }
    }
    /// Codificação padrão do PDF acima do ASCII.
    private static let plain: [Int: String] = [39: "’", 96: "‘", 161: "¡", 162: "¢", 163: "£", 164: "⁄", 165: "¥", 166: "ƒ", 167: "§", 168: "¤", 169: "'", 170: "“", 171: "«", 172: "‹", 173: "›", 174: "fi", 175: "fl", 177: "–", 178: "†", 179: "‡", 180: "·", 182: "¶", 183: "•", 184: "‚", 185: "„", 186: "”", 187: "»", 188: "…", 189: "‰", 191: "¿", 208: "—", 225: "Æ", 227: "ª", 232: "Ł", 233: "Ø", 234: "Œ", 235: "º", 241: "æ", 245: "ı", 248: "ł", 249: "ø", 250: "œ", 251: "ß"]
    private static let named: [String: String] = ["space": " ", "exclam": "!", "quotedbl": "\"", "numbersign": "#", "dollar": "$", "percent": "%", "ampersand": "&", "quotesingle": "'", "quoteright": "’", "quoteleft": "‘", "parenleft": "(", "parenright": ")", "asterisk": "*", "plus": "+", "comma": ",", "hyphen": "-", "sfthyphen": "-", "minus": "−", "period": ".", "slash": "/", "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "colon": ":", "semicolon": ";", "less": "<", "equal": "=", "greater": ">", "question": "?", "at": "@", "bracketleft": "[", "backslash": "\\", "bracketright": "]", "asciicircum": "^", "underscore": "_", "grave": "`", "braceleft": "{", "bar": "|", "braceright": "}", "asciitilde": "~", "exclamdown": "¡", "cent": "¢", "sterling": "£", "fraction": "⁄", "yen": "¥", "florin": "ƒ", "section": "§", "currency": "¤", "quotedblleft": "“", "quotedblright": "”", "guillemotleft": "«", "guillemotright": "»", "guilsinglleft": "‹", "guilsinglright": "›", "fi": "fi", "fl": "fl", "ff": "ff", "ffi": "ffi", "ffl": "ffl", "f_i": "fi", "f_l": "fl", "f_f": "ff", "endash": "–", "emdash": "—", "dagger": "†", "daggerdbl": "‡", "periodcentered": "·", "middot": "·", "paragraph": "¶", "bullet": "•", "quotesinglbase": "‚", "quotedblbase": "„", "ellipsis": "…", "perthousand": "‰", "questiondown": "¿", "acute": "´", "circumflex": "ˆ", "tilde": "˜", "macron": "¯", "breve": "˘", "dotaccent": "˙", "dieresis": "¨", "ring": "˚", "cedilla": "¸", "caron": "ˇ", "AE": "Æ", "ae": "æ", "ordfeminine": "ª", "ordmasculine": "º", "Oslash": "Ø", "oslash": "ø", "OE": "Œ", "oe": "œ", "germandbls": "ß", "dotlessi": "ı", "Lslash": "Ł", "lslash": "ł", "copyright": "©", "registered": "®", "trademark": "™", "degree": "°", "plusminus": "±", "multiply": "×", "divide": "÷", "logicalnot": "¬", "mu": "µ", "onehalf": "½", "onequarter": "¼", "threequarters": "¾", "onesuperior": "¹", "twosuperior": "²", "threesuperior": "³", "brokenbar": "¦", "Euro": "€", "eth": "ð", "Eth": "Ð", "thorn": "þ", "Thorn": "Þ", "nbspace": " ", "nonbreakingspace": " "]
    static func glyph(_ n: String) -> String? {
        if let s = named[n] { return s }
        let base = n.split(separator: ".").first.map(String.init) ?? n
        if base != n, let s = glyph(base) { return s }
        if n.count == 1 { return n }
        for (k, u) in [("grave", "\u{300}"), ("acute", "\u{301}"), ("circumflex", "\u{302}"), ("tilde", "\u{303}"), ("dieresis", "\u{308}"), ("ring", "\u{30a}"), ("cedilla", "\u{327}"), ("caron", "\u{30c}"), ("macron", "\u{304}"), ("breve", "\u{306}"), ("ogonek", "\u{328}")] where n.count == k.count + 1 && n.hasSuffix(k) { return (String(n.prefix(1)) + u).precomposedStringWithCanonicalMapping }
        if n.hasPrefix("uni"), n.count >= 7, let v = UInt32(n.dropFirst(3).prefix(4), radix: 16), let u = UnicodeScalar(v) { return String(u) }
        if n.hasPrefix("u"), let v = UInt32(n.dropFirst(), radix: 16), let u = UnicodeScalar(v) { return String(u) }
        return nil
    }
}

/// Comandos de um conteúdo de página, um a um, com o trecho que ocupam.
struct PDFOps {
    private var x: PDFRaw.Lex
    init(_ b: [UInt8]) { x = PDFRaw.Lex(b, 0) }
    mutating func next() -> (op: String, args: [PDFRaw.Obj], range: Range<Int>)? {
        var args: [PDFRaw.Obj] = [], from: Int?
        while true {
            x.space(); guard x.i < x.b.count else { return nil }
            let s = x.i, c = x.b[s]; if from == nil { from = s }
            let word = (65...90).contains(c) || (97...122).contains(c) || c == 39 || c == 34
            if !word { args.append(x.object(refs: false)); if x.i == s { x.i += 1; args.removeLast() }; if args.count > 60000 { args.removeFirst(30000) }; continue }
            if c == 39 || c == 34 { x.i += 1 } else { while x.i < x.b.count, !PDFRaw.Lex.blank(x.b[x.i]), !PDFRaw.Lex.mark(x.b[x.i]) { x.i += 1 } }
            let w = x.latin(s..<x.i)
            if ["true", "false", "null"].contains(w) { args.append(w == "null" ? .null : .bool(w == "true")); continue }
            if w == "BI" { // Imagem dentro do conteúdo: pula os bytes até o fim dela.
                while x.i + 2 < x.b.count, !(x.b[x.i] == 73 && x.b[x.i + 1] == 68 && PDFRaw.Lex.blank(x.b[x.i + 2]) && PDFRaw.Lex.blank(x.b[x.i - 1])) { x.i += 1 }
                x.i += 3; while x.i + 2 <= x.b.count, !(x.b[x.i] == 69 && x.b[x.i + 1] == 73 && PDFRaw.Lex.blank(x.b[x.i - 1]) && (x.i + 2 == x.b.count || PDFRaw.Lex.blank(x.b[x.i + 2]))) { x.i += 1 }
                x.i = min(x.b.count, x.i + 2)
            }
            return (w, args, from!..<x.i)
        }
    }
}

/// Textos e imagens de uma página, com o caminho de volta até o conteúdo original.
/// As medidas usam a página como ela aparece: pontos, origem embaixo à esquerda, já girada.
final class PDFPageContent: @unchecked Sendable {
    typealias Obj = PDFRaw.Obj
    /// Conteúdo da página ou de um formulário desenhado nela.
    struct Layer { var data: [UInt8], resources: [String: Obj], base: CGAffineTransform, form: Int?, parent: Int?, name: String, open = 0, short = 0 }
    struct Style: Hashable { var font: Int, res: String, size: Double, stretch: Double, skew: Double, fill: String, rgb: UInt32, track: Double }
    enum Piece { case code([UInt8], Double), shift(Double) }
    struct Show { let layer: Int, range: Range<Int>, before: String, pieces: [Piece] }
    struct Glyph { let show: Int, piece: Int, text: String, x: Double, y: Double, w: Double, style: Int, layer: Int }
    struct Line { var glyphs: [Glyph], x0: Double, x1: Double, y: Double, size: Double, layer: Int, order: Int }
    enum Align: String, CaseIterable, Identifiable { case left, center, right, justify; var id: Self { self } }
    struct Block: Identifiable { let id: Int; var lines: [Line], rect: CGRect, align: Align, leading: Double, indent: Double, layer: Int, runs: [(String, Int)] }
    struct Picture: Identifiable { let id: Int; let layer: Int, range: Range<Int>, name: String, ctm: CGAffineTransform, rect: CGRect }

    let raw: PDFRaw, index: Int, page: [String: Obj], pageID: Int, size: CGSize
    private(set) var layers: [Layer] = [], shows: [Show] = [], glyphs: [Glyph] = [], styles: [Style] = [], fonts: [PDFFontInfo] = [], blocks: [Block] = [], pictures: [Picture] = []
    private var styleIDs: [Style: Int] = [:], fontIDs: [String: Int] = [:]

    init(_ raw: PDFRaw, _ index: Int, box: CGRect, rotation: Int) throws {
        self.raw = raw; self.index = index
        guard let p = raw.pageParts(index) else { throw PDFRaw.Failure.broken }
        page = p.dict; pageID = p.id
        let turn = ((rotation % 360) + 360) % 360; size = turn % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let m = switch turn { case 90: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -box.minY, ty: box.maxX); case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.maxX, ty: box.maxY); case 270: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.maxY, ty: -box.minX); default: CGAffineTransform(translationX: -box.minX, y: -box.minY) }
        var data: [UInt8] = []
        let c = p.dict["Contents"], list: [Obj] = { if let a = raw.resolve(c)?.array { return a }; return c.map { [$0] } ?? [] }()
        for o in list { guard case .ref(let n, _) = o else { continue }; guard let b = raw.content(n) else { throw PDFRaw.Failure.broken }; data += b; data.append(10) }
        layers = [Layer(data: data, resources: p.resources, base: m, form: nil, parent: nil, name: "")]
        read(0, 0)
        gather()
    }

    // MARK: Leitura

    private struct State { var ctm: CGAffineTransform, font: Int? = nil, res = "", size = 0.0, tc = 0.0, tw = 0.0, th = 1.0, tl = 0.0, rise = 0.0, mode = 0, space = "", fill = "0 g", rgb: UInt32 = 0, gs = "" }
    private func read(_ li: Int, _ depth: Int) {
        let l = layers[li]; var x = PDFOps(l.data), s = State(ctm: .identity), stack: [State] = [], tm = CGAffineTransform.identity, line = CGAffineTransform.identity, short = 0
        let res = l.resources, fontMap = raw.resolve(res["Font"])?.dict ?? [:], xo = raw.resolve(res["XObject"])?.dict ?? [:], spaces = raw.resolve(res["ColorSpace"])?.dict ?? [:]
        func mat(_ a: [Obj]) -> CGAffineTransform? { let v = a.suffix(6).compactMap(\.double); return v.count == 6 ? CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]) : nil }
        func move(_ a: Double, _ b: Double) { line = CGAffineTransform(translationX: a, y: b).concatenating(line); tm = line }
        func rgb(_ v: [Double], _ k: String = "") -> UInt32 {
            func b(_ r: Double, _ g: Double, _ bl: Double) -> UInt32 { func c(_ v: Double) -> UInt32 { UInt32(min(255, max(0, v * 255)).rounded()) }; return c(r) << 16 | c(g) << 8 | c(bl) }
            switch v.count {
            case 1: let g = k == "Separation" || k == "DeviceN" ? 1 - v[0] : v[0]; return b(g, g, g)
            case 3: return b(v[0], v[1], v[2])
            case 4: let w: Double = 1 - v[3]; let r: Double = (1 - v[0]) * w, g: Double = (1 - v[1]) * w, bl: Double = (1 - v[2]) * w; return b(r, g, bl)
            default: return 0
            }
        }
        func show(_ r: Range<Int>, _ before: String, _ list: [Obj]) {
            guard let fi = s.font else { return }; let f = fonts[fi], n = shows.count; var pieces: [Piece] = []
            for o in list {
                if let v = o.double { pieces.append(.shift(v)); tm = CGAffineTransform(translationX: -v / 1000 * s.size * s.th, y: 0).concatenating(tm); continue }
                guard let b = o.bytes else { continue }
                for c in f.codes(b) {
                    let w = f.width(c), step = w * s.size + s.tc + (c == 32 && !f.wide ? s.tw : 0)
                    let t = CGAffineTransform(a: s.size * s.th, b: 0, c: 0, d: s.size, tx: 0, ty: s.rise).concatenating(tm).concatenating(s.ctm).concatenating(l.base)
                    pieces.append(.code(f.bytes(c), s.size == 0 ? 0 : -1000 * step / s.size))
                    if s.mode != 3, s.mode != 7, t.d > 0.5, t.a > 0.1, abs(t.b) < t.a * 0.01, let u = f.text[c], !u.isEmpty {
                        f.seen.insert(c)
                        let size = (Double(t.d) * 100).rounded() / 100, stretch = (Double(t.a / t.d) * 1000).rounded() / 1000, k = s.tc * Double(t.a) / max(0.0001, s.size * s.th) * s.th
                        let st = Style(font: fi, res: s.res, size: size, stretch: stretch, skew: (Double(t.c / t.d) * 100).rounded() / 100, fill: s.gs + s.fill, rgb: s.rgb, track: abs(k) < size * 0.03 ? 0 : (k * 10).rounded() / 10)
                        let si = styleIDs[st] ?? { styles.append(st); styleIDs[st] = styles.count - 1; return styles.count - 1 }()
                        glyphs.append(Glyph(show: n, piece: pieces.count - 1, text: u, x: Double(t.tx), y: Double(t.ty), w: w * Double(t.a), style: si, layer: li))
                    }
                    tm = CGAffineTransform(translationX: step * s.th, y: 0).concatenating(tm)
                }
            }
            shows.append(Show(layer: li, range: r, before: before, pieces: pieces))
        }
        while let o = x.next() {
            let a = o.args, v = { (i: Int) in i < a.count ? a[i].double ?? 0 : 0 }
            switch o.op {
            case "q": stack.append(s)
            case "Q": if let p = stack.popLast() { s = p } else { short += 1 }
            case "cm": if let m = mat(a) { s.ctm = m.concatenating(s.ctm) }
            case "BT": tm = .identity; line = .identity
            case "Tf":
                s.size = a.last?.double ?? 0; s.res = a.first?.name ?? ""; s.font = nil
                if let r = fontMap[s.res] {
                    let key = if case .ref(let n, _) = r { "r\(n)" } else { "l\(li)/\(s.res)" }
                    if let i = fontIDs[key] { s.font = i } else if let d = raw.resolve(r)?.dict { fonts.append(PDFFontInfo(d, raw)); fontIDs[key] = fonts.count - 1; s.font = fonts.count - 1 }
                }
            case "Tc": s.tc = v(0); case "Tw": s.tw = v(0); case "Tz": s.th = v(0) / 100; case "TL": s.tl = v(0); case "Ts": s.rise = v(0); case "Tr": s.mode = a.first?.int ?? 0
            case "Td": move(v(0), v(1)); case "TD": s.tl = -v(1); move(v(0), v(1)); case "T*": move(0, -s.tl); case "Tm": if let m = mat(a) { line = m; tm = m }
            case "Tj": show(o.range, "", a); case "TJ": show(o.range, "", a.first?.array ?? [])
            case "'": move(0, -s.tl); show(o.range, "T* ", a)
            case "\"": s.tw = v(0); s.tc = v(1); move(0, -s.tl); show(o.range, "\(num(v(0))) Tw \(num(v(1))) Tc T* ", Array(a.dropFirst(2)))
            case "g", "rg", "k": s.space = ""; s.fill = a.map(\.text).joined(separator: " ") + " " + o.op; s.rgb = rgb(a.compactMap(\.double))
            case "cs": s.space = a.first?.name ?? ""; s.fill = "/\(s.space) cs"; s.rgb = 0
            case "sc", "scn": let k = raw.resolve(spaces[s.space]).map { $0.array?.first?.name ?? $0.name ?? "" } ?? s.space; s.fill = (s.space.isEmpty ? "" : "/\(s.space) cs ") + a.map(\.text).joined(separator: " ") + " " + o.op; s.rgb = rgb(a.compactMap(\.double), k)
            case "gs": s.gs = (a.first?.text ?? "") + " gs "
            case "Do":
                guard let n = a.first?.name, case .ref(let id, _)? = xo[n], let (d, _) = raw.stream(id) else { break }
                let kind = raw.resolve(d["Subtype"])?.name
                if kind == "Image" {
                    let m = s.ctm.concatenating(l.base), r = CGRect(x: 0, y: 0, width: 1, height: 1).applying(m)
                    if r.width > 6, r.height > 6 { pictures.append(Picture(id: pictures.count, layer: li, range: o.range, name: n, ctm: s.ctm, rect: r)) }
                } else if kind == "Form", depth < 8, layers.count < 200, let b = raw.content(id) {
                    let m = raw.resolve(d["Matrix"])?.array.flatMap(mat) ?? .identity
                    layers.append(Layer(data: b, resources: raw.resolve(d["Resources"])?.dict ?? res, base: m.concatenating(s.ctm).concatenating(l.base), form: id, parent: li, name: n)); read(layers.count - 1, depth + 1)
                }
            default: break
            }
        }
        layers[li].open = stack.count; layers[li].short = short
    }

    // MARK: Linhas e parágrafos

    private func gather() {
        var lines: [Line] = []
        for g in glyphs {
            let sz = styles[g.style].size
            if var l = lines.last, l.layer == g.layer, abs(g.y - l.y) < max(sz, l.size) * 0.38, let p = l.glyphs.last {
                let gap = g.x - (p.x + p.w), em = min(sz, l.size)
                if gap > -em * 0.6, gap < em * 1.1 { l.glyphs.append(g); l.x1 = max(l.x1, g.x + g.w); if sz > l.size { l.size = sz; l.y = g.y }; lines[lines.count - 1] = l; continue }
            }
            lines.append(Line(glyphs: [g], x0: g.x, x1: g.x + g.w, y: g.y, size: sz, layer: g.layer, order: lines.count))
        }
        lines = lines.filter { $0.glyphs.contains { !$0.text.allSatisfy(\.isWhitespace) } }
        // Trechos da mesma linha gravados fora de ordem.
        lines.sort { abs($0.y - $1.y) > 0.5 ? $0.y > $1.y : $0.x0 < $1.x0 }
        var joined: [Line] = []
        for l in lines {
            if let i = joined.indices.reversed().prefix(12).first(where: { k in let j = joined[k], em = min(j.size, l.size), gap = l.x0 - j.x1; return j.layer == l.layer && abs(j.y - l.y) < max(j.size, l.size) * 0.2 && gap > -em * 0.3 && gap < em * 0.9 }) { joined[i].glyphs += l.glyphs; joined[i].x1 = max(joined[i].x1, l.x1); joined[i].size = max(joined[i].size, l.size) } else { joined.append(l) }
        }
        var open: [[Line]] = []
        func heavy(_ l: Line) -> Bool { l.glyphs.allSatisfy { $0.text == " " || fonts[styles[$0.style].font].bold } }
        func word(_ l: Line) -> Double { var w = 0.0; for g in l.glyphs { if g.text == " " { break }; w = g.x + g.w - l.x0 }; return w }
        for l in joined {
            var best: Int?, near = Double.infinity
            for (i, b) in open.enumerated() {
                guard let p = b.last, p.layer == l.layer, abs(p.size - l.size) < l.size * 0.08 else { continue }
                let d = p.y - l.y; guard d > l.size * 0.75, d < l.size * 1.9, d < near else { continue }
                if b.count > 1 { let lead = (b[0].y - p.y) / Double(b.count - 1); if abs(lead - d) > lead * 0.12 { continue } }
                guard min(p.x1, l.x1) - max(p.x0, l.x0) > 0, heavy(p) == heavy(l) else { continue }
                let em = l.size, left = b.count == 1 ? l.x0 - p.x0 < em * 0.6 && p.x0 - l.x0 < em * 5 : abs(l.x0 - p.x0) < em * 0.6
                let middle = abs((p.x0 + p.x1) / 2 - (l.x0 + l.x1) / 2) < em * 0.5 && abs(l.x0 - p.x0) > em * 0.6, right = max(b.map(\.x1).max() ?? 0, l.x1)
                // A próxima palavra caberia na linha de cima: ali terminou um parágrafo.
                if !middle, !left || p.x1 + em * 0.25 + word(l) < right - em * 0.2 { continue }
                best = i; near = d
            }
            if let best { open[best].append(l) } else { open.append([l]) }
        }
        blocks = open.enumerated().map { i, b in make(i, b) }
    }
    private func make(_ id: Int, _ b: [Line]) -> Block {
        let x0 = b.map(\.x0).min()!, x1 = b.map(\.x1).max()!, em = b[0].size, top = b[0].y + em * 0.92, low = b.last!.y - b.last!.size * 0.26
        let rest = b.dropFirst(), indent = rest.isEmpty ? 0 : b[0].x0 - (rest.map(\.x0).min() ?? b[0].x0)
        var align = Align.left
        if b.count > 1 {
            let same = rest.allSatisfy { abs($0.x0 - rest.first!.x0) < em * 0.3 }, body = b.dropLast()
            if same, b.count > 2, body.allSatisfy({ abs($0.x1 - x1) < em * 0.35 }) { align = .justify } else if !same || abs(indent) > em * 0.6 {
                if b.allSatisfy({ abs(($0.x0 + $0.x1) / 2 - (x0 + x1) / 2) < em * 0.6 }) { align = .center } else if b.allSatisfy({ abs($0.x1 - x1) < em * 0.3 }) { align = .right }
            }
        } else if abs((x0 + x1) / 2 - Double(size.width) / 2) < em * 0.4, x0 > Double(size.width) * 0.2 { align = .center }
        var runs: [(String, Int)] = []
        func add(_ s: String, _ st: Int) { if let l = runs.last, l.1 == st { runs[runs.count - 1].0 += s } else { runs.append((s, st)) } }
        for (n, l) in b.enumerated() {
            var last: Glyph?
            for g in l.glyphs {
                // Espaço que o PDF representou só como distância.
                if let p = last, g.x - (p.x + p.w) > styles[g.style].size * 0.17, p.text != " ", g.text != " " { add(" ", p.style) }
                add(g.text, g.style); last = g
            }
            guard n < b.count - 1, var t = runs.last else { continue }
            let next = b[n + 1].glyphs.first?.text.first
            if align == .center { runs[runs.count - 1].0 = t.0.trimmingCharacters(in: .whitespaces) + "\n" }
            else if t.0.hasSuffix("\u{ad}") || t.0.hasSuffix("-") && t.0.dropLast().last?.isLetter == true && next?.isLowercase == true { t.0.removeLast(); runs[runs.count - 1] = t }
            else if !t.0.hasSuffix(" "), next != " " { runs[runs.count - 1].0 += " " }
        }
        return Block(id: id, lines: b, rect: CGRect(x: x0, y: low, width: x1 - x0, height: top - low), align: align, leading: b.count > 1 ? (b[0].y - b.last!.y) / Double(b.count - 1) : em * 1.2, indent: align == .left || align == .justify ? indent : 0, layer: b[0].layer, runs: runs)
    }
    /// Espaço livre à direita de um texto de uma linha.
    func room(_ b: Block) -> Double {
        let r = b.rect, right = blocks.filter { $0.id != b.id && $0.rect.minX > r.maxX - 1 && $0.rect.minY < r.maxY && $0.rect.maxY > r.minY }.map { Double($0.rect.minX) - 4 }.min() ?? Double(size.width - min(max(12, r.minX), 48))
        return max(Double(r.width) + 1, right - Double(r.minX))
    }

    // MARK: Regravação

    struct Fault: LocalizedError { let text: String; var errorDescription: String? { text } }
    /// Trecho de texto com a aparência pedida. Sem `base`, ou com `refont`, usa uma fonte do sistema.
    struct Look: Hashable { var base: Int?; var size: Double; var rgb: UInt32; var recolor = false; var refont = false; var family: String?; var bold = false; var italic = false }
    struct Result: Sendable { let data: Data, swapped: String? }

    private struct Cell { let ch: Character, look: Int, w: Double, res: String, code: [UInt8] }
    private final class Update {
        var next: Int, body: [(id: Int, text: String, stream: [UInt8]?)] = []
        init(_ n: Int) { next = n }
        func new() -> Int { next += 1; return next - 1 }
    }

    /// Troca o texto de um bloco (ou cria um novo em `origin`, a primeira linha de base).
    func write(_ block: Block?, _ runs: [(String, Look)], align: Align, origin: CGPoint, width: Double) throws -> Result {
        let u = Update(raw.size), li = block?.layer ?? 0; var fonts: [String: Obj] = [:], cells: [Cell] = [], swapped: Set<String> = []
        let looks = runs.map(\.1), text = runs.map { $0.0.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{2028}", with: "\n") }
        // 1. Fonte de cada trecho: a original, quando ela tem todos os caracteres.
        var faces: [Int: PDFFace] = [:], want: [UIFont: Set<Character>] = [:], system: [Int: UIFont] = [:]
        for (i, k) in looks.enumerated() {
            let need = Set(text[i]).subtracting(["\n", " ", "\t"])
            if let b = k.base, !k.refont { let f = self.fonts[styles[b].font]; if need.allSatisfy({ f.code($0) != nil }) { continue }; if !need.isEmpty { swapped.insert(f.title) } }
            let f = Self.font(k, k.base.map { self.fonts[styles[$0].font] }, 1000); system[i] = f; want[f, default: []].formUnion(need)
        }
        for (f, set) in want { let face = try PDFFace(f, set, avoid: Set((raw.resolve(layers[li].resources["Font"])?.dict ?? [:]).keys).union(fonts.keys)); for (n, o) in face.fonts { fonts[n] = copy(o, face.raw, u) }; for (i, g) in system where g == f { faces[i] = face } }
        for (i, t) in text.enumerated() {
            let k = looks[i], st = k.base.map { styles[$0] }, stretch = faces[i] == nil ? st?.stretch ?? 1 : 1, track = st?.track ?? 0
            for ch in t {
                if ch == "\n" { cells.append(Cell(ch: ch, look: i, w: 0, res: "", code: [])); continue }
                let c: Character = ch == "\t" ? " " : ch
                if let face = faces[i] {
                    guard let g = face.map[c] else { if c == " " { cells.append(Cell(ch: " ", look: i, w: face.space * k.size + track, res: "", code: [])) ; continue }; throw Fault(text: L("O caractere “{0}” não pode ser gravado neste PDF.", String(c))) }
                    cells.append(Cell(ch: c, look: i, w: g.w * k.size + track, res: g.res, code: g.code))
                } else if let st {
                    let f = self.fonts[st.font]
                    if let g = f.code(c) { cells.append(Cell(ch: c, look: i, w: f.width(g) * k.size * stretch + track, res: st.res, code: f.bytes(g))) } else { cells.append(Cell(ch: " ", look: i, w: 0.26 * k.size + track, res: "", code: [])) }
                }
            }
        }
        // 2. Quebra de linhas na largura do bloco.
        let indent = block?.indent ?? 0; var lines: [(cells: [Cell], hard: Bool)] = [], line: [Cell] = [], w = 0.0, gap: Int?
        func room() -> Double { width + 0.5 - (lines.isEmpty ? max(0, indent) : 0) }
        for c in cells {
            if c.ch == "\n" { lines.append((line, true)); line = []; w = 0; gap = nil; continue }
            line.append(c); w += c.w
            if c.ch == " " { gap = line.count; continue }
            if w > room(), let g = gap { let rest = Array(line[g...]); lines.append((Array(line[..<g]), false)); line = rest; w = rest.reduce(0) { $0 + $1.w }; gap = nil }
        }
        lines.append((line, true))
        // 3. Desenho.
        var out = "", y = Double(origin.y), biggest = block?.lines.first?.size ?? looks.map(\.size).max() ?? 12
        let ratio = (block?.leading ?? biggest * 1.2) / biggest
        for (n, l) in lines.enumerated() {
            var c = l.cells; while c.last?.ch == " " { c.removeLast() }
            let tall = c.map { looks[$0.look].size }.max() ?? biggest; if n > 0 { y -= max(tall, 1) * ratio }; biggest = tall
            guard !c.isEmpty else { continue }
            let total = c.reduce(0) { $0 + $1.w }, spaces = c.filter { $0.ch == " " }.count, first = lines[..<n].isEmpty
            let start = first ? max(0, indent) : indent < 0 ? 0 : 0, space = width - (first ? max(0, indent) : 0)
            var x = Double(origin.x), extra = 0.0
            switch align { case .left: x += start; case .center: x += (width - total) / 2; case .right: x += width - total; case .justify: x += start; if !l.hard, spaces > 0 { let e = (space - total) / Double(spaces); if e > -1, e < tall * 1.2 { extra = e } } }
            var i = 0
            while i < c.count {
                let s = c[i].look, k = looks[s], st = k.base.map { styles[$0] }, stretch = faces[s] == nil ? st?.stretch ?? 1 : 1, track = st?.track ?? 0
                if c[i].res.isEmpty { x += c[i].w + extra; i += 1; continue }
                let res = c[i].res, from = x; var arr = "", hex = ""
                func flush() { if !hex.isEmpty { arr += "<\(hex)>"; hex = "" } }
                while i < c.count, c[i].look == s, c[i].res == res || c[i].res.isEmpty {
                    if c[i].res.isEmpty { flush(); arr += num(-1000 * (c[i].w + extra) / (k.size * stretch)) + " "; x += extra } else { hex += c[i].code.map { String(format: "%02X", $0) }.joined(); if c[i].ch == " ", extra != 0 { flush(); arr += num(-1000 * extra / (k.size * stretch)) + " "; x += extra } }
                    x += c[i].w; i += 1
                }
                flush()
                let fill = st != nil && !k.recolor ? st!.fill : (st.map { $0.fill.contains(" gs ") ? String($0.fill[..<$0.fill.range(of: " gs ")!.upperBound]) : "" } ?? "") + [k.rgb >> 16 & 255, k.rgb >> 8 & 255, k.rgb & 255].map { num(Double($0) / 255) }.joined(separator: " ") + " rg"
                out += "BT \(fill) /\(res) \(num(k.size)) Tf \(num(stretch * 100)) Tz \(num(track / stretch)) Tc 1 0 \(num(faces[s] == nil ? st?.skew ?? 0 : 0)) 1 \(num(from)) \(num(y)) Tm [\(arr)] TJ ET\n"
            }
        }
        // 4. Tira o texto antigo e põe o novo.
        var data = layers[li].data
        if let block { data = without(block) }
        return Result(data: try finish(li, data, out, fonts: fonts, u), swapped: swapped.isEmpty ? nil : swapped.sorted().joined(separator: ", "))
    }
    /// Conteúdo sem os caracteres do bloco. O avanço de cada um fica, para nada em volta sair do lugar.
    private func without(_ b: Block) -> [UInt8] {
        var gone: [Int: Set<Int>] = [:]; for l in b.lines { for g in l.glyphs { gone[g.show, default: []].insert(g.piece) } }
        // Espaços soltos do mesmo comando saem junto quando nada visível sobra nele.
        var data = layers[b.layer].data
        for (n, set) in gone.sorted(by: { shows[$0.key].range.lowerBound > shows[$1.key].range.lowerBound }) {
            let s = shows[n]; var t = s.before + "["
            for (i, p) in s.pieces.enumerated() { switch p { case .shift(let v): t += num(v) + " "; case .code(let c, let v): t += set.contains(i) ? num(v) + " " : "<" + c.map { String(format: "%02X", $0) }.joined() + ">" } }
            data.replaceSubrange(s.range, with: Array((t + "] TJ").utf8))
        }
        return data
    }
    func delete(_ b: Block) throws -> Result { let u = Update(raw.size); return Result(data: try finish(b.layer, without(b), "", fonts: [:], u), swapped: nil) }
    /// Move, redimensiona, troca ou apaga uma imagem. `rect` nulo apaga.
    func write(_ p: Picture, rect: CGRect?, image: UIImage? = nil) throws -> Result {
        let u = Update(raw.size), base = layers[p.layer].base; var data = layers[p.layer].data, xo: [String: Obj] = [:], cmd = ""
        if let rect {
            var name = p.name, target = rect
            if let image { let r = try add(image, u); name = free("GI", in: "XObject", p.layer); xo[name] = r
                let k = min(rect.width / image.size.width, rect.height / image.size.height), w = image.size.width * k, h = image.size.height * k; target = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h) }
            let full = p.ctm.concatenating(base), t = CGAffineTransform(translationX: -p.rect.minX, y: -p.rect.minY).concatenating(CGAffineTransform(scaleX: target.width / p.rect.width, y: target.height / p.rect.height)).concatenating(CGAffineTransform(translationX: target.minX, y: target.minY))
            let want = image == nil ? full.concatenating(t) : CGAffineTransform(a: target.width, b: 0, c: 0, d: target.height, tx: target.minX, ty: target.minY)
            let m = want.concatenating(base.inverted()).concatenating(p.ctm.inverted()); cmd = "q \(mat(m)) cm /\(name) Do Q"
        }
        data.replaceSubrange(p.range, with: Array(cmd.utf8))
        return Result(data: try finish(p.layer, data, "", fonts: [:], u, xobjects: xo), swapped: nil)
    }
    func insert(_ image: UIImage, _ r: CGRect) throws -> Result {
        let u = Update(raw.size), n = free("GI", in: "XObject", 0), o = try add(image, u)
        return Result(data: try finish(0, layers[0].data, "q \(num(Double(r.width))) 0 0 \(num(Double(r.height))) \(num(Double(r.minX))) \(num(Double(r.minY))) cm /\(n) Do Q\n", fonts: [:], u, xobjects: [n: o]), swapped: nil)
    }
    private func free(_ p: String, in k: String, _ li: Int) -> String { let d = raw.resolve(layers[li].resources[k])?.dict ?? [:]; var n = 1; while d["\(p)\(n)"] != nil { n += 1 }; return "\(p)\(n)" }
    private func add(_ im: UIImage, _ u: Update) throws -> Obj {
        let s = min(1, 3000 / max(im.size.width * im.scale, im.size.height * im.scale)), w = Int(im.size.width * im.scale * s), h = Int(im.size.height * im.scale * s); guard w > 0, h > 0 else { throw PDFRaw.Failure.broken }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.preferredRange = .standard
        let flat = { (opaque: Bool) in f.opaque = opaque; return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { c in if opaque { UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: w, height: h)) }; im.draw(in: CGRect(x: 0, y: 0, width: w, height: h)) } }
        guard let j = flat(true).jpegData(compressionQuality: 0.88) else { throw PDFRaw.Failure.broken }
        var mask = ""
        if let a = im.cgImage?.alphaInfo, ![.none, .noneSkipLast, .noneSkipFirst].contains(a), let cg = flat(false).cgImage {
            var b = [UInt8](repeating: 0, count: w * h * 4); b.withUnsafeMutableBytes { p in CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)) }
            let al = PDFRaw.deflate((0..<(w * h)).map { b[$0 * 4 + 3] }), m = u.new(); u.body.append((m, "<</Type/XObject/Subtype/Image/Width \(w)/Height \(h)/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/FlateDecode/Length \(al.count)>>", al)); mask = "/SMask \(m) 0 R"
        }
        let n = u.new(); u.body.append((n, "<</Type/XObject/Subtype/Image/Width \(w)/Height \(h)/ColorSpace/DeviceRGB/BitsPerComponent 8\(mask)/Filter/DCTDecode/Length \(j.count)>>", [UInt8](j))); return .ref(n, 0)
    }
    /// Grava o conteúdo mudado em objetos novos, subindo até a página. Nada compartilhado com outras páginas é alterado.
    private func finish(_ li: Int, _ data: [UInt8], _ extra: String, fonts: [String: Obj], _ u: Update, xobjects: [String: Obj] = [:]) throws -> Data {
        var li = li, data = data, extra = extra, fonts = fonts, xo = xobjects, changed = true
        while true {
            let l = layers[li]; var res = l.resources
            for (k, more) in [("Font", fonts), ("XObject", xo)] where !more.isEmpty { res[k] = .dict((raw.resolve(res[k])?.dict ?? [:]).merging(more) { $1 }) }
            if !extra.isEmpty {
                // O que já existia fica isolado, e o novo começa em um estado limpo.
                let m = l.base.inverted()
                data = Array((String(repeating: "q\n", count: 1 + l.short)).utf8) + data + Array(("\n" + String(repeating: "Q\n", count: 1 + l.open) + "q \(mat(m)) cm\n" + extra + "Q\n").utf8)
            }
            func stream() -> (Int, [UInt8]) { (u.new(), PDFRaw.deflate(data)) }
            guard let form = l.form, let up = l.parent else {
                var p = page; p["Resources"] = .dict(res)
                if changed { let (n, z) = stream(); u.body.append((n, "<</Filter/FlateDecode/Length \(z.count)>>", z)); p["Contents"] = .ref(n, 0) }
                u.body.append((pageID, Obj.dict(p).text, nil)); break
            }
            var d = raw.stream(form)?.dict ?? [:]; for k in ["Filter", "DecodeParms", "Length", "FFilter", "F"] { d[k] = nil }
            let (n, z) = stream(); d["Resources"] = .dict(res); d["Filter"] = .name("FlateDecode"); d["Length"] = .num("\(z.count)"); u.body.append((n, Obj.dict(d).text, z))
            xo = [l.name: .ref(n, 0)]; fonts = [:]; extra = ""; li = up; data = layers[up].data; changed = false
            // O pai só troca a referência; se ele for um formulário, também ganha uma cópia própria.
        }
        return raw.appending(u.body)
    }
    private func copy(_ o: Obj, _ from: PDFRaw, _ u: Update) -> Obj {
        var known: [Int: Int] = [:]
        func go(_ o: Obj, _ depth: Int) -> Obj {
            guard depth < 40 else { return .null }
            switch o {
            case .arr(let a): return .arr(a.map { go($0, depth + 1) })
            case .dict(let d): return .dict(d.mapValues { go($0, depth + 1) })
            case .ref(let n, _):
                if let k = known[n] { return .ref(k, 0) }
                let id = u.new(); known[n] = id
                if let (d, b) = from.stream(n) { var t = d.mapValues { go($0, depth + 1) }; t["Length"] = .num("\(b.count)"); u.body.append((id, Obj.dict(t).text, b)) } else { u.body.append((id, go(from.object(n) ?? .null, depth + 1).text, nil)) }
                return .ref(id, 0)
            default: return o
            }
        }
        return go(o, 0)
    }

    /// Fonte do sistema mais próxima da original.
    static func font(_ k: Look, _ f: PDFFontInfo?, _ size: CGFloat) -> UIFont {
        let bold = k.refont || f == nil ? k.bold : f!.bold, italic = k.refont || f == nil ? k.italic : f!.italic
        func styled(_ u: UIFont) -> UIFont { var t = u.fontDescriptor.symbolicTraits; if bold { t.insert(.traitBold) } else { t.remove(.traitBold) }; if italic { t.insert(.traitItalic) } else { t.remove(.traitItalic) }; return u.fontDescriptor.withSymbolicTraits(t).map { UIFont(descriptor: $0, size: size) } ?? u }
        let system = "Sistema"
        if let n = k.family { return styled(n == system ? .systemFont(ofSize: size) : UIFont(name: n, size: size) ?? UIFont.fontNames(forFamilyName: n).first.flatMap { UIFont(name: $0, size: size) } ?? .systemFont(ofSize: size)) }
        guard let f else { return styled(.systemFont(ofSize: size)) }
        let low = f.name.lowercased()
        if low.hasPrefix(".sf") || low.hasPrefix("sfui") || low.hasPrefix("sfpro") || low.hasPrefix("sf-pro") {
            guard !k.refont, let w = f.weight else { return styled(.systemFont(ofSize: size)) }
            let steps: [(Int, UIFont.Weight)] = [(100, .ultraLight), (200, .thin), (300, .light), (400, .regular), (510, .medium), (590, .semibold), (700, .bold), (860, .heavy), (1000, .black)], u = UIFont.systemFont(ofSize: size, weight: steps.min { abs($0.0 - w) < abs($1.0 - w) }!.1)
            return italic ? u.fontDescriptor.withSymbolicTraits(u.fontDescriptor.symbolicTraits.union(.traitItalic)).map { UIFont(descriptor: $0, size: size) } ?? u : u
        }
        if !k.refont, let u = UIFont(name: f.name, size: size) { return u }
        let clean = f.name.components(separatedBy: CharacterSet(charactersIn: "-,")).first ?? f.name, spaced = clean.replacingOccurrences(of: "(PSMT|PS|MT)$", with: "", options: .regularExpression).replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        for n in [spaced, clean] { if let x = UIFont.fontNames(forFamilyName: n).first, let u = UIFont(name: x, size: size) { return styled(u) } }
        return styled(UIFont(name: f.mono ? "CourierNewPSMT" : f.serif ? "TimesNewRomanPSMT" : "ArialMT", size: size) ?? .systemFont(ofSize: size))
    }
}
private func num(_ v: Double) -> String { guard v.isFinite else { return "0" }; var s = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), v); while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() }; return s == "-0" || s.isEmpty ? "0" : s }
private func mat(_ m: CGAffineTransform) -> String { [m.a, m.b, m.c, m.d, m.tx, m.ty].map { String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), Double($0)) }.joined(separator: " ") }

/// Fonte do sistema pronta para embutir: o próprio sistema grava os caracteres pedidos em um PDF mínimo, de onde ela é copiada.
final class PDFFace {
    let raw: PDFRaw, space: Double
    private(set) var fonts: [String: PDFRaw.Obj] = [:], map: [Character: (res: String, code: [UInt8], w: Double)] = [:]
    init(_ f: UIFont, _ set: Set<Character>, avoid: Set<String>) throws {
        let list = Array(set).sorted(), step: CGFloat = 80, d = NSMutableData(), at: [NSAttributedString.Key: Any] = [.font: f.withSize(20), .ligature: 0, .foregroundColor: UIColor.black]
        var box = CGRect(x: 0, y: 0, width: step * CGFloat(max(1, list.count)) + 100, height: 100)
        guard let c = CGDataConsumer(data: d), let x = CGContext(consumer: c, mediaBox: &box, nil) else { throw PDFRaw.Failure.broken }
        x.beginPDFPage(nil); for (i, ch) in list.enumerated() { x.textPosition = CGPoint(x: step * CGFloat(i) + 20, y: 40); CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: at)), x) }; x.endPDFPage(); x.closePDF()
        space = Double((" " as NSString).size(withAttributes: at).width) / 20
        raw = try PDFRaw(d as Data); guard !list.isEmpty else { return }
        let p = try PDFPageContent(raw, 0, box: box, rotation: 0); var names: [String: String] = [:], n = 1, many: [Int: Int] = [:]
        let res = raw.resolve(p.layers[0].resources["Font"])?.dict ?? [:]
        for g in p.glyphs { many[Int(g.x / Double(step)), default: 0] += 1 }
        for g in p.glyphs {
            let i = Int(g.x / Double(step)); guard list.indices.contains(i), many[i] == 1, case .code(let b, _) = p.shows[g.show].pieces[g.piece] else { continue }
            let old = p.styles[g.style].res
            let new = names[old] ?? { while avoid.contains("GX\(n)") || names.values.contains("GX\(n)") { n += 1 }; names[old] = "GX\(n)"; if let o = res[old] { fonts["GX\(n)"] = o }; return "GX\(n)" }()
            map[list[i]] = (new, b, g.w / p.styles[g.style].size)
        }
    }
}
