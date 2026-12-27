import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Figurinhas próprias, modelos de selos e recentes.
@MainActor
final class CreateStore: ObservableObject {
    static let shared = CreateStore()
    struct Own: Codable, Equatable, Identifiable { var id: String; var w: Double; var h: Double }
    struct Value: Codable { var own: [Own] = [], badges: [LayerBadge] = [], recent: [LayerSticker] = [] }
    private let store = JSONStore<Value>("create-stickers.json", default: Value())
    var value: Value { get { store.value } set { objectWillChange.send(); store.value = newValue } }

    func addOwn(_ id: String, _ size: CGSize) { value.own.removeAll { $0.id == id }; value.own.insert(.init(id: id, w: size.width, h: size.height), at: 0) }
    func addBadge(_ b: LayerBadge) { value.badges.removeAll { $0 == b }; value.badges.insert(b, at: 0) }
    func use(_ s: LayerSticker) { value.recent = Array(([s] + value.recent.filter { $0 != s }).prefix(24)) }
}

// MARK: - Desenhar

struct QuickStyle: Identifiable {
    let id: String, title: String, color: String, edge: String?, shadow: Bool
    var fill: String?, gloss = false
    static let all: [QuickStyle] = [
        .init(id: "red", title: "Vermelho", color: "#ff3b30", edge: "#ffffff", shadow: true), .init(id: "yellow", title: "Amarelo", color: "#ffcc00", edge: "#1c1c1e", shadow: true),
        .init(id: "blue", title: "Azul", color: "#0a84ff", edge: "#ffffff", shadow: true), .init(id: "green", title: "Verde", color: "#30d158", edge: "#ffffff", shadow: true),
        .init(id: "purple", title: "Roxo", color: "#bf5af2", edge: "#ffffff", shadow: true), .init(id: "black", title: "Preto", color: "#1c1c1e", edge: "#ffffff", shadow: true),
        .init(id: "white", title: "Branco", color: "#ffffff", edge: "#1c1c1e", shadow: true), .init(id: "orange", title: "Laranja", color: "#ff9f0a", edge: nil, shadow: true),
        .init(id: "redfill", title: "Vermelho preenchido", color: "#ff3b30", edge: "#ffffff", shadow: true, fill: "#ff3b302e"), .init(id: "yellowfill", title: "Marca-texto", color: "#ffcc00", edge: nil, shadow: false, fill: "#ffd60a47"),
        .init(id: "bluegloss", title: "Azul com brilho", color: "#0a84ff", edge: "#ffffff", shadow: true, fill: "#0a84ff", gloss: true), .init(id: "plain", title: "Simples", color: "#ff3b30", edge: nil, shadow: false),
    ]
}

struct DrawPanel: View {
    @ObservedObject var doc: PhotoDocument
    @ObservedObject private var tools = CreateTools.shared
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 8)], spacing: 8) { ForEach(DrawTool.allCases) { toolButton($0) } }
            if tools.tool == .select {
                if doc.selection == nil { Text("Escolha uma ferramenta e desenhe na foto, ou toque numa camada para ajustá-la.").font(.footnote).foregroundStyle(p.dim) }
                quickStyles
                LayerInspector(doc: doc)
            } else { options }
        }
    }
    private func toolButton(_ t: DrawTool) -> some View {
        let on = tools.tool == t
        return Button { tools.tool = t } label: {
            VStack(spacing: 4) { Image(systemName: t.icon).font(.title3).frame(height: 24); Text(L(t.title)).font(.caption2).lineLimit(1).minimumScaleFactor(0.7) }
                .frame(maxWidth: .infinity, minHeight: 54).foregroundStyle(on ? p.background : p.text)
                .background(on ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private var quickStyles: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Estilos rápidos").font(.subheadline)
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { ForEach(QuickStyle.all) { quickButton($0) } } }
        }
    }
    private func quickButton(_ q: QuickStyle) -> some View {
        let edge = Color(css: q.edge ?? "#00000000"), back = q.fill.map { Color(css: $0) } ?? Color(white: 0.45)
        return Button { apply(q) } label: {
            Image(systemName: "arrow.up.right").font(.title2.weight(.heavy)).foregroundStyle(q.gloss ? .white : Color(css: q.color))
                .shadow(color: edge, radius: 0.8).shadow(color: edge, radius: 0.8)
                .frame(width: 48, height: 44).background(back, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(css: q.color), lineWidth: q.fill == nil ? 0 : 2))
        }.buttonStyle(.plain).accessibilityLabel(Text(L(q.title)))
    }
    private func apply(_ q: QuickStyle) {
        if let l = doc.selection {
            doc.updateLayer(l.id) { x in
                x.color = q.color; x.shape.edge = q.edge; x.style.shadow = q.shadow; x.shape.gloss = q.gloss
                if x.kind == .rect || x.kind == .ellipse { x.shape.fill = q.fill }
            }
        }
        tools.d.color = q.color; tools.d.shape.edge = q.edge; tools.d.shadow = q.shadow; tools.d.shape.fill = q.fill; tools.d.shape.gloss = q.gloss
    }
    @ViewBuilder private var options: some View {
        switch tools.tool {
        case .eraser:
            AdjustSlider("Tamanho da borracha", value: $tools.d.eraserSize, range: 10...300, neutral: 50)
            Text("A borracha apaga trechos dos traços à mão. Para apagar outras camadas, selecione e exclua.").font(.footnote).foregroundStyle(p.dim)
        case .blur, .pixelate:
            AdjustSlider("Intensidade", value: $tools.d.strength, range: 2...80, neutral: 14)
            Toggle("Área redonda", isOn: $tools.d.round).font(.subheadline)
        case .spotlight:
            AdjustSlider("Escurecer em volta", value: $tools.d.dim, range: 5...95, neutral: 55)
            Toggle("Área redonda", isOn: $tools.d.round).font(.subheadline)
        default:
            quickStyles
            ColorRow(title: "Cor", color: $tools.d.color, alpha: true)
            specific
            AdjustSlider("Opacidade", value: $tools.d.opacity, range: 0.05...1, step: 0.01, neutral: 1, format: LayerInspector.percent)
            Toggle("Sombra", isOn: $tools.d.shadow).font(.subheadline)
        }
        if tools.tool.isFreehand { Toggle("Desenhar só com o Apple Pencil", isOn: $tools.d.pencilOnly).font(.subheadline) }
    }
    @ViewBuilder private var specific: some View {
        switch tools.tool {
        case .pen:
            ChoiceChips(options: BrushTip.allCases.map { ($0, $0.title) }, selection: $tools.d.tip)
            BrushPreview(defaults: tools.d).frame(height: 54)
            AdjustSlider("Espessura", value: $tools.d.penWidth, range: 1...120, neutral: 8)
            if tools.d.tip.isPixel {
                AdjustSlider("Dureza", value: $tools.d.hardness, range: 0...1, step: 0.01, neutral: 0.75, format: LayerInspector.percent)
                AdjustSlider("Fluxo", value: $tools.d.flow, range: 0.05...1, step: 0.01, neutral: 1, format: LayerInspector.percent)
            }
            if tools.d.tip == .flat || tools.d.tip == .calligraphy { AdjustSlider("Ângulo", value: $tools.d.angle, range: 0...180, neutral: 35, format: LayerInspector.degrees) }
        case .highlighter: AdjustSlider("Espessura", value: $tools.d.highlighterWidth, range: 6...150, neutral: 34)
        case .line, .arrow, .rect, .ellipse: shapeOptions
        case .text:
            FontPicker(font: $tools.d.text.font)
            AdjustSlider("Tamanho do texto", value: $tools.d.text.size, range: 8...400, neutral: 60)
            Text("Toque na foto onde o texto deve ficar.").font(.footnote).foregroundStyle(p.dim)
        case .counter:
            Stepper("Próximo número: \(tools.d.counter)", value: $tools.d.counter, in: 1...999).font(.subheadline)
            AdjustSlider("Tamanho", value: $tools.d.shapeWidth, range: 4...40, neutral: 8)
        default: EmptyView()
        }
    }
    @ViewBuilder private var shapeOptions: some View {
        let t = tools.tool
        AdjustSlider("Espessura", value: $tools.d.shapeWidth, range: 1...80, neutral: 8)
        if t == .arrow {
            ChoiceChips(options: LayerShape.Arrow.allCases.map { ($0, $0.title) }, selection: $tools.d.shape.arrow)
            Toggle("Duas pontas", isOn: $tools.d.shape.both).font(.subheadline)
        }
        if t == .line || t == .arrow { Toggle("Curva", isOn: $tools.d.shape.curve).font(.subheadline) } else { OptionalColorRow(title: "Preenchimento", color: $tools.d.shape.fill, initial: tools.d.color) }
        if t == .rect { AdjustSlider("Cantos arredondados", value: $tools.d.shape.radius, range: 0...300, neutral: 0) }
        Toggle("Tracejado", isOn: $tools.d.shape.dash).font(.subheadline)
    }
}
private struct BrushPreview: View {
    let defaults: CreateTools.Defaults
    var body: some View {
        let layer = sample
        Canvas { ctx, size in ctx.withCGContext { LayerRenderer.draw([layer], in: $0, size: size) } }
            .background(Color(white: 0.92), in: RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
    }
    private var sample: PhotoLayer {
        var l = CreateTools.shared.layer(.pen)
        l.id = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? l.id
        // A espessura é relativa à foto; aqui, limitada à altura da amostra.
        l.lineWidth = min(420, max(20, l.lineWidth * 6)); l.style.shadow = false
        var pts: [(CGPoint, Double)] = []
        for i in 0...30 { let f = Double(i) / 30; pts.append((CGPoint(x: 0.06 + f * 0.88, y: 0.5 + sin(f * 6.28) * 0.2), 0.35 + 0.65 * sin(f * 3.14))) }
        l.setAbsolute(pts)
        return l
    }
}

// MARK: - Figurinhas

/// Miniatura desenhada pelo mesmo código da foto.
struct StickerImage: View {
    let sticker: LayerSticker, color: String
    var body: some View {
        Canvas { ctx, size in
            var l = PhotoLayer.sticker(sticker, size: 1, color: color, canvas: size)
            let b = l.box(in: size), k = min(size.width / max(1, b.width), size.height / max(1, b.height)) * 0.94
            l.w *= k; l.h *= k
            let layer = l
            ctx.withCGContext { LayerRenderer.draw([layer], in: $0, size: size) }
        }.accessibilityHidden(true)
    }
}

struct StickersPanel: View {
    @ObservedObject var doc: PhotoDocument
    @ObservedObject private var store = CreateStore.shared
    @AppStorage("create.stickerCat") private var cat = "badges"
    @AppStorage("create.stickerColor") private var color = "#ff3b30"
    @State private var search = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var libraryOpen = false
    @State private var badgeOpen = false
    @State private var qrOpen = false
    @State private var whatsApp = false
    @Environment(\.palette) private var p

    private static let cats: [(String, String)] = {
        var c: [(String, String)] = [("recent", "Recentes"), ("own", "Minhas")]
        c += StickerCatalog.badgeCats; c += StickerCatalog.vectorCats
        c += [("icons", "Ícones"), ("symbols-sf", "Símbolos do sistema"), ("comic", "Quadrinhos")]
        c += StickerCatalog.emojiOrder.map { ("emoji-" + $0.0, $0.1) }
        return c
    }()
    private var tinted: Bool { !search.isEmpty || ["shapes", "arrows", "bubbles", "frames", "icons", "symbols-sf"].contains(cat) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sources
            if let l = doc.selection, [.sticker, .image, .balloon, .text].contains(l.kind) { LayerInspector(doc: doc) }
            TextField(L("Buscar figurinhas"), text: $search).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            if search.isEmpty { ChoiceChips(options: Self.cats, selection: $cat) }
            if tinted { ColorRow(title: "Cor", color: $color) }
            grid
        }
        .onChange(of: photos) { importPhotos() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { r in
            attempt { for u in try r.get() { try add(url: u) } }
        }
        .sheet(isPresented: $libraryOpen) { LibraryPhotoPicker { items in addLibrary(items) }.themed() }
        .sheet(isPresented: $badgeOpen) { BadgeEditor(doc: doc, id: nil, insertNew: true).themed() }
        .sheet(isPresented: $qrOpen) { NavigationStack { QRCodeView(library: .shared, onInsert: { im in insertQR(im) }) }.themed() }
        .sheet(isPresented: $whatsApp) { NavigationStack { WhatsAppStickerView(doc: doc, library: .shared) }.themed() }
    }
    private var sources: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                PhotosPicker(selection: $photos, maxSelectionCount: 10, matching: .images) { Label("Fotos", systemImage: "photo.badge.plus") }.buttonStyle(.gcp)
                source("Biblioteca", "square.grid.2x2") { libraryOpen = true }
                source("Arquivo", "folder") { importing = true }
                source("Colar", "doc.on.clipboard") { paste() }
                source("Criar selo com meu texto", "seal") { badgeOpen = true }
                source("QR Code", "qrcode") { qrOpen = true }
                source("Figurinha do WhatsApp", "face.smiling") { whatsApp = true }
            }
        }
    }
    private func source(_ t: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(L(t), systemImage: icon) }.buttonStyle(.gcp)
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { MediaLibrary.shared.error = error.localizedDescription } }
    private func importPhotos() {
        let picked = photos
        if picked.isEmpty { return }
        photos = []
        Busy.shared.run("Adicionando imagens") {
            for i in picked {
                guard let data = try await i.loadTransferable(type: Data.self) else { throw MediaFailure.noImage }
                try add(data: data)
            }
        }
    }
    private var found: [LayerSticker] {
        let opts: String.CompareOptions = [.diacriticInsensitive, .caseInsensitive]
        let q = search.folding(options: opts, locale: nil), c = StickerCatalog.shared
        func ok(_ s: String) -> Bool { s.folding(options: opts, locale: nil).contains(q) }
        var out: [LayerSticker] = []
        for (k, _) in StickerCatalog.badgeCats { for b in c.badgeLists[k] ?? [] where ok(L(b.text)) { out.append(.badge(b)) } }
        for (k, _) in StickerCatalog.vectorCats { for v in c.vectors[k] ?? [] where ok(L(v.name)) || ok(v.id) { out.append(.vector(cat: k, id: v.id)) } }
        for i in c.icons where ok(L(i.name)) || ok(i.id) { out.append(.icon(i.id)) }
        for s in StickerCatalog.symbols where ok(s) { out.append(.symbol(s)) }
        for (k, _) in StickerCatalog.emojiOrder {
            for e in c.emoji[k] ?? [] where ok(e.unicodeScalars.compactMap { $0.properties.name }.joined(separator: " ")) { out.append(.emoji(e)) }
        }
        return Array(out.prefix(160))
    }
    private var shown: [LayerSticker] {
        let c = StickerCatalog.shared
        if !search.isEmpty { return found }
        if cat == "recent" { return store.value.recent }
        if cat == "icons" { return c.icons.map { .icon($0.id) } }
        if cat == "symbols-sf" { return StickerCatalog.symbols.map { .symbol($0) } }
        if cat.hasPrefix("emoji-") { return (c.emoji[String(cat.dropFirst(6))] ?? []).map { .emoji($0) } }
        if let v = c.vectors[cat] { return v.map { .vector(cat: cat, id: $0.id) } }
        var out: [LayerSticker] = cat == "badges" ? store.value.badges.map { .badge($0) } : []
        // O texto dos selos prontos segue o idioma do app.
        for b in c.badgeLists[cat] ?? [] { var t = b; t.text = L(b.text); out.append(.badge(t)) }
        return out
    }
    @ViewBuilder private var grid: some View {
        if cat == "own", search.isEmpty { own }
        else if cat == "comic", search.isEmpty { ComicSection(doc: doc) }
        else {
            let list = shown, emoji = cat.hasPrefix("emoji-") && search.isEmpty
            if list.isEmpty { Text(L(search.isEmpty ? "As figurinhas usadas aparecem aqui." : "Nada encontrado.")).font(.footnote).foregroundStyle(p.dim) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: emoji ? 46 : 72), spacing: 6)], spacing: 6) {
                ForEach(Array(list.enumerated()), id: \.offset) { _, s in cell(s, emoji: emoji) }
            }
        }
    }
    private func cell(_ s: LayerSticker, emoji: Bool) -> some View {
        var wide = false
        if case .badge = s { wide = true }
        return Button { store.use(s); doc.addLayer(.sticker(s, size: wide ? 0.34 : 0.24, color: color, canvas: doc.layerCanvas)) } label: {
            Group { if case .emoji(let e) = s { Text(verbatim: e).font(.system(size: 32)) } else { StickerImage(sticker: s, color: color).padding(5) } }
                .frame(maxWidth: .infinity).frame(height: emoji ? 46 : 62).background(p.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: s.label))
        .contextMenu {
            if case .badge(let b) = s, store.value.badges.contains(b) { Button("Apagar modelo", role: .destructive) { store.value.badges.removeAll { $0 == b } } }
        }
    }
    @ViewBuilder private var own: some View {
        if let l = doc.selection { Button { saveOwn(l) } label: { Label("Guardar a camada em Minhas", systemImage: "tray.and.arrow.down") }.buttonStyle(.gcp) }
        if store.value.own.isEmpty { Text("Imagens que você adicionar ficam guardadas aqui para usar de novo.").font(.footnote).foregroundStyle(p.dim) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], spacing: 6) {
            ForEach(store.value.own) { o in
                Button { doc.addImage(o.id, CGSize(width: o.w, height: o.h), name: "", size: 0.4) } label: {
                    AssetThumb(id: o.id).frame(maxWidth: .infinity).frame(height: 72).background(p.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).accessibilityLabel(Text("Minha figurinha"))
                    .contextMenu { Button("Tirar de Minhas", role: .destructive) { store.value.own.removeAll { $0.id == o.id } } }
            }
        }
    }
    private func saveOwn(_ l: PhotoLayer) {
        let c = doc.layerCanvas, k = min(1, 2048 / max(c.width, c.height)), s = CGSize(width: c.width * k, height: c.height * k)
        attempt {
            guard let im = LayerRenderer.raster([l], size: s), let r = CreatePixels.visibleBounds(im), let crop = im.cropping(to: r) else { throw MediaFailure.noImage }
            store.addOwn(try LayerAssets.store(crop), r.size)
        }
    }
    private func add(data: Data) throws { let a = try LayerAssets.importImage(data); store.addOwn(a.id, a.size); doc.addImage(a.id, a.size, name: "") }
    private func add(url: URL) throws {
        let ok = url.startAccessingSecurityScopedResource(); defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let a = try LayerAssets.importImage(url); store.addOwn(a.id, a.size)
        doc.addImage(a.id, a.size, name: url.deletingPathExtension().lastPathComponent)
    }
    private func addLibrary(_ items: [MediaItem]) {
        attempt { for i in items { let a = try LayerAssets.importImage(MediaLibrary.shared.file(for: i)); doc.addImage(a.id, a.size, name: i.stem) } }
    }
    private func paste() {
        let b = UIPasteboard.general
        if let im = b.image, let d = im.pngData() { attempt { try add(data: d) } }
        else if let s = b.string, !s.isEmpty { doc.addLayer(.text(String(s.prefix(2000)), size: 50)) }
        else { Busy.shared.say(L("Não há imagem nem texto para colar.")) }
    }
    private func insertQR(_ im: CGImage) {
        attempt { doc.addImage(try LayerAssets.store(im), CGSize(width: im.width, height: im.height), name: L("QR Code"), size: 0.35); Busy.shared.say(L("QR Code inserido")) }
    }
}

struct AssetThumb: View {
    let id: String
    @State private var image: UIImage?
    var body: some View {
        ZStack { if let image { Image(uiImage: image).resizable().scaledToFit().padding(3) } else { ProgressView() } }
            .task(id: id) {
                let url = LayerAssets.url(id)
                image = await Task.detached { CreateImageIO.load(url, max: 200).map { UIImage(cgImage: $0) } }.value
            }
    }
}
struct PhotoThumb: View {
    let url: URL
    var side = 240
    @State private var image: UIImage?
    var body: some View {
        Color.gray.opacity(0.2).overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }.clipped()
            .task(id: url) { let u = url, s = side; image = await Task.detached { CreateImageIO.load(u, max: s).map { UIImage(cgImage: $0) } }.value }
    }
}

/// Escolha de fotos já guardadas na biblioteca do app.
struct LibraryPhotoPicker: View {
    let pick: ([MediaItem]) -> Void
    @ObservedObject private var library = MediaLibrary.shared
    @State private var chosen: [UUID] = []
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        let list = library.items.filter { $0.kind == .photo && (search.isEmpty || $0.originalName.localizedCaseInsensitiveContains(search)) }
        NavigationStack {
            ScrollView {
                if list.isEmpty { Text("Nenhuma foto na biblioteca.").foregroundStyle(p.dim).padding(40) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 6)], spacing: 6) { ForEach(list) { cell($0) } }.padding()
            }
            .searchable(text: $search).navigationTitle("Biblioteca").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Adicionar") { let l = chosen.compactMap { id in library.items.first { $0.id == id } }; dismiss(); pick(l) }.disabled(chosen.isEmpty)
                }
            }
        }
    }
    private func cell(_ i: MediaItem) -> some View {
        let n = chosen.firstIndex(of: i.id)
        return Button { if let n { chosen.remove(at: n) } else { chosen.append(i.id) } } label: {
            PhotoThumb(url: library.file(for: i)).frame(height: 96).clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if let n { Text(verbatim: "\(n + 1)").font(.caption.bold()).padding(6).background(p.accent, in: Circle()).foregroundStyle(p.background).padding(4) }
                }
        }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: i.originalName)).accessibilityAddTraits(n != nil ? .isSelected : [])
    }
}

/// Balões, onomatopeias e estilos de letreiro.
struct ComicSection: View {
    @ObservedObject var doc: PhotoDocument
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Balões").font(.subheadline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) { ForEach(LayerBalloon.Kind.allCases, id: \.self) { balloon($0) } }
            Text("Onomatopeias").font(.subheadline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(TextStylePreset.sfx, id: \.self) { w in
                    Chip(action: { doc.addLayer(TextStylePreset.named("sfx").layer(w)) }) { Text(verbatim: w).font(Font(LayerFont.make("comicbold", size: 16, bold: false, italic: false))) }
                } }
            }
            Text("Letreiros").font(.subheadline)
            TextStyleStrip { doc.addLayer($0.layer()) }
        }
    }
    private func balloon(_ k: LayerBalloon.Kind) -> some View {
        Button { doc.addLayer(.balloon(k, canvas: doc.layerCanvas)) } label: {
            VStack(spacing: 2) {
                Canvas { ctx, size in
                    var l = PhotoLayer.balloon(k, text: "…", x: 0.5, y: 0.42, canvas: size)
                    l.w = 0.72; l.h = 0.55; l.text.size = 150; l.balloon.strokeWidth = 24; l.balloon.tailY = 0.85
                    let layer = l
                    ctx.withCGContext { LayerRenderer.draw([layer], in: $0, size: size) }
                }.frame(height: 62)
                Text(L(k.title)).font(.caption2)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - Camadas

struct LayersPanel: View {
    @ObservedObject var doc: PhotoDocument
    @State private var picked: Set<UUID> = []
    @State private var multi = false
    @State private var renaming: UUID?
    @State private var newName = ""
    @State private var target: UUID?
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if doc.state.layers.isEmpty { Text("Nenhuma camada ainda. Use Desenhar ou Figurinhas para criar.").font(.footnote).foregroundStyle(p.dim) }
            LazyVStack(spacing: 6) { ForEach(doc.state.layers.reversed()) { row($0) } }
            if multi { multiBar } else if let l = doc.selection { selectedBar(l); LayerInspector(doc: doc) }
        }
        .alert("Renomear camada", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L("Nome"), text: $newName)
            Button("Cancelar", role: .cancel) {}
            Button("Renomear") { let n = newName.trimmingCharacters(in: .whitespaces); doc.updateLayer(renaming) { $0.name = n } }
        }
    }
    private func all(_ change: @escaping (inout PhotoLayer) -> Void) { doc.commit { s in for i in s.layers.indices { change(&s.layers[i]) } } }
    private var header: some View {
        HStack {
            Button(L(multi ? "Pronto" : "Selecionar várias")) { multi.toggle(); picked = [] }.buttonStyle(.gcp).disabled(doc.state.layers.count < 2)
            Spacer()
            Menu {
                Button { merge(doc.state.layers.filter { !$0.hidden && !$0.kind.isEffect }.map(\.id)) } label: { Label("Mesclar visíveis", systemImage: "square.stack.3d.down.right") }
                Button { all { $0.hidden = false } } label: { Label("Mostrar todas", systemImage: "eye") }
                Button { all { $0.locked = false } } label: { Label("Desbloquear todas", systemImage: "lock.open") }
                Button(role: .destructive) { doc.commit { $0.layers = [] }; doc.selectedLayer = nil } label: { Label("Excluir todas", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }.disabled(doc.state.layers.isEmpty).accessibilityLabel(Text("Mais ações"))
        }
    }
    private func merge(_ ids: [UUID]) { doc.mergeLayers(ids, name: L("Camadas mescladas")) }
    private func detail(_ l: PhotoLayer) -> String {
        var d: [String] = []
        if l.blend != .normal { d.append(L(l.blend.title)) }
        if l.opacity < 1 { d.append(LayerInspector.percent(l.opacity)) }
        if let a = l.anim { d.append(L(a.type.title)) }
        return d.joined(separator: " · ")
    }
    private func small(_ t: String, _ icon: String, _ alpha: Double, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 40, height: 40).opacity(alpha).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(Text(L(t)))
    }
    private func row(_ l: PhotoLayer) -> some View {
        let on = multi ? picked.contains(l.id) : doc.selectedLayer == l.id, info = detail(l)
        return HStack(spacing: 8) {
            if multi { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(p.accent) }
            LayerThumb(layer: l, canvas: doc.layerCanvas).frame(width: 44, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: l.title).font(.subheadline).lineLimit(1)
                if !info.isEmpty { Text(verbatim: info).font(.caption2).foregroundStyle(p.dim).lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            small(l.locked ? "Desbloquear" : "Bloquear", l.locked ? "lock.fill" : "lock.open", l.locked ? 1 : 0.4) { doc.updateLayer(l.id) { $0.locked.toggle() } }
            small(l.hidden ? "Mostrar" : "Ocultar", l.hidden ? "eye.slash" : "eye", l.hidden ? 0.5 : 1) { doc.updateLayer(l.id) { $0.hidden.toggle() } }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(on ? p.selection : p.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .top) { if target == l.id { Rectangle().fill(p.accent).frame(height: 3) } }
        .contentShape(Rectangle())
        .onTapGesture { tap(l, on) }
        .draggable("layer:" + l.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let s = ids.first, s.hasPrefix("layer:"), let id = UUID(uuidString: String(s.dropFirst(6))) else { return false }
            drop(id, over: l.id); return true
        } isTargeted: { over in if over { target = l.id } else if target == l.id { target = nil } }
        .contextMenu { menu(l) }
        .accessibilityElement(children: .contain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func tap(_ l: PhotoLayer, _ on: Bool) {
        if multi { if on { picked.remove(l.id) } else { picked.insert(l.id) } } else { CreateTools.shared.tool = .select; doc.selectedLayer = on ? nil : l.id }
    }
    @ViewBuilder private func menu(_ l: PhotoLayer) -> some View {
        Button { newName = l.title; renaming = l.id } label: { Label("Renomear", systemImage: "pencil") }
        Button { doc.duplicateLayer(l.id) } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
        Button { doc.moveLayer(l.id, by: doc.state.layers.count) } label: { Label("Trazer para frente", systemImage: "square.3.layers.3d.top.filled") }
        Button { doc.moveLayer(l.id, by: -doc.state.layers.count) } label: { Label("Enviar para trás", systemImage: "square.3.layers.3d.bottom.filled") }
        Button(role: .destructive) { doc.deleteLayer(l.id) } label: { Label("Excluir", systemImage: "trash") }
    }
    /// A lista mostra a camada da frente em cima; soltar sobre uma linha põe a camada no lugar dela.
    private func drop(_ id: UUID, over other: UUID) {
        target = nil
        guard id != other else { return }
        doc.commit { s in
            guard let i = s.layers.firstIndex(where: { $0.id == id }), let j = s.layers.firstIndex(where: { $0.id == other }) else { return }
            s.layers.insert(s.layers.remove(at: i), at: j)
        }
    }
    private var multiBar: some View {
        HStack(spacing: 8) {
            IconButton("Mesclar", "square.stack.3d.down.right") { merge(Array(picked)); picked = []; multi = false }.disabled(picked.count < 2)
            IconButton("Duplicar", "plus.square.on.square") { let sel = picked; doc.commit { s in s.layers += s.layers.filter { sel.contains($0.id) }.map { $0.duplicated() } } }
            IconButton("Mostrar ou ocultar", "eye") {
                let sel = picked, hide = doc.state.layers.contains { sel.contains($0.id) && !$0.hidden }
                all { if sel.contains($0.id) { $0.hidden = hide } }
            }
            IconButton("Excluir", "trash") { let sel = picked; doc.commit { $0.layers.removeAll { sel.contains($0.id) } }; picked = [] }
        }.disabled(picked.isEmpty)
    }
    @ViewBuilder private func selectedBar(_ l: PhotoLayer) -> some View {
        let ls = doc.state.layers, i = ls.firstIndex { $0.id == l.id } ?? 0
        let below = i > 0 && i < ls.count ? ls[i - 1] : nil
        HStack(spacing: 8) {
            IconButton("Subir", "arrow.up") { doc.moveLayer(l.id, by: 1) }.disabled(i == ls.count - 1)
            IconButton("Descer", "arrow.down") { doc.moveLayer(l.id, by: -1) }.disabled(i == 0)
            IconButton("Mesclar com a de baixo", "square.stack.3d.down.right") { if let below { merge([below.id, l.id]) } }.disabled(below == nil || l.kind.isEffect || below?.kind.isEffect == true)
            IconButton("Duplicar", "plus.square.on.square") { doc.duplicateLayer(l.id) }
            IconButton("Excluir", "trash") { doc.deleteLayer(l.id) }
        }
        if !l.kind.isEffect {
            HStack {
                Text("Mesclagem").font(.subheadline); Spacer()
                Picker("Mesclagem", selection: doc.binding(\.blend, .normal)) { ForEach(LayerBlend.allCases, id: \.self) { Text(L($0.title)).tag($0) } }.labelsHidden()
            }
        }
    }
}
private struct LayerThumb: View {
    let layer: PhotoLayer, canvas: CGSize
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.45))
            if layer.kind.isEffect { Image(systemName: layer.kind.icon) } else if let image { Image(uiImage: image).resizable().scaledToFit().padding(2) }
        }
        .accessibilityHidden(true)
        .task(id: layer) {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled || layer.kind.isEffect { return }
            var l = layer; l.hidden = false; l.style.shadow = false; l.opacity = 1; l.blend = .normal
            let copy = l, c = canvas
            image = await Task.detached { Self.draw(copy, c) }.value
        }
    }
    nonisolated private static func draw(_ l: PhotoLayer, _ c: CGSize) -> UIImage? {
        let b = l.box(in: c)
        let k = min(110 / max(b.width, b.height, 1), 1200 / max(c.width, c.height, 1))
        guard let im = LayerRenderer.raster([l], size: CGSize(width: max(1, c.width * k), height: max(1, c.height * k))), let r = CreatePixels.visibleBounds(im) else { return nil }
        return im.cropping(to: r).map { UIImage(cgImage: $0) }
    }
}
