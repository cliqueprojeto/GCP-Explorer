import SwiftUI
import UIKit

struct PrintSource: Identifiable { let id = UUID(); let url: URL, name: String, caption: String, date: Date? }

struct PrintOptions: Codable, Equatable {
    enum Orientation: String, Codable, CaseIterable { case auto, portrait, landscape; var title: String { self == .auto ? "Automático" : self == .portrait ? "Retrato" : "Paisagem" } }
    enum Tone: String, Codable, CaseIterable { case color, gray, bw; var title: String { self == .color ? "Colorida" : self == .gray ? "Tons de cinza" : "Preto e branco" } }
    enum Fit: String, Codable, CaseIterable { case fit, fill, actual; var title: String { self == .fit ? "Inteira" : self == .fill ? "Preencher" : "Tamanho real" } }
    enum Caption: String, Codable, CaseIterable {
        case none, captionOrName, caption, name, date
        var title: String { switch self { case .none: "Nenhuma"; case .captionOrName: "Legenda, ou o nome se não houver"; case .caption: "Legenda da foto"; case .name: "Nome do arquivo"; case .date: "Data" } }
    }
    var paper = "a4", customW = 210.0, customH = 297.0
    var layout = "single", perPage = 12
    var orientation: Orientation = .auto, tone: Tone = .color, fit: Fit = .fit, caption: Caption = .none
    var margin = 10.0, gap = 4.0, boost = 0.0, copies = 1
    var marks = false
    /// nil = automático (repete quando há uma foto só).
    var repeats: Bool?

    static let papers: [(id: String, title: String, w: Double, h: Double)] = [
        ("a4", "A4 (210×297 mm)", 210, 297), ("a3", "A3 (297×420 mm)", 297, 420), ("a5", "A5 (148×210 mm)", 148, 210), ("a6", "A6 (105×148 mm)", 105, 148),
        ("letter", "Carta (8,5×11\")", 215.9, 279.4), ("legal", "Legal (8,5×14\")", 215.9, 355.6), ("oficio", "Ofício (216×330 mm)", 216, 330),
        ("p10x15", "Foto 10×15 cm", 100, 150), ("p13x18", "Foto 13×18 cm", 127, 178), ("p15x21", "Foto 15×21 cm", 150, 210), ("p20x25", "Foto 20×25 cm", 203, 254),
        ("p20x30", "Foto 20×30 cm", 203, 305), ("p9x13", "Foto 9×13 cm", 89, 127), ("square", "Quadrado 15×15 cm", 150, 150), ("custom", "Personalizado", 210, 297)]
    static let layouts: [(id: String, title: String, n: Int, photo: CGSize?)] = [
        ("single", "1 por página", 1, nil), ("two", "2 por página", 2, nil), ("four", "4 por página", 4, nil), ("six", "6 por página", 6, nil), ("nine", "9 por página", 9, nil), ("twelve", "12 por página", 12, nil),
        ("id3x4", "Fotos 3×4 (documento)", 0, CGSize(width: 30, height: 40)), ("id5x7", "Fotos 5×7", 0, CGSize(width: 50, height: 70)), ("wallet", "Tamanho carteira", 0, CGSize(width: 63, height: 88)), ("contact", "Folha de contatos (biblioteca)", 0, nil)]
}

/// Páginas em milímetros, com o índice da foto de cada espaço.
struct PrintPlan {
    struct Cell { var r: CGRect, image: Int, photo = false, captionY: Double? = nil }
    let size: CGSize, pages: [[Cell]], perPage: Int, contact: Bool

    init(_ o: PrintOptions, count: Int, first: CGSize) {
        let L = PrintOptions.layouts.first { $0.id == o.layout } ?? PrintOptions.layouts[0], paper = PrintOptions.papers.first { $0.id == o.paper } ?? PrintOptions.papers[0]
        let pw = o.paper == "custom" ? max(20, o.customW) : paper.w, ph = o.paper == "custom" ? max(20, o.customH) : paper.h
        contact = L.id == "contact"
        var land = o.orientation == .landscape
        if o.orientation == .auto {
            let wide = first.width > first.height
            land = L.photo != nil || contact ? false : L.n == 1 ? wide : L.n == 2 ? !wide : false
        }
        let W = land ? max(pw, ph) : min(pw, ph), H = land ? min(pw, ph) : max(pw, ph), m = o.margin, g = o.gap
        size = CGSize(width: W, height: H)
        var cells: [Cell] = []
        if let s = L.photo {
            let cols = max(1, Int((W - 2 * m + g) / (s.width + g))), rows = max(1, Int((H - 2 * m + g) / (s.height + g)))
            let ox = (W - (Double(cols) * s.width + Double(cols - 1) * g)) / 2, oy = (H - (Double(rows) * s.height + Double(rows - 1) * g)) / 2
            for r in 0..<rows { for c in 0..<cols { cells.append(Cell(r: CGRect(x: ox + Double(c) * (s.width + g), y: oy + Double(r) * (s.height + g), width: s.width, height: s.height), image: 0, photo: true)) } }
        } else {
            let n = contact ? o.perPage : L.n
            var (cols, rows) = [1: (1, 1), 2: (1, 2), 4: (2, 2), 6: (2, 3), 9: (3, 3), 12: (3, 4), 20: (4, 5), 30: (5, 6), 48: (6, 8)][n] ?? (3, 4)
            if land { swap(&cols, &rows) }
            let cw = max(1, (W - 2 * m - Double(cols - 1) * g) / Double(cols)), ch = max(1, (H - 2 * m - Double(rows - 1) * g) / Double(rows)), cap = o.caption == .none ? 0.0 : min(5, ch * 0.3)
            for k in 0..<(cols * rows) {
                let x = m + Double(k % cols) * (cw + g), y = m + Double(k / cols) * (ch + g)
                cells.append(Cell(r: CGRect(x: x, y: y, width: cw, height: ch - cap), image: 0, captionY: y + ch - cap / 2))
            }
        }
        perPage = cells.count
        var out: [[Cell]] = []
        if !contact, o.repeats ?? (count <= 1) { for i in 0..<count { out.append(cells.map { var c = $0; c.image = i; return c }) } }
        else { for i in stride(from: 0, to: count, by: max(1, cells.count)) { out.append(cells.prefix(count - i).enumerated().map { var c = $1; c.image = i + $0; return c }) } }
        pages = out.isEmpty ? [[]] : out
    }
}

enum PrintRenderer {
    struct Photo { let image: CGImage, original: CGSize }
    static func original(_ url: URL) -> CGSize? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let o = p[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
    static func load(_ s: PrintSource, max: Int) -> Photo? { CreateImageIO.load(s.url, max: max).map { Photo(image: $0, original: original(s.url) ?? CGSize(width: $0.width, height: $0.height)) } }
    static func text(_ s: PrintSource, _ c: PrintOptions.Caption) -> String {
        switch c {
        case .none: return ""
        case .caption: return String(s.caption.prefix(90))
        case .captionOrName: return String((s.caption.isEmpty ? s.name : s.caption).prefix(90))
        case .name: return String(s.name.prefix(60))
        case .date: return s.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
        }
    }
    private static func toned(_ im: CGImage, _ o: PrintOptions) -> CGImage {
        if o.tone == .color, o.boost == 0 { return im }
        let f = CIImage(cgImage: im).applyingFilter("CIColorControls", parameters: ["inputSaturation": o.tone == .color ? 1 + o.boost / 200 : 0, "inputContrast": o.tone == .bw ? 1.6 : 1, "inputBrightness": o.boost / 300])
        return LayerRenderer.ci.createCGImage(f, from: f.extent, format: .RGBA8, colorSpace: LayerColor.space) ?? im
    }
    /// Uma página em `dpi`; devolve também a menor resolução efetiva das fotos.
    static func page(_ o: PrintOptions, _ plan: PrintPlan, _ index: Int, _ sources: [PrintSource], dpi: Double) throws -> (image: CGImage, minDPI: Double) {
        let s = dpi / 25.4
        guard let x = CreateImageIO.canvas(Int((plan.size.width * s).rounded()), Int((plan.size.height * s).rounded()), opaque: true) else { throw MediaFailure.noExport }
        x.setFillColor(CGColor(gray: 1, alpha: 1)); x.fill(CGRect(x: 0, y: 0, width: x.width, height: x.height))
        var low = Double.infinity, last: (Int, Photo)?
        for c in plan.pages.indices.contains(index) ? plan.pages[index] : [] where sources.indices.contains(c.image) {
            try Task.checkCancellation()
            try autoreleasepool {
                let src = sources[c.image]
                if last?.0 != c.image {
                    guard let p = load(src, max: min(5000, Int(max(c.r.width, c.r.height) * s * 1.6) + 16)) else { throw MediaFailure.noImage }
                    last = (c.image, Photo(image: toned(p.image, o), original: p.original))
                }
                guard let p = last?.1 else { return }
                let iw = Double(p.image.width), ih = Double(p.image.height)
                let fit: PrintOptions.Fit = c.photo ? .fill : plan.contact || (o.fit == .actual && plan.perPage > 1) ? .fit : o.fit
                var w = p.original.width / 300 * 25.4, h = p.original.height / 300 * 25.4
                if fit != .actual { let k = fit == .fill ? max(c.r.width / iw, c.r.height / ih) : min(c.r.width / iw, c.r.height / ih); w = iw * k; h = ih * k }
                x.saveGState(); x.clip(to: c.r.applying(CGAffineTransform(scaleX: s, y: s))); x.interpolationQuality = .high
                x.drawUpright(p.image, in: CGRect(x: (c.r.midX - w / 2) * s, y: (c.r.midY - h / 2) * s, width: w * s, height: h * s)); x.restoreGState()
                low = min(low, p.original.width / w * 25.4)
                if o.marks, !plan.contact { marks(CGRect(x: c.r.midX - min(w, c.r.width) / 2, y: c.r.midY - min(h, c.r.height) / 2, width: min(w, c.r.width), height: min(h, c.r.height)), x, s) }
                let t = text(src, o.caption)
                if let y = c.captionY, !t.isEmpty {
                    var f = 3 * s
                    while f > 1.6 * s, LayerFont.width(LayerFont.line(t, font: LayerFont.make("sans", size: f, bold: false, italic: false))) > c.r.width * s * 0.96 { f *= 0.92 }
                    LayerFont.drawText(t, font: LayerFont.make("sans", size: f, bold: false, italic: false), in: x, x: c.r.midX * s, mid: y * s, color: LayerColor.cg("#333333"))
                }
            }
        }
        guard let im = x.makeImage() else { throw MediaFailure.noExport }
        return (im, low)
    }
    private static func marks(_ r: CGRect, _ x: CGContext, _ s: Double) {
        x.setStrokeColor(LayerColor.cg("#999999")); x.setLineWidth(max(1, s * 0.15))
        for (cx, cy, dx, dy) in [(r.minX, r.minY, -1.0, -1.0), (r.maxX, r.minY, 1, -1), (r.minX, r.maxY, -1, 1), (r.maxX, r.maxY, 1, 1)] {
            x.move(to: CGPoint(x: cx * s, y: (cy + dy * 0.8) * s)); x.addLine(to: CGPoint(x: cx * s, y: (cy + dy * 3.8) * s))
            x.move(to: CGPoint(x: (cx + dx * 0.8) * s, y: cy * s)); x.addLine(to: CGPoint(x: (cx + dx * 3.8) * s, y: cy * s))
        }
        x.strokePath()
    }
}

/// PDF de páginas em imagem, com JPEG embutido.
final class PDFWriter {
    private let out = NSMutableData()
    private var ctx: CGContext?
    func add(_ im: CGImage, width: Double, height: Double) throws {
        if ctx == nil {
            var box = CGRect(x: 0, y: 0, width: width, height: height)
            guard let sink = CGDataConsumer(data: out), let c = CGContext(consumer: sink, mediaBox: &box, nil) else { throw MediaFailure.noExport }
            ctx = c
        }
        let jpeg = try CreateImageIO.data(im, type: .jpeg, quality: 0.94)
        guard let ctx, let p = CGDataProvider(data: jpeg as CFData), let j = CGImage(jpegDataProviderSource: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw MediaFailure.noExport }
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary); ctx.draw(j, in: box); ctx.endPDFPage()
    }
    func finish() -> Data { ctx?.closePDF(); ctx = nil; return out as Data }
}

// MARK: - Interface

struct PrintView: View {
    let items: [MediaItem]
    @ObservedObject var library: MediaLibrary
    var body: some View { PrintSetupView(sources: library.printSources(items), library: library) }
}
struct ContactSheetView: View {
    let items: [MediaItem]
    @ObservedObject var library: MediaLibrary
    var body: some View { PrintSetupView(sources: library.printSources(items), library: library, preset: { $0.layout = "contact"; $0.caption = .captionOrName }) }
}
extension MediaLibrary {
    func printSources(_ items: [MediaItem]) -> [PrintSource] {
        items.filter { $0.kind == .photo }.map { let d = details(for: $0); return PrintSource(url: file(for: $0), name: $0.stem, caption: d.caption, date: d.recordedAt) }
    }
}

struct PrintSetupView: View {
    let sources: [PrintSource]
    @ObservedObject var library: MediaLibrary
    var preset: (inout PrintOptions) -> Void = { _ in }
    @State private var o = PrintOptions()
    @State private var ready = false
    @State private var index = 0
    @State private var preview: UIImage?
    @State private var dpi = Double.infinity
    @State private var share: SharePayload?
    @State private var first = CGSize(width: 3, height: 2)
    @Environment(\.palette) private var p
    @Environment(\.roomy) private var roomy

    private var plan: PrintPlan { PrintPlan(o, count: sources.count, first: first) }
    var body: some View {
        Group {
            if sources.isEmpty { ContentUnavailableView("Selecione ao menos uma foto", systemImage: "printer") }
            else if roomy { HStack(spacing: 0) { VStack { sheet; actions }.padding().frame(maxWidth: .infinity); ScrollView { options.padding() }.frame(width: 370).background(p.panel) } }
            else { ScrollView { VStack(spacing: 14) { sheet.frame(height: 340); actions; options }.padding() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(p.background).navigationTitle("Imprimir").navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
        .onChange(of: o) { index = min(index, max(0, plan.pages.count - 1)); if o.layout != "contact" { UserDefaults.standard.set(try? JSONEncoder().encode(o), forKey: "print.options") } }
        .task(id: "\(o)|\(index)|\(ready)") { await draw() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .busyOverlay()
    }
    private func load() {
        if ready { return }
        if let d = UserDefaults.standard.data(forKey: "print.options"), let v = try? JSONDecoder().decode(PrintOptions.self, from: d) { o = v }
        if let s = sources.first, let z = PrintRenderer.original(s.url) { first = z }
        o.copies = 1; preset(&o); ready = true
    }
    private func draw() async {
        guard ready, !sources.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(80))
        if Task.isCancelled { return }
        let opt = o, pl = plan, i = index, src = sources
        let t = Task.detached { try PrintRenderer.page(opt, pl, i, src, dpi: 72) }
        let r = await withTaskCancellationHandler { await t.result } onCancel: { t.cancel() }
        if Task.isCancelled { return }
        switch r {
        case .success(let v): preview = UIImage(cgImage: v.image); dpi = v.minDPI
        case .failure(let e): if !(e is CancellationError) { library.error = e.localizedDescription }
        }
    }
    private var sheet: some View {
        VStack(spacing: 8) {
            if let preview { Image(uiImage: preview).resizable().scaledToFit().shadow(radius: 6).accessibilityLabel(Text("Prévia da página")) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            let n = plan.pages.count
            if n > 1 { HStack { IconButton("Página anterior", "chevron.left") { index = max(0, index - 1) }; Text(verbatim: "\(index + 1) / \(n)").monospacedDigit(); IconButton("Próxima página", "chevron.right") { index = min(n - 1, index + 1) } } }
            Text(verbatim: "\(Int(plan.size.width.rounded())) × \(Int(plan.size.height.rounded())) mm · \(quality)").font(.caption).foregroundStyle(dpi < 150 ? .orange : p.dim)
        }
    }
    private var quality: String {
        guard dpi.isFinite else { return "—" }
        return "\(L(dpi >= 290 ? "Excelente" : dpi >= 200 ? "Boa" : dpi >= 150 ? "Aceitável" : "Baixa resolução")) (\(Int(dpi)) dpi)"
    }
    private var actions: some View {
        HStack(spacing: 8) {
            Button { printNow() } label: { Label("Imprimir", systemImage: "printer") }.buttonStyle(.gcpPrimary).keyboardShortcut("p", modifiers: .command)
            Button { export(pdf: true) } label: { Label("PDF", systemImage: "doc.richtext") }.buttonStyle(.gcp)
            Button { export(pdf: false) } label: { Label("Imagem", systemImage: "photo") }.buttonStyle(.gcp)
        }
    }
    @ViewBuilder private var options: some View {
        let L10 = PrintOptions.layouts.first { $0.id == o.layout } ?? PrintOptions.layouts[0], contact = o.layout == "contact"
        VStack(alignment: .leading, spacing: 12) {
            row("Papel") { Picker("Papel", selection: $o.paper) { ForEach(PrintOptions.papers, id: \.id) { Text(L($0.title)).tag($0.id) } } }
            if o.paper == "custom" {
                AdjustSlider("Largura (mm)", value: $o.customW, range: 40...420, neutral: 210, format: { String(Int($0)) }); AdjustSlider("Altura (mm)", value: $o.customH, range: 40...600, neutral: 297, format: { String(Int($0)) })
            }
            row("Disposição") { Picker("Disposição", selection: $o.layout) { ForEach(PrintOptions.layouts, id: \.id) { Text(L($0.title)).tag($0.id) } } }
            if contact { Text("Fotos por página").font(.subheadline); ChoiceChips(options: [12, 20, 30, 48].map { ($0, "\($0)") }, selection: $o.perPage) }
            if !contact, L10.n > 1 || L10.photo != nil, sources.count > 1 { ChoiceChips(options: [(false, "Uma foto em cada"), (true, "Repetir a foto")], selection: Binding(get: { o.repeats ?? false }, set: { o.repeats = $0 })) }
            if L10.photo == nil, !contact { Text("Encaixe").font(.subheadline); ChoiceChips(options: PrintOptions.Fit.allCases.map { ($0, $0.title) }, selection: $o.fit) }
            Text("Orientação").font(.subheadline); ChoiceChips(options: PrintOptions.Orientation.allCases.map { ($0, $0.title) }, selection: $o.orientation)
            Text("Cor").font(.subheadline); ChoiceChips(options: PrintOptions.Tone.allCases.map { ($0, $0.title) }, selection: $o.tone)
            extra
        }
    }
    @ViewBuilder private var extra: some View {
        AdjustSlider("Margem (mm)", value: $o.margin, range: 0...30, neutral: 10, format: { String(Int($0)) })
        AdjustSlider("Espaçamento (mm)", value: $o.gap, range: 0...20, neutral: 4, format: { String(Int($0)) })
        AdjustSlider("Clarear para impressão", value: $o.boost, range: 0...30, neutral: 0, format: { "+\(Int($0))%" })
        Toggle("Marcas de corte", isOn: $o.marks).font(.subheadline)
        row("Legenda sob a foto") { Picker("Legenda sob a foto", selection: $o.caption) { ForEach(PrintOptions.Caption.allCases, id: \.self) { Text(L($0.title)).tag($0) } } }
        Stepper("Cópias: \(o.copies)", value: $o.copies, in: 1...99).font(.subheadline)
    }
    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View { HStack { Text(L(t)).font(.subheadline).layoutPriority(1); Spacer(minLength: 8); c().labelsHidden().lineLimit(1).fixedSize(horizontal: false, vertical: true) }.frame(minHeight: 44) }

    /// Todas as páginas a 300 dpi, uma de cada vez.
    private func each(_ f: @escaping (CGImage, Int) throws -> Void) async throws {
        let opt = o, pl = plan, src = sources
        for i in pl.pages.indices {
            Busy.shared.progress = Double(i) / Double(pl.pages.count)
            let t = Task.detached { try PrintRenderer.page(opt, pl, i, src, dpi: 300).image }
            try f(try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }, i)
        }
    }
    private var base: String { sources.count == 1 ? sources[0].name : "\(L("Impressão")) \(CreateImageIO.stamp())" }
    private func pdf() async throws -> Data {
        let w = PDFWriter(), pt = 72.0 / 25.4, pw = Double(plan.size.width) * pt, ph = Double(plan.size.height) * pt
        try await each { im, _ in try w.add(im, width: pw, height: ph) }
        return w.finish()
    }
    private func export(pdf asPDF: Bool) {
        Busy.shared.run(asPDF ? "Criando o PDF…" : "Exportando…") {
            var urls: [URL] = []
            if asPDF { let u = try CreateImageIO.temp(base + ".pdf"); try await pdf().write(to: u); urls = [u] }
            else {
                let many = plan.pages.count > 1
                try await each { im, i in let u = try CreateImageIO.temp(base + (many ? String(format: "-%02d", i + 1) : "") + ".png"); try CreateImageIO.data(im, type: .png, dpi: 300).write(to: u); urls.append(u) }
            }
            share = SharePayload(urls: urls)
        }
    }
    private func printNow() {
        guard UIPrintInteractionController.isPrintingAvailable else { library.error = L("A impressão não está disponível neste aparelho. Exporte em PDF."); return }
        Busy.shared.run("Preparando a impressão…") {
            let data = try await pdf(), c = UIPrintInteractionController.shared, info = UIPrintInfo(dictionary: nil)
            info.jobName = base; info.outputType = o.tone == .color ? (o.layout == "contact" ? .general : .photo) : .grayscale; info.orientation = plan.size.width > plan.size.height ? .landscape : .portrait
            let choice = PaperChoice(size: plan.size.applying(CGAffineTransform(scaleX: 72 / 25.4, y: 72 / 25.4))); PaperChoice.current = choice
            c.printInfo = info; c.delegate = choice; c.showsNumberOfCopies = true; c.showsPaperSelectionForLoadedPapers = true
            // A folha do sistema abre em 1 cópia: as cópias pedidas vão como páginas repetidas.
            c.printingItem = nil; c.printingItems = nil
            if o.copies > 1 { c.printingItems = Array(repeating: data, count: o.copies) } else { c.printingItem = data }
            c.present(animated: true) { _, done, error in
                if let error { MediaLibrary.shared.error = error.localizedDescription } else if done { Busy.shared.say(L("Enviado para a impressora")) }
                PaperChoice.current = nil
            }
        }
    }
}
/// Pede à impressora o papel do tamanho escolhido.
private final class PaperChoice: NSObject, UIPrintInteractionControllerDelegate {
    @MainActor static var current: PaperChoice?
    let size: CGSize
    init(size: CGSize) { self.size = size }
    func printInteractionController(_: UIPrintInteractionController, choosePaper list: [UIPrintPaper]) -> UIPrintPaper { UIPrintPaper.bestPaper(forPageSize: size, withPapersFrom: list) }
}
