import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Miniaturas do conteúdo (não só ícones), com cache em memória.
actor FileThumbs {
    static let shared = FileThumbs()
    private let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 400; return c }()
    private var running = 0, queue: [CheckedContinuation<Void, Never>] = []
    func image(_ e: FileEntry) async -> UIImage? {
        let k = (e.id + "|\(e.modified?.timeIntervalSince1970 ?? 0)|\(e.revision ?? "")") as NSString
        if let i = cache.object(forKey: k) { return i }
        if running >= 6 { await withCheckedContinuation { queue.append($0) } } else { running += 1 }
        defer { if queue.isEmpty { running -= 1 } else { queue.removeFirst().resume() } }
        if Task.isCancelled { return nil }
        var out: UIImage?
        if let u = e.url {
            let r = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: 240, height: 240), scale: 2, representationTypes: .thumbnail)
            out = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).uiImage
        } else if let t = e.thumbnail, let (d, _) = try? await URLSession.shared.data(from: t) { out = UIImage(data: d) }
        if let out { cache.setObject(out, forKey: k) }
        return out
    }
}
struct FileIcon: View {
    let entry: FileEntry; var size: CGFloat = 96
    @State private var image: UIImage?
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: size > 60 ? 8 : 4)).overlay(RoundedRectangle(cornerRadius: size > 60 ? 8 : 4).stroke(p.text.opacity(0.1))).shadow(color: .black.opacity(size > 60 ? 0.14 : 0), radius: 4, y: 2)
                    .overlay { if entry.kind == .video, size > 60 { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white, .black.opacity(0.45)) } }
            } else if entry.isFolder { FolderArt(color: Places.shared.folderColor(entry.id), symbol: Places.shared.looks[entry.id]?.symbol, size: size) }
            else {
                RoundedRectangle(cornerRadius: size * 0.16).fill(entry.kind.color.opacity(0.14)).frame(width: size * 0.78, height: size * 0.92)
                VStack(spacing: size * 0.06) { Image(systemName: entry.kind.icon).font(.system(size: size * 0.32)); if size > 60, !entry.ext.isEmpty { Text(entry.ext.uppercased().prefix(5)).font(.system(size: size * 0.11, weight: .bold, design: .rounded)) } }.foregroundStyle(entry.kind.color)
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
        .task(id: "\(entry.id)\(entry.modified?.timeIntervalSince1970 ?? 0)") { if !entry.isFolder, [.pdf, .image, .video, .document, .sheet, .slides, .audio].contains(entry.kind) { image = await FileThumbs.shared.image(entry) } }
    }
}

struct PaneView: View {
    @ObservedObject var pane: Pane
    @ObservedObject private var ex = Explorer.shared
    @ObservedObject private var places = Places.shared
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var width
    @State private var naming: Naming?
    @State private var name = ""
    @State private var removing: [FileEntry] = []
    @State private var target: String?
    private enum Naming: Identifiable { case folder, text; var id: Self { self } }
    private var writable: Bool { !(places.sources[pane.folder.source] is GoogleDriveSource && ["", "@shared", "@drives"].contains(pane.folder.path)) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(p.text.opacity(0.06))
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if pane.selecting { ContextStrip(files: pane.picked); selectionBar }
        }
        .background(p.background)
        .overlay { if ex.dual, ex.active === pane { Rectangle().stroke(p.accent.opacity(0.55), lineWidth: 2).allowsHitTesting(false) } }
        .simultaneousGesture(TapGesture().onEnded { if ex.active !== pane { ex.active = pane } })
        .onDrop(of: [.item, .folder], isTargeted: nil) { drop($0, pane.folder) }
        .alert(naming == .text ? "Novo arquivo de texto" : "Nova pasta", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { n in
            TextField("Nome", text: $name)
            Button("Criar") { if n == .folder { ex.newFolder(name, in: pane.folder) } else { ex.newText(name, in: pane.folder) } }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog(removing.count == 1 ? L("Excluir “{0}”?", removing[0].name) : L("Excluir {0} itens?", removing.count), isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } }), titleVisibility: .visible) {
            Button("Excluir", role: .destructive) { ex.active = pane; ex.remove(removing); removing = [] }
        } message: { Text(ex.removalNote(removing)) }
        .onChange(of: ex.naming) { if ex.naming, ex.active === pane { ex.naming = false; name = ""; naming = .folder } }
        .task { if ex.naming, ex.active === pane { ex.naming = false; name = ""; naming = .folder }; if pane.entries.isEmpty { pane.reload() } }
    }

    // MARK: Cabeçalho

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 2) {
                tool("chevron.left", "Voltar") { pane.goBack() }.disabled(!pane.canBack)
                tool("chevron.right", "Avançar") { pane.goAhead() }.disabled(!pane.canAhead)
                ScrollViewReader { r in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(Array(pane.trail.enumerated()), id: \.offset) { n, f in
                                if n > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(p.dim).accessibilityHidden(true) }
                                Button { pane.jump(n) } label: {
                                    HStack(spacing: 6) { if n == 0 { Image(systemName: places.icon(f.source)).foregroundStyle(p.accent) }; Text(n == 0 ? places.title(f.source).isEmpty ? f.name : places.title(f.source) : f.name).lineLimit(1) }
                                        .font(.subheadline.weight(n == pane.trail.count - 1 ? .semibold : .regular)).foregroundStyle(n == pane.trail.count - 1 ? p.text : p.dim).padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
                                }.buttonStyle(.plain).hoverEffect(.highlight).id(n)
                                .onDrop(of: [.item, .folder], isTargeted: nil) { drop($0, f) }
                            }
                        }
                    }.onChange(of: pane.trail) { withAnimation { r.scrollTo(pane.trail.count - 1, anchor: .trailing) } }
                }
                Spacer(minLength: 0)
                Menu { create } label: { Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 40, height: 40).contentShape(Rectangle()) }.disabled(!writable).accessibilityLabel("Adicionar")
                Menu { view } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 40).contentShape(Rectangle()) }.accessibilityLabel("Opções")
                Button(pane.selecting ? "Concluir" : "Selecionar") { ex.active = pane; pane.selecting.toggle() }.font(.subheadline.weight(.medium)).frame(minHeight: 40).padding(.horizontal, 6)
            }
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(p.dim)
                    TextField(L("Buscar em {0}", pane.folder.name), text: $pane.query).autocorrectionDisabled().textInputAutocapitalization(.never)
                    if pane.searching { ProgressView().controlSize(.small) } else if !pane.query.isEmpty { Button("Limpar", systemImage: "xmark.circle.fill") { pane.query = "" }.labelStyle(.iconOnly).foregroundStyle(p.dim) }
                }.font(.subheadline).padding(.horizontal, 12).frame(height: 38).background(p.surface, in: RoundedRectangle(cornerRadius: 11))
                Menu {
                    Button("Tudo") { pane.filter = nil; pane.tagFilter = [] }
                    Section("Etiquetas") { ForEach(places.tagList) { t in Button { if pane.tagFilter.contains(t.id) { pane.tagFilter.remove(t.id) } else { pane.tagFilter.insert(t.id) } } label: { Label { Text(verbatim: t.title) } icon: { FileTag.dot(t.hex, pane.tagFilter.contains(t.id) ? "checkmark.circle.fill" : "circle.fill") } } } }
                    Section("Tipo") { ForEach(FileKind.allCases) { k in Button(L(k.label), systemImage: pane.filter == k ? "checkmark" : k.icon) { pane.filter = pane.filter == k ? nil : k } } }
                } label: {
                    Image(systemName: pane.filter == nil && pane.tagFilter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill").frame(width: 40, height: 38).contentShape(Rectangle())
                }.accessibilityLabel("Filtrar por tipo ou etiqueta")
            }
            TagFilterBar(pane: pane)
        }.padding(.horizontal, 12).padding(.vertical, 8).background(p.panel)
    }
    private func tool(_ i: String, _ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: i).font(.body.weight(.medium)).frame(width: 36, height: 40).contentShape(Rectangle()) }.hoverEffect(.highlight).accessibilityLabel(Text(L(t))) }
    @ViewBuilder private var create: some View {
        Button("Nova pasta", systemImage: "folder.badge.plus") { name = ""; naming = .folder }
        Button("Novo arquivo de texto", systemImage: "doc.badge.plus") { name = L("Nota") + ".txt"; naming = .text }
        Button("Digitalizar documento", systemImage: "doc.viewfinder") { ex.screen = .scan(pane.folder) }
        Divider()
        Button("Importar do app Arquivos", systemImage: "square.and.arrow.down") { ex.active = pane; Importer.shared.files = true }
        Button("Importar do app Fotos", systemImage: "photo.on.rectangle") { ex.active = pane; Importer.shared.photos = true }
        if let c = ex.clip { Divider(); Button(L("Colar {0} itens", c.items.count), systemImage: "doc.on.clipboard") { ex.paste(in: pane.folder) } }
    }
    @ViewBuilder private var view: some View {
        Picker("Exibição", selection: $ex.grid) { Label("Grade", systemImage: "square.grid.2x2").tag(true); Label("Lista", systemImage: "list.bullet").tag(false) }
        Menu("Ordenar por", systemImage: "arrow.up.arrow.down") {
            Picker("Ordenar por", selection: $pane.sort) { ForEach(Pane.Sort.allCases) { Text(L($0.rawValue)).tag($0) } }
            Picker("Ordem", selection: $pane.ascending) { Text("Crescente").tag(true); Text("Decrescente").tag(false) }
        }
        Button("Atualizar", systemImage: "arrow.clockwise") { pane.reload() }
        Button("Copiar endereço da pasta", systemImage: "link") { UIPasteboard.general.string = pane.trail.map(\.name).joined(separator: " / ") }
    }

    // MARK: Conteúdo

    @ViewBuilder private var content: some View {
        let shown = pane.shown
        if let e = pane.error { ContentUnavailableView { Label("Não foi possível abrir", systemImage: "wifi.exclamationmark") } description: { Text(e) } actions: { Button("Tentar de novo") { places.reconnect(); pane.reload() }.buttonStyle(.gcpPrimary) } }
        else if shown.isEmpty, pane.loading || pane.searching { ProgressView().controlSize(.large) }
        else if shown.isEmpty {
            ContentUnavailableView { Label(pane.query.isEmpty && pane.filter == nil && pane.tagFilter.isEmpty ? "Pasta vazia" : "Nada encontrado", systemImage: pane.query.isEmpty ? "folder" : "magnifyingglass") }
            description: { if pane.query.isEmpty, pane.filter == nil, pane.tagFilter.isEmpty, writable { Text("Arraste arquivos para cá ou use o botão +.") } }
        } else if ex.grid { grid(shown) } else { list(shown) }
    }
    private func grid(_ l: [FileEntry]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: ex.dual || width == .compact ? 100 : 128), spacing: 10)], spacing: 14) {
                ForEach(l) { e in
                    cell(e, l) {
                        VStack(spacing: 7) {
                            FileIcon(entry: e, size: ex.dual || width == .compact ? 78 : 96).overlay(alignment: .topTrailing) { badge(e) }.overlay(alignment: .bottomTrailing) { check(e) }
                            HStack(spacing: 4) { dot(e); Text(e.name).font(.footnote.weight(.medium)).lineLimit(2).multilineTextAlignment(.center) }.frame(maxWidth: .infinity, minHeight: 32, alignment: .top)
                            Text(caption(e, short: true)).font(.caption2).foregroundStyle(p.dim).lineLimit(1)
                        }.padding(8).background(back(e), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }.padding(14)
        }.refreshable { pane.reload() }
    }
    private func list(_ l: [FileEntry]) -> some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(l) { e in
                    cell(e, l) {
                        HStack(spacing: 12) {
                            if pane.selecting { check(e) }
                            FileIcon(entry: e, size: 40)
                            VStack(alignment: .leading, spacing: 2) { HStack(spacing: 5) { dot(e); Text(e.name).font(.subheadline.weight(.medium)).lineLimit(1) }; Text(caption(e)).font(.caption).foregroundStyle(p.dim).lineLimit(1) }
                            Spacer(minLength: 4); badge(e); if e.isFolder { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(p.dim.opacity(0.6)) }
                        }.padding(.horizontal, 10).frame(minHeight: 54).background(back(e), in: RoundedRectangle(cornerRadius: 11))
                    }
                }
            }.padding(8)
        }.refreshable { pane.reload() }
    }
    private func back(_ e: FileEntry) -> Color { pane.selection.contains(e.id) || target == e.id ? p.selection : .clear }
    @ViewBuilder private func check(_ e: FileEntry) -> some View { if pane.selecting { let on = pane.selection.contains(e.id); Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Color.white : p.dim, on ? p.accent : .clear) } }
    @ViewBuilder private func badge(_ e: FileEntry) -> some View { if places.isFavorite(e) { Image(systemName: "star.fill").font(.caption).foregroundStyle(Color(hex: 0xf2c230)).accessibilityLabel("Favorito") } }
    @ViewBuilder private func dot(_ e: FileEntry) -> some View { TagDots(tags: places.tags(of: e.id)) }
    private func caption(_ e: FileEntry, short: Bool = false) -> String {
        if short { return (e.isFolder ? nil : e.size.map { $0.formatted(.byteCount(style: .file)) }) ?? e.modified?.formatted(.dateTime.day().month(.abbreviated).locale(AppLanguage.locale)) ?? "" }
        return [e.isFolder ? nil : e.size.map { $0.formatted(.byteCount(style: .file)) }, e.modified?.formatted(.dateTime.day().month(.abbreviated).year().locale(AppLanguage.locale))].compactMap { $0 }.joined(separator: " · ")
    }
    private func cell<V: View>(_ e: FileEntry, _ l: [FileEntry], @ViewBuilder _ v: () -> V) -> some View {
        Button {
            ex.active = pane
            if pane.selecting { if pane.selection.contains(e.id) { pane.selection.remove(e.id) } else { pane.selection.insert(e.id) } } else { ex.open(e, among: l) }
        } label: { v().contentShape(Rectangle()) }
            .buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(Text(verbatim: e.name + ", " + caption(e))).accessibilityAddTraits(pane.selection.contains(e.id) ? .isSelected : [])
            .contextMenu { menu(e) }
            .onDrag { drag(e) }
            .modifier(FolderDrop(on: e.isFolder, hot: { h in if h { target = e.id } else if target == e.id { target = nil } }) { drop($0, e.folder) })
    }
    private struct FolderDrop: ViewModifier {
        let on: Bool, hot: (Bool) -> Void, act: ([NSItemProvider]) -> Bool
        @State private var over = false
        func body(content: Content) -> some View { if on { content.onDrop(of: [.item, .folder], isTargeted: $over, perform: act).onChange(of: over) { hot(over) } } else { content } }
    }

    // MARK: Menu do item

    @ViewBuilder private func menu(_ e: FileEntry) -> some View {
        let many = pane.selecting && pane.selection.contains(e.id) ? pane.picked : [e]
        if many.count == 1 {
            Button("Abrir", systemImage: "arrow.up.forward.app") { ex.active = pane; ex.open(e) }
            if !e.isFolder { OpenWithMenu(file: e) }
            if e.isFolder, width == .regular { Button("Abrir no outro painel", systemImage: "rectangle.split.2x1") { ex.dual = true; let o = pane === ex.left ? ex.right : ex.left; o.reset(e.folder); ex.active = o } }
        }
        if many.contains(where: { !$0.isFolder }) { Button("Compartilhar", systemImage: "square.and.arrow.up") { ex.share(many) } }
        Divider()
        Button("Copiar", systemImage: "doc.on.doc") { ex.copy(many, cut: false) }
        Button("Recortar", systemImage: "scissors") { ex.copy(many, cut: true) }
        Button("Copiar para…", systemImage: "folder") { ex.sheet = .pickFolder("Copiar para") { Transfers.shared.transfer(many, to: $0, move: false) } }
        Button("Mover para…", systemImage: "arrow.right.square") { ex.sheet = .pickFolder("Mover para") { Transfers.shared.transfer(many, to: $0, move: true) } }
        Button("Duplicar", systemImage: "plus.square.on.square") { ex.duplicate(many) }
        Button("Renomear", systemImage: "pencil") { ex.sheet = .rename(many) }
        Divider()
        if many.count == 1, Archive.ext.contains(e.ext) { Button("Extrair aqui", systemImage: "arrow.up.bin") { ex.extract(e) } }
        Button("Compactar…", systemImage: "doc.zipper") { ex.active = pane; ex.sheet = .compress(many) }
        let fit = QuickTool.matching(many).filter { !["zip", "unzip"].contains($0.id) }
        ForEach(QuickTool.Group.allCases) { g in let l = fit.filter { $0.group == g }; if !l.isEmpty { Menu(L(g.rawValue), systemImage: l[0].icon) { ForEach(l) { t in Button(L(t.title), systemImage: t.icon) { ex.active = pane; t.run(many) } } } } }
        if many.allSatisfy({ [.image, .video, .audio].contains($0.kind) }) { Button("Adicionar à biblioteca", systemImage: "plus.square.on.square") { ex.toMedia(many) } }
        Divider()
        if many.count == 1 { Button(places.isFavorite(e) ? "Remover dos favoritos" : "Adicionar aos favoritos", systemImage: places.isFavorite(e) ? "star.slash" : "star") { places.toggleFavorite(e) } }
        TagMenu(files: many)
        if many.allSatisfy(\.isFolder) { Button("Personalizar pasta…", systemImage: "paintpalette") { ex.sheet = .folderLook(many) } }
        if many.count == 1 { Button("Informações", systemImage: "info.circle") { ex.sheet = .info(e) } }
        Divider()
        Button("Excluir", systemImage: "trash", role: .destructive) { removing = many }
    }
    private var selectionBar: some View {
        let l = pane.picked
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button(l.count == pane.shown.count ? "Limpar" : "Tudo") { pane.selection = l.count == pane.shown.count ? [] : Set(pane.shown.map(\.id)) }.buttonStyle(.gcp)
                Text(L("{0} itens", l.count)).font(.subheadline.monospacedDigit()).foregroundStyle(p.dim).padding(.horizontal, 6)
                Group {
                    act("square.and.arrow.up", "Compartilhar") { ex.share(l) }
                    act("doc.on.doc", "Copiar") { ex.copy(l, cut: false); pane.selecting = false }
                    act("scissors", "Recortar") { ex.copy(l, cut: true); pane.selecting = false }
                    act("folder", "Mover para…") { ex.sheet = .pickFolder("Mover para") { Transfers.shared.transfer(l, to: $0, move: true); pane.selecting = false } }
                    act("pencil", "Renomear") { ex.sheet = .rename(l) }
                    Group { TagMenu(files: l).labelStyle(.iconOnly).font(.body.weight(.medium)).frame(width: 46, height: 42) }
                    act("doc.zipper", "Compactar") { ex.sheet = .compress(l) }
                    act("trash", "Excluir") { removing = l }.tint(.red)
                }.disabled(l.isEmpty)
            }.padding(.horizontal, 12).padding(.vertical, 8)
        }.background(p.panel)
    }
    private func act(_ i: String, _ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: i).font(.body.weight(.medium)).frame(width: 46, height: 42).contentShape(Rectangle()) }.hoverEffect(.highlight).accessibilityLabel(Text(L(t))).help(L(t)) }

    // MARK: Arrastar e soltar

    private func drag(_ e: FileEntry) -> NSItemProvider {
        ex.dragging = pane.selection.contains(e.id) ? pane.picked : [e]
        let n = NSItemProvider(); n.suggestedName = (e.name as NSString).deletingPathExtension
        let type = e.isFolder ? UTType.folder : UTType(filenameExtension: e.ext) ?? .data
        // Outros apps recebem o arquivo mesmo quando ele ainda está na nuvem.
        n.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
            let pr = Progress(totalUnitCount: 100)
            Task { @MainActor in do { let u = try await CloudCache.local(e) { pr.completedUnitCount = Int64($0 * 100) }; done(u, false, nil) } catch { done(nil, false, error) } }
            return pr
        }
        n.registerDataRepresentation(forTypeIdentifier: Self.mark, visibility: .ownProcess) { $0(Data(), nil); return nil }
        return n
    }
    static let mark = "br.com.gestaoculturalpro.explorer.itens"
    private func drop(_ l: [NSItemProvider], _ to: FolderRef) -> Bool {
        if l.contains(where: { $0.hasItemConformingToTypeIdentifier(Self.mark) }), !ex.dragging.isEmpty {
            let items = ex.dragging; ex.dragging = []
            // Mesma origem move; origens diferentes copiam, como no computador.
            Transfers.shared.transfer(items, to: to, move: items.allSatisfy { $0.source == to.source }); return true
        }
        return Importer.shared.take(l, to: to)
    }
}

/// Entradas de fora: app Arquivos, Fotos e itens soltos de outros apps.
@MainActor
final class Importer: ObservableObject {
    static let shared = Importer()
    @Published var files = false { didSet { if !files { DispatchQueue.main.async { self.types = nil } } } }
    @Published var photos = false
    /// Escolha dirigida a uma ferramenta. Sem ela, os arquivos vão para a pasta aberta.
    @Published private(set) var types: [UTType]?
    private(set) var many = true
    private var then: (([URL]) -> Void)?
    func ask(_ t: [UTType], many: Bool = false, _ f: @escaping ([URL]) -> Void) { types = t; self.many = many; then = f; files = true }
    func picked(_ u: [URL], to f: FolderRef) { if let t = then { then = nil; t(u) } else { add(u, to: f) } }
    func add(_ urls: [URL], to f: FolderRef) {
        Transfers.shared.add(L("Importar") + " · " + (urls.count == 1 ? urls[0].lastPathComponent : L("{0} itens", urls.count)), icon: "square.and.arrow.down") { job in
            let ok = urls.filter { $0.startAccessingSecurityScopedResource() }; defer { ok.forEach { $0.stopAccessingSecurityScopedResource() } }
            for u in urls { try await Task.detached { try LocalSource.read(u) { _ in } }.value }
            try await Transfers.store(urls, to: f, job: job)
        }
    }
    @discardableResult
    func take(_ l: [NSItemProvider], to f: FolderRef) -> Bool {
        let l = l.filter { !$0.registeredTypeIdentifiers.isEmpty }; guard !l.isEmpty else { return false }
        Transfers.shared.add(L("Importar") + " · " + L("{0} itens", l.count), icon: "square.and.arrow.down") { job in
            let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
            var urls: [URL] = []
            for p in l {
                let t = p.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true || UTType($0)?.conforms(to: .folder) == true } ?? p.registeredTypeIdentifiers[0]
                let u: URL? = try await withCheckedThrowingContinuation { k in
                    p.loadFileRepresentation(forTypeIdentifier: t) { u, e in
                        guard let u else { k.resume(throwing: e ?? CocoaError(.fileReadUnknown)); return }
                        let to = FileNames.free(in: d, FileNames.safe(u.lastPathComponent)); k.resume(with: Result { try FileManager.default.copyItem(at: u, to: to); return to })
                    }
                }
                if let u { urls.append(u) }
            }
            try await Transfers.store(urls, to: f, job: job)
        }
        return true
    }
}
