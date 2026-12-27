import Combine
import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Fotos reduzidas e já com efeito, guardadas entre os redesenhos.
final class CollagePhotos: @unchecked Sendable {
    private let cache = NSCache<NSString, CGImage>()
    private let lock = NSLock()
    private var urls: [UUID: URL] = [:]
    init() { cache.totalCostLimit = 400 << 20 }
    func set(_ u: [UUID: URL]) { lock.lock(); urls = u; lock.unlock() }
    func image(_ id: UUID, _ look: PhotoLook, _ side: CGFloat) -> CGImage? {
        lock.lock(); let url = urls[id]; lock.unlock()
        guard let url else { return nil }
        // Tamanhos em degraus: mexer no zoom não recarrega a cada quadro.
        let px = [256, 512, 900, 1400, 2200, 3200, 4600].first { CGFloat($0) >= side } ?? 4600
        let key = "\(id)|\(look.rawValue)|\(px)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let raw = CreateImageIO.load(url, max: px) else { return nil }
        let im = look.apply(raw)
        cache.setObject(im, forKey: key, cost: im.bytesPerRow * im.height)
        return im
    }
}

@MainActor
final class CollageModel: ObservableObject {
    @Published private(set) var pages: [CollagePage] = [CollagePage()]
    @Published private(set) var current = 0
    @Published var selected: Int?
    @Published var tray: [UUID] = []
    /// Camadas da página atual, editadas com as mesmas ferramentas do editor de fotos.
    @Published private(set) var doc: PhotoDocument
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    let photos = CollagePhotos()
    private struct Snapshot: Codable { var pages: [CollagePage]; var current: Int; var tray: [UUID] }
    private var past: [Snapshot] = [], future: [Snapshot] = []
    private var bag: Set<AnyCancellable> = []
    private var gesture: Snapshot?
    private let draft = JSONStore<Snapshot?>("collage-draft.json", default: nil)

    init() { doc = Self.document(CollagePage()); attach() }
    var page: CollagePage { pages.indices.contains(current) ? pages[current] : CollagePage() }
    var hasDraft: Bool { draft.value?.pages.contains { $0.cells.contains { $0.item != nil } } == true }
    private var snap: Snapshot { Snapshot(pages: pages, current: current, tray: tray) }

    private static func document(_ p: CollagePage) -> PhotoDocument {
        let d = PhotoDocument(item: nil, url: URL(fileURLWithPath: "/dev/null"), name: L("colagem"))
        d.canvasSize = p.size; d.state.layers = p.layers
        return d
    }
    private func attach() {
        bag = []
        var count = doc.history.count
        doc.$state.dropFirst().sink { [weak self] s in
            guard let self, self.pages.indices.contains(self.current), self.pages[self.current].layers != s.layers else { return }
            self.pages[self.current].layers = s.layers; self.save()
        }.store(in: &bag)
        doc.$history.dropFirst().sink { [weak self] h in
            guard let self else { return }
            if h.count > count, let last = h.last {
                var s = self.snap
                if s.pages.indices.contains(s.current) { s.pages[s.current].layers = last.layers }
                self.remember(s)
            }
            count = h.count
        }.store(in: &bag)
        doc.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
    }
    private func reload() { doc = Self.document(page); attach(); if let s = selected, s >= page.cells.count { selected = nil } }
    private func remember(_ s: Snapshot) { past.append(s); if past.count > 60 { past.removeFirst() }; future = []; flags() }
    private func flags() { canUndo = !past.isEmpty; canRedo = !future.isEmpty }
    private func save() { draft.value = snap }

    func change(_ f: (inout CollagePage) -> Void) {
        guard pages.indices.contains(current) else { return }
        var p = pages[current]; f(&p)
        if p == pages[current] { return }
        let before = snap, resized = p.size != pages[current].size
        pages[current] = p
        if gesture == nil { remember(before) }
        if resized { doc.canvasSize = p.size }
        save()
    }
    func begin() { if gesture == nil { gesture = snap } }
    func end() { if let g = gesture, g.pages != pages { remember(g) }; gesture = nil }
    private func restore(_ s: Snapshot) { pages = s.pages; current = min(s.current, max(0, s.pages.count - 1)); tray = s.tray; reload(); flags(); save() }
    func undo() { guard let s = past.popLast() else { return }; future.append(snap); restore(s) }
    func redo() { guard let s = future.popLast() else { return }; past.append(snap); restore(s) }
    func restoreDraft() { if let d = draft.value { past = []; future = []; restore(d) } }

    func start(_ ids: [UUID]) {
        tray = ids
        var p = CollagePage(n: max(ids.isEmpty ? 4 : 1, min(ids.count, 30)))
        for (i, id) in ids.prefix(p.cells.count).enumerated() { p.cells[i].item = id }
        pages = [p]; current = 0; reload()
    }
    func go(_ i: Int) { guard pages.indices.contains(i) else { return }; current = i; selected = nil; reload(); save() }
    func add(_ p: CollagePage) { remember(snap); pages.insert(p, at: current + 1); current += 1; selected = nil; reload(); save() }
    func duplicatePage() { var p = page; p.id = UUID(); p.layers = p.layers.map { var l = $0; l.id = UUID(); return l }; add(p) }
    func deletePage() { guard pages.count > 1 else { return }; remember(snap); pages.remove(at: current); current = min(current, pages.count - 1); selected = nil; reload(); save() }
    func movePage(_ by: Int) { let j = current + by; guard pages.indices.contains(j) else { return }; remember(snap); pages.swapAt(current, j); current = j; save() }

    func addPhotos(_ ids: [UUID], fill: Bool = true) {
        for id in ids where !tray.contains(id) { tray.append(id) }
        if fill { change { p in var left = ids; for i in p.cells.indices where p.cells[i].item == nil && !left.isEmpty { p.cells[i].item = left.removeFirst() } } }
    }
    func fillEmpty() {
        change { p in
            let used = Set(p.cells.compactMap(\.item)); var left = tray.filter { !used.contains($0) }
            if left.isEmpty { left = tray }
            var k = 0
            for i in p.cells.indices where p.cells[i].item == nil && !left.isEmpty { p.cells[i].item = left[k % left.count]; k += 1 }
        }
    }
    func shuffle() { change { p in let s = p.cells.shuffled(); p.cells = s } }
    func swap(_ a: Int, _ b: Int) { change { p in if p.cells.indices.contains(a), p.cells.indices.contains(b) { p.cells.swapAt(a, b) } } }
    func place(_ id: UUID, at i: Int) { change { p in guard p.cells.indices.contains(i) else { return }; p.cells[i].item = id; p.cells[i].ox = 0; p.cells[i].oy = 0; p.cells[i].zoom = 1; p.cells[i].caption = "" } }
}

struct CollageView: View {
    let items: [MediaItem]
    @ObservedObject var library: MediaLibrary
    @StateObject private var m = CollageModel()
    @ObservedObject private var tools = CreateTools.shared
    enum Tab: String, CaseIterable { case layout, design, cell, page, draw, stickers, layers
        var title: String { switch self { case .layout: "Quadros"; case .design: "Design"; case .cell: "Quadro"; case .page: "Página"; case .draw: "Desenhar"; case .stickers: "Balões e figurinhas"; case .layers: "Camadas" } }
        var layerTools: Bool { self == .draw || self == .stickers || self == .layers }
    }
    @State private var tab: Tab = .layout
    @State private var image: UIImage?
    @State private var started = false
    @State private var picker = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var share: SharePayload?
    @State private var printing: PrintJob?
    @State private var asking = false
    @Environment(\.palette) private var p
    @Environment(\.roomy) private var roomy
    @Environment(\.displayScale) private var scale
    struct PrintJob: Identifiable { let id = UUID(); let sources: [PrintSource] }

    @ViewBuilder private var layout: some View {
        if roomy {
            HStack(spacing: 0) { VStack(spacing: 0) { stage; pagesBar; tray }; panel.frame(width: 360).background(p.panel) }
        } else {
            VStack(spacing: 0) { stage; pagesBar; tray; panel.frame(height: 300).background(p.panel) }
        }
    }
    private var barItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { m.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!m.canUndo).keyboardShortcut("z", modifiers: .command).accessibilityLabel(Text("Desfazer"))
            Button { m.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!m.canRedo).keyboardShortcut("z", modifiers: [.command, .shift]).accessibilityLabel(Text("Refazer"))
            exportMenu
        }
    }
    private var chrome: some View { layout.background(p.background).navigationTitle("Colagem").navigationBarTitleDisplayMode(.inline).toolbar { barItems } }
    private var live: some View {
        chrome
        .onAppear { begin() }
        .onChange(of: library.items) { index() }
        .onChange(of: tab) { if !tab.layerTools { m.doc.selectedLayer = nil; tools.tool = .select } else { m.selected = nil } }
        .onChange(of: photos) { importPhotos() }
    }
    var body: some View {
        live
        .sheet(isPresented: $picker) { LibraryPhotoPicker { l in m.addPhotos(l.map(\.id)) }.themed() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .sheet(item: $printing) { j in NavigationStack { PrintSetupView(sources: j.sources, library: library) }.themed() }
        .confirmationDialog("Excluir esta página? Os balões e textos dela também saem.", isPresented: $asking, titleVisibility: .visible) { Button("Excluir página", role: .destructive) { m.deletePage() } }
        .busyOverlay()
    }
    private func begin() {
        index()
        if started { return }
        started = true
        m.start(items.filter { $0.kind == .photo }.map(\.id))
    }
    private func index() { m.photos.set(Dictionary(library.items.filter { $0.kind == .photo }.map { ($0.id, library.file(for: $0)) }, uniquingKeysWith: { a, _ in a })) }
    private func importPhotos() {
        let picked = photos
        if picked.isEmpty { return }
        photos = []
        Busy.shared.run("Adicionando imagens") {
            var urls: [URL] = []
            for i in picked { if let f = try await i.loadTransferable(type: ImportedPhoto.self) { urls.append(f.url) } }
            let before = Set(library.items.map(\.id))
            await library.importFiles(urls)
            index(); m.addPhotos(library.items.filter { !before.contains($0.id) && $0.kind == .photo }.map(\.id))
        }
    }

    // MARK: Página

    private var stage: some View {
        GeometryReader { geo in
            let pg = m.page, r = Self.frame(pg, in: geo.size), k: CGFloat = r.width / CGFloat(pg.w)
            ZStack(alignment: .topLeading) {
                if let image { Image(uiImage: image).resizable().frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).shadow(radius: 5).accessibilityLabel(Text("Página da colagem")) }
                if tab.layerTools { LayersOverlay(doc: m.doc, rect: r, drawing: tab == .draw) }
                else { CollageHandles(m: m, rect: r) { tab = .cell } }
            }
            .task(id: RenderKey(page: pg, width: (r.width * scale).rounded())) { await redraw(pg, (r.width * scale).rounded()) }
            .dropDestination(for: String.self) { s, at in
                guard let id = s.first.flatMap(UUID.init(uuidString:)) else { return false }
                let q = CGPoint(x: (at.x - r.minX) / k, y: (at.y - r.minY) / k)
                guard let c = CollageGeometry(pg).cells.last(where: { CollageGeometry.inside($0.poly, q) }) else { return false }
                m.place(id, at: c.i); return true
            }
        }.clipped()
    }
    private static func frame(_ q: CollagePage, in size: CGSize) -> CGRect {
        let pw = CGFloat(q.w), ph = CGFloat(q.h), k: CGFloat = max(0.001, min((size.width - 24) / pw, (size.height - 24) / ph)), w = pw * k, h = ph * k
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
    private struct RenderKey: Equatable { let page: CollagePage, width: CGFloat }
    private func redraw(_ page: CollagePage, _ w: CGFloat) async {
        let photos = m.photos
        let t = Task.detached(priority: .userInitiated) { CollageRenderer.render(page, width: max(64, min(w, 2400))) { photos.image($0, $1, $2) } }
        let im = await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
        if !Task.isCancelled, let im { image = UIImage(cgImage: im) }
    }
    private var pagesBar: some View {
        HStack(spacing: 6) {
            IconButton("Página anterior", "chevron.left") { m.go(m.current - 1) }.disabled(m.current == 0)
            Text(verbatim: "\(m.current + 1) / \(m.pages.count)").font(.subheadline.monospacedDigit())
            IconButton("Próxima página", "chevron.right") { m.go(m.current + 1) }.disabled(m.current == m.pages.count - 1)
            Spacer()
            Menu {
                Button { add(CollagePage(n: 4, page: m.page.pageID)) } label: { Label("Nova página", systemImage: "plus.rectangle") }
                Button { comicPage() } label: { Label("Nova página de HQ", systemImage: "book") }
                Button { comicCover() } label: { Label("Nova capa de HQ", systemImage: "star") }
                Button { m.duplicatePage() } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
                Button { m.movePage(-1) } label: { Label("Mover para antes", systemImage: "arrow.left") }.disabled(m.current == 0)
                Button { m.movePage(1) } label: { Label("Mover para depois", systemImage: "arrow.right") }.disabled(m.current == m.pages.count - 1)
                Button(role: .destructive) { asking = true } label: { Label("Excluir página", systemImage: "trash") }.disabled(m.pages.count < 2)
            } label: { Label("Páginas", systemImage: "book.pages") }.buttonStyle(.gcp)
        }.padding(.horizontal, 10).padding(.vertical, 4)
    }
    /// As próximas fotos da bandeja que ainda não estão em nenhuma página.
    private func unused(_ n: Int) -> [UUID] {
        let used = Set(m.pages.flatMap { $0.cells.compactMap(\.item) }), rest = m.tray.filter { !used.contains($0) }
        return Array((rest.isEmpty ? m.tray : rest).prefix(n))
    }
    private func add(_ page: CollagePage) {
        var q = page
        for (i, id) in unused(q.cells.count).enumerated() { q.cells[i].item = id }
        m.add(q)
    }
    private func comicPage() {
        var q = CollagePage(n: 5, page: "comic", design: .named("comic"))
        q.layers = [.balloon(.caption, x: 0.24, y: 0.07, canvas: q.size), .balloon(.speech, x: 0.7, y: 0.42, canvas: q.size)]
        add(q); tab = .stickers
    }
    private func comicCover() {
        var q = CollagePage(n: 3, page: "comic", design: .named("comiccover"))
        q.layers = [TextStylePreset.named("hq_title").layer(x: 0.5, y: 0.1), TextStylePreset.named("sfx").layer(x: 0.76, y: 0.83)]
        add(q); tab = .stickers
    }
    private var tray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                PhotosPicker(selection: $photos, maxSelectionCount: 30, matching: .images) { Image(systemName: "photo.badge.plus").frame(width: 48, height: 48).background(p.surface, in: RoundedRectangle(cornerRadius: 8)) }.accessibilityLabel(Text("Adicionar fotos"))
                Button { picker = true } label: { Image(systemName: "square.grid.2x2").frame(width: 48, height: 48).background(p.surface, in: RoundedRectangle(cornerRadius: 8)) }.accessibilityLabel(Text("Adicionar da biblioteca"))
                if m.hasDraft, m.tray.isEmpty { Button("Continuar a última colagem") { m.restoreDraft() }.buttonStyle(.gcp) }
                ForEach(m.tray, id: \.self) { trayItem($0) }
                if !m.tray.isEmpty {
                    Button("Preencher vazios") { m.fillEmpty() }.buttonStyle(.gcp)
                    Button("Embaralhar") { m.shuffle() }.buttonStyle(.gcp)
                }
            }.padding(.horizontal, 10)
        }.frame(height: 56)
    }
    @ViewBuilder private func trayItem(_ id: UUID) -> some View {
        if let i = library.items.first(where: { $0.id == id }) {
            let used = m.page.cells.contains { $0.item == id }
            Button {
                if let s = m.selected { m.place(id, at: s) } else if let e = m.page.cells.firstIndex(where: { $0.item == nil }) { m.place(id, at: e) } else { Busy.shared.say(L("Escolha um quadro para trocar a foto.")) }
            } label: {
                PhotoThumb(url: library.file(for: i), side: 140).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(used ? p.accent : .clear, lineWidth: 2))
            }.buttonStyle(.plain).draggable(id.uuidString).accessibilityLabel(Text(verbatim: i.originalName))
                .contextMenu { Button("Tirar da bandeja", role: .destructive) { m.tray.removeAll { $0 == id } } }
        }
    }

    // MARK: Painel

    private var panel: some View {
        VStack(spacing: 0) {
            ChoiceChips(options: Tab.allCases.map { ($0, $0.title) }, selection: $tab).padding(.horizontal, 10).padding(.vertical, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .layout: CollageLayoutPanel(m: m)
                    case .design: CollageDesignPanel(m: m)
                    case .cell: CollageCellPanel(m: m, library: library)
                    case .page: pagePanel
                    case .draw: DrawPanel(doc: m.doc)
                    case .stickers: ComicSection(doc: m.doc); Divider(); StickersPanel(doc: m.doc)
                    case .layers: LayersPanel(doc: m.doc)
                    }
                }.padding(12)
            }
        }
    }
    @ViewBuilder private var pagePanel: some View {
        Text("Página").font(.subheadline)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(CollagePage.sizes, id: \.id) { s in
                Chip(on: m.page.pageID == s.id, action: { m.change { $0.setSize(s.id) } }) {
                    VStack(spacing: 3) { RoundedRectangle(cornerRadius: 2).stroke(lineWidth: 1.5).aspectRatio(s.w / s.h, contentMode: .fit).frame(height: 30); Text(L(s.title)).font(.caption2).multilineTextAlignment(.center) }.frame(maxWidth: .infinity, minHeight: 58)
                }
            }
        }
        Button { m.change { p in Swift.swap(&p.w, &p.h) } } label: { Label("Girar página", systemImage: "rotate.right") }.buttonStyle(.gcp)
        Button { m.change { p in p.apply(p.style.look == .comic ? .named("comic") : .named("minimal")) } } label: { Label("Voltar ao design original", systemImage: "arrow.counterclockwise") }.buttonStyle(.gcp)
    }

    // MARK: Saída

    private var exportMenu: some View {
        Menu {
            Section("Salvar na biblioteca") {
                Button { export("png", save: true) } label: { Text(verbatim: "PNG") }
                Button { export("jpg", save: true) } label: { Text(verbatim: "JPG") }
            }
            Section("Compartilhar") {
                ForEach(["png", "jpg", "pdf", "cbz"], id: \.self) { f in Button { export(f, save: false) } label: { Text(verbatim: f.uppercased()) } }
            }
            Button { printPages() } label: { Label("Imprimir", systemImage: "printer") }
        } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel(Text("Exportar"))
    }
    private func render(_ pages: [CollagePage], _ each: @escaping (CGImage, CollagePage, Int) throws -> Void) async throws {
        let photos = m.photos
        for (i, q) in pages.enumerated() {
            Busy.shared.progress = Double(i) / Double(pages.count)
            let t = Task.detached { CollageRenderer.render(q, empty: false) { photos.image($0, $1, $2) } }
            let im = await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
            try Task.checkCancellation()
            guard let im else { throw MediaFailure.noExport }
            try each(im, q, i)
        }
    }
    private func export(_ format: String, save: Bool) {
        let pages = m.pages, base = "\(L("colagem")) \(CreateImageIO.stamp())"
        Busy.shared.run("Montando a colagem…") {
            var urls: [URL] = [], jpgs: [(name: String, data: Data)] = []
            let pdf = PDFWriter()
            try await render(pages) { im, q, i in
                switch format {
                case "pdf": try pdf.add(im, width: q.w / 300 * 72, height: q.h / 300 * 72)
                case "cbz": jpgs.append((String(format: "%03d.jpg", i + 1), try CreateImageIO.data(im, type: .jpeg, quality: 0.92)))
                default:
                    let u = try CreateImageIO.temp(base + (pages.count > 1 ? "-\(i + 1)" : "") + "." + format)
                    try CreateImageIO.data(im, type: format == "png" ? .png : .jpeg, quality: 0.94).write(to: u); urls.append(u)
                }
            }
            if format == "pdf" { let u = try CreateImageIO.temp(base + ".pdf"); try pdf.finish().write(to: u); urls = [u] }
            if format == "cbz" { let u = try CreateImageIO.temp(base + ".cbz"); try StoredZip.make(jpgs).write(to: u); urls = [u] }
            if save { for u in urls { _ = try library.addExport(u, name: u.lastPathComponent, from: nil) }; Busy.shared.say(L("Salvo na biblioteca")) } else { share = SharePayload(urls: urls) }
        }
    }
    private func printPages() {
        let pages = m.pages
        Busy.shared.run("Montando a colagem…") {
            var out: [PrintSource] = []
            try await render(pages) { im, _, i in
                let u = try CreateImageIO.temp("\(L("Página")) \(i + 1).jpg"); try CreateImageIO.data(im, type: .jpeg, quality: 0.95).write(to: u)
                out.append(PrintSource(url: u, name: "\(L("Página")) \(i + 1)", caption: "", date: nil))
            }
            printing = PrintJob(sources: out)
        }
    }
}

/// Toques na página: escolher quadro, deslocar/ampliar a foto, trocar por arraste longo e mover divisórias.
private struct CollageHandles: View {
    @ObservedObject var m: CollageModel
    let rect: CGRect
    let opened: () -> Void
    @State private var base: CollageCell?
    @State private var active: Int?
    @State private var zoomBase: Double?
    @State private var carrying: (from: Int, at: CGPoint)?
    @Environment(\.palette) private var p

    private var k: CGFloat { rect.width / max(1, m.page.w) }
    private func pagePoint(_ q: CGPoint) -> CGPoint { CGPoint(x: (q.x - rect.minX) / k, y: (q.y - rect.minY) / k) }
    private func cell(at q: CGPoint, _ g: CollageGeometry) -> Int? { let u = pagePoint(q); return g.cells.last { CollageGeometry.inside($0.poly, u) }?.i }

    var body: some View {
        let g = CollageGeometry(m.page)
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { q in let i = cell(at: q, g); m.selected = i == m.selected ? nil : i; if m.selected != nil { opened() } }
                .gesture(LongPressGesture(minimumDuration: 0.35).sequenced(before: DragGesture(minimumDistance: 0)).onChanged { v in
                    if case .second(true, let d?) = v {
                        if carrying == nil { if let i = cell(at: d.startLocation, g), m.page.cells[i].item != nil { carrying = (i, d.location); UIImpactFeedbackGenerator(style: .medium).impactOccurred() } }
                        else { carrying?.at = d.location }
                    }
                }.onEnded { _ in
                    if let c = carrying, let to = cell(at: c.at, g), to != c.from { m.swap(c.from, to); m.selected = to }
                    carrying = nil
                })
                .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { d in pan(d, g) }.onEnded { _ in base = nil; active = nil; m.end() })
                .simultaneousGesture(MagnifyGesture().onChanged { z in
                    guard let i = m.selected ?? cell(at: z.startLocation, g), m.page.cells.indices.contains(i) else { return }
                    if zoomBase == nil { zoomBase = m.page.cells[i].zoom; m.begin() }
                    let v = min(8, max(1, (zoomBase ?? 1) * z.magnification)); m.change { $0.cells[i].zoom = v }
                }.onEnded { _ in zoomBase = nil; m.end() })
            Canvas { ctx, _ in
                func path(_ poly: [CGPoint]) -> Path { var q = Path(); q.addLines(poly.map { CGPoint(x: rect.minX + $0.x * k, y: rect.minY + $0.y * k) }); q.closeSubpath(); return q }
                for c in g.cells where m.page.cells.indices.contains(c.i) {
                    if m.page.cells[c.i].item == nil { ctx.draw(Text(Image(systemName: "plus.circle")).font(.title2), at: CGPoint(x: rect.minX + c.c.x * k, y: rect.minY + c.c.y * k)) }
                    if c.i == m.selected { ctx.stroke(path(c.poly), with: .color(p.accent), lineWidth: 3) }
                    if let carrying, CollageGeometry.inside(c.poly, pagePoint(carrying.at)) { ctx.fill(path(c.poly), with: .color(p.accent.opacity(0.35))) }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            ForEach(g.dividers, id: \.index) { d in divider(d) }
            if let c = carrying { Image(systemName: "arrow.left.arrow.right.circle.fill").font(.largeTitle).foregroundStyle(p.accent).position(c.at).allowsHitTesting(false) }
        }.coordinateSpace(name: "collage")
    }
    private func pan(_ d: DragGesture.Value, _ g: CollageGeometry) {
        if carrying != nil || zoomBase != nil { return }
        if active == nil {
            guard let i = cell(at: d.startLocation, g), m.page.cells[i].item != nil else { return }
            active = i; base = m.page.cells[i]; m.selected = i; m.begin()
        }
        guard let i = active, let b = base, let c = g.cells.first(where: { $0.i == i }), let id = b.item, let im = m.photos.image(id, .none, 256) else { return }
        let turned = b.rot % 180 != 0, iw = Double(turned ? im.height : im.width), ih = Double(turned ? im.width : im.height), s = CollageRenderer.scale(iw, ih, c, b)
        // Deslocamento no eixo do quadro (quadros soltos podem estar girados).
        let dx = Double(d.translation.width / k), dy = Double(d.translation.height / k), rx = dx * cos(c.rot) + dy * sin(c.rot), ry = -dx * sin(c.rot) + dy * cos(c.rot)
        let sx = (iw * s - c.w) / 2, sy = (ih * s - c.h) / 2
        m.change { q in
            if abs(sx) > 1 { q.cells[i].ox = min(1, max(-1, b.ox + rx / sx)) }
            if abs(sy) > 1 { q.cells[i].oy = min(1, max(-1, b.oy + ry / sy)) }
        }
    }
    private func divider(_ d: CollageGeometry.Divider) -> some View {
        let mid = CGPoint(x: rect.minX + (d.p1.x + d.p2.x) / 2 * k, y: rect.minY + (d.p1.y + d.p2.y) / 2 * k)
        return Capsule().fill(.white).overlay(Capsule().stroke(p.accent, lineWidth: 1.5)).frame(width: d.x ? 7 : 30, height: d.x ? 30 : 7).shadow(radius: 2)
            .frame(width: 44, height: 44).contentShape(Rectangle()).position(mid)
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("collage")).onChanged { g in
                m.begin()
                let q = pagePoint(g.location), r = d.x ? (q.x - d.box.minX) / max(1, d.box.width) : (q.y - d.box.minY) / max(1, d.box.height)
                m.change { $0.layout.tree = $0.layout.tree?.setting(d.index, ratio: r) }
            }.onEnded { _ in m.end() })
            .accessibilityLabel(Text("Divisória entre quadros"))
            .accessibilityAdjustableAction { a in m.change { q in
                let now = d.x ? ((d.p1.x + d.p2.x) / 2 - d.box.minX) / max(1, d.box.width) : ((d.p1.y + d.p2.y) / 2 - d.box.minY) / max(1, d.box.height)
                q.layout.tree = q.layout.tree?.setting(d.index, ratio: now + (a == .increment ? 0.05 : -0.05))
            } }
    }
}

private struct CollageLayoutPanel: View {
    @ObservedObject var m: CollageModel
    var body: some View {
        let l = m.page.layout
        Stepper("Quadros: \(l.n)", value: Binding(get: { l.n }, set: { n in m.change { $0.setLayout(l.family.minimum <= n ? l.family : .grid, n, l.variant) } }), in: 1...60).font(.subheadline)
        ForEach(CollageFamily.allCases.filter { $0.minimum <= l.n || $0 == .heart }) { f in
            Text(L(f.title)).font(.caption)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(0..<f.variants, id: \.self) { v in
                    Button { m.change { $0.setLayout(f, l.n, v) } } label: { LayoutThumb(family: f, n: max(f.minimum, l.n), variant: v, on: l.family == f && l.variant == v, aspect: m.page.w / m.page.h) }
                        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: "\(L(f.title)) \(v + 1)")).accessibilityAddTraits(l.family == f && l.variant == v ? .isSelected : [])
                } }
            }
        }
        Text("Arraste as alças entre os quadros para mudar as proporções. Segure uma foto e arraste para trocá-la de lugar.").font(.caption).foregroundStyle(.secondary)
    }
}
private struct LayoutThumb: View {
    let family: CollageFamily, n: Int, variant: Int, on: Bool, aspect: Double
    @Environment(\.palette) private var p
    var body: some View {
        Canvas { ctx, size in
            var q = CollagePage(); q.w = 1000 * aspect; q.h = 1000; q.layout = .make(family, n, variant); q.style.gap = 40; q.style.margin = 30
            let k = size.height / q.h
            for c in CollageGeometry(q).cells {
                var s = Path(); s.addLines(c.poly.map { CGPoint(x: $0.x * k, y: $0.y * k) }); s.closeSubpath()
                ctx.fill(s, with: .color(on ? p.background : p.text.opacity(0.75)))
            }
        }.frame(width: 62 * aspect, height: 62).padding(4).background(on ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 8))
    }
}
private struct CollageDesignPanel: View {
    @ObservedObject var m: CollageModel
    private func bind<V: Equatable>(_ kp: WritableKeyPath<CollageStyle, V>) -> Binding<V> { Binding(get: { m.page.style[keyPath: kp] }, set: { v in m.change { $0.style[keyPath: kp] = v } }) }
    private func slider(_ t: String, _ kp: WritableKeyPath<CollageStyle, Double>, _ r: ClosedRange<Double>, _ neutral: Double = 0) -> some View { AdjustSlider(t, value: bind(kp), range: r, neutral: neutral) { $0 ? m.begin() : m.end() } }
    var body: some View {
        let s = m.page.style
        PanelSection("Design") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                ForEach(CollageDesign.all) { d in Chip(on: s == d.style, action: { m.change { $0.apply(d) } }) { Text(L(d.title)).font(.caption).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 40) } }
            }
        }
        PanelSection("Quadros") {
            slider("Espaçamento", \.gap, 0...100, 10); slider("Margem", \.margin, 0...150, 10); slider("Cantos arredondados", \.radius, 0...200); slider("Borda", \.border, 0...40)
            if s.border > 0 || s.frame == .neon { ColorRow(title: "Cor da borda", color: bind(\.borderColor)) }
            slider("Sombra", \.shadow, 0...60)
            Text("Moldura").font(.subheadline)
            ChoiceChips(options: CollageStyle.Frame.allCases.map { ($0, $0.title) }, selection: bind(\.frame))
        }
        PanelSection("Fundo") {
            ChoiceChips(options: CollageBackground.Kind.allCases.map { ($0, $0.title) }, selection: bind(\.bg.kind))
            ColorRow(title: "Cor 1", color: bind(\.bg.c1))
            if s.bg.kind.second { ColorRow(title: "Cor 2", color: bind(\.bg.c2)) }
            if s.bg.kind == .gradient { AdjustSlider("Ângulo", value: bind(\.bg.angle), range: 0...360, neutral: 135, format: LayerInspector.degrees) { $0 ? m.begin() : m.end() } }
        }
        PanelSection("Efeito nas fotos") {
            ChoiceChips(options: PhotoLook.allCases.map { ($0, $0.title) }, selection: bind(\.look))
            Text("Vale para todos os quadros; cada quadro pode ter o seu.").font(.caption).foregroundStyle(.secondary)
        }
        PanelSection("Legendas") {
            ChoiceChips(options: CollageStyle.Captions.allCases.map { ($0, $0.title) }, selection: bind(\.captions))
            FontPicker(font: Binding(get: { s.captionFont ?? (s.frame == .polaroid ? "hand" : "sans") }, set: { v in m.change { $0.style.captionFont = v } }))
            slider("Tamanho", \.captionSize, 40...250, 100)
            OptionalColorRow(title: "Cor da legenda", color: bind(\.captionColor), initial: "#ffffff")
        }
    }
}
private struct CollageCellPanel: View {
    @ObservedObject var m: CollageModel
    let library: MediaLibrary
    var body: some View {
        if let i = m.selected, m.page.cells.indices.contains(i) { editor(i, m.page.cells[i]) }
        else { Text("Toque num quadro para ajustar a foto dele.").font(.footnote).foregroundStyle(.secondary) }
        Button("Usar legendas da biblioteca") {
            var n = 0
            m.change { p in for k in p.cells.indices {
                if let id = p.cells[k].item, p.cells[k].caption.isEmpty, let it = library.items.first(where: { $0.id == id }) { let c = library.details(for: it).caption; if !c.isEmpty { p.cells[k].caption = c; n += 1 } }
            } }
            Busy.shared.say(L("{0} legenda(s) preenchida(s)", n))
        }.buttonStyle(.gcp)
        HStack {
            Button("Todas inteiras") { m.change { p in for k in p.cells.indices { p.cells[k].contain = true; p.cells[k].zoom = 1; p.cells[k].ox = 0; p.cells[k].oy = 0 } } }.buttonStyle(.gcp)
            Button("Todas preenchendo") { m.change { p in for k in p.cells.indices { p.cells[k].contain = false; p.cells[k].zoom = 1; p.cells[k].ox = 0; p.cells[k].oy = 0 } } }.buttonStyle(.gcp)
        }
    }
    private func bind<V: Equatable>(_ i: Int, _ kp: WritableKeyPath<CollageCell, V>, _ d: V) -> Binding<V> {
        Binding(get: { m.page.cells.indices.contains(i) ? m.page.cells[i][keyPath: kp] : d }, set: { v in m.change { if $0.cells.indices.contains(i) { $0.cells[i][keyPath: kp] = v } } })
    }
    @ViewBuilder private func editor(_ i: Int, _ c: CollageCell) -> some View {
        if c.item == nil { Text("Vazio: toque numa foto da bandeja.").font(.footnote).foregroundStyle(.secondary) }
        Text("Enquadramento").font(.subheadline)
        ChoiceChips(options: [(false, "Preencher"), (true, "Caber inteira")], selection: bind(i, \.contain, false))
        AdjustSlider("Zoom", value: bind(i, \.zoom, 1), range: 1...8, step: 0.05, neutral: 1, format: { String(format: "%.2f×", $0) }) { $0 ? m.begin() : m.end() }
        HStack(spacing: 8) {
            IconButton("Girar", "rotate.right") { m.change { $0.cells[i].rot = ($0.cells[i].rot + 90) % 360 } }
            IconButton("Espelhar", "arrow.left.and.right.righttriangle.left.righttriangle.right", on: c.flip) { m.change { $0.cells[i].flip.toggle() } }
            IconButton("Recentralizar", "scope") { m.change { $0.cells[i].ox = 0; $0.cells[i].oy = 0; $0.cells[i].zoom = 1 } }
            IconButton("Tirar a foto", "trash") { m.change { $0.cells[i] = CollageCell() } }
        }
        if c.contain {
            Text("Fundo do vão").font(.subheadline)
            ChoiceChips(options: [("blur", "A própria foto desfocada"), ("none", "Nenhum (fundo da página)"), ("color", "Cor")],
                        selection: Binding(get: { c.matte == nil ? "blur" : c.matte == "none" ? "none" : "color" }, set: { v in m.change { $0.cells[i].matte = v == "blur" ? nil : v == "none" ? "none" : "#ffffff" } }))
            if let mt = c.matte, mt != "none" { ColorRow(title: "Cor", color: Binding(get: { mt }, set: { v in m.change { $0.cells[i].matte = v } })) }
        }
        Text("Legenda desta foto").font(.subheadline)
        TextField(L("escreva a legenda (opcional)"), text: bind(i, \.caption, ""), axis: .vertical).textFieldStyle(.roundedBorder)
        Text("Efeito deste quadro").font(.subheadline)
        ChoiceChips(options: [(PhotoLook?.none, "Igual aos outros")] + PhotoLook.allCases.map { (Optional($0), $0.title) }, selection: bind(i, \.look, nil))
    }
}
