import CryptoKit
import PDFKit
import Security
import UIKit

/// Assina PDFs com certificado digital e confere assinaturas existentes.
enum PDFSigner {
    struct Stamp { var page: Int, center: CGPoint?, image: UIImage?, corner = Corner.bottomRight }
    enum Corner: String, CaseIterable, Identifiable { case bottomRight, bottomLeft, bottom, topRight; var id: Self { self }; var title: String { switch self { case .bottomRight: "Rodapé à direita"; case .bottomLeft: "Rodapé à esquerda"; case .bottom: "Rodapé ao centro"; case .topRight: "Topo à direita" } } }

    static func sign(_ data: Data, key: SigningKey, stamp: Stamp?, reason: String = "", now: Date = Date()) throws -> Data {
        try key.check(now)
        var raw: PDFRaw, data = data
        do { raw = try PDFRaw(data) } catch PDFRaw.Failure.broken {
            // Estrutura fora do padrão: regrava, desde que não exista assinatura a preservar.
            guard data.range(of: Data("/ByteRange".utf8)) == nil, let d = PDFDocument(data: data), !d.isLocked, let c = d.dataRepresentation() else { throw PDFRaw.Failure.broken }
            data = c; raw = try PDFRaw(c)
        }
        typealias O = PDFRaw.Obj
        guard let doc = PDFDocument(data: data), doc.pageCount > 0 else { throw PDFRaw.Failure.broken }
        let at = min(max(0, stamp?.page ?? 0), doc.pageCount - 1)
        guard let root = raw.root, var (pageID, page) = raw.page(at), let shown = doc.page(at: at) else { throw PDFRaw.Failure.broken }
        var next = raw.size, body: [(Int, [UInt8])] = []
        func new() -> Int { next += 1; return next - 1 }
        func put(_ n: Int, _ s: String, _ stream: [UInt8]? = nil) { body.append((n, Array("\(n) \(raw.generation(n)) obj\n\(s)\n".utf8latin) + (stream.map { Array("stream\n".utf8) + $0 + Array("\nendstream\n".utf8) } ?? []) + Array("endobj\n".utf8))) }

        let sig = new(), field = new(); var marks: [O] = [.ref(field, 0)]
        var form = raw.resolve(raw.catalog["AcroForm"])?.dict ?? [:], fields = raw.resolve(form["Fields"])?.array ?? []
        let used = Set(fields.compactMap { raw.resolve(raw.resolve($0)?.dict?["T"])?.string }); var n = 1; while used.contains("Assinatura\(n)") { n += 1 }
        var widget = "<</Type/Annot/Subtype/Widget/FT/Sig/T\(text("Assinatura\(n)"))/F 132/P \(pageID) \(raw.generation(pageID)) R/V \(sig) 0 R"
        if let stamp {
            let turn = ((shown.rotation % 360) + 360) % 360, flip = turn == 90 || turn == 270, look = appearance(key, stamp.image, now), box = shown.bounds(for: .cropBox), W = flip ? look.size.height : look.size.width, H = flip ? look.size.width : look.size.height
            var c = stamp.center ?? corner(stamp.corner, box, turn, look.size)
            c.x = min(max(c.x, box.minX + W / 2), max(box.minX + W / 2, box.maxX - W / 2)); c.y = min(max(c.y, box.minY + H / 2), max(box.minY + H / 2, box.maxY - H / 2))
            let ap = new(); var xo = ""
            if let im = look.image { let i = new(), m = new(); let a = PDFRaw.deflate(im.alpha), r = PDFRaw.deflate(im.rgb)
                put(m, "<</Type/XObject/Subtype/Image/Width \(im.w)/Height \(im.h)/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/FlateDecode/Length \(a.count)>>", a)
                put(i, "<</Type/XObject/Subtype/Image/Width \(im.w)/Height \(im.h)/ColorSpace/DeviceRGB/BitsPerComponent 8/SMask \(m) 0 R/Filter/FlateDecode/Length \(r.count)>>", r); xo = "/XObject<</Im \(i) 0 R>>" }
            let m = ["1 0 0 1", "0 1 -1 0", "-1 0 0 -1", "0 -1 1 0"][turn / 90]
            put(ap, "<</Type/XObject/Subtype/Form/BBox[0 0 \(f(look.size.width)) \(f(look.size.height))]/Matrix[\(m) 0 0]/Resources<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>/B<</Type/Font/Subtype/Type1/BaseFont/Helvetica-Bold/Encoding/WinAnsiEncoding>>>>\(xo)>>/Length \(look.code.count)>>", look.code)
            let place = "/Rect[\(f(c.x - W / 2)) \(f(c.y - H / 2)) \(f(c.x + W / 2)) \(f(c.y + H / 2))]/AP<</N \(ap) 0 R>>"
            if turn == 0 { widget += place } else {
                // O PDFKit não desenha campos em página girada: o carimbo vira uma anotação comum, coberta pela mesma assinatura.
                let mark = new(); put(mark, "<</Type/Annot/Subtype/Stamp/F 196/P \(pageID) \(raw.generation(pageID)) R\(place)>>"); marks.append(.ref(mark, 0)); widget += "/Rect[0 0 0 0]"
            }
        } else { widget += "/Rect[0 0 0 0]" }
        put(field, widget + ">>")
        page["Annots"] = .arr((raw.resolve(page["Annots"])?.array ?? []) + marks); put(pageID, O.dict(page).text)
        fields.append(.ref(field, 0)); form["Fields"] = .arr(fields); form["SigFlags"] = .num("3")
        if case .ref(let r, _)? = raw.catalog["AcroForm"] { put(r, O.dict(form).text) } else { var c = raw.catalog; c["AcroForm"] = .dict(form); put(root, O.dict(c).text) }

        // Espaço da assinatura: cadeia de certificados e folga.
        let room = key.chain.reduce(6000) { $0 + $1.count }, z = String(repeating: "0", count: room * 2), hole = "/ByteRange[" + String(repeating: " ", count: 46) + "]"
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.timeZone = TimeZone(identifier: "UTC"); df.dateFormat = "yyyyMMddHHmmss"
        put(sig, "<</Type/Sig/Filter/Adobe.PPKLite/SubFilter/ETSI.CAdES.detached/M(D:\(df.string(from: now))Z)/Name\(text(key.person))\(reason.isEmpty ? "" : "/Reason" + text(reason))\(hole)/Contents<\(z)>>>")

        var out = [UInt8](data); if out.last != 10 { out.append(10) }
        var offs: [(Int, Int)] = [], sigAt = 0
        for (n, b) in body { if n == sig { sigAt = out.count }; offs.append((n, out.count)); out += b }
        offs.sort { $0.0 < $1.0 }
        var t = raw.trailer.filter { ["Root", "Info", "ID"].contains($0.key) }; t["Prev"] = .num("\(raw.start)")
        let x = out.count
        if raw.streamed {
            let me = new(); offs.append((me, x)); t["Size"] = .num("\(next)")
            t["Type"] = .name("XRef"); t["W"] = .arr([.num("1"), .num("5"), .num("2")]); t["Index"] = .arr(offs.flatMap { [O.num("\($0.0)"), .num("1")] })
            let rows = offs.flatMap { n, o -> [UInt8] in [1] + (0..<5).map { UInt8(o >> (8 * (4 - $0)) & 255) } + [UInt8(raw.generation(n) >> 8 & 255), UInt8(raw.generation(n) & 255)] }
            t["Length"] = .num("\(rows.count)"); out += Array("\(me) 0 obj\n\(O.dict(t).text)\nstream\n".utf8latin) + rows + Array("\nendstream\nendobj\n".utf8)
        } else {
            t["Size"] = .num("\(next)")
            out += Array("xref\n".utf8); for (n, o) in offs { out += Array("\(n) 1\n\(String(format: "%010d %05d", o, raw.generation(n))) n \n".utf8) }
            out += Array("trailer\n\(O.dict(t).text)\n".utf8latin)
        }
        out += Array("startxref\n\(x)\n%%EOF\n".utf8)

        let tail = Array("/Contents<".utf8), br = Array("/ByteRange[".utf8)
        func seek(_ p: [UInt8], _ s: Int) -> Int? { (s..<(out.count - p.count)).first { out[$0] == p[0] && out[$0..<($0 + p.count)].elementsEqual(p) } }
        guard let b = seek(br, sigAt), let c = seek(tail, b) else { throw PDFRaw.Failure.broken }
        let lo = c + tail.count - 1, hi = lo + room * 2 + 2, range = Array("0 \(lo) \(hi) \(out.count - hi)".utf8)
        out.replaceSubrange((b + br.count)..<(b + br.count + range.count), with: range)
        var h = SHA256(); h.update(data: out[0..<lo]); h.update(data: out[hi...])
        let cms = try key.cms(digest: Array(h.finalize())); guard cms.count <= room else { throw PDFRaw.Failure.broken }
        let hex = Array("0123456789abcdef".utf8); for (i, v) in cms.enumerated() { out[lo + 1 + i * 2] = hex[Int(v >> 4)]; out[lo + 2 + i * 2] = hex[Int(v & 15)] }
        let done = Data(out)
        // Confere o resultado antes de entregar.
        guard PDFDocument(data: done)?.pageCount == doc.pageCount, let r = verify(done).last, r.state == .intact, r.whole else { throw PDFEngine.Failure(L("A assinatura não passou na conferência. Nada foi gravado.")) }
        return done
    }

    private static func f(_ v: CGFloat) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(v)) }
    /// Texto do PDF em UTF‑16, que aceita qualquer acento.
    private static func text(_ s: String) -> String { "<FEFF" + s.utf16.map { String(format: "%04X", $0) }.joined() + ">" }
    private static func ansi(_ s: String) -> String { String(String.UnicodeScalarView((s.data(using: .windowsCP1252, allowLossyConversion: true) ?? Data()).flatMap { [40, 41, 92].contains($0) ? [UnicodeScalar(92), UnicodeScalar($0)] : [UnicodeScalar($0)] })) }
    private static func corner(_ k: Corner, _ b: CGRect, _ turn: Int, _ s: CGSize) -> CGPoint {
        let flip = turn == 90 || turn == 270, w = flip ? b.height : b.width, h = flip ? b.width : b.height, m: CGFloat = 28
        let x = k == .bottom ? w / 2 : k == .bottomLeft ? m + s.width / 2 : w - m - s.width / 2, y = k == .topRight ? h - m - s.height / 2 : m + s.height / 2
        switch turn { case 90: return CGPoint(x: b.minX + b.width - y, y: b.minY + x); case 180: return CGPoint(x: b.maxX - x, y: b.maxY - y); case 270: return CGPoint(x: b.minX + y, y: b.maxY - x); default: return CGPoint(x: b.minX + x, y: b.minY + y) }
    }
    private static func appearance(_ k: SigningKey, _ im: UIImage?, _ now: Date) -> (size: CGSize, code: [UInt8], image: (w: Int, h: Int, rgb: [UInt8], alpha: [UInt8])?) {
        let px = im.flatMap(pixels), left: CGFloat = px == nil ? 8 : 88, bold = UIFont(name: "Helvetica-Bold", size: 8.5) ?? .boldSystemFont(ofSize: 8.5)
        var lines = [""], room: CGFloat = 150
        for w in k.person.split(separator: " ") { let t = lines[lines.count - 1].isEmpty ? String(w) : lines[lines.count - 1] + " " + w; if (t as NSString).size(withAttributes: [.font: bold]).width > room, !lines[lines.count - 1].isEmpty, lines.count < 3 { lines.append(String(w)) } else { lines[lines.count - 1] = t } }
        room = max(130, lines.map { ($0 as NSString).size(withAttributes: [.font: bold]).width }.max() ?? 0)
        let H = CGFloat(34 + lines.count * 10), W = left + room + 8; var y = H - 13, c = "q 0.27 0.34 0.75 RG 0.6 w 0.4 0.4 \(f(W - 0.8)) \(f(H - 0.8)) re S Q\n"
        if let px { let s = min(76 / CGFloat(px.w), (H - 8) / CGFloat(px.h)), w = CGFloat(px.w) * s, h = CGFloat(px.h) * s; c += "q \(f(w)) 0 0 \(f(h)) \(f(6 + (76 - w) / 2)) \(f((H - h) / 2)) cm /Im Do Q\n" }
        func line(_ s: String, _ n: String, _ size: CGFloat, _ g: String) { c += "BT \(g) g /\(n) \(f(size)) Tf \(f(left)) \(f(y)) Td (\(ansi(s))) Tj ET\n"; y -= 10 }
        line(L("Assinado digitalmente por"), "F", 6.5, "0.35"); for l in lines { line(l, "B", 8.5, "0.1") }
        line(now.formatted(date: .numeric, time: .standard) + " " + (TimeZone.current.abbreviation(for: now) ?? ""), "F", 6.5, "0.35")
        return (CGSize(width: W, height: H), Array(c.utf8latin), px)
    }
    private static func pixels(_ im: UIImage) -> (w: Int, h: Int, rgb: [UInt8], alpha: [UInt8])? {
        guard let cg = im.cgImage else { return nil }
        let s = min(1, 700 / CGFloat(max(cg.width, cg.height))), w = max(1, Int(CGFloat(cg.width) * s)), h = max(1, Int(CGFloat(cg.height) * s)); var b = [UInt8](repeating: 0, count: w * h * 4)
        guard b.withUnsafeMutableBytes({ p -> Bool in guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }; c.interpolationQuality = .high; c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)); return true }) else { return nil }
        var rgb = [UInt8](repeating: 0, count: w * h * 3), a = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { let v = Int(b[i * 4 + 3]); a[i] = UInt8(v); if v > 0 { for j in 0..<3 { rgb[i * 3 + j] = UInt8(min(255, Int(b[i * 4 + j]) * 255 / v)) } } }
        return (w, h, rgb, a)
    }

    // MARK: Conferência

    struct Report: Identifiable, Equatable {
        enum State { case intact, broken, unknown }
        let id: String, signer: String, issuer: String, date: Date?, state: State
        /// Cobre o arquivo inteiro: nada foi acrescentado depois.
        let whole: Bool
    }
    static func signed(_ u: URL) -> Bool { guard let d = try? Data(contentsOf: u, options: .mappedIfSafe) else { return false }; return d.range(of: Data("/ByteRange".utf8)) != nil }
    static func verify(_ data: Data) -> [Report] {
        guard let raw = try? PDFRaw(data) else { return [] }
        return raw.signatures.map { name, v in
            let when = raw.resolve(v["M"]).flatMap { date($0.string) }
            func fail(_ s: Report.State, _ who: String = "", _ by: String = "") -> Report { Report(id: name, signer: who.isEmpty ? raw.resolve(v["Name"])?.string ?? "" : who, issuer: by, date: when, state: s, whole: false) }
            guard let r = raw.resolve(v["ByteRange"])?.array?.compactMap(\.int), r.count == 4, r[0] == 0, r[1] > 0, r[2] > r[1], r[3] >= 0, r[2] + r[3] <= raw.d.count, let c = raw.resolve(v["Contents"])?.bytes else { return fail(.broken) }
            guard let sd = DER(c)?.kids.last?.kids.first?.kids, let certs = sd.first(where: { $0.tag == 0xA0 })?.kids, let si = sd.last?.kids.first?.kids, si.count >= 5 else { return fail(.unknown) }
            guard let leaf = certs.first(where: { let i = CertInfo($0.all); return i != nil && i?.serial == si[1].kids.last?.all && i?.issuer == si[1].kids.first?.all }), let info = CertInfo(leaf.all), let cert = SecCertificateCreateWithData(nil, Data(leaf.all) as CFData), let key = SecCertificateCopyKey(cert) else { return fail(.unknown) }
            let who = ((SecCertificateCopySubjectSummary(cert) as String?) ?? "").replacingOccurrences(of: ":\\d+$", with: "", options: .regularExpression)
            guard let alg = si[2].kids.first?.all, let bits = ["2.16.840.1.101.3.4.2.1": 256, "2.16.840.1.101.3.4.2.2": 384, "2.16.840.1.101.3.4.2.3": 512, "1.3.14.3.2.26": 1].first(where: { DER.oid($0.key) == alg })?.value else { return fail(.unknown, who, info.issuerName) }
            func hash(_ p: [ArraySlice<UInt8>]) -> [UInt8] { func run<H: HashFunction>(_: H.Type) -> [UInt8] { var h = H(); p.forEach { h.update(data: $0) }; return Array(h.finalize()) }; switch bits { case 256: return run(SHA256.self); case 384: return run(SHA384.self); case 512: return run(SHA512.self); default: return run(Insecure.SHA1.self) } }
            let parts = [raw.d[0..<r[1]], raw.d[r[2]..<(r[2] + r[3])]]
            let hasAttrs = si[3].tag == 0xA0; let sigAlg = si[hasAttrs ? 4 : 3], sigVal = si[hasAttrs ? 5 : 4].bytes; var signedBytes = Data()
            if hasAttrs {
                guard let md = si[3].kids.first(where: { $0.kids.first?.all == DER.oid("1.2.840.113549.1.9.4") })?.kids.last?.kids.first?.bytes else { return fail(.unknown, who, info.issuerName) }
                guard md == hash(parts) else { return fail(.broken, who, info.issuerName) }
                var a = si[3].all; a[0] = 0x31; signedBytes = Data(a)
            } else { parts.forEach { signedBytes.append(contentsOf: $0) } }
            let rsa = (SecKeyCopyAttributes(key) as? [String: Any])?[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String, pss = sigAlg.kids.first?.all == DER.oid("1.2.840.113549.1.1.10")
            let how: SecKeyAlgorithm = switch bits { case 256: rsa ? pss ? .rsaSignatureMessagePSSSHA256 : .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256; case 384: rsa ? pss ? .rsaSignatureMessagePSSSHA384 : .rsaSignatureMessagePKCS1v15SHA384 : .ecdsaSignatureMessageX962SHA384; case 512: rsa ? pss ? .rsaSignatureMessagePSSSHA512 : .rsaSignatureMessagePKCS1v15SHA512 : .ecdsaSignatureMessageX962SHA512; default: rsa ? .rsaSignatureMessagePKCS1v15SHA1 : .ecdsaSignatureMessageX962SHA1 }
            let ok = SecKeyVerifySignature(key, how, signedBytes as CFData, Data(sigVal) as CFData, nil)
            // O vão entre os trechos só pode conter a própria assinatura.
            let gap = raw.d[r[1]] == 60 && raw.d[r[2] - 1] == 62 && raw.d[(r[1] + 1)..<(r[2] - 1)].allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
            return Report(id: name, signer: who, issuer: info.issuerName, date: when, state: ok && gap ? .intact : .broken, whole: r[2] + r[3] == raw.d.count)
        }
    }
    private static func date(_ s: String) -> Date? {
        let n = s.filter(\.isNumber); guard n.count >= 14 else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMddHHmmss"
        var z = 0; if let i = s.lastIndex(where: { "+-".contains($0) }) { let t = s[i...].filter(\.isNumber); z = ((Int(t.prefix(2)) ?? 0) * 3600 + (Int(t.dropFirst(2).prefix(2)) ?? 0) * 60) * (s[i] == "-" ? -1 : 1) }
        f.timeZone = TimeZone(secondsFromGMT: z); return f.date(from: String(n.prefix(14)))
    }
}
private extension String { /// Um byte por caractere: os textos já chegam no intervalo de 0 a 255.
    var utf8latin: [UInt8] { unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } } }
