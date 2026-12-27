import PDFKit
import PencilKit
import SwiftUI

/// Imagem carimbada na página (assinatura). O PDFKit grava o desenho junto do arquivo.
final class ImageStamp: PDFAnnotation {
    private var image: UIImage?
    var picture: UIImage? { image }
    init(_ im: UIImage, _ b: CGRect) { image = im; super.init(bounds: b, forType: .stamp, withProperties: nil) }
    required init?(coder: NSCoder) { super.init(coder: coder) }
    override func draw(with box: PDFDisplayBox, in c: CGContext) {
        guard let cg = image?.cgImage else { super.draw(with: box, in: c); return }
        c.saveGState(); c.draw(cg, in: bounds); c.restoreGState()
    }
}

@MainActor
final class PDFSession: NSObject, ObservableObject {
    enum Tool: Equatable { case read, pen, marker, eraser, text, note, sign, place, seal }
    enum Change { case add(PDFAnnotation, PDFPage), remove(PDFAnnotation, PDFPage) }
    let view = PDFView()
    /// Ferramenta já escolhida para o próximo PDF aberto.
    static var start: Tool?
    let entry: FileEntry, file: URL
    @Published var document: PDFDocument?
    @Published var locked = false
    @Published var tool = Tool.read { didSet { apply() } }
    @Published var color = UIColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)
    @Published var width: CGFloat = 2.5
    @Published private(set) var dirty = false
    @Published private(set) var hasSelection = false
    @Published private(set) var page = 0
    @Published private(set) var undo: [Change] = []
    @Published private(set) var redo: [Change] = []
    @Published var signature: UIImage?
    /// Assinatura recém-colocada, que ainda pode ser movida.
    @Published private(set) var placed: (a: ImageStamp, page: PDFPage)?
    /// Lugar escolhido para a assinatura digital.
    @Published var spot: (page: Int, point: CGPoint)?
    /// PDF já assinado com certificado: alterações vão para uma cópia.
    let signed: Bool
    /// Ponto tocado que espera um texto.
    @Published var asking: (point: CGPoint, page: PDFPage, note: Bool)?
    private var pan: UIPanGestureRecognizer!, tap: UITapGestureRecognizer!
    private let shape = CAShapeLayer()
    private var stroke: [CGPoint] = [], strokePage: PDFPage?

    init(_ e: FileEntry, _ u: URL) {
        entry = e; file = u; signed = PDFSigner.signed(u); super.init()
        document = PDFDocument(url: u); locked = document?.isLocked ?? false
        view.document = document; view.autoScales = true; view.displayMode = .singlePageContinuous; view.displaysPageBreaks = true
        view.backgroundColor = .clear; view.pageShadowsEnabled = true; view.isFindInteractionEnabled = true
        pan = UIPanGestureRecognizer(target: self, action: #selector(drag)); pan.maximumNumberOfTouches = 1; pan.isEnabled = false
        tap = UITapGestureRecognizer(target: self, action: #selector(touch)); tap.isEnabled = false; tap.delegate = self
        view.addGestureRecognizer(pan); view.addGestureRecognizer(tap)
        shape.fillColor = nil; shape.lineCap = .round; shape.lineJoin = .round; view.layer.addSublayer(shape)
        let n = NotificationCenter.default
        n.addObserver(self, selector: #selector(selected), name: .PDFViewSelectionChanged, object: view)
        n.addObserver(self, selector: #selector(paged), name: .PDFViewPageChanged, object: view)
        // Campos de formulário preenchidos também contam como alteração.
        n.addObserver(self, selector: #selector(filled), name: UITextField.textDidEndEditingNotification, object: nil)
        n.addObserver(self, selector: #selector(filled), name: UITextView.textDidEndEditingNotification, object: nil)
    }
    func unlock(_ s: String) -> Bool {
        guard let d = document, d.unlock(withPassword: s) else { return false }
        locked = false; view.document = nil; view.document = d; return true
    }
    @objc private func selected() { hasSelection = !(view.currentSelection?.string ?? "").isEmpty }
    @objc private func paged() { if let p = view.currentPage, let d = document { page = d.index(for: p) } }
    @objc private func filled(_ n: Notification) { if let v = n.object as? UIView, v.isDescendant(of: view) { dirty = true } }

    private func apply() {
        let draw = tool == .pen || tool == .marker || tool == .eraser || tool == .place
        if tool != .place { placed = nil }
        pan.isEnabled = draw; tap.isEnabled = ![.read, .pen, .marker, .place].contains(tool)
        // Desenhando, a rolagem passa a pedir dois dedos.
        for s in scrolls(view) { s.panGestureRecognizer.minimumNumberOfTouches = draw ? 2 : 1 }
        if tool != .read { view.clearSelection() }
    }
    private func scrolls(_ v: UIView) -> [UIScrollView] { v.subviews.flatMap { ($0 as? UIScrollView).map { [$0] } ?? scrolls($0) } }

    @objc private func drag(_ g: UIPanGestureRecognizer) {
        let at = g.location(in: view)
        if tool == .eraser { erase(at); return }
        if tool == .place { if let (a, p) = placed { let t = g.translation(in: view), o = view.convert(CGPoint.zero, to: p), n = view.convert(t, to: p); g.setTranslation(.zero, in: view); a.bounds = a.bounds.offsetBy(dx: n.x - o.x, dy: n.y - o.y); redraw(a, p) }; return }
        switch g.state {
        case .began:
            let t = g.translation(in: view), start = CGPoint(x: at.x - t.x, y: at.y - t.y)
            strokePage = view.page(for: start, nearest: true); stroke = [start, at]
            shape.strokeColor = (tool == .marker ? color.withAlphaComponent(0.35) : color).cgColor; shape.lineWidth = penWidth * view.scaleFactor
        case .changed: stroke.append(at)
        case .ended: stroke.append(at); finish(); return
        default: stroke = []; shape.path = nil; return
        }
        shape.path = Self.smooth(stroke).cgPath
    }
    private var penWidth: CGFloat { tool == .marker ? width * 5 : width }
    private func finish() {
        defer { stroke = []; shape.path = nil; strokePage = nil }
        guard let p = strokePage, stroke.count > 1 else { return }
        let pts = stroke.map { view.convert($0, to: p) }, w = penWidth
        var box = CGRect(origin: pts[0], size: .zero); for q in pts { box = box.union(CGRect(origin: q, size: .zero)) }
        box = box.insetBy(dx: -w, dy: -w)
        let a = PDFAnnotation(bounds: box, forType: .ink, withProperties: nil)
        // O traço é relativo ao canto da anotação.
        a.add(Self.smooth(pts.map { CGPoint(x: $0.x - box.minX, y: $0.y - box.minY) }))
        a.color = tool == .marker ? color.withAlphaComponent(0.35) : color
        let b = PDFBorder(); b.lineWidth = w; a.border = b
        put(a, p)
    }
    static func smooth(_ p: [CGPoint]) -> UIBezierPath {
        let b = UIBezierPath(); guard let f = p.first else { return b }
        b.move(to: f)
        for i in 1..<max(1, p.count) { let m = CGPoint(x: (p[i - 1].x + p[i].x) / 2, y: (p[i - 1].y + p[i].y) / 2); b.addQuadCurve(to: m, controlPoint: p[i - 1]) }
        if let l = p.last { b.addLine(to: l) }
        return b
    }
    @objc private func touch(_ g: UITapGestureRecognizer) {
        let at = g.location(in: view)
        if tool == .eraser { erase(at); return }
        guard let p = view.page(for: at, nearest: false) else { return }
        let q = view.convert(at, to: p)
        switch tool {
        case .text: asking = (q, p, false)
        case .note: asking = (q, p, true)
        case .sign:
            guard let im = signature else { return }
            let w: CGFloat = 170, h = w * im.size.height / max(1, im.size.width)
            let a = ImageStamp(im, CGRect(x: q.x - w / 2, y: q.y - h / 2, width: w, height: h)); put(a, p); tool = .place; placed = (a, p)
        case .seal: if let d = document { spot = (d.index(for: p), q); tool = .read }
        default: break
        }
    }
    private func redraw(_ a: PDFAnnotation, _ p: PDFPage) { p.removeAnnotation(a); p.addAnnotation(a); dirty = true }
    func resize(_ k: CGFloat) { guard let (a, p) = placed else { return }; let b = a.bounds, w = min(600, max(30, b.width * k)), h = b.height * w / b.width; a.bounds = CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h); redraw(a, p) }
    func discardPlaced() { guard let (a, _) = placed, case .add(let l, _)? = undo.last, l === a else { return }; undoLast(); redo.removeLast(); tool = .read }
    /// Repete a rubrica no mesmo lugar das demais páginas.
    func everyPage() {
        guard let (a, from) = placed, let d = document, let im = a.picture else { return }
        for i in 0..<d.pageCount { if let p = d.page(at: i), p !== from { put(ImageStamp(im, a.bounds), p) } }
        tool = .read; Busy.shared.say(L("Aplicada em {0} páginas", d.pageCount))
    }
    private func erase(_ at: CGPoint) {
        guard let p = view.page(for: at, nearest: false) else { return }
        let q = view.convert(at, to: p)
        if let a = p.annotations.last(where: { !["Widget", "Link", "Popup"].contains($0.type ?? "") && $0.bounds.insetBy(dx: -6, dy: -6).contains(q) }) { p.removeAnnotation(a); log(.remove(a, p)) }
    }
    func answer(_ text: String) {
        guard let a = asking else { return }; asking = nil
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        if a.note {
            let n = PDFAnnotation(bounds: CGRect(x: a.point.x - 12, y: a.point.y - 12, width: 24, height: 24), forType: .text, withProperties: nil); n.contents = t; n.color = .systemYellow; put(n, a.page)
        } else {
            let f = UIFont.systemFont(ofSize: 10 + width * 1.6), s = (t as NSString).boundingRect(with: CGSize(width: 360, height: 2000), options: .usesLineFragmentOrigin, attributes: [.font: f], context: nil).size
            let n = PDFAnnotation(bounds: CGRect(x: a.point.x, y: a.point.y - s.height, width: s.width + 14, height: s.height + 8), forType: .freeText, withProperties: nil)
            n.contents = t; n.font = f; n.fontColor = color; n.color = .clear; put(n, a.page)
        }
        tool = .read
    }
    func markup(_ kind: PDFAnnotationSubtype) {
        guard let s = view.currentSelection else { return }
        for l in s.selectionsByLine() { for p in l.pages {
            let a = PDFAnnotation(bounds: l.bounds(for: p), forType: kind, withProperties: nil)
            a.color = kind == .highlight ? UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 0.55) : kind == .strikeOut ? .systemRed : color
            put(a, p)
        } }
        view.clearSelection()
    }
    private func put(_ a: PDFAnnotation, _ p: PDFPage) { p.addAnnotation(a); log(.add(a, p)) }
    private func log(_ c: Change) { undo.append(c); redo = []; dirty = true }
    func undoLast() { guard let c = undo.popLast() else { return }; redo.append(c); flip(c, back: true) }
    func redoLast() { guard let c = redo.popLast() else { return }; undo.append(c); flip(c, back: false) }
    private func flip(_ c: Change, back: Bool) {
        switch c {
        case .add(let a, let p): if back { p.removeAnnotation(a) } else { p.addAnnotation(a) }
        case .remove(let a, let p): if back { p.addAnnotation(a) } else { p.removeAnnotation(a) }
        }
        dirty = true
    }
    /// Mudança nas páginas: o histórico de anotações deixa de valer.
    func pagesChanged() { undo = []; redo = []; dirty = true; view.layoutDocumentView(); objectWillChange.send() }

    func save() async throws {
        view.endEditing(true)
        guard let d = document else { return }
        let dir = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: dir) }
        let u = dir.appendingPathComponent(file.lastPathComponent)
        try PDFEngine.write(d, u)
        // Confere antes de substituir o original.
        guard let c = PDFDocument(url: u), c.isLocked || c.pageCount == d.pageCount else { throw PDFEngine.Failure(L("Não foi possível gravar o PDF.")) }
        if signed {
            let s = try Places.shared.source(entry.source), f = FolderRef(source: entry.source, path: entry.parent ?? "", name: ""), n = FileNames.free((entry.name as NSString).deletingPathExtension + " (\(L("cópia"))).pdf", taken: Set(try await s.list(f).map(\.name)))
            try await s.store(u, name: n, in: f, replacing: nil, progress: { _ in }); dirty = false; Explorer.shared.changed(f); return
        }
        try await Places.shared.source(entry.source).store(u, name: entry.name, in: FolderRef(source: entry.source, path: entry.parent ?? "", name: ""), replacing: entry, progress: { _ in })
        if entry.url == nil { try? FileManager.default.removeItem(at: file); try? FileManager.default.copyItem(at: u, to: file) }
        dirty = false; Explorer.shared.changed(FolderRef(source: entry.source, path: entry.parent ?? "", name: ""))
    }
    /// Cópia atual para compartilhar ou imprimir, com as alterações ainda não salvas.
    func snapshot() throws -> URL {
        view.endEditing(true)
        guard let d = document else { throw PDFEngine.Failure(L("Não foi possível gravar o PDF.")) }
        let u = try TempFolder.make().appendingPathComponent(file.lastPathComponent); try PDFEngine.write(d, u); return u
    }
}
extension PDFSession: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
}

private struct PDFCanvas: UIViewRepresentable { let view: PDFView; func makeUIView(context: Context) -> PDFView { view }; func updateUIView(_: PDFView, context: Context) {} }

struct PDFEditorView: View {
    @StateObject private var s: PDFSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var width
    @State private var side = false
    @State private var organizing = false
    @State private var signing = false
    @State private var checking = false
    @State private var closing = false
    @State private var password = ""
    @State private var wrong = false
    @State private var typed = ""
    @State private var share: SharePayload?
    @State private var error: String?
    @State private var saving = false
    private let colors: [UIColor] = [.black, UIColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1), .systemRed, .systemGreen, .systemOrange, .systemPurple]
    init(entry: FileEntry, file: URL) { _s = StateObject(wrappedValue: PDFSession(entry, file)) }

    var body: some View {
        NavigationStack {
            Group {
                if s.document == nil { ContentUnavailableView("Não foi possível abrir este PDF", systemImage: "exclamationmark.triangle") }
                else if s.locked { lock } else { editor }
            }
            .background(p.deep.ignoresSafeArea())
            .navigationTitle(s.entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { bar }
        }
        .sheet(isPresented: $organizing) { if let d = s.document { PageOrganizer(document: d, name: s.entry.name) { s.pagesChanged() }.themed() } }
        .sheet(isPresented: $signing) { SignatureBankView(use: { s.signature = $0; s.tool = .sign; Busy.shared.say(L("Toque onde a assinatura deve ficar.")) }, certificate: { s.tool = .seal; Busy.shared.say(L("Toque onde o carimbo da assinatura digital deve ficar.")) }).themed() }
        .sheet(isPresented: Binding(get: { s.spot != nil }, set: { if !$0 { s.spot = nil } })) { CertificateSignSheet(files: [s.entry], spot: s.spot, source: { s.dirty ? try s.snapshot() : s.file }) { l in dismiss(); if let e = l.first { Task { try? await Task.sleep(for: .milliseconds(700)); Explorer.shared.open(e) } } }.themed() }
        .sheet(isPresented: $checking) { SignatureReportView(file: s.file).themed() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .alert(s.asking?.note == true ? "Nota" : "Texto na página", isPresented: Binding(get: { s.asking != nil }, set: { if !$0 { s.asking = nil } })) {
            TextField("Escreva aqui", text: $typed, axis: .vertical); Button("Adicionar") { s.answer(typed); typed = "" }; Button("Cancelar", role: .cancel) { typed = "" }
        }
        .alert("PDF", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
        .confirmationDialog("Salvar as alterações?", isPresented: $closing, titleVisibility: .visible) { Button("Salvar") { save(close: true) }; Button("Descartar", role: .destructive) { dismiss() } }
        .interactiveDismissDisabled()
        .onAppear { if let t = PDFSession.start { PDFSession.start = nil; if t == .sign { Task { try? await Task.sleep(for: .milliseconds(500)); signing = true } } else { s.tool = t } } }
    }
    private var lock: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(p.accent); Text("Este PDF tem senha").font(.headline)
            SecureField("Senha", text: $password).textFieldStyle(.roundedBorder).frame(maxWidth: 280).onSubmit(open)
            if wrong { Text("Senha incorreta.").foregroundStyle(.red).font(.footnote) }
            Button("Abrir", action: open).buttonStyle(.gcpPrimary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func open() { wrong = !s.unlock(password) }

    private var editor: some View {
        HStack(spacing: 0) {
            if side, width == .regular { PDFSidebar(session: s).frame(width: 200).background(p.panel); Divider() }
            PDFCanvas(view: s.view).ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .bottom) { tools.padding(.bottom, 14) }
        .overlay(alignment: .topTrailing) { if let d = s.document { Text(verbatim: "\(s.page + 1) / \(d.pageCount)").font(.caption.monospacedDigit().weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6).background(.ultraThinMaterial, in: Capsule()).padding(12) } }
    }
    private var tools: some View {
        VStack(spacing: 8) {
            if s.hasSelection {
                HStack(spacing: 4) { mark("highlighter", "Realçar", .highlight); mark("underline", "Sublinhar", .underline); mark("strikethrough", "Riscar", .strikeOut); item("doc.on.doc", "Copiar", false) { UIPasteboard.general.string = s.view.currentSelection?.string; Busy.shared.say(L("Copiado")) } }.floating(p)
            }
            if s.signed { Button { checking = true } label: { Label("PDF com assinatura digital. Alterações vão para uma cópia.", systemImage: "checkmark.seal.fill").font(.footnote.weight(.medium)) }.floating(p) }
            if s.tool == .place, s.placed != nil {
                HStack(spacing: 6) { Text("Arraste para posicionar").font(.footnote).foregroundStyle(p.dim).padding(.leading, 6); item("minus.magnifyingglass", "Diminuir", false) { s.resize(0.85) }; item("plus.magnifyingglass", "Aumentar", false) { s.resize(1.18) }; item("trash", "Remover", false) { s.discardPlaced() }; Button("Em todas as páginas") { s.everyPage() }.buttonStyle(.gcp); Button("Pronto") { s.tool = .read }.buttonStyle(.gcpPrimary) }.floating(p)
            }
            if [.pen, .marker, .text].contains(s.tool) {
                HStack(spacing: 10) {
                    ForEach(colors, id: \.self) { c in Button { s.color = c } label: { Circle().fill(Color(uiColor: c)).frame(width: 26, height: 26).overlay(Circle().stroke(p.accent, lineWidth: s.color == c ? 3 : 0).padding(-4)) }.buttonStyle(.plain).frame(width: 34, height: 40) }
                    Slider(value: $s.width, in: 1...8).frame(width: 120).accessibilityLabel("Espessura")
                }.floating(p)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    item("hand.draw", "Ler", s.tool == .read) { s.tool = .read }
                    item("pencil.tip", "Caneta", s.tool == .pen) { s.tool = .pen }
                    item("highlighter", "Marcador", s.tool == .marker) { s.tool = .marker }
                    item("eraser", "Borracha", s.tool == .eraser) { s.tool = .eraser }
                    item("textformat", "Texto", s.tool == .text) { s.tool = .text }
                    item("note.text", "Nota", s.tool == .note) { s.tool = .note }
                    item("signature", "Assinar", s.tool == .sign) { signing = true }
                    Divider().frame(height: 28)
                    item("arrow.uturn.backward", "Desfazer", false) { s.undoLast() }.disabled(s.undo.isEmpty)
                    item("arrow.uturn.forward", "Refazer", false) { s.redoLast() }.disabled(s.redo.isEmpty)
                }
            }.fixedSize(horizontal: width == .regular, vertical: true).floating(p)
        }.padding(.horizontal, 12)
    }
    private func mark(_ i: String, _ t: String, _ k: PDFAnnotationSubtype) -> some View { item(i, t, false) { s.markup(k) } }
    private func item(_ i: String, _ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: i).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 42).foregroundStyle(on ? p.background : p.text).background(on ? p.accent : .clear, in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle()) }
            .buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(Text(L(t))).accessibilityAddTraits(on ? .isSelected : []).help(L(t))
    }
    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Fechar") { s.view.endEditing(true); if s.dirty { closing = true } else { dismiss() } } }
        if s.document != nil, !s.locked {
            if width == .regular { ToolbarItem(placement: .topBarLeading) { Button("Miniaturas", systemImage: "sidebar.left") { withAnimation { side.toggle() } } } }
            ToolbarItem(placement: .primaryAction) { Button("Buscar", systemImage: "magnifyingglass") { s.view.findInteraction.presentFindNavigator(showingReplace: false) }.keyboardShortcut("f") }
            ToolbarItem(placement: .primaryAction) { Button("Páginas", systemImage: "square.grid.3x3") { organizing = true } }
            ToolbarItem(placement: .primaryAction) {
                Menu("Mais", systemImage: "ellipsis.circle") {
                    if !s.dirty { Menu("Ferramentas", systemImage: "wand.and.stars") { ContextMenuTools(files: [s.entry]) { dismiss() } }; Divider() }
                    Button("Conferir assinaturas", systemImage: "checkmark.seal") { checking = true }
                    Button("Compartilhar", systemImage: "square.and.arrow.up") { attempt { share = SharePayload(urls: [try s.snapshot()]) } }
                    Button("Imprimir", systemImage: "printer") { attempt { let c = UIPrintInteractionController.shared; c.printingItem = try s.snapshot(); c.present(animated: true) } }
                    Picker("Exibição", selection: Binding(get: { s.view.displayMode }, set: { s.view.displayMode = $0; s.view.autoScales = true; s.objectWillChange.send() })) { Text("Contínua").tag(PDFDisplayMode.singlePageContinuous); Text("Uma página").tag(PDFDisplayMode.singlePage); Text("Duas páginas").tag(PDFDisplayMode.twoUpContinuous) }
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Salvar") { save(close: false) }.bold().disabled(!s.dirty || saving).keyboardShortcut("s") }
        }
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { self.error = error.localizedDescription } }
    private func save(close: Bool) {
        saving = true
        Task { do { try await s.save(); Busy.shared.say(s.signed ? L("Cópia salva. O original assinado não mudou.") : L("PDF salvo")); if close { dismiss() } } catch { self.error = error.localizedDescription }; saving = false }
    }
}
private extension View { func floating(_ p: Palette) -> some View { padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(p.text.opacity(0.08))).shadow(color: .black.opacity(0.18), radius: 14, y: 5) } }

private struct PDFSidebar: View {
    @ObservedObject var session: PDFSession
    @State private var outline = false
    private struct Row: Identifiable { let id: Int, title: String, level: Int, to: PDFDestination? }
    var body: some View {
        VStack(spacing: 0) {
            if session.document?.outlineRoot != nil { Picker("Painel", selection: $outline) { Text("Páginas").tag(false); Text("Sumário").tag(true) }.pickerStyle(.segmented).padding(8) }
            if outline { List(rows) { r in Button { if let d = r.to { session.view.go(to: d) } } label: { Text(r.title).font(.footnote).padding(.leading, CGFloat(r.level) * 10) }.buttonStyle(.plain) }.listStyle(.plain).scrollContentBackground(.hidden) }
            else { Thumbs(view: session.view) }
        }
    }
    private var rows: [Row] {
        var out: [Row] = []
        func walk(_ o: PDFOutline, _ l: Int) { for i in 0..<o.numberOfChildren where out.count < 2000 { if let c = o.child(at: i) { out.append(Row(id: out.count, title: c.label ?? "", level: l, to: c.destination)); walk(c, l + 1) } } }
        if let r = session.document?.outlineRoot { walk(r, 0) }
        return out
    }
    private struct Thumbs: UIViewRepresentable {
        let view: PDFView
        func makeUIView(context: Context) -> PDFThumbnailView { let t = PDFThumbnailView(); t.pdfView = view; t.layoutMode = .vertical; t.thumbnailSize = CGSize(width: 130, height: 170); t.backgroundColor = .clear; return t }
        func updateUIView(_: PDFThumbnailView, context: Context) {}
    }
}

/// Grade de páginas: reordenar, girar, excluir, inserir e extrair.
struct PageOrganizer: View {
    let document: PDFDocument, name: String
    let changed: () -> Void
    @State private var pages: [PDFPage] = []
    @State private var picked: Set<ObjectIdentifier> = []
    @State private var inserting = false
    @State private var error: String?
    @State private var version = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 16)], spacing: 18) {
                    ForEach(Array(pages.enumerated()), id: \.element) { n, page in
                        let on = picked.contains(ObjectIdentifier(page))
                        VStack(spacing: 6) {
                            Image(uiImage: page.thumbnail(of: CGSize(width: 260, height: 340), for: .cropBox)).resizable().scaledToFit().frame(height: 170).background(.white).clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? p.accent : p.text.opacity(0.12), lineWidth: on ? 4 : 1)).overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, p.accent).font(.title3).padding(6) } }
                                .id("\(version)-\(page.rotation)")
                            Text(verbatim: "\(n + 1)").font(.caption.monospacedDigit()).foregroundStyle(p.dim)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if on { picked.remove(ObjectIdentifier(page)) } else { picked.insert(ObjectIdentifier(page)) } }
                        .accessibilityElement(children: .ignore).accessibilityLabel(L("página {0}", n + 1)).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                        .draggable("gcp-page-\(n)")
                        .dropDestination(for: String.self) { s, _ in guard let f = s.first, f.hasPrefix("gcp-page-"), let i = Int(f.dropFirst(9)) else { return false }; move(i, n); return true }
                    }
                }.padding(20)
            }
            .background(p.background).navigationTitle("Páginas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) { Button(picked.count == pages.count ? "Limpar" : "Selecionar tudo") { picked = picked.count == pages.count ? [] : Set(pages.map(ObjectIdentifier.init)) } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Girar", systemImage: "rotate.right") { for q in chosen { q.rotation = (q.rotation + 90) % 360 }; touch() }.disabled(picked.isEmpty)
                    Spacer()
                    Button("Mover para o início", systemImage: "arrow.up.to.line") { let c = chosen; for (n, q) in c.enumerated() { document.removePage(at: document.index(for: q)); document.insert(q, at: n) }; touch() }.disabled(picked.isEmpty)
                    Spacer()
                    Button("Extrair", systemImage: "doc.badge.plus") { extract() }.disabled(picked.isEmpty)
                    Spacer()
                    Button("Inserir PDF", systemImage: "plus.rectangle.on.rectangle") { inserting = true }
                    Spacer()
                    Button("Excluir", systemImage: "trash", role: .destructive) { for q in chosen { document.removePage(at: document.index(for: q)) }; touch() }.disabled(picked.isEmpty || picked.count == pages.count)
                }
            }
            .fileImporter(isPresented: $inserting, allowedContentTypes: [.pdf]) { r in
                do {
                    let u = try r.get(), ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    let d = try PDFEngine.open(u), at = chosen.last.map { document.index(for: $0) + 1 } ?? document.pageCount
                    for i in 0..<d.pageCount { if let q = d.page(at: i)?.copy() as? PDFPage { document.insert(q, at: at + i) } }
                    touch()
                } catch { self.error = error.localizedDescription }
            }
            .alert("PDF", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
        }.onAppear(perform: load)
    }
    private var chosen: [PDFPage] { pages.filter { picked.contains(ObjectIdentifier($0)) } }
    private func load() { pages = (0..<document.pageCount).compactMap { document.page(at: $0) } }
    private func touch() { load(); let all = Set(pages.map(ObjectIdentifier.init)); picked.formIntersection(all); version += 1; changed() }
    private func move(_ a: Int, _ b: Int) { guard a != b, let q = document.page(at: a) else { return }; document.removePage(at: a); document.insert(q, at: b); touch() }
    private func extract() {
        do {
            let d = PDFDocument(); for q in chosen { if let c = q.copy() as? PDFPage { d.insert(c, at: d.pageCount) } }
            let dir = try TempFolder.make(), u = dir.appendingPathComponent((name as NSString).deletingPathExtension + " - " + L("extraído") + ".pdf")
            try PDFEngine.write(d, u); Transfers.shared.save([u], to: Explorer.shared.output, title: L("Extrair páginas"), cleanup: dir); Busy.shared.say(L("Páginas salvas em um novo PDF")); picked = []
        } catch { self.error = error.localizedDescription }
    }
}

