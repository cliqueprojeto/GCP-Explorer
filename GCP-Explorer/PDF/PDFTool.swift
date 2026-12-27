import CoreImage.CIFilterBuiltins
import Foundation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision
import WebKit

enum PDFTool: String, CaseIterable, Identifiable {
    case merge, split, compress, images, toImages, ocr, office, toWord, toText, protect, unlock, watermark, numbers, rotate, flatten
    var id: String { rawValue }
    var title: String {
        switch self {
        case .merge: "Juntar PDFs"; case .split: "Dividir PDF"; case .compress: "Compactar PDF"; case .images: "Imagens para PDF"; case .toImages: "PDF para imagens"
        case .ocr: "Reconhecer texto (OCR)"; case .office: "Office e web para PDF"; case .toWord: "PDF para Word"; case .toText: "PDF para texto"; case .protect: "Proteger com senha"; case .unlock: "Remover senha"
        case .watermark: "Marca-d’água"; case .numbers: "Numerar páginas"; case .rotate: "Girar páginas"; case .flatten: "Achatar anotações"
        }
    }
    var hint: String {
        switch self {
        case .merge: "Vários PDFs em um só, na ordem que você escolher"; case .split: "Por intervalos ou uma página por arquivo"; case .compress: "Reduz fotos e digitalizações"
        case .images: "Fotos e digitalizações em um documento"; case .toImages: "Cada página em JPG ou PNG"; case .ocr: "Torna digitalizações pesquisáveis, sem internet"
        case .office: "Word, Excel, PowerPoint, RTF, HTML e texto"; case .toWord: "Texto editável em .docx, sem o layout"; case .toText: "Todo o texto em .txt"; case .protect: "Exige senha para abrir"
        case .unlock: "Salva uma cópia sem senha, se você souber a atual"; case .watermark: "Texto diagonal em todas as páginas"; case .numbers: "No rodapé, com total opcional"; case .rotate: "Todas as páginas de uma vez"; case .flatten: "Assinaturas e notas viram parte da página"
        }
    }
    var icon: String {
        switch self {
        case .merge: "doc.on.doc.fill"; case .split: "scissors"; case .compress: "arrow.down.right.and.arrow.up.left"; case .images: "photo.on.rectangle.angled"; case .toImages: "photo.stack"
        case .ocr: "text.viewfinder"; case .office: "doc.badge.arrow.up"; case .toWord: "doc.text"; case .toText: "text.alignleft"; case .protect: "lock.fill"; case .unlock: "lock.open.fill"
        case .watermark: "drop.halffull"; case .numbers: "number"; case .rotate: "rotate.right"; case .flatten: "square.3.layers.3d.down.right"
        }
    }
    var many: Bool { ![.split].contains(self) }
    var types: [UTType] {
        switch self {
        case .images: [.image]
        case .office: [.html, .rtf, .plainText, .commaSeparatedText] + ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "webarchive", "md"].compactMap { UTType(filenameExtension: $0) }
        default: [.pdf]
        }
    }
    func accepts(_ ext: String) -> Bool {
        switch self {
        case .images: FileKind.of(ext) == .image
        case .office: ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "webarchive", "html", "htm", "rtf", "txt", "csv", "md"].contains(ext)
        default: ext == "pdf"
        }
    }
}

struct PDFOptions: Equatable {
    var ranges = ""
    var everyPage = false
    var quality = 1            // 0 menor, 1 equilibrada, 2 alta
    var png = false
    var dpi = 150.0
    var password = ""
    var current = ""
    var text = ""
    var total = true
    var angle = 90
    var a4 = true
}

/// Operações sobre PDFs. Nunca alteram o original: devolvem arquivos novos na pasta dada.
enum PDFEngine {
    struct Failure: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

    static func open(_ u: URL, password: String = "") throws -> PDFDocument {
        guard let d = PDFDocument(url: u) else { throw Failure(L("“{0}” não é um PDF válido.", u.lastPathComponent)) }
        if d.isLocked, !d.unlock(withPassword: password) { throw Failure(L("“{0}” tem senha. Use Remover senha antes.", u.lastPathComponent)) }
        return d
    }
    /// "1-3, 5, 8-" → grupos de índices.
    static func groups(_ text: String, count: Int) throws -> [[Int]] {
        var out: [[Int]] = []
        for part in text.split(whereSeparator: { ",;\n".contains($0) }) {
            let p = part.trimmingCharacters(in: .whitespaces); if p.isEmpty { continue }
            let ends = p.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let a = ends[0].isEmpty ? 1 : Int(ends[0]), b = ends.count == 1 ? a : ends[1].isEmpty ? count : Int(ends[1])
            guard ends.count <= 2, let a, let b, a >= 1, b >= a, b <= count else { throw Failure(L("Intervalo inválido: “{0}”. O documento tem {1} páginas.", p, count)) }
            out.append(Array(a - 1...b - 1))
        }
        guard !out.isEmpty else { throw Failure(L("Informe ao menos um intervalo, como 1-3, 5.")) }
        return out
    }
    static func write(_ d: PDFDocument, _ u: URL, _ o: [PDFDocumentWriteOption: Any] = [:]) throws { guard d.write(to: u, withOptions: o) else { throw Failure(L("Não foi possível gravar o PDF.")) } }
    private static func name(_ u: URL, _ suffix: String, _ ext: String = "pdf") -> String { u.deletingPathExtension().lastPathComponent + (suffix.isEmpty ? "" : " - " + suffix) + "." + ext }

    @MainActor
    static func run(_ tool: PDFTool, _ files: [URL], _ o: PDFOptions, in dir: URL, progress: @escaping ProgressReport) async throws -> [URL] {
        guard let first = files.first else { throw Failure(L("Escolha ao menos um arquivo.")) }
        func each(_ f: @escaping @Sendable (URL, @escaping ProgressReport) throws -> [URL]) async throws -> [URL] {
            let t = Task.detached(priority: .userInitiated) {
                var out: [URL] = []
                for (n, u) in files.enumerated() { try Task.checkCancellation(); out += try f(u) { p in progress((Double(n) + p) / Double(files.count)) } }
                return out
            }
            return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
        }
        let place: @Sendable (String) -> URL = { FileNames.free(in: dir, $0) }
        switch tool {
        case .merge:
            guard files.count > 1 else { throw Failure(L("Escolha dois ou mais PDFs para juntar.")) }
            let out = PDFDocument()
            for (n, u) in files.enumerated() {
                let d = try open(u)
                for i in 0..<d.pageCount { if let p = d.page(at: i)?.copy() as? PDFPage { out.insert(p, at: out.pageCount) } }
                progress(Double(n + 1) / Double(files.count)); await Task.yield(); try Task.checkCancellation()
            }
            let u = place(name(first, L("junto"))); try write(out, u); return [u]
        case .split:
            let d = try open(first)
            let g = o.everyPage ? (0..<d.pageCount).map { [$0] } : try groups(o.ranges, count: d.pageCount)
            var out: [URL] = []
            for (n, pages) in g.enumerated() {
                let part = PDFDocument()
                for i in pages { if let p = d.page(at: i)?.copy() as? PDFPage { part.insert(p, at: part.pageCount) } }
                let label = pages.count == 1 ? L("página {0}", pages[0] + 1) : L("páginas {0} a {1}", pages[0] + 1, pages[pages.count - 1] + 1)
                let u = place(name(first, label)); try write(part, u); out.append(u)
                progress(Double(n + 1) / Double(g.count)); await Task.yield(); try Task.checkCancellation()
            }
            return out
        case .compress:
            return try await each { u, report in
                let d = try open(u), to = place(name(u, L("compactado")))
                try compress(d, to, quality: o.quality, report)
                // Um PDF já enxuto pode crescer: nesse caso avisa em vez de entregar algo pior.
                let a = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, b = (try? to.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if b >= a, a > 0 { try? FileManager.default.removeItem(at: to); throw Failure(L("“{0}” já está no menor tamanho possível nesta qualidade.", u.lastPathComponent)) }
                return [to]
            }
        case .images:
            let u = place(name(first, files.count > 1 ? L("imagens") : "")), a4 = o.a4
            let t = Task.detached { try images(files, u, a4: a4, progress) }
            try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
            return [u]
        case .toImages:
            return try await each { u, report in
                let d = try open(u), folder = place(u.deletingPathExtension().lastPathComponent)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for i in 0..<d.pageCount {
                    try Task.checkCancellation()
                    guard let p = d.page(at: i) else { continue }
                    try autoreleasepool {
                        let im = render(p, scale: o.dpi / 72)
                        guard let data = o.png ? im.pngData() : im.jpegData(compressionQuality: 0.88) else { throw Failure(L("Não foi possível criar a imagem.")) }
                        try data.write(to: folder.appendingPathComponent(String(format: "%03d.", i + 1) + (o.png ? "png" : "jpg")))
                    }
                    report(Double(i + 1) / Double(d.pageCount))
                }
                return [folder]
            }
        case .ocr: return try await each { u, report in let to = place(name(u, L("pesquisável"))); try ocr(open(u), to, report); return [to] }
        case .office:
            var out: [URL] = []
            for (n, u) in files.enumerated() {
                let to = place(name(u, "")); try await OfficePrinter().print(u, to: to); out.append(to)
                progress(Double(n + 1) / Double(files.count)); try Task.checkCancellation()
            }
            return out
        case .toWord: return try await each { u, _ in let d = try open(u), to = place(name(u, "", "docx")); try DocxWriter.write(d, to); return [to] }
        case .toText:
            return try await each { u, _ in
                let s = try open(u).string ?? ""
                guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure(L("Este PDF não tem texto. Use Reconhecer texto (OCR) antes.")) }
                let to = place(name(u, "", "txt")); try Data(s.utf8).write(to: to); return [to]
            }
        case .protect:
            guard o.password.count >= 4 else { throw Failure(L("Use uma senha com 4 caracteres ou mais.")) }
            return try await each { u, _ in let to = place(name(u, L("protegido"))); try write(open(u), to, [.userPasswordOption: o.password, .ownerPasswordOption: o.password]); return [to] }
        case .unlock:
            return try await each { u, _ in
                guard let d = PDFDocument(url: u) else { throw Failure(L("“{0}” não é um PDF válido.", u.lastPathComponent)) }
                if d.isLocked, !d.unlock(withPassword: o.current) { throw Failure(L("Senha incorreta.")) }
                // Só páginas copiadas para um documento novo saem sem a proteção.
                let n = PDFDocument(); for i in 0..<d.pageCount { if let p = d.page(at: i)?.copy() as? PDFPage { n.insert(p, at: i) } }
                let to = place(name(u, L("sem senha"))); try write(n, to)
                guard let check = PDFDocument(url: to), !check.isEncrypted else { try? FileManager.default.removeItem(at: to); throw Failure(L("Não foi possível remover a senha deste PDF.")) }
                return [to]
            }
        case .watermark:
            guard !o.text.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure(L("Escreva o texto da marca-d’água.")) }
            return try await each { u, report in let to = place(name(u, L("marca"))); try stamp(open(u), to, report) { r, _, _ in mark(o.text, r) }; return [to] }
        case .numbers:
            return try await each { u, report in
                let to = place(name(u, L("numerado")))
                try stamp(open(u), to, report) { r, i, n in
                    let s = NSAttributedString(string: o.total ? "\(i + 1) / \(n)" : "\(i + 1)", attributes: [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray]), z = s.size()
                    s.draw(at: CGPoint(x: r.midX - z.width / 2, y: r.maxY - z.height - 18))
                }
                return [to]
            }
        case .rotate:
            return try await each { u, _ in
                let d = try open(u), to = place(name(u, L("girado")))
                for i in 0..<d.pageCount { if let p = d.page(at: i) { p.rotation = (p.rotation + o.angle + 360) % 360 } }
                try write(d, to); return [to]
            }
        case .flatten: return try await each { u, _ in let to = place(name(u, L("achatado"))); try write(open(u), to, [.burnInAnnotationsOption: true]); return [to] }
        }
    }

    // MARK: Desenho

    static func size(_ p: PDFPage) -> CGSize { let b = p.bounds(for: .cropBox); return p.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width) }
    /// Desenha a página já girada, em coordenadas do UIKit.
    static func draw(_ p: PDFPage, _ c: CGContext) {
        c.saveGState(); c.translateBy(x: 0, y: size(p).height); c.scaleBy(x: 1, y: -1); p.draw(with: .cropBox, to: c); c.restoreGState()
    }
    static func render(_ p: PDFPage, scale: Double) -> UIImage {
        let s = size(p), f = UIGraphicsImageRendererFormat(); f.opaque = true
        // Limite de 40 MP por página para caber na memória do iPad.
        f.scale = min(scale, sqrt(40_000_000 / max(1, s.width * s.height)))
        return UIGraphicsImageRenderer(size: s, format: f).image { c in UIColor.white.setFill(); c.fill(CGRect(origin: .zero, size: s)); draw(p, c.cgContext) }
    }
    /// Redesenha as páginas em vetor com algo por cima.
    private static func stamp(_ d: PDFDocument, _ to: URL, _ report: ProgressReport, _ over: (CGRect, Int, Int) -> Void) throws {
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).writePDF(to: to) { c in
            for i in 0..<d.pageCount where !Task.isCancelled {
                guard let p = d.page(at: i) else { continue }
                let r = CGRect(origin: .zero, size: size(p)); c.beginPage(withBounds: r, pageInfo: [:]); draw(p, c.cgContext)
                c.cgContext.saveGState(); over(r, i, d.pageCount); c.cgContext.restoreGState(); report(Double(i + 1) / Double(d.pageCount))
            }
        }
        try Task.checkCancellation()
    }
    private static func mark(_ text: String, _ r: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        var f = UIFont.systemFont(ofSize: 100, weight: .bold)
        let w = (text as NSString).size(withAttributes: [.font: f]).width, diag = hypot(r.width, r.height) * 0.72
        f = f.withSize(min(110, 100 * diag / max(1, w)))
        let s = NSAttributedString(string: text, attributes: [.font: f, .foregroundColor: UIColor.gray.withAlphaComponent(0.24)]), z = s.size()
        c.translateBy(x: r.midX, y: r.midY); c.rotate(by: -atan2(r.height, r.width)); s.draw(at: CGPoint(x: -z.width / 2, y: -z.height / 2))
    }
    /// Páginas com texto continuam em texto; páginas de imagem são refeitas em resolução menor.
    private static func compress(_ d: PDFDocument, _ to: URL, quality: Int, _ report: ProgressReport) throws {
        let dpi = [96.0, 130, 180][quality], q = [0.45, 0.6, 0.75][quality]
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).writePDF(to: to) { c in
            for i in 0..<d.pageCount where !Task.isCancelled {
                autoreleasepool {
                    guard let p = d.page(at: i) else { return }
                    let r = CGRect(origin: .zero, size: size(p)); c.beginPage(withBounds: r, pageInfo: [:])
                    if (p.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count > 20 { draw(p, c.cgContext) }
                    else if let j = render(p, scale: dpi / 72).jpegData(compressionQuality: q), let im = UIImage(data: j) { im.draw(in: r) }
                }
                report(Double(i + 1) / Double(d.pageCount))
            }
        }
        try Task.checkCancellation()
    }
    static func images(_ files: [URL], _ to: URL, a4: Bool, _ report: ProgressReport) throws {
        var bad: String?
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).writePDF(to: to) { c in
            for (n, u) in files.enumerated() where !Task.isCancelled && bad == nil {
                autoreleasepool {
                    guard let s = CGImageSourceCreateWithURL(u as CFURL, nil),
                          let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 3000, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
                          let j = UIImage(cgImage: cg).jpegData(compressionQuality: 0.85), let im = UIImage(data: j) else { bad = u.lastPathComponent; return }
                    let wide = im.size.width > im.size.height
                    let page = a4 ? CGSize(width: wide ? 842 : 595, height: wide ? 595 : 842) : CGSize(width: 595, height: 595 * im.size.height / im.size.width)
                    let m: CGFloat = a4 ? 24 : 0, k = min((page.width - 2 * m) / im.size.width, (page.height - 2 * m) / im.size.height), z = CGSize(width: im.size.width * k, height: im.size.height * k)
                    c.beginPage(withBounds: CGRect(origin: .zero, size: page), pageInfo: [:])
                    im.draw(in: CGRect(x: (page.width - z.width) / 2, y: (page.height - z.height) / 2, width: z.width, height: z.height))
                }
                report(Double(n + 1) / Double(files.count))
            }
        }
        if let bad { throw Failure(L("Não foi possível ler a imagem “{0}”.", bad)) }
        try Task.checkCancellation()
    }

    // MARK: OCR

    struct Line { var text: String, box: CGRect }
    static func recognize(_ image: CGImage) throws -> [Line] {
        let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = true; r.recognitionLanguages = ["pt-BR", "en-US", "es-ES"]
        try VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).compactMap { o in o.topCandidates(1).first.map { Line(text: $0.string, box: o.boundingBox) } }
    }
    static func ocr(_ d: PDFDocument, _ to: URL, _ report: ProgressReport, read: (CGImage) throws -> [Line] = recognize) throws {
        var problem: Error?
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).writePDF(to: to) { c in
            for i in 0..<d.pageCount where !Task.isCancelled && problem == nil {
                autoreleasepool {
                    guard let p = d.page(at: i) else { return }
                    let r = CGRect(origin: .zero, size: size(p)); c.beginPage(withBounds: r, pageInfo: [:]); draw(p, c.cgContext)
                    guard (p.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count < 20, let im = render(p, scale: 220 / 72).cgImage else { return }
                    do { for l in try read(im) { ghost(l, r, c.cgContext) } } catch { problem = error }
                }
                report(Double(i + 1) / Double(d.pageCount))
            }
        }
        if let problem { throw problem }
        try Task.checkCancellation()
    }
    /// Texto invisível exatamente sobre a linha reconhecida: dá para buscar, selecionar e copiar.
    static func ghost(_ l: Line, _ r: CGRect, _ c: CGContext) {
        let b = CGRect(x: l.box.minX * r.width, y: (1 - l.box.maxY) * r.height, width: l.box.width * r.width, height: l.box.height * r.height)
        guard b.width > 1, b.height > 1 else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [.font: UIFont.systemFont(ofSize: max(1, b.height * 0.8))]))
        let w = CTLineGetTypographicBounds(line, nil, nil, nil); guard w > 0 else { return }
        c.saveGState(); c.setTextDrawingMode(.invisible); c.textMatrix = .identity
        c.translateBy(x: b.minX, y: b.maxY - b.height * 0.2); c.scaleBy(x: b.width / w, y: -1); c.textPosition = .zero
        CTLineDraw(line, c); c.restoreGState()
    }
}

/// O sistema já sabe desenhar Word, Excel, PowerPoint e páginas web: aqui isso vira um PDF A4 paginado.
@MainActor
final class OfficePrinter: NSObject, WKNavigationDelegate {
    private var done: CheckedContinuation<Void, Error>?
    func print(_ u: URL, to: URL) async throws {
        let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); c.defaultWebpagePreferences.allowsContentJavaScript = false
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 794, height: 1123), configuration: c); w.navigationDelegate = self
        let limit = Task { try await Task.sleep(for: .seconds(90)); self.finish(.failure(PDFEngine.Failure(L("“{0}” demorou demais para abrir.", u.lastPathComponent)))) }
        defer { limit.cancel() }
        try await withCheckedThrowingContinuation { k in
            done = k
            if ["txt", "csv", "md"].contains(u.pathExtension.lowercased()), let t = TextFile.read(u)?.text {
                let e = t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                w.loadHTMLString("<meta charset=utf-8><pre style='font:13px ui-monospace;white-space:pre-wrap;word-wrap:break-word'>\(e)</pre>", baseURL: nil)
            } else { w.loadFileURL(u, allowingReadAccessTo: u) }
        }
        // Fontes e imagens internas terminam depois do aviso de carregado.
        try await Task.sleep(for: .milliseconds(600))
        let r = UIPrintPageRenderer(); r.addPrintFormatter(w.viewPrintFormatter(), startingAtPageAt: 0)
        let slides = ["ppt", "pptx", "key"].contains(u.pathExtension.lowercased())
        let page = slides ? CGRect(x: 0, y: 0, width: 842, height: 595) : CGRect(x: 0, y: 0, width: 595, height: 842)
        r.setValue(page, forKey: "paperRect"); r.setValue(page.insetBy(dx: slides ? 12 : 36, dy: slides ? 12 : 40), forKey: "printableRect")
        let n = r.numberOfPages; guard n > 0 else { throw PDFEngine.Failure(L("Não foi possível converter “{0}”.", u.lastPathComponent)) }
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: to) { c in for i in 0..<n { c.beginPage(); r.drawPage(at: i, in: page) } }
    }
    private func finish(_ r: Result<Void, Error>) { done?.resume(with: r); done = nil }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { finish(.success(())) }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { finish(.failure(e)) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { finish(.failure(e)) }
}

/// Texto do PDF em um .docx simples: parágrafos, negrito, itálico e tamanho.
enum DocxWriter {
    static func write(_ d: PDFDocument, _ to: URL) throws {
        var body = "", any = false
        for i in 0..<d.pageCount {
            guard let s = d.page(at: i)?.attributedString else { continue }
            if i > 0 { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
            var runs = ""
            s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
                let f = a[.font] as? UIFont, t = f?.fontDescriptor.symbolicTraits ?? []
                let p = "<w:rPr>" + (t.contains(.traitBold) ? "<w:b/>" : "") + (t.contains(.traitItalic) ? "<w:i/>" : "") + "<w:sz w:val=\"\(Int(((f?.pointSize ?? 11) * 2).rounded()))\"/></w:rPr>"
                for (n, piece) in (s.string as NSString).substring(with: r).components(separatedBy: "\n").enumerated() {
                    if n > 0 { body += "<w:p>\(runs)</w:p>"; runs = "" }
                    if !piece.isEmpty { any = true; runs += "<w:r>\(p)<w:t xml:space=\"preserve\">\(escape(piece))</w:t></w:r>" }
                }
            }
            if !runs.isEmpty { body += "<w:p>\(runs)</w:p>" }
        }
        guard any else { throw PDFEngine.Failure(L("Este PDF não tem texto. Use Reconhecer texto (OCR) antes.")) }
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
        try StoredZip.make([
            ("[Content_Types].xml", Data((head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>").utf8)),
            ("_rels/.rels", Data((head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>").utf8)),
            ("word/document.xml", Data((head + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>" + body + "<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1134\" w:right=\"1134\" w:bottom=\"1134\" w:left=\"1134\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>").utf8)),
        ]).write(to: to)
    }
    private static func escape(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\t" })).replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
