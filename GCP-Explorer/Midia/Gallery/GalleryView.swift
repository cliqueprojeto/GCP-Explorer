import Combine
import SwiftUI
import UniformTypeIdentifiers

struct GalleryView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var app = AppState.shared
    @AppStorage("gallery.layout") private var layout = "grid"
    @AppStorage("gallery.sort") private var sortRaw = GallerySort.date.rawValue
    @AppStorage("gallery.ascending") private var ascending = false
    @AppStorage("gallery.thumb") private var thumb = 130.0
    @AppStorage("gallery.filters") private var showFilters = false
    @AppStorage("gallery.level") private var level = "months"
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var width
    @State private var sections: [GallerySectionData] = []
    @State private var pinchBase: Double?
    @State private var renaming: MediaItem?
    @State private var newName = ""
    @State private var dropping = false

    struct GallerySectionData: Identifiable { let id: String; let items: [MediaItem] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
                header
                if showFilters { filterBar }
                if app.section == .days && app.filter.month == nil && level != "all" { timeCards }
                else if sections.isEmpty { empty }
                else if layout == "compare" { CompareGrid(items: Array((app.selection.isEmpty ? app.visible : app.selectedItems).prefix(4)), library: library) }
                else { ForEach(sections) { s in section(s) } }
            }
            .padding(.horizontal).padding(.bottom, 90)
        }
        .background(p.background)
        .refreshable { await library.refreshFolders() }
        .simultaneousGesture(MagnifyGesture().onChanged { g in
            let base = pinchBase ?? thumb
            pinchBase = base
            thumb = min(320, max(70, base * g.magnification))
        }.onEnded { _ in pinchBase = nil })
        .safeAreaInset(edge: .bottom) { if app.selecting || !app.selection.isEmpty { SelectionBar(library: library) } }
        .onAppear(perform: rebuild)
        .onReceive(library.objectWillChange.debounce(for: .milliseconds(60), scheduler: RunLoop.main)) { _ in rebuild() }
        .onChange(of: app.filter) { rebuild() }
        .onChange(of: app.section) { rebuild() }
        .onChange(of: sortRaw) { rebuild() }
        .onChange(of: ascending) { rebuild() }
        .dropDestination(for: URL.self) { urls, _ in ImportCenter.shared.add(urls); return true } isTargeted: { dropping = $0 }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 12).stroke(p.accent, lineWidth: 3).padding(6).allowsHitTesting(false) } }
        .alert("Renomear", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $newName)
            Button("Salvar") { if let r = renaming { library.rename(r, to: newName) } }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func rebuild() {
        let persons = Dictionary(library.catalog.persons.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let base = app.list(for: app.section, library: library)
        let kept = base.compactMap { i -> (MediaItem, MediaDetails)? in
            let d = library.details(for: i)
            return AppState.passes(i, d, app.filter, persons: persons) ? (i, d) : nil
        }
        let sort = GallerySort(rawValue: sortRaw) ?? .date
        var ordered: [(MediaItem, MediaDetails)]
        switch sort {
        case .date: ordered = app.section == .recent ? kept : kept.sorted { ($0.1.recordedAt ?? .distantPast) > ($1.1.recordedAt ?? .distantPast) }
        case .name: ordered = kept.sorted { $0.0.originalName.localizedStandardCompare($1.0.originalName) == .orderedAscending }
        case .size: ordered = kept.sorted { ($0.1.size ?? 0) > ($1.1.size ?? 0) }
        case .stars: ordered = kept.sorted { $0.1.stars > $1.1.stars }
        }
        if ascending { ordered.reverse() }
        app.visible = ordered.map(\.0)
        guard sort == .date, app.section != .recent else {
            sections = ordered.isEmpty ? [] : [.init(id: "", items: app.visible)]
            return
        }
        var out: [GallerySectionData] = [], key: String?, bucket: [MediaItem] = []
        for (i, d) in ordered {
            let k = String(AppState.dayKey(d.recordedAt ?? d.importedAt).prefix((app.filter.month?.count ?? 0) >= 7 ? 10 : 7))
            if k != key { if let key { out.append(.init(id: key, items: bucket)) }; key = k; bucket = [] }
            bucket.append(i)
        }
        if let key { out.append(.init(id: key, items: bucket)) }
        sections = out
    }

    // MARK: Cabeçalho

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {

                    Text(L("{0} itens", app.visible.count)).font(.caption).foregroundStyle(p.dim)
                }
                Spacer()
                if app.filter.active {
                    Button("Limpar filtros", systemImage: "xmark.circle") { app.filter = GalleryFilter() }.buttonStyle(.gcp)
                }
            }
            if app.section == .days {
                Picker("Agrupar por", selection: $level) {
                    Text("Anos").tag("years"); Text("Meses").tag("months"); Text("Dias").tag("days"); Text("Todas").tag("all")
                }.pickerStyle(.segmented).onChange(of: level) { app.filter.month = nil }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Picker("Layout", selection: $layout) {
                        Image(systemName: "square.grid.2x2").tag("grid").accessibilityLabel("Grade")
                        Image(systemName: "rectangle.3.group").tag("mosaic").accessibilityLabel("Mosaico")
                        Image(systemName: "list.bullet").tag("list").accessibilityLabel("Lista")
                        Image(systemName: "rectangle.split.2x1").tag("compare").accessibilityLabel("Comparar")
                    }.pickerStyle(.segmented).frame(width: 190)
                    Menu {
                        Picker("Ordenar", selection: $sortRaw) { ForEach(GallerySort.allCases) { Text(L($0.rawValue)).tag($0.rawValue) } }
                        Toggle("Ordem inversa", isOn: $ascending)
                    } label: { Label(L(sortRaw), systemImage: "arrow.up.arrow.down") }.buttonStyle(.gcp)
                    Button("Filtros", systemImage: "line.3.horizontal.decrease") { withAnimation { showFilters.toggle() } }.buttonStyle(GCPButtonStyle(primary: showFilters))
                    Button("Selecionar", systemImage: "checkmark.circle") { app.selecting.toggle(); if !app.selecting { app.selection = [] } }.buttonStyle(GCPButtonStyle(primary: app.selecting))
                    Button("Apresentação", systemImage: "play") { app.tool = .slideshow(scope.filter { $0.kind != .audio }, 0) }.buttonStyle(.gcp).disabled(!scope.contains { $0.kind != .audio })
                    Button("Imprimir", systemImage: "printer") { app.tool = .print(photos) }.buttonStyle(.gcp).disabled(photos.isEmpty)
                    Button("Folha de contatos", systemImage: "square.grid.3x3") { app.tool = .contactSheet(photos) }.buttonStyle(.gcp).disabled(photos.isEmpty)
                    Button("Colagem", systemImage: "rectangle.3.offgrid") { app.tool = .collage(Array(photos.prefix(20))) }.buttonStyle(.gcp).disabled(photos.isEmpty)
                }
            }
        }.padding(.top, 6)
    }
    private var scope: [MediaItem] { app.selection.isEmpty ? app.visible : app.selectedItems }
    private var photos: [MediaItem] { scope.filter { $0.kind == .photo } }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(p.dim)
                TextField("Buscar por nome, legenda, pessoa ou tag", text: $app.filter.text).autocorrectionDisabled()
                if !app.filter.text.isEmpty { Button("Limpar", systemImage: "xmark.circle.fill") { app.filter.text = "" }.labelStyle(.iconOnly).buttonStyle(.plain) }
            }.padding(10).background(p.deep, in: RoundedRectangle(cornerRadius: 9))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    StarRow(value: app.filter.stars) { app.filter.stars = app.filter.stars == $0 ? 0 : $0 }
                    Picker("Bandeira", selection: $app.filter.flag) {
                        Text("Todas").tag(""); Image(systemName: "flag.fill").tag("pick").accessibilityLabel("Escolhidas")
                        Image(systemName: "minus").tag("unflagged").accessibilityLabel("Sem bandeira"); Image(systemName: "xmark.circle").tag("reject").accessibilityLabel("Rejeitadas")
                    }.pickerStyle(.segmented).frame(width: 220)
                    HStack(spacing: 4) {
                        ForEach(ColorLabel.allCases) { l in
                            Button { app.filter.label = app.filter.label == l ? nil : l } label: {
                                Circle().fill(Color(hex: l.hex)).frame(width: 24, height: 24)
                                    .overlay(Circle().stroke(p.bright, lineWidth: app.filter.label == l ? 3 : 0)).frame(width: 38, height: 40)
                            }.buttonStyle(.plain).accessibilityLabel(L(l.name))
                        }
                    }
                    Picker("Tipo", selection: $app.filter.kind) {
                        Text("Todos os tipos").tag(TypeFilter?.none)
                        ForEach(TypeFilter.allCases) { Text(L($0.label)).tag(TypeFilter?.some($0)) }
                    }
                }
            }
        }.padding(12).background(p.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var timeCards: some View {
        let len = level == "years" ? 4 : level == "months" ? 7 : 10
        let groups = Dictionary(grouping: app.visible) { i -> String in
            let d = library.details(for: i)
            return String(AppState.dayKey(d.recordedAt ?? d.importedAt).prefix(len))
        }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: level == "years" ? 260 : 165), spacing: 12)], spacing: 12) {
            ForEach(groups.keys.sorted(by: >), id: \.self) { key in
                let list = groups[key] ?? []
                Button { app.filter.month = key; if level == "years" { level = "months" } } label: {
                    if let cover = list.first(where: { $0.kind != .audio }) ?? list.first {
                        MediaThumbnail(item: cover, url: library.file(for: cover))
                            .frame(height: level == "years" ? 180 : 140)
                            .overlay(LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                            .overlay(alignment: .topLeading) { Text(AppState.dayLabel(key)).font(.headline).foregroundStyle(.white).padding(10) }
                            .overlay(alignment: .bottomLeading) { Text(L("{0} itens", list.count)).font(.caption).foregroundStyle(.white).padding(10) }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if library.items.isEmpty {
            ContentUnavailableView {
                Label("Sua biblioteca está vazia", systemImage: "photo.on.rectangle.angled")
            } description: { Text("Importe do app Fotos, do Arquivos ou vincule uma pasta. Os originais nunca são alterados.") } actions: {
                ImportButtons()
            }.padding(.top, 50)
        } else {
            ContentUnavailableView("Nada por aqui", systemImage: "line.3.horizontal.decrease.circle", description: Text("Mude os filtros ou escolha outra seção.")).padding(.top, 50)
        }
    }

    // MARK: Itens

    @ViewBuilder private func section(_ s: GallerySectionData) -> some View {
        if !s.id.isEmpty {
            HStack {
                Text(AppState.dayLabel(s.id)).font(.subheadline.weight(.semibold))
                Text("· \(s.items.count)").font(.subheadline).foregroundStyle(p.dim)
                Spacer()
                if app.selecting {
                    let all = s.items.allSatisfy { app.selection.contains($0.id) }
                    Button(all ? "Desmarcar" : "Marcar todas") { if all { app.selection.subtract(s.items.map(\.id)) } else { app.selection.formUnion(s.items.map(\.id)) } }.font(.subheadline)
                }
            }.padding(.top, 6)
        }
        switch layout {
        case "list":
            LazyVStack(spacing: 6) { ForEach(s.items) { row($0) } }
        case "mosaic":
            MosaicRows(items: s.items, library: library, height: thumb * 1.15) { tile($0) }
        default:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: thumb), spacing: 6)], spacing: 6) {
                ForEach(s.items) { tile($0).aspectRatio(1, contentMode: .fit) }
            }
        }
    }

    private func tap(_ i: MediaItem) {
        if app.selecting || !app.selection.isEmpty { toggle(i) }
        else if i.kind == .audio { app.play(app.visible, from: i) }
        else { app.viewing = i }
    }
    private func toggle(_ i: MediaItem) { if app.selection.remove(i.id) == nil { app.selection.insert(i.id) } }

    private func tile(_ i: MediaItem) -> some View {
        let d = library.details(for: i), on = app.selection.contains(i.id)
        return Button { tap(i) } label: {
            MediaThumbnail(item: i, url: library.file(for: i))
                .overlay(alignment: .bottomLeading) { badges(i, d) }
                .overlay(alignment: .topLeading) {
                    if app.selecting || !app.selection.isEmpty {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2).symbolRenderingMode(.palette)
                            .foregroundStyle(on ? p.background : .white, on ? p.accent : .black.opacity(0.4)).padding(6)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(on ? p.accent : .clear, lineWidth: 3) }
                .opacity(d.flag == .reject ? 0.45 : 1)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 8))
        .contextMenu { ItemMenu(item: i, library: library, rename: { newName = i.originalName; renaming = i }) }
        .draggable(library.file(for: i))
        .accessibilityLabel(i.originalName)
        .accessibilityValue(d.stars > 0 ? L("{0} estrelas", d.stars) : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func badges(_ i: MediaItem, _ d: MediaDetails) -> some View {
        HStack(spacing: 4) {
            if i.kind == .video { Image(systemName: "play.fill") }
            if i.isRaw { Text("RAW") }
            if i.isAnimated { Text("GIF") }
            if d.stars > 0 { Text("★\(d.stars)") }
            if d.flag == .pick { Image(systemName: "flag.fill") }
            if let l = d.label { Circle().fill(Color(hex: l.hex)).frame(width: 9, height: 9) }
            if i.kind == .audio { Text(d.tags?.title ?? i.originalName).lineLimit(1) }
        }
        .font(.caption2.bold()).foregroundStyle(.white)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.black.opacity(i.kind == .photo && !i.isRaw && !i.isAnimated && d.stars == 0 && d.flag != .pick && d.label == nil ? 0 : 0.55), in: Capsule()).padding(5)
    }

    private func row(_ i: MediaItem) -> some View {
        let d = library.details(for: i), on = app.selection.contains(i.id)
        return Button { tap(i) } label: {
            HStack(spacing: 12) {
                if app.selecting { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(p.accent).font(.title3) }
                MediaThumbnail(item: i, url: library.file(for: i)).frame(width: 62, height: 48).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(i.originalName).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text([d.width.flatMap { w in d.height.map { "\(w) × \($0)" } }, d.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
                          d.recordedAt?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim).lineLimit(1)
                }
                Spacer()
                if d.stars > 0 { Text(String(repeating: "★", count: d.stars)).font(.caption).foregroundStyle(p.accent) }
                if let l = d.label { Circle().fill(Color(hex: l.hex)).frame(width: 10, height: 10) }
            }.padding(8).background(on ? p.selection : p.surface, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { ItemMenu(item: i, library: library, rename: { newName = i.originalName; renaming = i }) }
    }
}

struct StarRow: View {
    let value: Int
    let set: (Int) -> Void
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { n in
                Button { set(n) } label: { Image(systemName: n <= value ? "star.fill" : "star").foregroundStyle(n <= value ? p.accent : p.dim).frame(width: 34, height: 40) }
                    .buttonStyle(.plain).accessibilityLabel(L("{0} estrelas", n))
            }
        }
    }
}

/// Linhas justificadas mantendo a proporção de cada foto.
private struct MosaicRows<Tile: View>: View {
    let items: [MediaItem]
    let library: MediaLibrary
    let height: Double
    let tile: (MediaItem) -> Tile
    @State private var width: CGFloat = 0
    private func ratio(_ i: MediaItem) -> CGFloat {
        let d = library.details(for: i)
        guard let w = d.width, let h = d.height, w > 0, h > 0 else { return i.kind == .video ? 1.6 : 1 }
        return min(3, max(0.45, CGFloat(w) / CGFloat(h)))
    }
    private var rows: [[MediaItem]] {
        guard width > 0 else { return [] }
        var out: [[MediaItem]] = [], row: [MediaItem] = [], sum: CGFloat = 0
        for i in items {
            row.append(i); sum += ratio(i)
            if sum * height + CGFloat(row.count - 1) * 6 >= width { out.append(row); row = []; sum = 0 }
        }
        if !row.isEmpty { out.append(row) }
        return out
    }
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.element.first?.id) { _, row in
                let total = row.map(ratio).reduce(0, +)
                let h = min(height * 1.3, (width - CGFloat(row.count - 1) * 6) / max(0.1, total))
                HStack(spacing: 6) { ForEach(row) { tile($0).frame(width: h * ratio($0), height: h) } }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 1, alignment: .leading)
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = g.size.width } })
    }
}

private struct CompareGrid: View {
    let items: [MediaItem]
    let library: MediaLibrary
    @Environment(\.palette) private var p
    var body: some View {
        Text("Selecione de 2 a 4 fotos para comparar lado a lado.").font(.caption).foregroundStyle(p.dim)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: items.count > 1 ? 2 : 1), spacing: 8) {
            ForEach(items) { i in
                VStack {
                    ZoomableImage(url: library.file(for: i)).frame(height: items.count > 2 ? 280 : 480).background(p.deep).clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack { Text(i.originalName).font(.caption).lineLimit(1); Spacer(); StarRow(value: library.details(for: i).stars) { n in library.editDetails(i) { $0.stars = $0.stars == n ? 0 : n } } }
                }
            }
        }
    }
}

/// Ações rápidas de um item (toque longo / botão direito).
struct ItemMenu: View {
    let item: MediaItem
    @ObservedObject var library: MediaLibrary
    var rename: () -> Void
    @ObservedObject private var app = AppState.shared
    var body: some View {
        if item.kind == .audio {
            Button("Tocar", systemImage: "play") { app.play([item], from: item) }
            Button("Editar no Estúdio de Áudio", systemImage: "waveform") { app.tool = .audioStudio(item) }
            Button("Separar voz e instrumental", systemImage: "person.wave.2") { app.tool = .separate(item) }
        } else {
            Button("Visualizar", systemImage: "eye") { app.viewing = item }
            if item.kind == .photo { Button("Editar", systemImage: "slider.horizontal.3") { app.tool = .edit(item) } }
        }
        Button("Adicionar ao filme", systemImage: "film") { FilmBridge.add([item], library: library) }
        Button("Converter", systemImage: "arrow.triangle.2.circlepath") { app.tool = .converter([item]) }
        Button("Compartilhar", systemImage: "square.and.arrow.up") { app.share([item]) }
        Button("Copiar", systemImage: "doc.on.doc") { ImportCenter.copy([item]) }
        Divider()
        Menu("Avaliar", systemImage: "star") {
            ForEach(0...5, id: \.self) { n in Button(n == 0 ? L("Sem estrelas") : String(repeating: "★", count: n)) { library.editDetails(item) { $0.stars = n } } }
        }
        Menu("Bandeira", systemImage: "flag") {
            Button("Escolhida") { library.editDetails(item) { $0.flag = .pick } }
            Button("Rejeitada") { library.editDetails(item) { $0.flag = .reject } }
            Button("Sem bandeira") { library.editDetails(item) { $0.flag = nil } }
        }
        Menu("Rótulo de cor", systemImage: "circle.fill") {
            ForEach(ColorLabel.allCases) { l in Button(L(l.name)) { library.editDetails(item) { $0.label = l } } }
            Button("Sem cor") { library.editDetails(item) { $0.label = nil } }
        }
        Button("Catálogos", systemImage: "bookmark") { app.tool = .catalogs([item]) }
        Button("Informações", systemImage: "info.circle") { app.tool = .info(item) }
        if item.folder == nil { Button("Renomear", systemImage: "pencil", action: rename) }
        Divider()
        Button(item.folder == nil ? "Mover para a lixeira" : "Retirar da biblioteca", systemImage: "trash", role: .destructive) { app.remove([item]) }
    }
}

struct SelectionBar: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var app = AppState.shared
    @Environment(\.palette) private var p
    var body: some View {
        let items = app.selectedItems, none = items.isEmpty
        VStack(spacing: 6) {
            HStack {
                Text(L("{0} selecionados", items.count)).font(.subheadline.bold())
                Spacer()
                Button("Marcar todas") { app.selection = Set(app.visible.map(\.id)) }.font(.subheadline)
                Button("Concluir") { app.selection = []; app.selecting = false }.font(.subheadline.bold())
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("Compartilhar", systemImage: "square.and.arrow.up") { app.share(items) }
                    Button("Catálogos", systemImage: "bookmark") { app.tool = .catalogs(items) }
                    Menu {
                        Section("Estrelas") { ForEach(0...5, id: \.self) { n in Button(n == 0 ? L("Sem estrelas") : String(repeating: "★", count: n)) { mark { $0.stars = n } } } }
                        Section("Bandeira") {
                            Button("Escolhida") { mark { $0.flag = .pick } }; Button("Rejeitada") { mark { $0.flag = .reject } }; Button("Sem bandeira") { mark { $0.flag = nil } }
                        }
                        Section("Rótulo de cor") { ForEach(ColorLabel.allCases) { l in Button(L(l.name)) { mark { $0.label = l } } }; Button("Sem cor") { mark { $0.label = nil } } }
                    } label: { Label("Marcar", systemImage: "star") }
                    Button("Converter", systemImage: "arrow.triangle.2.circlepath") { app.tool = .converter(items) }
                    Button("Filme", systemImage: "film") { FilmBridge.add(items, library: library) }
                    if items.contains(where: { $0.kind == .audio }) { Button("Tocar", systemImage: "play") { if let f = items.first(where: { $0.kind == .audio }) { app.play(items, from: f) } } }
                    Button("Copiar", systemImage: "doc.on.doc") { ImportCenter.copy(items) }
                    Button("Apagar", systemImage: "trash", role: .destructive) { app.remove(items) }
                }.buttonStyle(.gcp).disabled(none)
            }
        }.padding(12).background(.bar)
    }
    private func mark(_ f: @escaping (inout MediaDetails) -> Void) { library.editDetails(app.selection, change: f) }
}

@MainActor enum FilmBridge {
    static func add(_ items: [MediaItem], library: MediaLibrary) {
        Busy.shared.run("Adicionando ao filme…") {
            try await FilmProject.append(items: items, library: library)
            AppState.shared.selection = []; AppState.shared.selecting = false
            AppState.shared.viewing = nil
            AppState.shared.tab = .film
        }
    }
}
