import PDFKit
import XCTest
@testable import GCP_Explorer

final class ExplorerTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default
    override func setUpWithError() throws { dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath(); try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? fm.removeItem(at: dir) }

    private func pdf(_ n: String, pages: Int, word: String = "Contrato") throws -> URL {
        let u = dir.appendingPathComponent(n), b = CGRect(x: 0, y: 0, width: 595, height: 842)
        try UIGraphicsPDFRenderer(bounds: b).writePDF(to: u) { c in for i in 1...pages { c.beginPage(); ("\(word) folha \(i)" as NSString).draw(at: CGPoint(x: 60, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 20)]) } }
        return u
    }
    private func photo(_ n: String, _ s: CGFloat = 1600) throws -> URL {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let i = UIGraphicsImageRenderer(size: CGSize(width: s, height: s * 0.7), format: f).image { c in for k in 0..<400 { UIColor(hue: CGFloat(k % 37) / 37, saturation: 0.7, brightness: 0.9, alpha: 1).setFill(); c.fill(CGRect(x: CGFloat(k * 73 % Int(s)), y: CGFloat(k * 41 % Int(s * 0.7)), width: 90, height: 70)) } }
        let u = dir.appendingPathComponent(n); try i.jpegData(compressionQuality: 1)!.write(to: u); return u
    }

    // MARK: ZIP
    func testZipIdaEVolta() throws {
        let a = dir.appendingPathComponent("Pasta ção"); try fm.createDirectory(at: a.appendingPathComponent("vazia"), withIntermediateDirectories: true)
        var big = Data(count: 3_000_000); for i in stride(from: 0, to: big.count, by: 7) { big[i] = UInt8(truncatingIfNeeded: i &* 31) }
        try big.write(to: a.appendingPathComponent("grande.bin")); try Data().write(to: a.appendingPathComponent("zero.txt")); try Data("olá".utf8).write(to: a.appendingPathComponent("olá.txt"))
        let z = dir.appendingPathComponent("a.zip"), o = dir.appendingPathComponent("saida")
        try ZipArchive.create([a], to: z); XCTAssertEqual(try ZipArchive.items(z).count, 5)
        try ZipArchive.extract(z, to: o)
        XCTAssertEqual(try Data(contentsOf: o.appendingPathComponent("Pasta ção/grande.bin")), big)
        XCTAssertEqual(try String(contentsOf: o.appendingPathComponent("Pasta ção/olá.txt"), encoding: .utf8), "olá")
        XCTAssertTrue(fm.fileExists(atPath: o.appendingPathComponent("Pasta ção/vazia").path)); XCTAssertTrue(fm.fileExists(atPath: o.appendingPathComponent("Pasta ção/zero.txt").path))
        try fm.copyItem(at: z, to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conferir.zip").removingIfNeeded())
    }
    func testZipRecusaCaminhoPerigoso() {
        XCTAssertNil(ZipArchive.cleanPath("../fora.txt")); XCTAssertNil(ZipArchive.cleanPath("a/../../b")); XCTAssertNil(ZipArchive.cleanPath("__MACOSX/x")); XCTAssertEqual(ZipArchive.cleanPath("/a/./b"), ["a", "b"])
    }
    func testZipDanificado() throws {
        let u = dir.appendingPathComponent("x.zip"); try Data(repeating: 7, count: 500).write(to: u); XCTAssertThrowsError(try ZipArchive.items(u))
        let f = dir.appendingPathComponent("t.txt"); try Data(repeating: 65, count: 9000).write(to: f); let z = dir.appendingPathComponent("y.zip"); try ZipArchive.create([f], to: z)
        var d = try Data(contentsOf: z); d[60] ^= 0xff; try d.write(to: z); XCTAssertThrowsError(try ZipArchive.extract(z, to: dir.appendingPathComponent("o")))
    }

    // MARK: Nomes e pastas
    func testNomes() {
        XCTAssertEqual(FileNames.free("Nota.txt", taken: ["nota.txt", "Nota 2.txt"]), "Nota 3.txt")
        XCTAssertFalse(FileNames.safe("../../etc/senha").contains("/")); XCTAssertThrowsError(try FileNames.valid("a/b")); XCTAssertThrowsError(try FileNames.valid(" ")); XCTAssertEqual(try FileNames.valid(" ok.pdf "), "ok.pdf")
    }
    func testPastaLocal() async throws {
        let s = LocalSource(id: "teste", base: dir, title: "T"), f = try await s.makeFolder("Um", in: s.root)
        let t = dir.appendingPathComponent("a.txt"); try Data("1".utf8).write(to: t)
        let e = try await s.list(s.root).first { $0.name == "a.txt" }; let a = try XCTUnwrap(e)
        try await s.move(a, to: f, name: "b.txt")
        let l = try await s.list(f); XCTAssertEqual(l.map(\.name), ["b.txt"]); XCTAssertEqual(l[0].path, "Um/b.txt")
        try await s.rename(l[0], to: "B.txt"); let r = try await s.list(f); XCTAssertEqual(r.map(\.name), ["B.txt"])
        try Data("2".utf8).write(to: t); try await s.store(t, name: "B.txt", in: f, replacing: r[0]) { _ in }
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("Um/B.txt"), encoding: .utf8), "2")
        let q = try await s.search("b.t", in: s.root); XCTAssertEqual(q?.count, 1)
        do { _ = try await s.makeFolder("Um", in: s.root); XCTFail("aceitou repetida") } catch {}
        try await s.remove(FileEntry(source: "teste", path: "Um", name: "Um", isFolder: true, url: dir.appendingPathComponent("Um"))); let z = try await s.list(s.root); XCTAssertEqual(z.map(\.name), ["a.txt"])
    }
    func testLixeira() throws {
        let t = FileTrash(dir: dir.appendingPathComponent("Lixo")), u = dir.appendingPathComponent("x.txt"); try Data("x".utf8).write(to: u)
        try t.put(u, original: "Sub/x.txt"); XCTAssertFalse(fm.fileExists(atPath: u.path)); XCTAssertEqual(t.items().count, 1)
        try t.restore(t.items()[0], base: dir); XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("Sub/x.txt").path)); XCTAssertTrue(t.items().isEmpty)
    }

    // MARK: PDF
    @MainActor private func run(_ t: PDFTool, _ f: [URL], _ set: (inout PDFOptions) -> Void = { _ in }) async throws -> [URL] {
        var o = PDFOptions(); set(&o); let d = dir.appendingPathComponent(UUID().uuidString); try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return try await PDFEngine.run(t, f, o, in: d) { _ in }
    }
    @MainActor func testJuntarDividir() async throws {
        let a = try pdf("a.pdf", pages: 3), b = try pdf("b.pdf", pages: 2, word: "Anexo")
        let j = try await run(.merge, [a, b]); let d = try XCTUnwrap(PDFDocument(url: j[0])); XCTAssertEqual(d.pageCount, 5); XCTAssertTrue(d.page(at: 3)?.string?.contains("Anexo") == true)
        let s = try await run(.split, [j[0]]) { $0.ranges = "1-2, 5" }; XCTAssertEqual(s.map { PDFDocument(url: $0)?.pageCount }, [2, 1])
        let u = try await run(.split, [a]) { $0.everyPage = true }; XCTAssertEqual(u.count, 3)
        XCTAssertThrowsError(try PDFEngine.groups("2-9", count: 3)); XCTAssertEqual(try PDFEngine.groups("2-", count: 3), [[1, 2]])
    }
    @MainActor func testSenha() async throws {
        let a = try pdf("a.pdf", pages: 1), p = try await run(.protect, [a]) { $0.password = "abc123" }
        XCTAssertTrue(try XCTUnwrap(PDFDocument(url: p[0])).isLocked)
        do { _ = try await run(.unlock, p) { $0.current = "errada" }; XCTFail("abriu com a senha errada") } catch {}
        let u = try await run(.unlock, p) { $0.current = "abc123" }; let d = try XCTUnwrap(PDFDocument(url: u[0])); XCTAssertFalse(d.isLocked); XCTAssertFalse(d.isEncrypted); XCTAssertTrue(d.string?.contains("Contrato") == true)
    }
    @MainActor func testImagensECompactar() async throws {
        let i = try [photo("1.jpg"), photo("2.jpg")], p = try await run(.images, i); XCTAssertEqual(PDFDocument(url: p[0])?.pageCount, 2)
        let g = try await run(.compress, p) { $0.quality = 0 }
        let a = try XCTUnwrap(fm.attributesOfItem(atPath: p[0].path)[.size] as? Int), b = try XCTUnwrap(fm.attributesOfItem(atPath: g[0].path)[.size] as? Int); XCTAssertLessThan(b, a); XCTAssertEqual(PDFDocument(url: g[0])?.pageCount, 2)
        let o = try await run(.toImages, [try pdf("a.pdf", pages: 2)]); XCTAssertFalse(o.isEmpty)
        let n = o.reduce(0) { $0 + ((try? fm.contentsOfDirectory(atPath: $1.path).count) ?? 1) }; XCTAssertEqual(n, 2)
    }
    @MainActor func testCarimbosETexto() async throws {
        let a = try pdf("a.pdf", pages: 2)
        let w = try await run(.watermark, [a]) { $0.text = "RASCUNHO" }; XCTAssertTrue(PDFDocument(url: w[0])?.string?.contains("Contrato") == true)
        let n = try await run(.numbers, [a]); XCTAssertTrue(PDFDocument(url: n[0])?.page(at: 1)?.string?.contains("2") == true)
        let r = try await run(.rotate, [a]) { $0.angle = 90 }; XCTAssertEqual(PDFDocument(url: r[0])?.page(at: 0)?.rotation, 90)
        let t = try await run(.toText, [a]); XCTAssertTrue(try String(contentsOf: t[0], encoding: .utf8).contains("Contrato folha 2"))
        let d = try await run(.toWord, [a]); let z = dir.appendingPathComponent("w"); try ZipArchive.extract(d[0], to: z)
        let x = try Data(contentsOf: z.appendingPathComponent("word/document.xml")); XCTAssertTrue(XMLParser(data: x).parse()); XCTAssertTrue(String(decoding: x, as: UTF8.self).contains("Contrato folha 1"))
        let f = try await run(.flatten, [a]); XCTAssertEqual(PDFDocument(url: f[0])?.pageCount, 2)
    }
    @MainActor func testOfficeParaPDF() async throws {
        let h = dir.appendingPathComponent("p.html"); try Data("<meta charset=utf-8><h1>Relatório</h1><p>Conteúdo</p>".utf8).write(to: h)
        let c = dir.appendingPathComponent("t.txt"); try Data("Texto simples ção".utf8).write(to: c)
        let w = try await run(.toWord, [try pdf("a.pdf", pages: 1)])
        let o = try await run(.office, [h, c, w[0]]); XCTAssertEqual(o.count, 3)
        XCTAssertTrue(PDFDocument(url: o[0])?.string?.contains("Relatório") == true); XCTAssertTrue(PDFDocument(url: o[1])?.string?.contains("ção") == true); XCTAssertTrue(PDFDocument(url: o[2])?.string?.contains("Contrato") == true)
    }
    func testOCRPesquisavel() throws {
        let p = try pdf("a.pdf", pages: 1), blank = dir.appendingPathComponent("foto.pdf")
        try PDFEngine.images([photo("s.jpg")], blank, a4: true) { _ in }; _ = p
        let to = dir.appendingPathComponent("o.pdf")
        try PDFEngine.ocr(try XCTUnwrap(PDFDocument(url: blank)), to, { _ in }) { _ in [.init(text: "Nota fiscal 123", box: CGRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05))] }
        XCTAssertTrue(PDFDocument(url: to)?.string?.contains("Nota fiscal 123") == true)
    }
    /// A assinatura precisa continuar no arquivo depois de salvar e reabrir.
    func testAssinaturaPermanece() throws {
        let d = try XCTUnwrap(PDFDocument(url: pdf("a.pdf", pages: 1))), g = try XCTUnwrap(d.page(at: 0))
        let im = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80)).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 80)) }
        g.addAnnotation(ImageStamp(im, CGRect(x: 200, y: 300, width: 200, height: 80)))
        let u = dir.appendingPathComponent("s.pdf"); try PDFEngine.write(d, u)
        let r = try XCTUnwrap(PDFDocument(url: u)?.page(at: 0)); XCTAssertEqual(r.annotations.count, 1)
        let shot = PDFEngine.render(r, scale: 1), cg = try XCTUnwrap(shot.cgImage)
        var px = [UInt8](repeating: 0, count: 4); let c = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(cg, in: CGRect(x: -300, y: -340, width: cg.width, height: cg.height)); XCTAssertGreaterThan(px[0], 200); XCTAssertLessThan(px[1], 60)
    }

    // MARK: Rede
    func testWiFi() async throws {
        try Data("oi".utf8).write(to: dir.appendingPathComponent("a.txt")); try fm.createSymbolicLink(at: dir.appendingPathComponent("fuga"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        let s = ShareServer(root: dir, code: "123456") {}; let port = try await s.start(); defer { s.stop() }
        XCTAssertNil(s.resolve("../x")); XCTAssertNil(s.resolve("fuga/hosts")); XCTAssertNil(s.resolve(".oculto"))
        let web = URLSession(configuration: .ephemeral)
        func go(_ p: String, _ m: String = "GET", _ b: Data? = nil) async throws -> (Int, Data) { var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(p)")!); r.httpMethod = m; let (d, h) = b == nil ? try await web.data(for: r) : try await web.upload(for: r, from: b!); return ((h as! HTTPURLResponse).statusCode, d) }
        var a = try await go("/"); XCTAssertEqual(a.0, 200); a = try await go("/lista?p="); XCTAssertEqual(a.0, 401)
        a = try await go("/entrar", "POST", Data("000000".utf8)); XCTAssertEqual(a.0, 403); a = try await go("/entrar", "POST", Data("123456".utf8)); XCTAssertEqual(a.0, 200)
        a = try await go("/lista?p="); XCTAssertTrue(String(decoding: a.1, as: UTF8.self).contains("a.txt")); a = try await go("/baixar?p=a.txt"); XCTAssertEqual(a.1, Data("oi".utf8))
        a = try await go("/baixar?p=../../etc/hosts"); XCTAssertEqual(a.0, 404)
        let big = Data(repeating: 9, count: 2_500_000); a = try await go("/enviar?p=&n=novo%20%C3%A7.bin", "POST", big); XCTAssertEqual(a.0, 200); XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("novo ç.bin")), big)
    }
    /// Usa um servidor WebDAV local de teste em 127.0.0.1:8099; sem ele, o teste é pulado.
    func testWebDAV() async throws {
        let s = WebDAVSource(id: "d", title: "D", base: URL(string: "http://127.0.0.1:8099/dav/")!, user: "teste", password: "segredo")
        let first: [FileEntry]; do { first = try await s.list(s.root) } catch is URLError { throw XCTSkip("servidor de teste desligado") }
        for e in first { try await s.remove(e) }
        let f = try await s.makeFolder("Pasta & ção #1", in: s.root), u = dir.appendingPathComponent("a.txt"); try Data("nuvem".utf8).write(to: u)
        try await s.store(u, name: "50% +é.txt", in: f, replacing: nil) { _ in }
        let l = try await s.list(f); XCTAssertEqual(l.map(\.name), ["50% +é.txt"]); XCTAssertEqual(l[0].size, 5); XCTAssertNotNil(l[0].modified)
        let b = dir.appendingPathComponent("b.txt"); try await s.fetch(l[0], to: b) { _ in }; XCTAssertEqual(try Data(contentsOf: b), Data("nuvem".utf8))
        try await s.rename(l[0], to: "novo.txt"); let r = try await s.list(f); XCTAssertEqual(r.map(\.name), ["novo.txt"])
        do { try await s.store(u, name: "novo.txt", in: f, replacing: nil) { _ in }; XCTFail("sobrescreveu") } catch {}
        let bad = WebDAVSource(id: "e", title: "E", base: s.base, user: "teste", password: "x"); do { _ = try await bad.list(bad.root); XCTFail("entrou") } catch {}
        try await s.remove(FileEntry(source: "d", path: f.path, name: f.name, isFolder: true)); let z = try await s.list(s.root); XCTAssertTrue(z.isEmpty)
    }
    func testEnderecosWebDAV() {
        func p(_ i: String) -> WebDAVSource.Preset { WebDAVSource.Preset.all.first { $0.id == i }! }
        XCTAssertEqual(WebDAVSource.address("nuvem.org", preset: p("nextcloud"), user: "ana b")?.absoluteString, "https://nuvem.org/remote.php/dav/files/ana%20b/")
        XCTAssertEqual(WebDAVSource.address("http://10.0.0.2:5005", preset: p("nas"), user: "a")?.absoluteString, "http://10.0.0.2:5005/"); XCTAssertEqual(WebDAVSource.address("10.0.0.2", preset: p("nas"), user: "a")?.port, 5006)
        XCTAssertNil(WebDAVSource.address("", preset: p("outro"), user: "")); XCTAssertEqual(WebDAVSource.address("", preset: p("koofr"), user: "")?.host, "app.koofr.net")
    }
}
private extension URL { func removingIfNeeded() -> URL { try? FileManager.default.removeItem(at: self); return self } }
