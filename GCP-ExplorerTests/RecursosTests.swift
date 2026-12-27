import PDFKit
import XCTest
@testable import GCP_Explorer

/// Compactados, FTP, assinatura digital, digitalização e mídia das pastas.
final class RecursosTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default
    override func setUpWithError() throws { dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath(); try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? fm.removeItem(at: dir) }
    private func put(_ n: String, _ b64: String) throws -> URL { let u = dir.appendingPathComponent(n); try Data(base64Encoded: b64)!.write(to: u); return u }

    // MARK: Compactados
    func testRAR() throws {
        let a = try put("a.rar", Fixo.rar4), o = dir.appendingPathComponent("o")
        XCTAssertEqual(try Archive.items(a).map(\.name), ["pasta/ola.txt", "dois.txt"]); try Archive.extract(a, to: o)
        XCTAssertEqual(try String(contentsOf: o.appendingPathComponent("pasta/ola.txt"), encoding: .utf8), String(repeating: "ola rar4\n", count: 50))
        // RAR5: acento preservado e caminho para fora da pasta ignorado.
        let b = try put("b.rar", Fixo.rar5), p = dir.appendingPathComponent("p"); try Archive.extract(b, to: p)
        XCTAssertEqual(try String(contentsOf: p.appendingPathComponent("ação/olá.txt"), encoding: .utf8), String(repeating: "olá rar5\n", count: 50))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("fora.txt").path)); XCTAssertEqual(try Archive.items(b).count, 1)
    }
    func testSeteZipEZipComSenha() throws {
        let s = dir.appendingPathComponent("Relatório"); try fm.createDirectory(at: s, withIntermediateDirectories: true); var big = Data(count: 900_000); for i in stride(from: 0, to: big.count, by: 5) { big[i] = UInt8(truncatingIfNeeded: i &* 13) }
        try big.write(to: s.appendingPathComponent("dados.bin")); try Data("olá".utf8).write(to: s.appendingPathComponent("maçã.txt"))
        for f in [Archive.Format.sevenZip, .zipSecret] {
            let z = dir.appendingPathComponent("x." + f.ext), o = dir.appendingPathComponent("o" + f.rawValue); try? fm.removeItem(at: z)
            try Archive.create([s], to: z, format: f, password: "abcd1234"); XCTAssertEqual(try Archive.items(z).filter { !$0.isFolder }.count, 2)
            try Archive.extract(z, to: o, password: "abcd1234", only: ["Relatório/dados.bin"]); XCTAssertEqual(try Data(contentsOf: o.appendingPathComponent("Relatório/dados.bin")), big); XCTAssertFalse(fm.fileExists(atPath: o.appendingPathComponent("Relatório/maçã.txt").path))
            if f == .zipSecret { XCTAssertThrowsError(try Archive.extract(z, to: dir.appendingPathComponent("n1"))) { XCTAssertEqual("\($0)", "password") }; XCTAssertThrowsError(try Archive.extract(z, to: dir.appendingPathComponent("n2"), password: "errada")) { XCTAssertEqual("\($0)", "password") } }
            try? fm.removeItem(atPath: NSTemporaryDirectory() + "conferir." + f.rawValue); try fm.copyItem(atPath: z.path, toPath: NSTemporaryDirectory() + "conferir." + f.rawValue)
        }
        let bad = dir.appendingPathComponent("r.7z"); try Data(repeating: 9, count: 800).write(to: bad); XCTAssertThrowsError(try Archive.items(bad))
    }

    // MARK: FTP
    func testFTP() async throws { try await ftp(8021) }
    func testFTPAntigo() async throws { try await ftp(8022) }
    private func ftp(_ port: Int) async throws {
        let base = try XCTUnwrap(FTPSource.address("127.0.0.1:\(port)")), s = FTPSource(id: "f", title: "F", base: base, user: "teste", password: "segredo")
        do { _ = try await s.list(s.root) } catch let e as URLError { throw XCTSkip("servidor de teste desligado: \(e)") } catch { if "\(error)".contains("refused") || "\(error)".contains("61") { throw XCTSkip("servidor de teste desligado") }; throw error }
        for e in try await s.list(s.root) { try await s.remove(e) }
        let f = try await s.makeFolder("Notas de março", in: s.root), u = dir.appendingPathComponent("a.bin"); var big = Data(count: 1_500_000); big[77] = 9; try big.write(to: u)
        try await s.store(u, name: "ação 1.bin", in: f, replacing: nil, progress: { _ in })
        var l = try await s.list(f); XCTAssertEqual(l.map(\.name), ["ação 1.bin"]); XCTAssertEqual(l[0].size, 1_500_000); XCTAssertLessThan(abs(l[0].modified?.timeIntervalSinceNow ?? 9e9), 90_000)
        let v = dir.appendingPathComponent("v.bin"); try await s.fetch(l[0], to: v, progress: { _ in }); XCTAssertEqual(try Data(contentsOf: v), big)
        try Data("novo".utf8).write(to: u); try await s.store(u, name: l[0].name, in: f, replacing: l[0], progress: { _ in }); l = try await s.list(f); XCTAssertEqual(l.map(\.size), [4])
        try await s.rename(l[0], to: "b.txt"); l = try await s.list(f); XCTAssertEqual(l.map(\.name), ["b.txt"]); try await s.move(l[0], to: s.root, name: "b.txt")
        let r = try await s.list(s.root); XCTAssertEqual(Set(r.map(\.name)), ["Notas de março", "b.txt"]); for e in r { try await s.remove(e) }; let end = try await s.list(s.root); XCTAssertTrue(end.isEmpty)
        do { _ = try await FTPSource(id: "x", title: "", base: base, user: "teste", password: "errada").list(s.root); XCTFail() } catch { XCTAssertTrue(error is LoginFailure) }
        do { _ = try await s.makeFolder("a\r\nDELE x", in: s.root); XCTFail() } catch {}
    }
    func testListagensFTP() {
        let u = FTPLine.list("total 2\r\ndrwxr-xr-x 2 u g 4096 Jan 05 2024 Minha pasta\r\n-rw-r--r-- 1 u g 12 Jan 05 2024 a  b.txt\r\n"); XCTAssertEqual(u.map(\.name), ["Minha pasta", "a  b.txt"]); XCTAssertEqual(u.map(\.folder), [true, false])
        let w = FTPLine.list("01-05-24 03:20PM <DIR> Docs\r\n01-05-24 03:20PM 55 x y.pdf\r\n"); XCTAssertEqual(w.map(\.name), ["Docs", "x y.pdf"]); XCTAssertEqual(w[1].size, 55); XCTAssertNil(FTPSource.address("http://a"))
    }

    // MARK: Assinatura digital
    private func key(_ b: String = Fixo.pfx) throws -> SigningKey { try SigningKey(Data(base64Encoded: b)!, password: "teste") }
    private func simple() -> Data { UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { c in for i in 1...2 { c.beginPage(); ("Contrato \(i)" as NSString).draw(at: CGPoint(x: 60, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 20)]) } } }
    func testCertificado() throws {
        let k = try key(); XCTAssertEqual(k.person, "JOAO DA SILVA TESTE"); XCTAssertEqual(k.issuer, "AC Teste GCP"); XCTAssertEqual(k.chain.count, 2); XCTAssertNoThrow(try k.check()); for f in [Fixo.pfx, Fixo.pfxNovo] { let r = try PKCS12.read([UInt8](Data(base64Encoded: f)!), password: "teste"); XCTAssertEqual(r.others.count, 1); XCTAssertThrowsError(try PKCS12.read([UInt8](Data(base64Encoded: f)!), password: "x")) }
        let n = try key(Fixo.pfxNovo); XCTAssertEqual(n.leaf, k.leaf); XCTAssertEqual(PDFSigner.verify(try PDFSigner.sign(simple(), key: n, stamp: nil)).first?.state, .intact)
        XCTAssertThrowsError(try SigningKey(Data(base64Encoded: Fixo.pfx)!, password: "errada")) { XCTAssertEqual($0.localizedDescription, SigningKey.Failure.password.localizedDescription) }
        XCTAssertThrowsError(try PDFSigner.sign(simple(), key: k, stamp: nil, now: Date(timeIntervalSinceNow: 9e9))); XCTAssertThrowsError(try SigningKey(Data([1, 2, 3]), password: "x"))
    }
    func testAssinaDuasVezesEDetectaAlteracao() throws {
        let k = try key(), im = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80)).image { c in UIColor.blue.setStroke(); let b = UIBezierPath(); b.lineWidth = 5; b.move(to: CGPoint(x: 5, y: 70)); b.addCurve(to: CGPoint(x: 195, y: 20), controlPoint1: CGPoint(x: 60, y: -40), controlPoint2: CGPoint(x: 120, y: 140)); b.stroke() }
        for (n, base) in [("comum", simple()), ("moderno", Data(base64Encoded: Fixo.pdf)!)] {
            let a = try PDFSigner.sign(base, key: k, stamp: .init(page: 0, center: nil, image: im), reason: "Aprovação"); XCTAssertEqual(a.prefix(base.count), base, "o original não pode mudar")
            let b = try PDFSigner.sign(a, key: k, stamp: .init(page: .max, center: CGPoint(x: 200, y: 300), image: nil, corner: .bottom)); let r = PDFSigner.verify(b)
            XCTAssertEqual(r.map(\.state), [.intact, .intact], n); XCTAssertEqual(r.map(\.whole), [false, true]); XCTAssertEqual(r[0].signer, "JOAO DA SILVA TESTE"); XCTAssertLessThan(abs(r[0].date!.timeIntervalSinceNow), 60)
            var bad = b; bad[20] ^= 1; if PDFDocument(data: bad) != nil { XCTAssertFalse(PDFSigner.verify(bad).contains { $0.state == .intact }) }
            XCTAssertEqual(PDFDocument(data: b)?.page(at: 0)?.annotations.filter { $0.type == "Widget" }.count, 1); let i = try PDFSigner.sign(base, key: k, stamp: nil); XCTAssertEqual(PDFSigner.verify(i).first?.state, .intact)
            try b.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "assinado-\(n).pdf"))
            let q = PDFDocument(data: b)!; for p in 0..<2 { try q.page(at: p)!.thumbnail(of: CGSize(width: 900, height: 900), for: .cropBox).pngData()!.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "assinado-\(n)-\(p).png")) }
        }
    }
    func testPDFComSenhaNaoEAssinado() throws { let u = dir.appendingPathComponent("s.pdf"); PDFDocument(data: simple())!.write(to: u, withOptions: [.userPasswordOption: "a", .ownerPasswordOption: "b"]); XCTAssertThrowsError(try PDFSigner.sign(Data(contentsOf: u), key: key(), stamp: nil)) }
    func testLimpaFotoDeAssinatura() throws {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; let im = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: f).image { c in UIColor(white: 0.86, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 900, height: 600)); UIColor(red: 0.1, green: 0.1, blue: 0.5, alpha: 1).setFill(); c.fill(CGRect(x: 300, y: 250, width: 200, height: 40)) }
        let o = try XCTUnwrap(SignatureBank.clean(im)?.cgImage); XCTAssertEqual(o.width, 208, accuracy: 4); XCTAssertEqual(o.height, 48, accuracy: 4)
        XCTAssertNil(SignatureBank.clean(UIGraphicsImageRenderer(size: CGSize(width: 90, height: 60), format: f).image { c in UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 90, height: 60)) }))
    }

    // MARK: Digitalização
    func testDigitalizacao() throws {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 1500, height: 2000), format: f).image { c in
            UIColor(red: 0.28, green: 0.2, blue: 0.15, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 1500, height: 2000))
            let g = c.cgContext, q = [CGPoint(x: 260, y: 300), CGPoint(x: 1240, y: 380), CGPoint(x: 1180, y: 1700), CGPoint(x: 200, y: 1620)]; g.addLines(between: q); g.closePath(); g.setFillColor(UIColor(white: 0.9, alpha: 1).cgColor); g.fillPath()
            g.translateBy(x: 330, y: 420); g.rotate(by: 0.08); for i in 0..<14 { ("Contrato de prestação linha \(i)" as NSString).draw(at: CGPoint(x: 0, y: i * 80), withAttributes: [.font: UIFont.systemFont(ofSize: 40), .foregroundColor: UIColor.black]) }
        }
        try photo.jpegData(compressionQuality: 0.9)!.write(to: dir.appendingPathComponent("f.jpg")); let cg = try XCTUnwrap(ScanEngine.load(dir.appendingPathComponent("f.jpg"), 2400))
        let q = try XCTUnwrap(ScanEngine.detect(cg), "página não encontrada"); XCTAssertEqual(q.tl.x, 260.0 / 1500, accuracy: 0.04); XCTAssertEqual(q.br.y, 1700.0 / 2000, accuracy: 0.04)
        for k in ScanFilter.allCases { var p = ScanPage(file: "f.jpg"); p.quad = q; p.filter = k; let im = try XCTUnwrap(ScanEngine.render(p, cg), k.rawValue); XCTAssertGreaterThan(im.size.height, im.size.width); try im.jpegData(compressionQuality: 0.7)!.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "scan-\(k.rawValue).jpg")) }
        var p = ScanPage(file: "f.jpg"); p.quad = q; let u = dir.appendingPathComponent("o.pdf"); try ScanEngine.pdf([p, p, p], in: dir, to: u, layout: .a4, quality: 1, ocr: false) { _ in }
        let d = try XCTUnwrap(PDFDocument(url: u)); XCTAssertEqual(d.pageCount, 3); XCTAssertEqual(d.page(at: 0)!.bounds(for: .mediaBox).width, 595, accuracy: 2)
    }

    // MARK: Mídia das pastas e assistente
    @MainActor func testMidiaDaPastaVoltaParaAPasta() throws {
        let s = Places.shared.app, base = s.url("Teste mídia"); try? fm.removeItem(at: base); try fm.createDirectory(at: base, withIntermediateDirectories: true); defer { try? fm.removeItem(at: base) }
        let u = base.appendingPathComponent("foto.jpg"), im = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { c in UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 40, height: 30)) }; try im.jpegData(compressionQuality: 1)!.write(to: u)
        let e = try XCTUnwrap(s.entry(u, parent: "Teste mídia")), lib = MediaLibrary.shared, n = lib.items.count, i = try XCTUnwrap(lib.open(u, e)); XCTAssertEqual(lib.file(for: i).path, u.path); XCTAssertEqual(lib.item(i.id)?.originalName, "foto.jpg"); XCTAssertGreaterThan(lib.details(for: i).width ?? 0, 0)
        let t = dir.appendingPathComponent("r.png"); try im.pngData()!.write(to: t); let r = try lib.addExport(t, name: "foto editada.png", from: i)
        XCTAssertTrue(fm.fileExists(atPath: base.appendingPathComponent("foto editada.png").path)); XCTAssertEqual(lib.items.count, n, "não pode entrar na biblioteca"); XCTAssertEqual(r.originalName, "foto editada.png"); XCTAssertEqual(try Data(contentsOf: u), try im.jpegData(compressionQuality: 1)!)
    }
    /// Tocar em foto ou música na pasta precisa abrir o visualizador do app, e não o do sistema.
    @MainActor func testMidiaDaPastaAbreNoVisualizador() throws {
        let s = Places.shared.app, base = s.url("Teste abrir"), app = AppState.shared, ex = Explorer.shared; try? fm.removeItem(at: base); try fm.createDirectory(at: base, withIntermediateDirectories: true); defer { try? fm.removeItem(at: base); app.viewing = nil; app.showPlayer = false }
        let im = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { c in UIColor.blue.setFill(); c.fill(CGRect(x: 0, y: 0, width: 40, height: 30)) }
        let l = try ["a.jpg", "b.jpg"].map { n in let u = base.appendingPathComponent(n); try im.jpegData(compressionQuality: 0.9)!.write(to: u); return try XCTUnwrap(s.entry(u, parent: "Teste abrir")) }
        app.viewing = nil; ex.screen = nil; ex.open(l[1], among: l)
        XCTAssertEqual(app.viewing?.originalName, "b.jpg"); XCTAssertEqual(app.loose.map(\.originalName), ["a.jpg", "b.jpg"]); XCTAssertNil(ex.screen)
    }
    @MainActor func testFerramentasPorTipo() {
        func e(_ n: String, _ folder: Bool = false) -> FileEntry { FileEntry(source: "a", path: n, name: n, isFolder: folder) }
        func ids(_ l: [FileEntry]) -> Set<String> { Set(QuickTool.matching(l).map(\.id)) }
        XCTAssertTrue(ids([e("a.pdf")]).isSuperset(of: ["sign", "cert", "pdf.compress", "ai"])); XCTAssertTrue(ids([e("a.pdf"), e("b.pdf")]).contains("pdf.merge")); XCTAssertFalse(ids([e("a.pdf")]).contains("pdf.merge"))
        XCTAssertTrue(ids([e("a.mp3")]).contains("audio.edit")); XCTAssertTrue(ids([e("a.rar")]).contains("unzip")); XCTAssertTrue(ids([e("a.jpg")]).isSuperset(of: ["photo", "pdf.images"])); XCTAssertEqual(ids([e("p", true)]), ["zip"]); XCTAssertEqual(Set(QuickTool.list.map(\.id)).count, QuickTool.list.count)
        for i in PinnedTools.standard { XCTAssertTrue(QuickTool.list.contains { $0.id == i }, i) }
        for t in QuickTool.list { XCTAssertNotNil(UIImage(systemName: t.icon), t.icon) }
    }
    func testLeituraDeDocumentos() throws {
        XCTAssertEqual(DocText.strip("<p>Olá &amp; tchau</p><script>x</script><p>2</p>"), "Olá & tchau\n2"); let u = dir.appendingPathComponent("a.pdf"); try simple().write(to: u); XCTAssertTrue(try DocText.read(u).contains("Contrato 1"))
        let w = dir.appendingPathComponent("word"); try fm.createDirectory(at: w, withIntermediateDirectories: true); try Data("<w:document><w:p><w:t>Cláusula 1</w:t></w:p></w:document>".utf8).write(to: w.appendingPathComponent("document.xml")); let d = dir.appendingPathComponent("a.docx"); try ZipArchive.create([w], to: d); XCTAssertEqual(try DocText.read(d), "Cláusula 1")
    }
    func testModelosIndicados() {
        func m(_ i: String) -> AIClient.Model { .init(id: i) }
        XCTAssertEqual(AIClient.rank("gemini", [m("gemini-2.5-flash"), m("gemini-3-pro"), m("text-embedding-004")]).first, "gemini-3-pro"); XCTAssertGreaterThan(AIClient.tier("claude-opus-4"), AIClient.tier("claude-haiku-4"))
    }
}
/// Arquivos de teste. O certificado é fictício e só serve aqui.
private enum Fixo {
    static let rar4 = "UmFyIRoHAM+QcwAADQAAAAAAAABsFnQAgC0AwgEAAMIBAAAD8CLlBQAAIVoUMA0A7QEAAHBhc3RhL29sYS50eHRvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApvbGEgcmFyNApp0XQAgCgAAQAAAAEAAAADDb7VGgAAIVoUMAgA7QEAAGRvaXMudHh0MsQ9ewBABwA="
    static let rar5 = "UmFyIRoHAQDFGjMyAwEAAGw0DeofAgL0AwT0A6QDNS5p1QABD2HDp8Ojby9vbMOhLnR4dG9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKb2zDoSByYXI1Cm9sw6EgcmFyNQpvbMOhIHJhcjUKKSd+qBkCAgEEAaQDgxbcjAABCy4uL2ZvcmEudHh0eBmyOjUDBQAA"
    static let pdf = "JVBERi0xLjUKJeLjz9MKNSAwIG9iago8PC9MZW5ndGggNDk+PgpzdHJlYW0KQlQgL0YgMjQgVGYgODAgNzAwIFRkIChDb250cmF0byAoZGUpIHRlc3RlKSBUaiBFVAplbmRzdHJlYW0KZW5kb2JqCjcgMCBvYmoKPDwvVHlwZS9PYmpTdG0vTiA1L0ZpcnN0IDI2L0ZpbHRlci9GbGF0ZURlY29kZS9MZW5ndGggMTkwPj4Kc3RyZWFtCniclY/BCsIwDIZfJW+Qrtt0AxmoIIIIMr0ND3WGMZBV1kz07U0m7OBBsIeUfH/+9G8EBizEBmLIE0ggmmcwA2tnsFjg6XUnXDt2N9/gwTUUZNZAWRSTOlLctddQxSqJWeoZ137oGCzu6dq6lX9WRniap5Al9vzll9KTTqsVS8+OCXIjOzoWHiD9CBT80NcUxLsRSS9JPObRM+1UEY/DhbVREuHKBRrxlm4P4rZ2PzP89TIuu85zqPRbbw9kYrMKZW5kc3RyZWFtCmVuZG9iago4IDAgb2JqCjw8L1R5cGUvWFJlZi9TaXplIDkvV1sxIDIgMV0vUm9vdCAxIDAgUi9GaWx0ZXIvRmxhdGVEZWNvZGUvRGVjb2RlUGFybXM8PC9QcmVkaWN0b3IgMTIvQ29sdW1ucyA0Pj4vTGVuZ3RoIDQwPj4Kc3RyZWFtCnicY2IAAiYmBnYGJiCDEYn4z8Dxl4mR4QcLkJX5h4mBUZoBAESkBaAKZW5kc3RyZWFtCmVuZG9iagpzdGFydHhyZWYKMzk1CiUlRU9GCg=="
    static let pfx = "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"
    static let pfxNovo = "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"
}
