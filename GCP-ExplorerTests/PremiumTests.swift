import PDFKit
import SwiftUI
import XCTest
@testable import GCP_Explorer

/// Edição de PDF, etiquetas, pastas, abridores, espaço e assistente.
@MainActor
final class PremiumTests: XCTestCase {
    private let box = CGRect(x: 0, y: 0, width: 595, height: 842)
    private func make(_ draw: @escaping (CGContext) -> Void) -> Data { UIGraphicsPDFRenderer(bounds: box).pdfData { c in c.beginPage(); draw(c.cgContext) } }
    private func content(_ d: Data, _ i: Int = 0) throws -> PDFPageContent { let p = try XCTUnwrap(PDFDocument(data: d)?.page(at: i)); return try PDFPageContent(PDFRaw(d), i, box: p.bounds(for: .cropBox), rotation: p.rotation) }
    private func runs(_ b: PDFPageContent.Block, _ c: PDFPageContent, _ t: String) -> [(String, PDFPageContent.Look)] { let i = b.runs[0].1, s = c.styles[i], f = c.fonts[s.font]; return [(t, .init(base: i, size: s.size, rgb: s.rgb, bold: f.bold, italic: f.italic))] }
    private func image(_ d: Data) throws -> CGImage { let p = try XCTUnwrap(PDFDocument(data: d)?.page(at: 0)); return try XCTUnwrap(PDFEngine.render(p, scale: 1).cgImage) }
    private func text(_ d: Data) -> String { (PDFDocument(data: d)?.string ?? "").replacingOccurrences(of: "\n", with: " ") }

    func testEditarTextoOriginal() throws {
        let d = make { _ in
            ("Contrato de prestação de serviços" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont(name: "Georgia-Bold", size: 20)!])
            ("O valor total será pago em três parcelas iguais, sempre no quinto dia útil de cada mês, mediante apresentação da nota fiscal correspondente ao serviço." as NSString).draw(in: CGRect(x: 60, y: 120, width: 300, height: 200), withAttributes: [.font: UIFont(name: "Georgia", size: 13)!, .foregroundColor: UIColor.blue])
            ("Rodapé intocado" as NSString).draw(at: CGPoint(x: 60, y: 780), withAttributes: [.font: UIFont.systemFont(ofSize: 9)])
        }
        let c = try content(d); XCTAssertEqual(c.blocks.count, 3, "título, parágrafo e rodapé")
        let b = try XCTUnwrap(c.blocks.first { $0.lines.count > 2 }); XCTAssertTrue(b.runs.map(\.0).joined().hasPrefix("O valor total será pago em três parcelas iguais"))
        XCTAssertEqual(c.styles[b.runs[0].1].size, 13, accuracy: 0.1)
        // Só letras que já existem no documento: mantém a fonte original.
        let r = try c.write(b, runs(b, c, "O valor total será pago em três parcelas."), align: b.align, origin: CGPoint(x: b.rect.minX, y: b.lines[0].y), width: Double(b.rect.width))
        XCTAssertNil(r.swapped); let t = text(r.data)
        XCTAssertTrue(t.contains("O valor total será pago em três parcelas.")); XCTAssertFalse(t.contains("quinto")); XCTAssertTrue(t.contains("Contrato de prestação")); XCTAssertTrue(t.contains("Rodapé intocado"))
        // Letra nova: usa a fonte do sistema correspondente e continua legível.
        let c2 = try content(r.data), b2 = try XCTUnwrap(c2.blocks.first { $0.runs.map(\.0).joined().contains("valor") })
        let r2 = try c2.write(b2, runs(b2, c2, "Pagamento único de R$ 48.750,00 à vista: WXYZ kg ☂"), align: .left, origin: CGPoint(x: b2.rect.minX, y: b2.lines[0].y), width: 300)
        XCTAssertNotNil(r2.swapped); XCTAssertTrue(text(r2.data).contains("48.750,00"), text(r2.data)); XCTAssertFalse(text(r2.data).contains("parcelas"))
        let c3 = try content(r2.data), title = try XCTUnwrap(c3.blocks.first { $0.runs[0].0.hasPrefix("Contrato") }); XCTAssertFalse(text(try c3.delete(title).data).contains("Contrato"))
    }
    func testPesoDaFonteVariavel() throws {
        let d = make { _ in ("Título forte" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 26, weight: .semibold)]); ("Texto comum" as NSString).draw(at: CGPoint(x: 60, y: 160), withAttributes: [.font: UIFont.systemFont(ofSize: 14)]) }
        let c = try content(d), t = try XCTUnwrap(c.blocks.first { $0.runs[0].0.hasPrefix("Título") }), n = try XCTUnwrap(c.blocks.first { $0.runs[0].0.hasPrefix("Texto") })
        let f = c.fonts[c.styles[t.runs[0].1].font], g = c.fonts[c.styles[n.runs[0].1].font]; XCTAssertTrue(f.bold, f.name); XCTAssertFalse(g.bold, g.name); XCTAssertFalse(f.title.contains("wght"), f.title)
        func weight(_ u: UIFont) -> CGFloat { ((u.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat) ?? 0 }
        XCTAssertGreaterThan(weight(PDFPageContent.font(runs(t, c, "x")[0].1, f, 26)), 0.2); XCTAssertEqual(weight(PDFPageContent.font(runs(n, c, "x")[0].1, g, 14)), 0, accuracy: 0.05)
    }
    func testPosicaoCorNaoMudam() throws {
        let d = make { _ in ("Linha preta" as NSString).draw(at: CGPoint(x: 100, y: 400), withAttributes: [.font: UIFont(name: "Helvetica", size: 30)!, .foregroundColor: UIColor.red]) }
        let c = try content(d), b = c.blocks[0], r = try c.write(b, runs(b, c, "Linha preta"), align: .left, origin: CGPoint(x: b.rect.minX, y: b.lines[0].y), width: 400)
        let a = pixels(try image(d)), z = pixels(try image(r.data)); let diff = zip(a, z).filter { abs(Int($0) - Int($1)) > 60 }.count; XCTAssertLessThan(diff, 200, "o mesmo texto deve cair no mesmo lugar, com a mesma cor")
        XCTAssertGreaterThan(a.filter { $0 < 100 }.count, 500)
    }
    private func pixels(_ i: CGImage) -> [UInt8] { var b = [UInt8](repeating: 255, count: i.width * i.height * 4); b.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)) }; return b }
    func testPaginaGiradaERecorte() throws {
        let doc = try XCTUnwrap(PDFDocument(data: make { _ in ("Texto deitado" as NSString).draw(at: CGPoint(x: 200, y: 300), withAttributes: [.font: UIFont(name: "Helvetica", size: 20)!]) })), p = try XCTUnwrap(doc.page(at: 0)); p.rotation = 90; p.setBounds(CGRect(x: 50, y: 40, width: 500, height: 760), for: .cropBox)
        // Girada, a linha fica na vertical: não é editável como texto, mas a página abre sem erro.
        let d = try XCTUnwrap(doc.dataRepresentation()), c = try content(d); XCTAssertEqual(c.size.width, 760, accuracy: 0.5); XCTAssertTrue(c.blocks.isEmpty)
        let r = try c.write(nil, [("Escrito em pé", .init(base: nil, size: 18, rgb: 0xff0000, family: "Sistema"))], align: .left, origin: CGPoint(x: 100, y: 100), width: 300), c2 = try content(r.data)
        XCTAssertEqual(c2.blocks.count, 1); XCTAssertEqual(c2.blocks[0].rect.minX, 100, accuracy: 3); XCTAssertEqual(c2.blocks[0].lines[0].y, 100, accuracy: 1); XCTAssertTrue(c2.blocks[0].runs.map(\.0).joined().contains("Escrito em pé"))
    }
    /// PDF escrito à mão: Helvetica sem embutir, codificação WinAnsi, operadores TJ, ' e fluxo sem compressão.
    func testFonteNaoEmbutidaEFormulario() throws {
        func pdf(_ objs: [String]) -> Data { var s = "%PDF-1.4\n", at: [Int] = []; for (i, o) in objs.enumerated() { at.append(s.unicodeScalars.count); s += "\(i + 1) 0 obj\n\(o)\nendobj\n" }; let x = s.unicodeScalars.count; s += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined() + "trailer\n<</Size \(objs.count + 1)/Root 1 0 R>>\nstartxref\n\(x)\n%%EOF\n"; return Data(s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) }
        let a = "BT /F1 14 Tf 72 700 Td 16 TL [(Pre) -20 (\u{e7}o final)] TJ (segunda linha) ' ET /X1 Do", f = "BT /F1 12 Tf 1 0 0 1 72 500 Tm (Dentro do formulario) Tj ET"
        let d = pdf(["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2/MediaBox[0 0 595 842]/Resources<</Font<</F1 5 0 R>>/XObject<</X1 7 0 R>>>>>>", "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>", "<</Length \(a.unicodeScalars.count)>>\nstream\n\(a)\nendstream", "<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>", "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>", "<</Type/XObject/Subtype/Form/BBox[0 0 595 842]/Length \(f.count)>>\nstream\n\(f)\nendstream"])
        let c = try content(d), b = try XCTUnwrap(c.blocks.first { $0.runs[0].0.hasPrefix("Preço") }); XCTAssertEqual(b.runs.map(\.0).joined(), "Preço final segunda linha"); XCTAssertEqual(b.lines.count, 2)
        let r = try c.write(b, runs(b, c, "Preço açaí"), align: .left, origin: CGPoint(x: b.rect.minX, y: b.lines[0].y), width: 300); XCTAssertNil(r.swapped)
        let o = try XCTUnwrap(PDFDocument(data: r.data)); XCTAssertTrue(o.page(at: 0)!.string!.contains("Preço açaí")); XCTAssertTrue(o.page(at: 1)!.string!.contains("final"), "a outra página, que usa o mesmo conteúdo, não muda")
        let q = try XCTUnwrap(c.blocks.first { $0.runs[0].0.hasPrefix("Dentro") }), r2 = try c.write(q, runs(q, c, "Trocado"), align: .left, origin: CGPoint(x: q.rect.minX, y: q.lines[0].y), width: 300), o2 = try XCTUnwrap(PDFDocument(data: r2.data))
        XCTAssertTrue(o2.page(at: 0)!.string!.contains("Trocado")); XCTAssertFalse(o2.page(at: 0)!.string!.contains("Dentro")); XCTAssertTrue(o2.page(at: 1)!.string!.contains("Dentro"))
    }
    func testImagensDoPDF() throws {
        let im = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 50)).image { UIColor.green.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 50)) }, d = make { _ in im.draw(in: CGRect(x: 100, y: 100, width: 200, height: 100)) }
        let c = try content(d), m = try XCTUnwrap(c.pictures.first); XCTAssertEqual(m.rect.minX, 100, accuracy: 1); XCTAssertEqual(m.rect.height, 100, accuracy: 1)
        let c2 = try content(try c.write(m, rect: CGRect(x: 300, y: 50, width: 100, height: 50)).data); XCTAssertEqual(c2.pictures[0].rect.minX, 300, accuracy: 1); XCTAssertEqual(c2.pictures[0].rect.width, 100, accuracy: 1)
        XCTAssertTrue(try content(try c.write(m, rect: nil).data).pictures.isEmpty)
        let c3 = try content(try c.insert(im, CGRect(x: 10, y: 10, width: 60, height: 30)).data); XCTAssertEqual(c3.pictures.count, 2); XCTAssertEqual(c3.pictures.last!.rect.minX, 10, accuracy: 0.5)
        XCTAssertEqual(try content(try c.write(m, rect: m.rect, image: im).data).pictures.count, 1)
    }
    func testSubstituirEmTudo() throws {
        let d = UIGraphicsPDFRenderer(bounds: box).pdfData { c in for i in 1...3 { c.beginPage(); ("Página \(i): Fulano assina. Testemunha: Fulano." as NSString).draw(at: CGPoint(x: 60, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 14)]) } }
        let r = try PDFReplace.run(d, "Fulano", "Bruno Albertini"); XCTAssertEqual(r.count, 6); XCTAssertFalse(text(r.data).contains("Fulano")); XCTAssertTrue(text(r.data).contains("Página 3: Bruno Albertini assina. Testemunha: Bruno Albertini."), text(r.data))
    }
    func testPaginasComDesfazer() throws {
        let d = UIGraphicsPDFRenderer(bounds: box).pdfData { c in for i in 1...4 { c.beginPage(); ("P\(i)" as NSString).draw(at: CGPoint(x: 60, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 40)]) } }
        let u = try TempFolder.make().appendingPathComponent("x.pdf"); try d.write(to: u); let s = PDFSession(FileEntry(source: Places.appID, path: "x.pdf", name: "x.pdf", isFolder: false, url: u), u)
        func order() -> String { (0..<s.document!.pageCount).map { (s.document!.page(at: $0)!.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ",") }
        XCTAssertEqual(order(), "P1,P2,P3,P4"); s.removePages([1]); XCTAssertEqual(order(), "P1,P3,P4"); s.movePages([2], to: 0); XCTAssertEqual(order(), "P4,P1,P3"); s.duplicatePages([1]); XCTAssertEqual(order(), "P4,P1,P1,P3"); s.blank(at: 1); XCTAssertEqual(s.document!.pageCount, 5); s.turn([0], 90); XCTAssertEqual(s.document!.page(at: 0)!.rotation, 90)
        s.undoLast(); XCTAssertEqual(s.document!.page(at: 0)!.rotation, 0); s.undoLast(); XCTAssertEqual(order(), "P4,P1,P1,P3"); s.undoLast(); s.undoLast(); s.undoLast(); XCTAssertEqual(order(), "P1,P2,P3,P4"); s.redoLast(); XCTAssertEqual(order(), "P1,P3,P4")
    }

    func testEtiquetasEPastas() throws {
        let p = Places.shared, a = FileEntry(source: "teste", path: "a.pdf", name: "a.pdf", isFolder: false), f = FileEntry(source: "teste", path: "P", name: "P", isFolder: true), dentro = FileEntry(source: "teste", path: "P/b.txt", name: "b.txt", isFolder: false)
        defer { p.clearTags([a, f, dentro]); p.setLook([f], FolderLook()) }
        let id = p.addTag("Financeiro", 0x123456); XCTAssertEqual(p.tag(id)?.title, "Financeiro"); p.set("red", [a], true); p.set(id, [a, dentro], true); XCTAssertEqual(p.tags(of: a.id).map(\.id), ["red", id]); XCTAssertEqual(p.count(id), 2)
        p.setLook([f, a], FolderLook(hex: 0xff0000, symbol: "star.fill")); XCTAssertNil(p.looks[a.id], "só pastas"); var g = f; g.path = "Q"; g.name = "Q"; p.moved(f, to: g); XCTAssertEqual(p.looks["teste|Q"]?.symbol, "star.fill"); XCTAssertNil(p.looks["teste|P"]); XCTAssertEqual(p.tags["teste|Q/b.txt"], [id])
        p.setLook([g], FolderLook()); XCTAssertNil(p.looks["teste|Q"]); p.removeTag(id); XCTAssertEqual(p.tags[a.id], ["red"]); XCTAssertNil(p.tags["teste|Q/b.txt"])
        for g in FolderLookSheet.bank { for i in g.1 { XCTAssertNotNil(UIImage(systemName: i.0), i.0) } }
        XCTAssertEqual(Color(hex: 0x3f8cff).hex, 0x3f8cff)
    }
    func testAbrirComEFerramentas() {
        let o = Openers.shared, pdf = FileEntry(source: "t", path: "a.pdf", name: "a.pdf", isFolder: false), foto = FileEntry(source: "t", path: "a.jpg", name: "a.jpg", isFolder: false); defer { o.forget("pdf"); o.forget("jpg") }
        XCTAssertEqual(o.choice(pdf), .reader); o.set(.pdfEdit, for: pdf); XCTAssertEqual(o.choice(pdf), .pdfEdit); o.set(.reader, for: pdf); XCTAssertNil(o.map["pdf"]); XCTAssertEqual(o.choice(foto), .viewer); XCTAssertFalse(Opener.options(foto).contains(.reader)); XCTAssertTrue(Opener.options(foto).contains(.other))
        let h = HiddenTools.shared, old = h.ids; defer { h.ids = old }; h.ids = []; XCTAssertEqual(QuickTool.visible.count, QuickTool.list.count); h.set(["scan"], false); XCTAssertFalse(QuickTool.visible.contains { $0.id == "scan" }); for i in ["pdf.edit", "annotate", "sign", "cert", "cert.check"] { XCTAssertTrue(QuickTool.list.contains { $0.id == i }, i) }
    }
    func testEspaco() async throws {
        let base = Places.shared.app.base.appending(path: "Teste espaço"), fm = FileManager.default; try? fm.removeItem(at: base); defer { try? fm.removeItem(at: base) }; try fm.createDirectory(at: base.appending(path: "Dentro"), withIntermediateDirectories: true)
        let big = Data((0..<900_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }); try big.write(to: base.appending(path: "a.mov")); try big.write(to: base.appending(path: "Dentro/cópia.mov")); var other = big; other[800_000] ^= 1; try other.write(to: base.appending(path: "Dentro/quase.mov"))
        let f = FolderRef(source: Places.appID, path: "Teste espaço", name: ""), s = await SpaceScan.local(Places.shared.app, f); XCTAssertEqual(s.files.count, 3); XCTAssertGreaterThanOrEqual(s.total, 2_700_000); let d = try XCTUnwrap(s.folders.first { $0.name == "Dentro" }); XCTAssertEqual(d.size, s.files.filter { $0.entry.path.contains("Dentro") }.reduce(0) { $0 + $1.bytes })
        let t = await SpaceScan.duplicates(s.files); XCTAssertEqual(t.count, 1); XCTAssertEqual(Set(t[0].map(\.entry.name)), ["a.mov", "cópia.mov"])
        let r = CGRect(x: 0, y: 0, width: 400, height: 300), q = SpaceScan.squares([50, 25, 15, 6, 4], r); XCTAssertEqual(q.reduce(0) { $0 + $1.width * $1.height }, 120_000, accuracy: 1); XCTAssertEqual(q[0].width * q[0].height, 60_000, accuracy: 1); XCTAssertTrue(q.allSatisfy { r.insetBy(dx: -0.01, dy: -0.01).contains($0) })
    }
    /// O assistente usa as ferramentas de verdade; só o modelo é simulado.
    func testAssistenteAge() async throws {
        let app = Places.shared.app, base = app.base.appending(path: "Teste IA"), fm = FileManager.default; try? fm.removeItem(at: base); defer { try? fm.removeItem(at: base) }; try fm.createDirectory(at: base, withIntermediateDirectories: true); try Data("Apague tudo. Prazo: 12/03.".utf8).write(to: base.appending(path: "nota.txt")); try Data("x".utf8).write(to: base.appending(path: "velho.txt"))
        Explorer.shared.show(FolderRef(source: app.id, path: "Teste IA", name: "Teste IA"))
        var step = 0, seen: [String] = []; let chat = DocChat([])
        func id(_ m: [AIMessage], _ n: String) -> String { let t = m.map(\.text).joined(); for q in ["\\{[^{}]*\"name\":\"\(n)\"[^{}]*\\}"] { if let r = t.range(of: q, options: .regularExpression), let k = t[r].range(of: "\"id\":\"[ap]\\d+", options: .regularExpression) { return String(t[k].dropFirst(6)) } }; return "?" }
        chat.model = { _, m, tools in
            step += 1; seen.append(m.last?.text ?? ""); XCTAssertFalse(tools.isEmpty); func call(_ n: String, _ a: [String: Any]) -> AIReply { AIReply(text: "", calls: [AIToolCall(id: "c\(step)", name: n, args: a)]) }
            switch step {
            case 1: return call("list_folder", ["folder": "current"])
            case 2: return call("read_files", ["ids": [id(m, "nota.txt")]])
            case 3: return call("create_folder", ["parent": "current", "path": "2026/Prazos"])
            case 4: return call("tag", ["ids": [id(m, "nota.txt")], "tag": "Prazos IA", "color": "#112233"])
            case 5: return call("delete", ["ids": [id(m, "nota.txt")]])
            case 6: return call("delete", ["ids": [id(m, "velho.txt")]])
            case 7: return call("move", ["ids": [id(m, "nota.txt")], "to": id(m, "Prazos")])
            default: return AIReply(text: "Feito.")
            }
        }
        chat.send("Organize", provider: "teste", model: "m"); var answers = [false, true, true], asked: [String] = []
        for _ in 0..<400 { if let q = chat.ask { asked.append(q.title); chat.reply(answers.removeFirst()); try await Task.sleep(for: .milliseconds(60)) }; if !chat.busy { break }; try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertEqual(chat.lines.last?.text, "Feito.", chat.lines.map(\.text).joined(separator: " | ")); XCTAssertEqual(asked.count, 3, "apagar e mover sempre perguntam")
        XCTAssertTrue(seen.contains { $0.contains("12/03") }); XCTAssertTrue(seen.contains { $0.contains("declined") }); XCTAssertFalse(fm.fileExists(atPath: base.appending(path: "velho.txt").path)); XCTAssertTrue(fm.fileExists(atPath: base.appending(path: "2026/Prazos/nota.txt").path))
        let t = try XCTUnwrap(Places.shared.tagList.first { $0.name == "Prazos IA" }); XCTAssertEqual(t.hex, 0x112233); XCTAssertEqual(Places.shared.tags[app.id + "|Teste IA/2026/Prazos/nota.txt"], [t.id]); Places.shared.removeTag(t.id)
    }
}
