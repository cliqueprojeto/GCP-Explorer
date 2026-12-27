import SwiftUI

/// Camadas que a área de mídia apresenta por cima do app: visualizador, player, ferramentas e avisos.
struct MediaChrome<Content: View>: View {
    @Environment(\.palette) private var p
    @ObservedObject var library: MediaLibrary
    @ObservedObject var music: MusicQueue
    @ObservedObject private var app = AppState.shared
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .modifier(ImportHost())
            .overlay(alignment: .bottom) { undoBar }
            .fullScreenCover(isPresented: Binding(get: { app.viewing != nil }, set: { if !$0 { app.viewing = nil } })) {
                // Ferramentas abertas do visualizador são apresentadas por cima dele.
                MediaViewer(library: library).modifier(ToolHost(library: library, music: music, enabled: true)).modifier(ErrorAlert(library: library)).themed().busyOverlay()
            }
            .modifier(ToolHost(library: library, music: music, enabled: app.viewing == nil))
            .background { Color.clear.fullScreenCover(isPresented: $app.showPlayer) { NowPlayingView(music: music, library: library).roomy().themed().busyOverlay() } }
            .modifier(ErrorAlert(library: library, enabled: app.viewing == nil))
            .busyOverlay()
    }
    @ViewBuilder private var undoBar: some View {
        if !app.undoRemoval.isEmpty {
            HStack { Text(L("{0} itens retirados", app.undoRemoval.count)); Button("Desfazer") { app.undoRemove() }.bold() }
                .font(.subheadline).padding(.horizontal, 18).padding(.vertical, 11).background(p.surface, in: Capsule()).shadow(radius: 6).padding(.bottom, 76)
        }
    }
}

/// Área de mídia aberta pela barra lateral.
struct MediaPage: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var music: MusicQueue
    @ObservedObject private var app = AppState.shared
    var body: some View {
        switch app.tab {
        case .library: LibraryDetail(library: library, sections: true)
        case .music: MusicLibraryView(library: library, music: music)
        case .film: FilmView(library: library, importMedia: { app.go(.all) })
        case .tools: ToolsPage()
        }
    }
}
/// No iPhone, as quatro áreas ficam em um seletor no topo.
struct MediaHub: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var music: MusicQueue
    @ObservedObject private var app = AppState.shared
    var body: some View {
        VStack(spacing: 0) {
            Picker("Mídia", selection: $app.tab) { Text("Galeria").tag(AppState.Tab.library); Text("Músicas").tag(AppState.Tab.music); Text("Filmes").tag(AppState.Tab.film); Text("Ferramentas").tag(AppState.Tab.tools) }.pickerStyle(.segmented).padding(10)
            MediaPage(library: library, music: music).id(app.tab)
        }
    }
}

struct ErrorAlert: ViewModifier {
    @ObservedObject var library: MediaLibrary
    var enabled = true
    func body(content: Content) -> some View {
        content.alert("GCP Explorer", isPresented: Binding(get: { enabled && library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK", role: .cancel) { library.error = nil }
        } message: { Text(library.error ?? "") }
    }
}

/// Apresenta a ferramenta pedida em AppState.tool.
struct ToolHost: ViewModifier {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var music: MusicQueue
    let enabled: Bool
    @ObservedObject private var app = AppState.shared
    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: shown(true)) { page }
            .sheet(isPresented: shown(false)) { page }
    }
    private func shown(_ full: Bool) -> Binding<Bool> {
        Binding(get: { enabled && app.tool.map { $0.fullScreen == full } ?? false }, set: { if !$0, app.tool?.fullScreen == full { app.tool = nil } })
    }
    /// AnyView: sem isso o tipo do app inteiro vira um só e o compilador otimizado não termina.
    @ViewBuilder private var page: some View {
        if let t = app.tool { AnyView(tool(t)).roomy().modifier(ErrorAlert(library: library)).themed().busyOverlay() }
    }
    @ViewBuilder private func tool(_ t: Tool) -> some View {
        switch t {
        case .converter(let i): closable { ConverterView(items: i, library: library) }
        case .audioStudio(let i): closable { AudioStudioView(item: i, library: library) }
        case .audioFile(let u): closable { AudioStudioView(item: nil, url: u, library: library, tab: .edit) }
        case .collage(let i): closable { CollageView(items: i, library: library) }
        case .qr: closable { QRCodeView(library: library) }
        case .print(let i): closable { PrintView(items: i, library: library) }
        case .contactSheet(let i): closable { ContactSheetView(items: i, library: library) }
        case .organizer: OrganizerHost(library: library)
        case .assistant: AssistantView(library: library)
        case .settings: SettingsView(library: library)
        case .slideshow(let i, let n): SlideshowView(items: i, start: n, library: library)
        case .catalogs(let i): CatalogsSheet(items: i, library: library)
        case .info(let i): InfoSheet(item: i, library: library)
        case .separate(let i): closable { VocalSeparationView(item: i, library: library) }
        case .tuner: closable { TunerView() }
        case .share(let u): ShareSheet(items: u)
        case .permissions: NavigationStack { PermissionsView(firstRun: true) }
        case .edit(let i): PhotoEditorView(item: i, library: library)
        }
    }
    #if GCP_DEV
    func devPage(_ t: Tool) -> AnyView { AnyView(AnyView(tool(t)).roomy()) }
    #endif
    private func closable<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        NavigationStack { v().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { app.tool = nil } } } }
    }
}

/// Conteúdo da seção escolhida, com título‑menu no iPhone.
struct LibraryDetail: View {
    @ObservedObject var library: MediaLibrary
    /// Mostra o botão de seções também no iPad, onde a barra lateral é a do app.
    var sections = false
    @ObservedObject private var app = AppState.shared
    @Environment(\.horizontalSizeClass) private var width
    @State private var drawer = false
    private func open(_ item: MediaItem) {
        if item.kind == .audio {
            let q = MusicQueue.shared, e = q.entry(item)
            do { try q.start([e], from: e) } catch { library.error = error.localizedDescription }
        } else { app.viewing = item }
    }
    var body: some View {
        Group {
            switch app.section {
            case .map: PhotoMap(library: library)
            case .people: PeopleView(library: library)
            case .storage: StorageView(library: library)
            case .trash: TrashView(library: library)
            case .downloads: DownloadsView(library: library, openItem: open)
            default: GalleryView(library: library)
            }
        }
        .navigationTitle(app.title(app.section, library: library)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if sections || width != .regular { ToolbarItem(placement: .topBarLeading) { Button("Seções", systemImage: "line.3.horizontal") { drawer = true } } }
            ToolbarItem(placement: .primaryAction) { Button("Assistente", systemImage: "sparkles") { app.tool = .assistant } }
            ToolbarItem(placement: .primaryAction) { Menu { ImportButtons() } label: { Label("Importar", systemImage: "plus") } }
        }
        .sheet(isPresented: $drawer) { NavigationStack { Sidebar(library: library, picked: { drawer = false }).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fechar") { drawer = false } } } }.themed() }
    }
}

struct Sidebar: View {
    @ObservedObject var library: MediaLibrary
    var picked: () -> Void = {}
    @ObservedObject private var app = AppState.shared
    @Environment(\.palette) private var p
    @State private var newCatalog = false
    @State private var editCatalog: MediaAlbum?
    @State private var unlinking: LinkedFolder?

    var body: some View {
        let counts = Dictionary(grouping: library.items, by: TypeFilter.of).mapValues(\.count)
        List {
            Section("Biblioteca") {
                row(.all, "photo.stack", library.items.count); row(.recent, "clock"); row(.days, "calendar"); row(.map, "map")
                row(.people, "person.2", library.catalog.persons.count)
                button(L("Músicas"), "music.note", app.tab == .music, counts[.audio]) { app.tab = .music }
                button(L("Editor de Filmes"), "film", app.tab == .film) { app.tab = .film }
                button(L("Ferramentas"), "wrench.and.screwdriver", app.tab == .tools) { app.tab = .tools }
                row(.downloads, "arrow.down.circle"); row(.storage, "chart.pie"); row(.trash, "trash", library.catalog.trash.count)
            }
            Section("Tipos de mídia") { ForEach(TypeFilter.allCases) { t in if t == .photo || t == .video || t == .audio || counts[t] != nil { row(.type(t), t.icon, counts[t] ?? 0) } } }
            Section {
                ForEach(library.catalog.albums) { a in
                    row(.album(a.id), a.icon ?? "bookmark.fill", library.items.lazy.filter { library.catalog.details[$0.id]?.albumIDs.contains(a.id) == true }.count, Color(css: a.color ?? "#8b9cff"))
                        .contextMenu { Button("Editar", systemImage: "pencil") { editCatalog = a } }
                }
                Button("Novo catálogo", systemImage: "plus") { newCatalog = true }.foregroundStyle(p.dim)
            } header: { HStack { Text("Catálogos"); Spacer(); Button("Gerenciar") { picked(); app.tool = .catalogs([]) }.font(.caption) } }
            Section {
                ForEach(library.catalog.folders) { f in
                    row(.folder(f.id), library.available(f) ? "folder" : "externaldrive.badge.xmark", library.items.lazy.filter { $0.folder == f.id }.count)
                        .contextMenu { Button("Desvincular pasta", systemImage: "xmark", role: .destructive) { unlinking = f } }
                }
                Button("Vincular pasta ou pendrive", systemImage: "plus") { picked(); later { ImportCenter.shared.picker = .linkFolder } }.foregroundStyle(p.dim)
                Button("Organizador de Pastas", systemImage: "folder.badge.gearshape") { picked(); later { app.tool = .organizer } }
            } header: { HStack { Text("Pastas"); Spacer(); Button("Atualizar", systemImage: "arrow.clockwise") { Task { await library.refreshFolders() } }.labelStyle(.iconOnly) } }
            Section { button(L("Configurações"), "gearshape", false) { later { app.tool = .settings } } }
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden).background(p.panel)
        .navigationTitle("Mídia").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $newCatalog) { CatalogEditor(album: nil, library: library).themed() }
        .sheet(item: $editCatalog) { CatalogEditor(album: $0, library: library).themed() }
        .confirmationDialog("Desvincular a pasta? Os arquivos continuam nela.", isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }), titleVisibility: .visible, presenting: unlinking) { f in
            Button("Desvincular", role: .destructive) { if app.section == .folder(f.id) { app.section = .all }; library.unlink(f) }
        }
    }
    /// Espera a gaveta do iPhone fechar antes de apresentar outra folha.
    private func later(_ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: f) }
    private func row(_ s: LibrarySection, _ icon: String, _ count: Int? = nil, _ color: Color? = nil) -> some View {
        button(app.title(s, library: library), icon, app.tab == .library && app.section == s, count, color) { app.go(s) }
    }
    private func button(_ title: String, _ icon: String, _ on: Bool, _ count: Int? = nil, _ color: Color? = nil, _ act: @escaping () -> Void) -> some View {
        Button { picked(); act() } label: {
            HStack { Image(systemName: icon).foregroundStyle(color ?? (on ? p.accent : p.dim)).frame(width: 26); Text(title).lineLimit(1); Spacer(); if let count, count > 0 { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(p.dim) } }.contentShape(Rectangle())
        }.buttonStyle(.plain).listRowBackground(on ? p.selection : Color.clear).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ToolsPage: View {
    @ObservedObject private var app = AppState.shared
    @Environment(\.palette) private var p
    private struct Entry: Identifiable { let id: String, icon: String, hint: String, run: @MainActor () -> Void }
    private var entries: [Entry] {
        let photos: () -> [MediaItem] = { app.selectedItems.filter { $0.kind == .photo } }
        var out: [Entry] = []
        out.append(Entry(id: "Baixar e Separar", icon: "arrow.down.circle", hint: "Baixe mídias de links e separe voz e instrumental") { app.go(.downloads) })
        out.append(Entry(id: "Conversor", icon: "arrow.triangle.2.circlepath", hint: "Fotos, vídeos e áudios para outros formatos") { app.tool = .converter(app.selectedItems) })
        out.append(Entry(id: "Estúdio de Áudio", icon: "waveform", hint: "Grave, edite, aplique efeitos e transcreva") { app.tool = .audioStudio(nil) })
        out.append(Entry(id: "Editor de Filmes", icon: "film", hint: "Vídeos, fotos, títulos e trilha") { app.tab = .film })
        out.append(Entry(id: "Separar voz", icon: "person.wave.2", hint: "Karaokê, acapella e instrumental") { app.tool = .separate(app.selectedItems.first { $0.kind == .audio }) })
        out.append(Entry(id: "Afinador", icon: "tuningfork", hint: "Violão, guitarra, baixo, ukulele e mais") { app.tool = .tuner })
        out.append(Entry(id: "Colagem e HQ", icon: "rectangle.3.offgrid", hint: "Páginas, molduras e balões") { app.tool = .collage(photos()) })
        out.append(Entry(id: "QR Code", icon: "qrcode", hint: "Links, Wi-Fi, contato e PIX") { app.tool = .qr })
        out.append(Entry(id: "Imprimir", icon: "printer", hint: "Papéis, tamanhos e PDF") { app.tool = .print(photos()) })
        out.append(Entry(id: "Organizador de Pastas", icon: "folder.badge.gearshape", hint: "Por artista, data ou tipo; envie para pendrive") { app.tool = .organizer })
        out.append(Entry(id: "Armazenamento", icon: "chart.pie", hint: "Espaço, maiores arquivos e duplicadas") { app.go(.storage) })
        out.append(Entry(id: "Assistente", icon: "sparkles", hint: "Peça em linguagem natural") { app.tool = .assistant })
        return out
    }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 12)], spacing: 12) {
                ForEach(entries) { e in
                    Button(action: e.run) {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: e.icon).font(.title).foregroundStyle(p.accent)
                            Text(L(e.id)).font(.headline)
                            Text(L(e.hint)).font(.caption).foregroundStyle(p.dim).multilineTextAlignment(.leading).lineLimit(3)
                            Spacer(minLength: 0)
                        }.padding(14).frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading).background(p.surface, in: RoundedRectangle(cornerRadius: 14))
                    }.buttonStyle(.plain)
                }
            }.padding()
        }.background(p.background).navigationTitle("Ferramentas")
            .toolbar { ToolbarItem(placement: .primaryAction) { Button("Configurações", systemImage: "gearshape") { app.tool = .settings } } }
    }
}

private struct OrganizerHost: View {
    let library: MediaLibrary
    var body: some View { NavigationStack { OrganizerView(library: library) } }
}
