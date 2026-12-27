import PhotosUI
import SwiftUI

struct ExplorerRoot: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject var music: MusicQueue
    @ObservedObject private var ex = Explorer.shared
    @ObservedObject private var app = AppState.shared
    @ObservedObject private var importer = Importer.shared
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.palette) private var p
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// Subtelas abertas na coluna de conteúdo.
    @State private var path: [AppPage] = []
    @State private var narrow = false
    @State private var picks: [PhotosPickerItem] = []
    @AppStorage("ex.welcome") private var welcomed = false

    var body: some View {
        MediaChrome(library: library, music: music) {
            Group { if width == .regular { split } else { tabs } }
                .fullScreenCover(item: $ex.screen) { s in ScreenView(screen: s).themed().busyOverlay() }
                .sheet(item: $ex.sheet) { s in SheetView(sheet: s).themed().busyOverlay() }
                .fileImporter(isPresented: $importer.files, allowedContentTypes: importer.types ?? [.item, .folder], allowsMultipleSelection: importer.many) { r in switch r { case .success(let u): importer.picked(u, to: ex.output); case .failure(let e): library.error = e.localizedDescription } }
                .background { Color.clear.photosPicker(isPresented: $importer.photos, selection: $picks, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) }
                .fullScreenCover(isPresented: Binding(get: { !welcomed }, set: { if !$0 { welcomed = true } })) { WelcomeView { welcomed = true }.themed() }
                #if DEBUG
                .task { await DemoFiles.open() }
                #endif
                .onChange(of: picks) { if !picks.isEmpty { take(picks); picks = [] } }
        }
        .environment(\.palette, p)
    }
    private func take(_ l: [PhotosPickerItem]) {
        let to = ex.output
        Transfers.shared.add(L("Importar do app Fotos"), icon: "photo.on.rectangle") { job in
            for (n, i) in l.enumerated() {
                try Task.checkCancellation()
                guard let f = try await i.loadTransferable(type: ImportedPhoto.self) else { throw MediaFailure.noImage }
                defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
                try await Transfers.store([f.url], to: to); job.progress = Double(n + 1) / Double(l.count)
            }
        }
    }
    private var split: some View {
        NavigationSplitView(columnVisibility: $columns) { ExplorerSidebar(library: library) { if narrow { withAnimation { columns = .detailOnly } } }.navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 330) }
        detail: {
            NavigationStack(path: $path) { page(ex.section).barTheme().navigationDestination(for: AppPage.self) { $0.barTheme() } }.id(stackID).onChange(of: stackID) { path = [] }.roomy().safeAreaInset(edge: .bottom, spacing: 0) { mini }
                .modifier(AssistantDock(files: [], shows: [.home, .files, .tools, .pdf, .space].contains(ex.section) || isTag, open: $ex.assistant, lift: music.current == nil ? 18 : 84))
        }
            .onGeometryChange(for: Bool.self) { $0.size.width < 1000 || $0.size.width < $0.size.height } action: { narrow = $0; columns = $0 ? .detailOnly : .all }
    }
    /// Troca de área recomeça a navegação interna; trocar de pasta, não.
    private var stackID: String { ex.section == .media ? "m\(app.tab)" : "s\(ex.section)" }
    @ViewBuilder private var mini: some View { if music.current != nil, !(ex.section == .media && app.tab == .music) { MiniPlayerBar(music: music) { app.showPlayer = true } } }

    private var tabs: some View {
        TabView(selection: Binding(get: { compactTab }, set: { ex.section = $0 })) {
            NavigationStack { HomeView(library: library).barTheme() }.safeAreaInset(edge: .bottom, spacing: 0) { mini }.tabItem { Label("Início", systemImage: "house") }.tag(Explorer.Section.home)
            NavigationStack { page([.files, .trash, .browser, .wifi, .transfers, .accounts, .tools, .space].contains(ex.section) || isTag ? ex.section : .files).navigationDestination(for: AppPage.self) { $0 } }.safeAreaInset(edge: .bottom, spacing: 0) { mini }.tabItem { Label("Arquivos", systemImage: "folder") }.tag(Explorer.Section.files)
            NavigationStack { PDFToolsPage() }.tabItem { Label("PDF", systemImage: "doc.richtext") }.tag(Explorer.Section.pdf)
            NavigationStack { MediaHub(library: library, music: music) }.tabItem { Label("Mídia", systemImage: "play.square.stack") }.tag(Explorer.Section.media)
            NavigationStack { ExplorerSettings(library: library).navigationDestination(for: AppPage.self) { $0 } }.tabItem { Label("Configurações", systemImage: "gearshape") }.tag(Explorer.Section.settings)
        }
    }
    private var isTag: Bool { if case .tagged = ex.section { return true }; return false }
    private var compactTab: Explorer.Section { switch ex.section { case .home, .pdf, .media, .settings: ex.section; default: .files } }

    @ViewBuilder private func page(_ s: Explorer.Section) -> some View {
        switch s {
        case .home: HomeView(library: library)
        case .files: FilesPage()
        case .tagged(let t): TaggedView(tag: t)
        case .trash: FileTrashView()
        case .pdf: PDFToolsPage()
        case .browser: WebBrowserView()
        case .wifi: WiFiShareView()
        case .media: MediaPage(library: library, music: music)
        case .transfers: TransfersView()
        case .accounts: ConnectView()
        case .settings: ExplorerSettings(library: library)
        case .tools: AllToolsPage()
        case .space: SpacePage()
        }
    }
}

struct FilesPage: View {
    @ObservedObject private var ex = Explorer.shared
    @ObservedObject private var transfers = Transfers.shared
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 0) {
            PaneView(pane: ex.dual && width == .regular ? ex.left : ex.active)
            if ex.dual, width == .regular { Divider(); PaneView(pane: ex.right) }
        }
        .background(p.background).navigationTitle("Arquivos").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if width == .regular { ToolbarItem(placement: .primaryAction) { Button("Dois painéis", systemImage: ex.dual ? "rectangle.split.2x1.fill" : "rectangle.split.2x1") { withAnimation(.snappy) { ex.dual.toggle() } } } }
            ToolbarItem(placement: .primaryAction) { Button("Transferências", systemImage: transfers.running > 0 ? "arrow.left.arrow.right.circle.fill" : "arrow.left.arrow.right") { ex.section = .transfers } }
            if width != .regular { ToolbarItem(placement: .topBarLeading) { Menu("Locais", systemImage: "sidebar.left") { PlacesMenu() } } }
        }
    }
}
private struct PlacesMenu: View {
    @ObservedObject private var places = Places.shared
    var body: some View {
        ForEach(places.sources.values.map(\.root).sorted { $0.source == Places.appID ? true : $1.source == Places.appID ? false : $0.name < $1.name }) { f in Button(places.title(f.source), systemImage: places.icon(f.source)) { Explorer.shared.show(f) } }
        Divider()
        Button("Conectar", systemImage: "plus") { Explorer.shared.section = .accounts }
        Button("Navegador", systemImage: "globe") { Explorer.shared.section = .browser }
        Button("Transferência por Wi‑Fi", systemImage: "wifi") { Explorer.shared.section = .wifi }
        Button("Lixeira", systemImage: "trash") { Explorer.shared.section = .trash }
    }
}

struct ScreenView: View {
    let screen: Explorer.Screen
    @State private var assistant = false
    @Environment(\.horizontalSizeClass) private var width
    /// O Assistente fica à mão com qualquer arquivo aberto, já sabendo qual é ele.
    var body: some View {
        let e: FileEntry? = switch screen { case .pdf(let e, _), .text(let e, _), .player(let e, _), .look(let e, _, _): e; case .scan: nil }
        page.modifier(AssistantDock(files: e.map { [$0] } ?? [], shows: e != nil, open: $assistant, lift: width == .regular ? 18 : 86)).onDisappear { Explorer.shared.unsaved = false }
    }
    @ViewBuilder private var page: some View {
        switch screen {
        case .pdf(let e, let u): PDFEditorView(entry: e, file: u)
        case .text(let e, let u): TextEditorView(entry: e, file: u)
        case .player(let e, let u): PlayerView(entry: e, file: u)
        case .look(let e, let u, let s): LookView(entry: e, file: u, siblings: s).ignoresSafeArea()
        case .scan(let f): ScanView(folder: f)
        }
    }
}
struct SheetView: View {
    let sheet: Explorer.Sheet
    var body: some View {
        switch sheet {
        case .share(let u): ShareSheet(items: u)
        case .info(let e): FileInfoSheet(entry: e)
        case .tags: NavigationStack { TagEditor { Explorer.shared.sheet = nil } }
        case .folderLook(let l): FolderLookSheet(folders: l)
        case .pdfTool(let t, let u): PDFToolSheet(tool: t, files: u)
        case .connect: NavigationStack { ConnectView { Explorer.shared.sheet = nil }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { Explorer.shared.sheet = nil } } } }
        case .pickFolder(let t, let f): FolderPickerSheet(title: t, done: f)
        case .rename(let l): RenameSheet(items: l)
        case .compress(let l): CompressSheet(items: l)
        case .archive(let e, let u): ArchiveSheet(entry: e, file: u)
        case .arrived(let l): ArrivedSheet(files: l)
        case .certificate(let l): CertificateSignSheet(files: l)
        case .signatures(let u): SignatureReportView(file: u)
        case .assistant(let l, let t): DocAssistantView(files: l, first: t)
        }
    }
}

struct ExplorerSidebar: View {
    @ObservedObject var library: MediaLibrary
    var picked: () -> Void = {}
    @ObservedObject private var ex = Explorer.shared
    @ObservedObject private var app = AppState.shared
    @ObservedObject private var places = Places.shared
    @ObservedObject private var accounts = CloudAccounts.shared
    @ObservedObject private var transfers = Transfers.shared
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.palette) private var p
    @State private var linking = false
    @State private var unlinking: Places.Linked?
    var body: some View {
        List {
            Section { go("Início", "house.fill", .home); place(places.app.root, UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone") }
            Section("Locais") {
                ForEach(places.linked) { f in place(FolderRef(source: f.id, path: "", name: f.name), places.reachable(f) ? "externaldrive.fill" : "externaldrive.badge.xmark").contextMenu { RootMenu(root: FolderRef(source: f.id, path: "", name: f.name)); Divider(); Button("Desvincular pasta", systemImage: "xmark", role: .destructive) { unlinking = f } } }
                ForEach(accounts.list) { a in place(FolderRef(source: a.id, path: "", name: a.title), a.kind.icon, Color(hex: a.kind.tint)).contextMenu { RootMenu(root: FolderRef(source: a.id, path: "", name: a.title)) } }
                row("Conectar nuvem", "plus.circle.fill", ex.section == .accounts, nil, p.accent) { ex.section = .accounts }
                row("Vincular pasta", "externaldrive.badge.plus", false) { linking = true }
            }
            if !places.favorites.isEmpty { Section("Favoritos") { ForEach(places.favorites) { m in Button { picked(); MarkList.open(m) } label: { label(m.name, m.folder ? "folder.fill" : FileKind.of((m.name as NSString).pathExtension.lowercased()).icon, false, nil, Color(hex: 0xf2c230)) }.buttonStyle(.plain).contextMenu { MarkMenu(mark: m) } } } }
            Section("Produtividade") {
                go("Ferramentas", "square.grid.3x3.fill", .tools); row("Assistente", "sparkles", false, nil, p.accent) { if width == .regular { withAnimation(.snappy) { ex.assistant.toggle() } } else { ex.sheet = .assistant([], nil) } }; go("Ferramentas de PDF", "doc.richtext.fill", .pdf); go("Navegador", "globe", .browser); go("Enviar por Wi‑Fi", "wifi", .wifi)
                go("Transferências", "arrow.left.arrow.right", .transfers, transfers.running)
            }
            Section("Mídia") {
                media("Galeria", "photo.stack.fill", .library); media("Músicas", "music.note", .music); media("Editor de Filmes", "film.fill", .film); media("Ferramentas", "wand.and.stars", .tools)
            }
            Section("Etiquetas") {
                ForEach(places.tagList.filter { places.count($0.id) > 0 }) { t in row(t.title, "circle.fill", ex.section == .tagged(t.id), places.count(t.id), t.color) { ex.section = .tagged(t.id) }.contextMenu { Button("Editar etiquetas…", systemImage: "slider.horizontal.3") { ex.sheet = .tags } } }
                row("Editar etiquetas", "tag", false) { ex.sheet = .tags }
            }
            Section { go("Armazenamento", "chart.pie.fill", .space); go("Lixeira", "trash", .trash); go("Configurações", "gearshape.fill", .settings) }
        }
        .listStyle(.sidebar).environment(\.defaultMinListRowHeight, 46).scrollContentBackground(.hidden).background(p.panel).navigationTitle("GCP Explorer").navigationBarTitleDisplayMode(.inline).barTheme()
        .fileImporter(isPresented: $linking, allowedContentTypes: [.folder]) { r in do { let f = try places.link(r.get()); picked(); ex.show(f) } catch { library.error = error.localizedDescription } }
        .confirmationDialog("Desvincular a pasta? Os arquivos continuam nela.", isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }), titleVisibility: .visible, presenting: unlinking) { f in Button("Desvincular", role: .destructive) { places.unlink(f) } }
    }
    private func place(_ f: FolderRef, _ i: String, _ c: Color? = nil) -> some View {
        Button { picked(); ex.show(f) } label: { label(f.name, i, ex.section == .files && ex.active.folder.source == f.source, nil, c) }.buttonStyle(.plain).listRowBackground(RoundedRectangle(cornerRadius: 12).fill(ex.section == .files && ex.active.folder.source == f.source ? p.selection : .clear).padding(.vertical, 2))
            .onDrop(of: [.item, .folder], isTargeted: nil) { l in
                if l.contains(where: { $0.hasItemConformingToTypeIdentifier(PaneView.mark) }), !ex.dragging.isEmpty { let d = ex.dragging; ex.dragging = []; Transfers.shared.transfer(d, to: f, move: d.allSatisfy { $0.source == f.source }); return true }
                return Importer.shared.take(l, to: f)
            }
    }
    private func go(_ t: String, _ i: String, _ s: Explorer.Section, _ n: Int? = nil) -> some View { row(t, i, ex.section == s, n) { ex.section = s } }
    private func media(_ t: String, _ i: String, _ tab: AppState.Tab) -> some View { row(t, i, ex.section == .media && app.tab == tab) { app.tab = tab; ex.section = .media } }
    private func row(_ t: String, _ i: String, _ on: Bool, _ n: Int? = nil, _ c: Color? = nil, _ f: @escaping () -> Void) -> some View {
        Button { picked(); f() } label: { label(L(t), i, on, n, c) }.buttonStyle(.plain).listRowBackground(RoundedRectangle(cornerRadius: 12).fill(on ? p.selection : .clear).padding(.vertical, 2)).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func label(_ t: String, _ i: String, _ on: Bool, _ n: Int?, _ c: Color?) -> some View {
        HStack(spacing: 10) { Image(systemName: i).foregroundStyle(c ?? (on ? p.accent : p.dim)).frame(width: 26); Text(t).lineLimit(1).fontWeight(on ? .semibold : .regular); Spacer(minLength: 0); if let n, n > 0 { Text("\(n)").font(.caption.monospacedDigit()).foregroundStyle(p.dim) } }.contentShape(Rectangle())
    }
}

struct HomeView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var ex = Explorer.shared
    @ObservedObject private var places = Places.shared
    @ObservedObject private var accounts = CloudAccounts.shared
    @ObservedObject private var pins = PinnedTools.shared
    @ObservedObject private var hidden = HiddenTools.shared
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var width
    @State private var free: Int64 = 0
    @State private var total: Int64 = 1
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                hero
                VStack(alignment: .leading, spacing: 12) {
                    HStack { title("Ferramentas rápidas"); Spacer(); Button("Ver todas") { ex.section = .tools }.font(.subheadline.weight(.medium)) }
                    ToolGrid(tools: pins.tools)
                }
                VStack(alignment: .leading, spacing: 12) {
                    title("Locais")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                        ForEach(roots) { f in
                            Button { ex.show(f) } label: {
                                HStack(spacing: 12) { Image(systemName: places.icon(f.source)).font(.title2).foregroundStyle(tint(f.source)).frame(width: 36); VStack(alignment: .leading, spacing: 2) { Text(places.title(f.source)).font(.subheadline.weight(.semibold)).lineLimit(1); Text(kind(f.source)).font(.caption).foregroundStyle(p.dim) }; Spacer(minLength: 0) }
                                    .padding(16).background(p.surface, in: RoundedRectangle(cornerRadius: 18))
                            }.buttonStyle(PressStyle()).contextMenu { RootMenu(root: f) }
                        }
                        Button { ex.section = .accounts } label: { HStack(spacing: 12) { Image(systemName: "plus").font(.title3.bold()).foregroundStyle(p.accent).frame(width: 36); Text("Conectar nuvem ou servidor").font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading); Spacer(minLength: 0) }.padding(16).frame(minHeight: 66).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(p.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))) }.buttonStyle(PressStyle())
                    }
                }
                if !places.recents.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack { title("Recentes"); Spacer(); Button("Limpar") { places.clearRecents() }.font(.subheadline) }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(places.recents.prefix(20)) { m in
                                    Button { MarkList.open(m) } label: { VStack(spacing: 8) { FileIcon(entry: places.entry(m) ?? FileEntry(source: m.source, path: m.path, name: m.name, isFolder: false), size: 104); Text(m.name).font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.center).frame(height: 32, alignment: .top) }.frame(width: 124).padding(10).background(p.surface, in: RoundedRectangle(cornerRadius: 18)) }.buttonStyle(PressStyle()).contextMenu { MarkMenu(mark: m, recent: true) }
                                }
                            }
                        }
                    }
                }
            }.padding(width == .regular ? 28 : 18)
        }.background(p.background).navigationTitle("Início").navigationBarTitleDisplayMode(.inline)
            .task { let v = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]); free = v?.volumeAvailableCapacityForImportantUsage ?? 0; total = Int64(v?.volumeTotalCapacity ?? 1) }
    }
    private var hero: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L(hello)).font(width == .regular ? .largeTitle.bold() : .title.bold())
                Text("Seus arquivos, nuvens, PDFs e mídias em um só lugar.").opacity(0.88)
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 9); Circle().trim(from: 0, to: CGFloat(total - free) / CGFloat(max(1, total))).stroke(.white, style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(-90))
                VStack(spacing: 0) { Text(free.formatted(.byteCount(style: .file))).font(.footnote.bold()).minimumScaleFactor(0.6).lineLimit(1); Text("livres").font(.caption2).opacity(0.85) }.padding(12)
            }.frame(width: 96, height: 96).accessibilityElement(children: .combine)
        }
        .foregroundStyle(.white).padding(width == .regular ? 28 : 20)
        .background { RoundedRectangle(cornerRadius: 26).fill(LinearGradient(colors: [Color(hex: 0x2b3a8f), Color(hex: 0x5b3fb0), Color(hex: 0x9a4bb8)], startPoint: .topLeading, endPoint: .bottomTrailing)) }
    }
    private var hello: String { switch Calendar.current.component(.hour, from: Date()) { case 5..<12: "Bom dia"; case 12..<18: "Boa tarde"; default: "Boa noite" } }
    private var roots: [FolderRef] { [places.app.root] + places.linked.map { FolderRef(source: $0.id, path: "", name: $0.name) } + accounts.list.map { FolderRef(source: $0.id, path: "", name: $0.title) } }
    private func tint(_ s: String) -> Color { accounts.list.first { $0.id == s }.map { Color(hex: $0.kind.tint) } ?? p.accent }
    private func kind(_ s: String) -> String { s == Places.appID ? L("Espaço do app") : accounts.list.first { $0.id == s }?.kind.name ?? L("Pasta vinculada") }
    private func title(_ t: String) -> some View { Text(L(t)).font(.title3.bold()) }
}

/// Ações de um local: aparelho, pasta vinculada ou nuvem.
struct RootMenu: View {
    let root: FolderRef
    @Environment(\.horizontalSizeClass) private var width
    var body: some View {
        let ex = Explorer.shared
        Button("Abrir", systemImage: "arrow.up.forward.app") { ex.show(root) }
        if width == .regular { Button("Abrir no outro painel", systemImage: "rectangle.split.2x1") { ex.dual = true; let o = ex.active === ex.left ? ex.right : ex.left; o.reset(root); ex.active = o; ex.section = .files } }
        Button("Ver espaço ocupado", systemImage: "chart.pie") { SpaceModel.shared.scope = root.source; ex.section = .space }
    }
}

struct ExplorerSettings: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var lock = AppLock.shared
    @AppStorage("theme") private var theme = "prisma"
    @AppStorage("appearance") private var appearance = "auto"
    @AppStorage("lang") private var lang = "auto"
    @State private var cache: Int64 = 0
    @Environment(\.palette) private var p
    var body: some View {
        Form {
            Section("Aparência") {
                Picker("Modo", selection: $appearance) { Text("Automático").tag("auto"); Text("Claro").tag("light"); Text("Escuro").tag("dark") }.pickerStyle(.segmented)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) { ForEach(AppTheme.all) { t in Button { theme = t.id } label: { VStack(spacing: 6) { ZStack { Circle().fill(t.dark.background); Circle().fill(t.dark.accent).padding(12) }.frame(width: 48, height: 48).overlay(Circle().stroke(theme == t.id ? p.accent : p.text.opacity(0.15), lineWidth: theme == t.id ? 3 : 1)); Text(L(t.name)).font(.caption2) } }.buttonStyle(.plain).accessibilityAddTraits(theme == t.id ? .isSelected : []) } }.padding(.vertical, 6)
                }
                Picker("Idioma", selection: Binding(get: { lang }, set: { AppLanguage.chosen = $0; lang = $0 })) { ForEach(AppLanguage.options, id: \.id) { Text(L($0.name)).tag($0.id) } }
            }
            Section { Toggle("Bloquear com Face ID, Touch ID ou código", isOn: Binding(get: { lock.enabled }, set: { lock.turn($0) })) } header: { Text("Privacidade") } footer: { Text("O app não tem anúncios, rastreamento nem conta própria.") }
            Section("Conexões") { NavigationLink(value: AppPage.accounts)  { Label("Contas e pastas", systemImage: "cloud") } }
            Section { NavigationLink(value: AppPage.ai)  { Label("Chaves e modelos de IA", systemImage: "sparkles") } } header: { Text("Assistente") } footer: { Text("Opcional, com a sua própria chave. Há opções gratuitas.") }
            Section("Personalizar") {
                NavigationLink(value: AppPage.tools) { Label("Ferramentas visíveis", systemImage: "square.grid.2x2") }
                NavigationLink(value: AppPage.tags) { Label("Etiquetas", systemImage: "tag") }
                NavigationLink(value: AppPage.openers) { Label("Abrir com", systemImage: "arrow.up.forward.app") }
            }
            Section("Mídia") { Button("Configurações de mídia", systemImage: "photo.stack") { AppState.shared.tool = .settings }; NavigationLink(value: AppPage.permissions)  { Label("Permissões e app padrão", systemImage: "hand.raised") } }
            Section("Armazenamento") { LabeledContent("Cópias temporárias da nuvem", value: cache.formatted(.byteCount(style: .file))); Button("Limpar cópias temporárias") { CloudCache.clear(); cache = 0 }.disabled(cache == 0) }
            Section("Sobre") {
                LabeledContent("Versão", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("Desenvolvido por", value: "Bruno Albertini")
                Link("Gestão Cultural Pro", destination: URL(string: "https://www.gestaoculturalpro.com.br")!)
                NavigationLink("Instalar e renovar no SideStore", value: AppPage.sideStore)
                NavigationLink("Licenças", value: AppPage.licenses)
                NavigationLink("Apoie o projeto", value: AppPage.support)
            }
        }.gcpForm().navigationTitle("Configurações").navigationBarTitleDisplayMode(.inline).task { cache = await Task.detached { CloudCache.size() }.value }
    }
}

/// Subtelas abertas por valor, para a barra lateral poder fechá-las ao trocar de área.
enum AppPage: Hashable, View {
    case accounts, ai, permissions, tools, tags, openers, sideStore, licenses, support, cloud(CloudKind)
    var body: some View {
        switch self {
        case .accounts: AccountsView()
        case .ai: AISetupView()
        case .permissions: PermissionsView()
        case .tools: ToolVisibilityPage()
        case .tags: TagEditor()
        case .openers: OpenersPage()
        case .sideStore: SideStoreGuide()
        case .licenses: AboutView()
        case .support: SupportView()
        case .cloud(let k): CloudSetupView(kind: k)
        }
    }
}

/// Primeira abertura: o que o app faz e os acessos, com um botão que faz os pedidos do sistema em sequência.
struct WelcomeView: View {
    let done: () -> Void
    @StateObject private var perms = Permissions()
    @State private var step = 0
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    private let points: [(String, UInt32, String, String)] = [
        ("folder.fill", 0x4c9ffe, "Arquivos e nuvens", "Pastas do iPad, iCloud, Google Drive, OneDrive, Dropbox, WebDAV e FTP."),
        ("doc.viewfinder", 0xff5a52, "Digitalização e PDF", "Escaneie, junte, compacte, anote e assine, inclusive com certificado A1."),
        ("waveform.path", 0xaf6cf5, "Áudio, fotos e vídeo", "Grave, edite, converta e organize em um só lugar."),
        ("sparkles", 0x7b5cf5, "Assistente opcional", "Resuma e traduza documentos com a sua própria chave.")]
    private let access: [(Permissions.Kind, String, UInt32, String, String)] = [
        (.camera, "camera.fill", 0xff5a52, "Câmera", "Digitalizar documentos e ler QR Code"), (.photos, "photo.fill", 0xf25c9a, "Fotos", "Importar fotos e salvar o que você exportar"),
        (.microphone, "mic.fill", 0xff9f0a, "Microfone", "Gravar áudio e usar o afinador"), (.speech, "text.bubble.fill", 0x2fb457, "Reconhecimento de fala", "Transcrever áudios e criar legendas"),
        (.network, "wifi", 0x3f8cff, "Rede local", "Conectar servidores seus e enviar por Wi‑Fi")]
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 28) {
                    Image(systemName: step == 0 ? "folder.fill.badge.gearshape" : "hand.raised.fill").font(.system(size: 44, weight: .semibold)).foregroundStyle(.white).frame(width: 96, height: 96).background(LinearGradient(colors: [Color(hex: 0x2b3f9e), Color(hex: 0x9a4fc4)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 26))
                    VStack(spacing: 8) { Text(step == 0 ? "Boas-vindas ao GCP Explorer" : "Libere os acessos").font(.largeTitle.bold()); Text(step == 0 ? "Tudo o que você faz com arquivos, em um só app." : "O iPad pergunta um de cada vez. Toque em Permitir em cada pedido.").foregroundStyle(p.dim) }.multilineTextAlignment(.center)
                    VStack(spacing: 10) {
                        if step == 0 { ForEach(points, id: \.0) { i in line(i.0, i.1, i.2, i.3) { EmptyView() } } }
                        else { ForEach(access, id: \.1) { i in line(i.1, i.2, i.3, i.4) { state(i.0) } } }
                    }
                    if step == 1 { Text("Arquivos e pastas são liberados quando você os escolhe. Tudo pode ser mudado depois em Ajustes.").font(.footnote).foregroundStyle(p.dim).multilineTextAlignment(.center) }
                }.frame(maxWidth: 560).padding(.horizontal, 24).padding(.vertical, 48).frame(maxWidth: .infinity)
            }
            VStack(spacing: 12) {
                if step == 0 { Button { withAnimation { step = 1 } } label: { Text("Continuar").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary) }
                else if perms.pending { Button { Task { await perms.askAll(); if !perms.blocked { done() } } } label: { Text(perms.asking ? "Aguardando…" : "Permitir tudo").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary).disabled(perms.asking); Button("Agora não", action: done).disabled(perms.asking) }
                else { Button(action: done) { Text("Começar").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary) }
            }.frame(maxWidth: 420).padding(20)
        }.background(p.background.ignoresSafeArea()).interactiveDismissDisabled()
    }
    @ViewBuilder private func state(_ k: Permissions.Kind) -> some View {
        switch perms.status[k] ?? .ask { case .allowed, .partial: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3).accessibilityLabel("Permitido"); case .denied: Button("Ajustes") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.font(.footnote); case .ask: Image(systemName: "circle").foregroundStyle(p.dim).font(.title3).accessibilityHidden(true) }
    }
    private func line<V: View>(_ i: String, _ c: UInt32, _ t: String, _ d: String, @ViewBuilder _ end: () -> V) -> some View {
        HStack(spacing: 14) { Image(systemName: i).font(.title3.weight(.semibold)).foregroundStyle(.white).frame(width: 46, height: 46).background(Color(hex: c).gradient, in: RoundedRectangle(cornerRadius: 13)); VStack(alignment: .leading, spacing: 2) { Text(L(t)).font(.headline); Text(L(d)).font(.subheadline).foregroundStyle(p.dim) }; Spacer(minLength: 4); end() }.padding(14).background(p.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}
