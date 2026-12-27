import Foundation
import zlib

/// Leitura da estrutura do PDF para gravar mudanças no fim do arquivo, sem tocar no que já existe.
/// É o que mantém válidas as assinaturas digitais anteriores.
final class PDFRaw {
    indirect enum Obj {
        case null, bool(Bool), num(String), raw(String), name(String), arr([Obj]), dict([String: Obj]), ref(Int, Int)
        var int: Int? { if case .num(let s) = self { return Int(s) ?? Double(s).flatMap { Int(exactly: $0.rounded()) } }; return nil }
        var double: Double? { if case .num(let s) = self { return Double(s) }; return nil }
        var dict: [String: Obj]? { if case .dict(let d) = self { return d }; return nil }
        var array: [Obj]? { if case .arr(let a) = self { return a }; return nil }
        var name: String? { if case .name(let n) = self { return n }; return nil }
        var text: String {
            switch self {
            case .null: "null"; case .bool(let b): b ? "true" : "false"; case .num(let s), .raw(let s): s; case .name(let n): "/" + n; case .ref(let n, let g): "\(n) \(g) R"
            case .arr(let a): "[" + a.map(\.text).joined(separator: " ") + "]"
            case .dict(let d): "<<" + d.sorted { $0.key < $1.key }.map { "/\($0.key) \($0.value.text)" }.joined(separator: " ") + ">>"
            }
        }
        /// Bytes de um texto `( )` ou `< >`.
        var bytes: [UInt8]? {
            guard case .raw(let s) = self else { return nil }
            let b = Array(s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
            if b.first == 60 { var h = b.dropFirst().dropLast().compactMap { Character(UnicodeScalar($0)).hexDigitValue.map(UInt8.init) }; if h.count % 2 == 1 { h.append(0) }; return stride(from: 0, to: h.count, by: 2).map { h[$0] << 4 | h[$0 + 1] } }
            guard b.count >= 2 else { return [] }
            var o: [UInt8] = [], i = 1; let end = b.count - 1
            while i < end {
                if b[i] != 92 { o.append(b[i]); i += 1; continue }
                i += 1; guard i < end else { break }
                switch b[i] {
                case 110: o.append(10); case 114: o.append(13); case 116: o.append(9); case 98: o.append(8); case 102: o.append(12); case 10: break
                case 13: if i + 1 < end, b[i + 1] == 10 { i += 1 }
                case 48...55: var v = 0, n = 0; while n < 3, i < end, (48...55).contains(b[i]) { v = v * 8 + Int(b[i] - 48); i += 1; n += 1 }; o.append(UInt8(truncatingIfNeeded: v)); continue
                default: o.append(b[i])
                }
                i += 1
            }
            return o
        }
        var string: String { let b = bytes ?? []; return b.starts(with: [0xFE, 0xFF]) ? String(decoding: stride(from: 2, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }, as: UTF16.self) : b.starts(with: [0xEF, 0xBB, 0xBF]) ? String(decoding: b.dropFirst(3), as: UTF8.self) : String(data: Data(b), encoding: .windowsCP1252) ?? "" }
    }
    enum Failure: LocalizedError {
        case broken, encrypted
        var errorDescription: String? { self == .encrypted ? L("Este PDF tem senha. Remova a senha antes de assinar.") : L("A estrutura deste PDF não pôde ser lida.") }
    }
    private enum Place { case at(Int, Int), inside(Int, Int), free }
    let d: [UInt8]
    private var places: [Int: Place] = [:]
    private(set) var trailer: [String: Obj] = [:], start = 0, streamed = false
    private var boxes: [Int: (first: Int, heads: [(Int, Int)], data: [UInt8])] = [:]

    init(_ data: Data) throws {
        d = [UInt8](data)
        guard let k = find("startxref", from: max(0, d.count - 2048), last: true) else { throw Failure.broken }
        var x = Lex(d, k + 9); guard let s = x.object().int else { throw Failure.broken }; start = s
        var todo = [s], seen: Set<Int> = [], first = true
        while !todo.isEmpty {
            let o = todo.removeFirst(); guard o >= 0, o < d.count, seen.insert(o).inserted else { continue }
            let (t, isStream) = try section(o)
            if first { trailer = t; streamed = isStream; first = false } else { for (k, v) in t where trailer[k] == nil { trailer[k] = v } }
            if let h = t["XRefStm"]?.int { todo.append(h) }
            if let p = t["Prev"]?.int { todo.append(p) }
        }
        if trailer["Encrypt"] != nil { throw Failure.encrypted }
        guard catalog["Pages"] != nil else { throw Failure.broken }
    }
    func find(_ s: String, from: Int, last: Bool = false) -> Int? {
        let p = Array(s.utf8); guard d.count >= p.count, from <= d.count - p.count else { return nil }
        let r = from...(d.count - p.count); func hit(_ i: Int) -> Bool { d[i] == p[0] && d[i..<(i + p.count)].elementsEqual(p) }
        return last ? r.last(where: hit) : r.first(where: hit)
    }
    private func section(_ at: Int) throws -> ([String: Obj], Bool) {
        var x = Lex(d, at); x.space()
        if x.take("xref") {
            while true {
                x.space(); if x.take("trailer") { break }
                guard let a = x.object(refs: false).int, let n = x.object(refs: false).int, n >= 0, n < 10_000_000 else { throw Failure.broken }
                for i in 0..<n {
                    guard let o = x.object(refs: false).int, let g = x.object(refs: false).int else { throw Failure.broken }
                    x.space(); let used = x.i < d.count && d[x.i] == 110; x.i += 1
                    if places[a + i] == nil { places[a + i] = used ? .at(o, g) : .free }
                }
            }
            guard let t = x.object().dict else { throw Failure.broken }; return (t, false)
        }
        guard let (o, body) = indirect(at), let t = o.dict, let raw = body, let w = t["W"]?.array?.compactMap(\.int), w.count == 3, w.allSatisfy({ (0...8).contains($0) }), w.reduce(0, +) > 0 else { throw Failure.broken }
        let b = try Self.decode(raw, t), ix = t["Index"]?.array?.compactMap(\.int) ?? [0, t["Size"]?.int ?? 0]; var i = 0
        func read(_ n: Int, _ other: Int) -> Int { if n == 0 { return other }; var v = 0; for _ in 0..<n { v = v << 8 | Int(b[i]); i += 1 }; return v }
        for s in stride(from: 0, to: ix.count - 1, by: 2) { for n in 0..<max(0, ix[s + 1]) where i + w.reduce(0, +) <= b.count {
            let k = read(w[0], 1), a = read(w[1], 0), c = read(w[2], 0)
            if places[ix[s] + n] == nil { places[ix[s] + n] = k == 1 ? .at(a, c) : k == 2 ? .inside(a, c) : .free }
        } }
        return (t, true)
    }
    /// Objeto `n g obj` e, se for fluxo, seu conteúdo ainda codificado.
    private func indirect(_ at: Int, expect: Int? = nil) -> (Obj, [UInt8]?)? {
        guard at >= 0, at < d.count else { return nil }
        var x = Lex(d, at); guard let n = x.object(refs: false).int, x.object(refs: false).int != nil, expect == nil || n == expect else { return nil }
        x.space(); guard x.take("obj") else { return nil }
        let o = x.object(); x.space()
        guard let t = o.dict, x.take("stream") else { return (o, nil) }
        if x.i < d.count, d[x.i] == 13 { x.i += 1 }; if x.i < d.count, d[x.i] == 10 { x.i += 1 }
        guard let l = resolve(t["Length"])?.int, l >= 0, x.i + l <= d.count else { return (o, nil) }
        return (o, Array(d[x.i..<(x.i + l)]))
    }
    /// Fluxo com o dicionário e o conteúdo ainda codificado.
    func stream(_ n: Int) -> (dict: [String: Obj], raw: [UInt8])? { guard case .at(let o, _)? = places[n], let (h, b) = indirect(o, expect: n), let t = h.dict, let b else { return nil }; return (t, b) }
    func content(_ n: Int) -> [UInt8]? { guard var (t, b) = stream(n) else { return nil }; t["Filter"] = resolve(t["Filter"]); t["DecodeParms"] = resolve(t["DecodeParms"]); return try? Self.decode(b, t) }
    /// Página com os recursos herdados dos grupos.
    func pageParts(_ index: Int) -> (id: Int, dict: [String: Obj], resources: [String: Obj])? {
        guard let (n, d) = page(index) else { return nil }
        var at: [String: Obj]? = d, seen = 0; while let a = at, seen < 40 { if let r = resolve(a["Resources"])?.dict { return (n, d, r) }; at = resolve(a["Parent"])?.dict; seen += 1 }
        return (n, d, [:])
    }
    /// Acrescenta objetos no fim do arquivo, com a tabela que aponta para eles.
    func appending(_ body: [(id: Int, text: String, stream: [UInt8]?)]) -> Data {
        func bytes(_ s: String) -> [UInt8] { s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } }
        var out = d, offs: [(Int, Int)] = []; if out.last != 10 { out.append(10) }
        for b in body { offs.append((b.id, out.count)); out += bytes("\(b.id) \(generation(b.id)) obj\n\(b.text)\n"); if let s = b.stream { out += bytes("stream\n"); out += s; out += bytes("\nendstream\n") }; out += bytes("endobj\n") }
        offs.sort { $0.0 < $1.0 }
        var next = max(size, (offs.last?.0 ?? 0) + 1), t = trailer.filter { ["Root", "Info", "ID"].contains($0.key) }; t["Prev"] = .num("\(start)"); let x = out.count
        if streamed {
            let me = next; next += 1; offs.append((me, x)); t["Size"] = .num("\(next)"); t["Type"] = .name("XRef"); t["W"] = .arr([.num("1"), .num("5"), .num("2")]); t["Index"] = .arr(offs.flatMap { [Obj.num("\($0.0)"), .num("1")] })
            let rows = offs.flatMap { n, o -> [UInt8] in [1] + (0..<5).map { UInt8(o >> (8 * (4 - $0)) & 255) } + [UInt8(generation(n) >> 8 & 255), UInt8(generation(n) & 255)] }
            t["Length"] = .num("\(rows.count)"); out += bytes("\(me) 0 obj\n\(Obj.dict(t).text)\nstream\n") + rows + bytes("\nendstream\nendobj\n")
        } else {
            t["Size"] = .num("\(next)"); out += bytes("xref\n")
            for (n, o) in offs { out += bytes("\(n) 1\n\(String(format: "%010d %05d", o, generation(n))) n \n") }
            out += bytes("trailer\n\(Obj.dict(t).text)\n")
        }
        out += bytes("startxref\n\(x)\n%%EOF\n"); return Data(out)
    }
    func generation(_ n: Int) -> Int { if case .at(_, let g) = places[n] { return g }; return 0 }
    func object(_ n: Int) -> Obj? {
        switch places[n] {
        case .at(let o, _): return indirect(o, expect: n)?.0
        case .inside(let s, let k):
            if boxes[s] == nil {
                guard case .at(let o, _) = places[s], let (h, raw) = indirect(o, expect: s), let t = h.dict, let raw, let b = try? Self.decode(raw, t), let c = resolve(t["N"])?.int, let f = resolve(t["First"])?.int, f <= b.count, c >= 0, c < 100_000 else { return nil }
                var x = Lex(b, 0); boxes[s] = (f, (0..<c).compactMap { _ in if let a = x.object(refs: false).int, let p = x.object(refs: false).int { return (a, p) }; return nil }, b)
            }
            guard let b = boxes[s], let h = k < b.heads.count && b.heads[k].0 == n ? b.heads[k] : b.heads.first(where: { $0.0 == n }), b.first + h.1 < b.data.count else { return nil }
            var x = Lex(b.data, b.first + h.1); return x.object()
        default: return nil
        }
    }
    func resolve(_ o: Obj?) -> Obj? { var o = o, n = 0; while case .ref(let i, _)? = o, n < 20 { o = object(i); n += 1 }; return o }
    var root: Int? { if case .ref(let n, _)? = trailer["Root"] { return n }; return nil }
    var catalog: [String: Obj] { resolve(trailer["Root"])?.dict ?? [:] }
    var size: Int { max(trailer["Size"]?.int ?? 0, (places.keys.max() ?? 0) + 1) }
    func page(_ index: Int) -> (Int, [String: Obj])? {
        var left = index, seen: Set<Int> = []
        func walk(_ o: Obj?) -> (Int, [String: Obj])? {
            guard case .ref(let n, _)? = o, seen.insert(n).inserted, let t = object(n)?.dict else { return nil }
            guard let kids = resolve(t["Kids"])?.array else { if left == 0 { return (n, t) }; left -= 1; return nil }
            for k in kids { if let r = walk(k) { return r } }; return nil
        }
        return walk(catalog["Pages"])
    }
    /// Campos de assinatura já preenchidos.
    var signatures: [(field: String, value: [String: Obj])] {
        var o: [(String, [String: Obj])] = [], n = 0
        func walk(_ f: Obj, _ kind: String?, _ name: String) {
            n += 1; guard n < 5000, let t = resolve(f)?.dict else { return }
            let k = resolve(t["FT"])?.name ?? kind, m = [name, resolve(t["T"])?.string ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
            if k == "Sig", let v = resolve(t["V"])?.dict { o.append((m, v)) } else { resolve(t["Kids"])?.array?.forEach { walk($0, k, m) } }
        }
        resolve(resolve(catalog["AcroForm"])?.dict?["Fields"])?.array?.forEach { walk($0, nil, "") }; return o
    }

    static func decode(_ b: [UInt8], _ t: [String: Obj]) throws -> [UInt8] {
        let f = t["Filter"].map { $0.array ?? [$0] } ?? [], p = t["DecodeParms"].map { $0.array ?? [$0] } ?? []; var o = b
        for (i, k) in f.enumerated() {
            switch k.name {
            case "FlateDecode", "Fl": o = try flate(o, i < p.count ? p[i].dict : nil)
            case "ASCII85Decode", "A85": o = ascii85(o)
            case "ASCIIHexDecode", "AHx": o = Obj.raw("<" + String(String.UnicodeScalarView(o.prefix { $0 != 62 }.map { UnicodeScalar($0) })) + ">").bytes ?? []
            case "LZWDecode", "LZW": o = lzw(o, early: i < p.count ? p[i].dict?["EarlyChange"]?.int ?? 1 : 1)
            default: throw Failure.broken
            }
        }
        return o
    }
    private static func ascii85(_ b: [UInt8]) -> [UInt8] {
        var o: [UInt8] = [], g: [UInt32] = []
        for c in b {
            if c == 126 { break }; if c == 122, g.isEmpty { o += [0, 0, 0, 0]; continue }; guard (33...117).contains(c) else { continue }
            g.append(UInt32(c - 33)); if g.count == 5 { let v = g.reduce(UInt32(0)) { $0 &* 85 &+ $1 }; o += [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]; g = [] }
        }
        if g.count > 1 { let n = g.count - 1; while g.count < 5 { g.append(84) }; let v = g.reduce(UInt32(0)) { $0 &* 85 &+ $1 }; o += [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255)].prefix(n) }
        return o
    }
    private static func lzw(_ b: [UInt8], early: Int) -> [UInt8] {
        var o: [UInt8] = [], table: [[UInt8]] = [], width = 9, acc = 0, bits = 0, last: [UInt8]?
        func fresh() -> [[UInt8]] { (0..<256).map { [UInt8($0)] } + [[], []] }
        table = fresh()
        for c in b {
            acc = (acc << 8 | Int(c)) & 0xFFFFFF; bits += 8; guard bits >= width else { continue }
            let k = acc >> (bits - width) & (1 << width - 1); bits -= width
            if k == 257 { break }; if k == 256 { table = fresh(); width = 9; last = nil; continue }
            guard k <= table.count, last != nil || k < 256 else { break }
            let e = k < table.count ? table[k] : last! + [last![0]]; o += e; if let l = last { table.append(l + [e[0]]) }; last = e
            let n = table.count + early; width = n >= 2048 ? 12 : n >= 1024 ? 11 : n >= 512 ? 10 : 9
        }
        return o
    }
    private static func flate(_ b: [UInt8], _ pd: [String: Obj]?) throws -> [UInt8] {
        let o = try inflate(b); guard let pd, let k = pd["Predictor"]?.int, k >= 10 else { return o }
        let c = max(1, (pd["Columns"]?.int ?? 1) * (pd["Colors"]?.int ?? 1) * (pd["BitsPerComponent"]?.int ?? 8) / 8), bpp = max(1, (pd["Colors"]?.int ?? 1) * (pd["BitsPerComponent"]?.int ?? 8) / 8)
        var out: [UInt8] = [], last = [UInt8](repeating: 0, count: c), i = 0; out.reserveCapacity(o.count)
        while i + c < o.count + 0 || i + c + 1 == o.count {
            let m = o[i]; var r = Array(o[(i + 1)..<min(o.count, i + 1 + c)]); if r.count < c { break }
            for j in 0..<c {
                let a = j >= bpp ? Int(r[j - bpp]) : 0, u = Int(last[j]), ul = j >= bpp ? Int(last[j - bpp]) : 0
                let add: Int
                switch m { case 1: add = a; case 2: add = u; case 3: add = (a + u) / 2; case 4: let q = a + u - ul, pa = abs(q - a), pb = abs(q - u), pc = abs(q - ul); add = pa <= pb && pa <= pc ? a : pb <= pc ? u : ul; default: add = 0 }
                r[j] = UInt8(truncatingIfNeeded: Int(r[j]) + add)
            }
            out += r; last = r; i += c + 1
        }
        return out
    }
    static func inflate(_ b: [UInt8]) throws -> [UInt8] {
        var z = z_stream(), o: [UInt8] = [], buf = [UInt8](repeating: 0, count: 1 << 16), b = b
        guard inflateInit_(&z, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Failure.broken }; defer { inflateEnd(&z) }
        let n = b.count
        try b.withUnsafeMutableBufferPointer { p in
            z.next_in = p.baseAddress; z.avail_in = uInt(n); var r = Z_OK
            while r == Z_OK { let got = buf.withUnsafeMutableBufferPointer { q -> Int in z.next_out = q.baseAddress; z.avail_out = uInt(q.count); r = zlib.inflate(&z, Z_NO_FLUSH); return q.count - Int(z.avail_out) }; o += buf[0..<got]; if o.count > 256 << 20 { throw Failure.broken }; if got == 0 { break } }
            guard r == Z_STREAM_END || r == Z_BUF_ERROR || !o.isEmpty else { throw Failure.broken }
        }
        return o
    }
    static func deflate(_ b: [UInt8]) -> [UInt8] { var n = compressBound(uLong(b.count)), o = [UInt8](repeating: 0, count: Int(n)); guard compress2(&o, &n, b, uLong(b.count), 9) == Z_OK else { return [] }; return Array(o[0..<Int(n)]) }

    struct Lex {
        let b: [UInt8]; var i: Int, depth = 0
        init(_ b: [UInt8], _ i: Int) { self.b = b; self.i = i }
        static func blank(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0 }
        static func mark(_ c: UInt8) -> Bool { [40, 41, 60, 62, 91, 93, 123, 125, 47, 37].contains(c) }
        mutating func space() { while i < b.count { if Self.blank(b[i]) { i += 1 } else if b[i] == 37 { while i < b.count, b[i] != 10, b[i] != 13 { i += 1 } } else { break } } }
        mutating func take(_ s: String) -> Bool { let p = Array(s.utf8); guard i + p.count <= b.count, b[i..<(i + p.count)].elementsEqual(p) else { return false }; i += p.count; return true }
        func latin(_ r: Range<Int>) -> String { String(String.UnicodeScalarView(b[r].map { UnicodeScalar($0) })) }
        mutating func object(refs: Bool = true) -> Obj {
            space(); guard i < b.count, depth < 200 else { return .null }; depth += 1; defer { depth -= 1 }
            let s = i
            switch b[i] {
            case 47: i += 1; while i < b.count, !Self.blank(b[i]), !Self.mark(b[i]) { i += 1 }; return .name(latin((s + 1)..<i))
            case 91: i += 1; var a: [Obj] = []; while true { space(); if i >= b.count { return .arr(a) }; if b[i] == 93 { i += 1; return .arr(a) }; let k = i; a.append(object()); if i == k { i += 1 } }
            case 40:
                var n = 0; while i < b.count { if b[i] == 92 { i += 2; continue }; if b[i] == 40 { n += 1 }; if b[i] == 41 { n -= 1; if n == 0 { i += 1; break } }; i += 1 }
                i = min(i, b.count); return .raw(latin(s..<i))
            case 60 where i + 1 < b.count && b[i + 1] == 60:
                i += 2; var t: [String: Obj] = [:]
                while true { space(); if i >= b.count { return .dict(t) }; if b[i] == 62 { i = min(b.count, i + 2); return .dict(t) }; guard case .name(let k) = object() else { i += 1; continue }; t[k] = object() }
            case 60: while i < b.count, b[i] != 62 { i += 1 }; i = min(b.count, i + 1); return .raw(latin(s..<i))
            default:
                while i < b.count, !Self.blank(b[i]), !Self.mark(b[i]) { i += 1 }
                if i == s { return .null }
                let w = latin(s..<i)
                switch w { case "true": return .bool(true); case "false": return .bool(false); case "null": return .null; default: break }
                guard Double(w) != nil || w.hasSuffix(".") else { return .null }
                if refs, let n = Int(w), n >= 0 {
                    let keep = i; space(); let g = i; while i < b.count, (48...57).contains(b[i]) { i += 1 }
                    if i > g, let v = Int(latin(g..<i)) { space(); if i < b.count, b[i] == 82, i + 1 >= b.count || Self.blank(b[i + 1]) || Self.mark(b[i + 1]) { i += 1; return .ref(n, v) } }
                    i = keep
                }
                return .num(w)
            }
        }
    }
}
