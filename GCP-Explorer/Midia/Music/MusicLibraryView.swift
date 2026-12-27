import SwiftUI
import UniformTypeIdentifiers

/// Central de músicas: faixas, álbuns, artistas, gêneros, anos, pastas, listas e diagnóstico.
struct MusicLibraryView: View {
    enum Section: String, CaseIterable { case tracks, albums, artists, genres, years, folders, playlists, diagnose
        var name: String {
            switch self {
            case .tracks: "Faixas"
            case .albums: "Álbuns"
            case .artists: "Artistas"
            case .genres: "Gêneros"
            case .years: "Anos"
            case .folders: "Pastas"
            case .playlists: "Listas (Playlists)"
            case .diagnose: "Diagnóstico"
            }
        }
    }
    enum Sort: String, CaseIterable { case title, artist, album, year, track, duration, added, plays, rating, quality, folder
        var name: String {
            switch self {
            case .title: "Título"
            case .artist: "Artista"
            case .album: "Álbum"
            case .year: "Ano do disco"
            case .track: "Nº da faixa"
            case .duration: "Duração"
            case .added: "Adicionada em"
            case .plays: "Mais tocadas"
            case .rating: "Avaliação"
            case .quality: "Qualidade"
            case .folder: "Pasta (ordem do disco)"
            }
        }
    }
    /// Recorte aberto (um álbum, um artista, uma lista…).
    enum Scope: Hashable { case album(String), artist(String), genre(String), year(Int), folder(String), playlist(UUID), smart(Smart) }
    enum Smart: String, CaseIterable, Hashable { case favorites, mostPlayed, recentPlayed, recentAdded, never, top, hires
        var name: String {
            switch self {
            case .favorites: "Favoritas"
            case .mostPlayed: "Mais tocadas"
            case .recentPlayed: "Tocadas recentemente"
            case .recentAdded: "Adicionadas recentemente"
            case .never: "Nunca tocadas"
            case .top: "Mais bem avaliadas"
            case .hires: "Alta resolução"
            }
        }
        var icon: String {
            switch self {
            case .favorites: "heart.fill"
            case .mostPlayed: "flame"
            case .recentPlayed: "clock.arrow.circlepath"
            case .recentAdded: "sparkles"
            case .never: "moon.zzz"
            case .top: "star.fill"
            case .hires: "waveform.badge.plus"
            }
        }
    }
    struct Group: Identifiable { let id: String, title: String, subtitle: String, cover: String?, count: Int, scope: Scope }

    @ObservedObject var library: MediaLibrary
    @ObservedObject var music: MusicQueue
    @ObservedObject private var store = MusicStore.shared
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("music.section") private var section = Section.tracks
    @AppStorage("music.sort") private var sort = Sort.title
    @AppStorage("music.sort.down") private var descending = false
    @AppStorage("music.covers") private var coversView = true
    @State private var path: [Scope] = []
    @State private var search = ""
    @State private var genre = ""
    @State private var format = ""
    @State private var decade = 0
    @State private var stars = 0
    @State private var label: ColorLabel?
    @State private var lossless = false
    @State private var hires = false
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var sheet: MusicSheet?
    @State private var importing = false
    @State private var linking = false
    @State private var importM3U = false
    @State private var reorder = false
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmDelete: MusicPlaylist?
    @State private var shown: [MusicTrack] = []
    @State private var groups: [Group] = []
    private enum Naming { case new([UUID]), rename(UUID) }

    init(library: MediaLibrary, music: MusicQueue) { self.library = library; self.music = music }

    var body: some View {
        VStack(spacing: 0) {
            if path.isEmpty { ChoiceChips(options: Section.allCases.map { ($0, $0.name) }, selection: $section).padding(.horizontal).padding(.vertical, 8) }
            else { crumb }
            if let i = store.indexing { ProgressView(value: Double(i.0), total: Double(max(1, i.1))) { Text(L("Lendo tags {0}/{1}…", i.0, i.1)).font(.caption) }.padding(.horizontal) }
            content
            if selecting { selectionBar }
        }
        .background(p.background)
        .navigationTitle(path.isEmpty ? Text("Música") : Text(scopeTitle))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: Text("Buscar título, artista, álbum, gênero ou ano…"))
        .toolbar { toolbar }
        .task(id: key) { recompute() }
        .onChange(of: section) { path = []; selecting = false; selected = [] }
        .sheet(item: $sheet) { $0.view.themed().busyOverlay() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio] + MediaKind.audioExt.compactMap { UTType(filenameExtension: $0) }, allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            Busy.shared.run("Importando…") {
                let out = await library.importFiles(urls) { Busy.shared.progress = $0 }
                if !out.failures.isEmpty { library.error = out.failures.joined(separator: "\n") }
            }
        }
        .background { Color.clear.fileImporter(isPresented: $linking, allowedContentTypes: [.folder]) { r in
            guard case .success(let u) = r else { return }
            do { try library.link(folder: u); Busy.shared.run("Lendo a pasta…") { await library.refreshFolders() } } catch { library.error = error.localizedDescription }
        } }
        .background { Color.clear.fileImporter(isPresented: $importM3U, allowedContentTypes: [.m3uPlaylist, .plainText] + ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }) { r in
            guard case .success(let u) = r else { return }
            do { Busy.shared.say(L("Playlist importada com {0} faixa(s)", try store.importM3U(u))) } catch { library.error = error.localizedDescription }
        } }
        .alert(renaming ? "Renomear playlist" : "Nova playlist", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Nome da playlist", text: $name)
            Button("Salvar") {
                switch naming {
                case .new(let ids): store.addPlaylist(name, ids)
                case .rename(let id):
                    let n = name.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty, let i = store.playlists.value.firstIndex(where: { $0.id == id }) { store.playlists.value[i].name = n }
                case nil: break
                }
                naming = nil
            }
            Button("Cancelar", role: .cancel) { naming = nil }
        }
        .confirmationDialog("Excluir a playlist? As músicas continuam na biblioteca.", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            Button("Excluir", role: .destructive) {
                if let c = confirmDelete { store.playlists.value.removeAll { $0.id == c.id }; if path.last == .playlist(c.id) { path.removeLast() } }
            }
        }
        .background { shortcuts }
    }

    private var renaming: Bool { if case .rename = naming { true } else { false } }
    private var shortcuts: some View {
        SwiftUI.Group {
            Button("") { try? music.toggle() }.keyboardShortcut("p", modifiers: .command)
            Button("") { music.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
            Button("") { music.previous() }.keyboardShortcut(.leftArrow, modifiers: .command)
        }.opacity(0).accessibilityHidden(true)
    }

    // MARK: Barra

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if music.current != nil { Button("Expandir Player Premium", systemImage: "play.circle") { AppState.shared.showPlayer = true } }
            Menu {
                if section != .playlists || !path.isEmpty {
                    Picker("Ordenar por", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text(LocalizedStringKey($0.name)).tag($0) } }
                    Toggle("Ordem decrescente", isOn: $descending)
                }
                filterMenu
            } label: { Label("Ordenar e filtrar", systemImage: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
            Menu {
                Button("Importar do app Arquivos", systemImage: "folder") { importing = true }
                Button("Vincular pasta", systemImage: "folder.badge.plus") { linking = true }
                Button("Importar M3U", systemImage: "square.and.arrow.down") { importM3U = true }
                Button("Nova playlist", systemImage: "music.note.list") { name = ""; naming = .new([]) }
                Divider()
                Button("Selecionar", systemImage: "checkmark.circle") { selecting = true; if path.isEmpty { section = .tracks } }
                if !shown.isEmpty { Button("Baixar capas e metadados (auto)", systemImage: "photo.badge.arrow.down") { MusicActions.fetchCovers(shown.filter { $0.cover == nil }) } }
                Button("Afinador", systemImage: "tuningfork") { sheet = .tuner }
            } label: { Label("Mais", systemImage: "ellipsis.circle") }
        }
    }
    private var filtering: Bool { !genre.isEmpty || !format.isEmpty || decade > 0 || stars > 0 || label != nil || lossless || hires }
    @ViewBuilder private var filterMenu: some View {
        Divider()
        Picker("Gênero", selection: $genre) {
            Text("Todos os gêneros").tag("")
            ForEach(Array(Set(store.tracks.flatMap { MusicText.split(genres: $0.genre) })).sorted(), id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.menu)
        Picker("Ano", selection: $decade) {
            Text("Todos os anos").tag(0)
            ForEach(Array(Set(store.tracks.filter { $0.year > 0 }.map { $0.year / 10 * 10 })).sorted(), id: \.self) { Text(L("Década de {0}", String($0))).tag($0) }
        }.pickerStyle(.menu)
        Picker("Formato", selection: $format) {
            Text("Todos os formatos").tag("")
            ForEach(Array(Set(store.tracks.map(\.item.ext))).sorted(), id: \.self) { Text($0.uppercased()).tag($0) }
        }.pickerStyle(.menu)
        Picker("Avaliação", selection: $stars) { Text("Todas").tag(0); ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0) + "+").tag($0) } }.pickerStyle(.menu)
        Picker("Etiqueta de cor", selection: $label) { Text("Todas").tag(ColorLabel?.none); ForEach(ColorLabel.allCases) { Text(LocalizedStringKey($0.name)).tag(ColorLabel?.some($0)) } }.pickerStyle(.menu)
        Toggle("Só sem perdas", isOn: $lossless)
        Toggle("Só alta resolução", isOn: $hires)
        if filtering { Button("Limpar filtros", systemImage: "xmark") { genre = ""; format = ""; decade = 0; stars = 0; label = nil; lossless = false; hires = false } }
    }

    private var crumb: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                MusicIconButton("Voltar", "chevron.left") { path.removeLast() }
                if case .folder = path.last {} else { MusicCover(key: shown.first { $0.cover != nil }?.cover, size: width == .compact ? 64 : 92) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(scopeTitle).font(.title3.bold()).lineLimit(2)
                    Text(summary).font(.caption).foregroundStyle(p.dim)
                    if case .album = path.last, let t = shown.first { Text([t.groupArtist, t.year > 0 ? String(t.year) : "", t.genre].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim) }
                }
                Spacer(minLength: 0)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button(isAlbum ? "Tocar álbum" : isFolder ? "Tocar pasta (ordem do disco)" : "Tocar tudo", systemImage: "play.fill") { music.start(playable) }.buttonStyle(.gcpPrimary).disabled(playable.isEmpty)
                    Button("Aleatório", systemImage: "shuffle") { music.start(playable, shuffled: true) }.buttonStyle(.gcp).disabled(playable.isEmpty)
                    if isAlbum { Button("Editar álbum", systemImage: "tag") { sheet = .tags(shown) }.buttonStyle(.gcp) }
                    if case .playlist(let id) = path.last, let l = store.playlists.value.first(where: { $0.id == id }) {
                        Button("Reordenar", systemImage: "arrow.up.arrow.down") { reorder.toggle() }.buttonStyle(.gcp)
                        Button("Renomear playlist", systemImage: "pencil") { name = l.name; naming = .rename(id) }.buttonStyle(.gcp)
                        Button("Exportar M3U", systemImage: "square.and.arrow.up") {
                            do { sheet = .share([try MusicActions.shareText(store.m3u(store.tracks(of: l)), name: l.name + ".m3u8")]) } catch { library.error = error.localizedDescription }
                        }.buttonStyle(.gcp).disabled(l.items.isEmpty)
                        Button("Excluir", systemImage: "trash") { confirmDelete = l }.buttonStyle(.gcp)
                    }
                }.padding(.horizontal)
            }
        }.padding(.vertical, 8).padding(.leading, 4)
    }
    private var isAlbum: Bool { if case .album = path.last { true } else { false } }
    private var isFolder: Bool { if case .folder = path.last { true } else { false } }
    private var isPlaylist: Bool { if case .playlist = path.last { true } else { false } }
    private var playable: [MusicTrack] {
        guard case .folder(let f) = path.last else { return shown }
        return store.tracks.filter { $0.folder == f || $0.folder.hasPrefix(f + "/") }.sorted { a, b in a.folder != b.folder ? a.folder.localizedStandardCompare(b.folder) == .orderedAscending : Self.discOrder(a, b) }
    }
    private var summary: String { [L("{0} faixa(s)", shown.count), L("{0} de música", MusicText.longTime(shown.reduce(0) { $0 + $1.duration }))].joined(separator: " · ") }
    private var scopeTitle: String {
        switch path.last {
        case .album: shown.first?.albumName ?? L("Álbum")
        case .artist(let a): a.isEmpty ? L("Artista desconhecido") : a
        case .genre(let g): g.isEmpty ? L("Sem gênero") : g
        case .year(let y): y == 0 ? L("Sem ano") : String(y)
        case .folder(let f): f.split(separator: "/").last.map(String.init) ?? L("Pastas da biblioteca")
        case .playlist(let id): store.playlists.value.first { $0.id == id }?.name ?? ""
        case .smart(let s): L(s.name)
        case nil: L("Música")
        }
    }

    // MARK: Conteúdo

    @ViewBuilder private var content: some View {
        if store.tracks.isEmpty {
            ContentUnavailableView { Label("Nenhuma música na biblioteca ainda.", systemImage: "music.note") } actions: {
                Button("Importar do app Arquivos") { importing = true }.buttonStyle(.gcpPrimary)
                Button("Vincular pasta") { linking = true }.buttonStyle(.gcp)
            }.frame(maxHeight: .infinity)
        } else if path.isEmpty, section == .diagnose { MusicDiagnosticsView(sheet: $sheet, music: music) }
        else if path.isEmpty, section == .playlists { playlistsList }
        else if !groups.isEmpty || (path.isEmpty && section != .tracks) {
            if isFolder || section == .folders { folderList } else { groupsView }
        } else { trackList }
    }

    private var trackList: some View {
        List {
            if path.isEmpty, !shown.isEmpty {
                HStack {
                    Button("Tocar tudo", systemImage: "play.fill") { music.start(shown) }.buttonStyle(.gcpPrimary).fixedSize()
                    Button("Aleatório", systemImage: "shuffle") { music.start(shown, shuffled: true) }.buttonStyle(.gcp).fixedSize()
                    Spacer()
                    Text(summary).multilineTextAlignment(.trailing).font(.caption).foregroundStyle(p.dim)
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            rows
            if shown.isEmpty { Text(isPlaylist ? "Esta lista está vazia." : "Nenhuma música passa nos filtros.").foregroundStyle(p.dim).frame(maxWidth: .infinity).padding().listRowBackground(Color.clear) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(reorder && isPlaylist ? .active : .inactive))
    }
    @ViewBuilder private var rows: some View {
        let discs = isAlbum && Set(shown.map { max(1, $0.disc) }).count > 1
        if discs {
            ForEach(Array(Set(shown.map { max(1, $0.disc) })).sorted(), id: \.self) { d in
                SwiftUI.Section { ForEach(shown.filter { max(1, $0.disc) == d }) { row($0) } } header: { Text(L("Disco {0}", d)) }
            }
        } else if isPlaylist {
            ForEach(shown) { row($0) }
                .onMove { from, to in editPlaylist { $0.move(fromOffsets: from, toOffset: to) } }
                .onDelete { at in editPlaylist { $0.remove(atOffsets: at) } }
        } else { ForEach(shown) { row($0) } }
    }
    /// Reordenar só com a lista inteira à vista; faixas fora do ar ficam no fim.
    private func editPlaylist(_ f: (inout [UUID]) -> Void) {
        guard search.isEmpty, !filtering, case .playlist(let id) = path.last, let i = store.playlists.value.firstIndex(where: { $0.id == id }) else { return }
        var ids = shown.map(\.id)
        let away = store.playlists.value[i].items.filter { !ids.contains($0) }
        f(&ids)
        store.playlists.value[i].items = ids + away
        recompute()
    }
    private func row(_ t: MusicTrack) -> some View {
        Button {
            if selecting { if selected.remove(t.id) == nil { selected.insert(t.id) } }
            else if music.current?.id == t.id { AppState.shared.showPlayer = true }
            else { music.start(shown, from: t) }
        } label: { MusicTrackRow(track: t, current: music.current?.id == t.id, playing: music.playing, number: isAlbum, selected: selecting ? selected.contains(t.id) : nil) }
        .buttonStyle(.plain)
        .listRowBackground(selected.contains(t.id) && selecting ? p.selection : Color.clear)
        .contextMenu { actions([t]) }
        .swipeActions(edge: .leading) { Button("Tocar em seguida", systemImage: "text.line.first.and.arrowtriangle.forward") { music.playNext([t.item]) }.tint(p.accent) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Adicionar à fila", systemImage: "text.append") { music.enqueue([t.item]) }
            Button("Favorita", systemImage: "heart") { store.toggleFavorite([t.id]) }.tint(p.accent)
        }
    }
    private func actions(_ t: [MusicTrack]) -> MusicTrackActions {
        var list: UUID?
        if case .playlist(let id) = path.last { list = id }
        return MusicTrackActions(tracks: t, music: music, sheet: $sheet, playlist: list,
                                 openAlbum: { path.append(.album(Self.albumKey($0))) }, openArtist: { path.append(.artist($0.groupArtist)) }, newPlaylist: { name = ""; naming = .new($0) })
    }

    @ViewBuilder private var groupsView: some View {
        let list = section == .years || section == .genres
        if coversView && !list {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width == .compact ? 140 : 165), spacing: 14)], spacing: 18) {
                    ForEach(groups) { g in
                        Button { path.append(g.scope) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                MusicCover(key: g.cover, symbol: section == .artists ? "music.mic" : "square.stack")
                                Text(g.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(g.subtitle).font(.caption).foregroundStyle(p.dim).lineLimit(1)
                            }
                        }.buttonStyle(.plain).contextMenu { actions(tracks(in: g.scope)) }
                    }
                }.padding()
                viewToggle
            }
        } else {
            List {
                ForEach(groups) { g in
                    Button { path.append(g.scope) } label: {
                        HStack(spacing: 12) {
                            MusicCover(key: g.cover, size: 48)
                            VStack(alignment: .leading) { Text(g.title).lineLimit(1); Text(g.subtitle).font(.caption).foregroundStyle(p.dim).lineLimit(1) }
                            Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(p.dim)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowBackground(Color.clear).contextMenu { actions(tracks(in: g.scope)) }
                }
                if !list { viewToggle.listRowBackground(Color.clear) }
            }.listStyle(.plain).scrollContentBackground(.hidden)
        }
    }
    private var viewToggle: some View { Picker("Exibição", selection: $coversView) { Text("Capas").tag(true); Text("Lista").tag(false) }.pickerStyle(.segmented).frame(maxWidth: 260).padding() }

    private var folderList: some View {
        List {
            ForEach(groups) { g in
                Button { path.append(g.scope) } label: {
                    HStack { Image(systemName: "folder.fill").foregroundStyle(p.accent).frame(width: 44, height: 44); VStack(alignment: .leading) { Text(g.title); Text(g.subtitle).font(.caption).foregroundStyle(p.dim) }; Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(p.dim) }.contentShape(Rectangle())
                }.buttonStyle(.plain).listRowBackground(Color.clear).contextMenu { actions(tracks(in: g.scope)) }
            }
            if isFolder { ForEach(shown) { row($0) } }
        }.listStyle(.plain).scrollContentBackground(.hidden)
    }

    private var playlistsList: some View {
        List {
            SwiftUI.Section("Listas inteligentes") {
                ForEach(Smart.allCases, id: \.self) { s in
                    let n = Self.smart(s, store.tracks).count
                    Button { path.append(.smart(s)) } label: { HStack { Label(LocalizedStringKey(s.name), systemImage: s.icon).frame(minHeight: 44); Spacer(); Text("\(n)").foregroundStyle(p.dim) }.contentShape(Rectangle()) }.buttonStyle(.plain).listRowBackground(p.surface.opacity(0.5))
                }
            }
            SwiftUI.Section("Playlists") {
                ForEach(store.playlists.value) { l in
                    Button { path.append(.playlist(l.id)) } label: {
                        HStack { MusicCover(key: store.tracks(of: l).first { $0.cover != nil }?.cover, size: 44, symbol: "music.note.list"); Text(l.name).lineLimit(1); Spacer(); Text("\(l.items.count)").foregroundStyle(p.dim) }.contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowBackground(p.surface.opacity(0.5))
                    .contextMenu {
                        Button("Tocar tudo", systemImage: "play") { music.start(store.tracks(of: l)) }
                        Button("Renomear playlist", systemImage: "pencil") { name = l.name; naming = .rename(l.id) }
                        Button("Excluir", systemImage: "trash", role: .destructive) { confirmDelete = l }
                    }
                }
                .onMove { store.playlists.value.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { at in confirmDelete = at.first.map { store.playlists.value[$0] } }
                if store.playlists.value.isEmpty { Text("Crie listas de reprodução para organizar suas músicas favoritas.").font(.subheadline).foregroundStyle(p.dim).listRowBackground(Color.clear) }
                Button("Nova playlist", systemImage: "plus") { name = ""; naming = .new([]) }.frame(minHeight: 44).listRowBackground(Color.clear)
            }
        }.scrollContentBackground(.hidden)
    }

    private var selectionBar: some View {
        let list = store.tracks.filter { selected.contains($0.id) }
        return HStack(spacing: 8) {
            Text(L("{0} selecionada(s)", selected.count)).font(.subheadline)
            Spacer(minLength: 0)
            Button("Selecionar tudo") { selected = selected.count == shown.count ? [] : Set(shown.map(\.id)) }.buttonStyle(.gcp)
            Menu { actions(list) } label: { Label("Ações", systemImage: "ellipsis.circle").frame(minHeight: 40) }.disabled(list.isEmpty)
            Button("Concluído") { selecting = false; selected = [] }.buttonStyle(.gcpPrimary)
        }.padding(10).background(p.panel)
    }

    // MARK: Consulta

    private struct Key: Equatable { var a: [AnyHashable] }
    private var key: Key {
        Key(a: [section, sort, descending, path, search, genre, format, decade, stars, label, lossless, hires, AnyHashable(listStamp)] as [AnyHashable])
    }
    /// Muda quando as faixas ou a lista aberta mudam.
    private var listStamp: [AnyHashable] {
        var h: [AnyHashable] = [store.stamp]
        if case .playlist(let id) = path.last { h.append(store.playlists.value.first { $0.id == id }?.items ?? []) }
        return h
    }

    static func albumKey(_ t: MusicTrack) -> String { MusicText.norm(t.album) + "|" + (t.albumArtist.isEmpty ? (t.album.isEmpty ? MusicText.norm(t.artist) : "") : MusicText.norm(t.albumArtist)) }
    static func discOrder(_ a: MusicTrack, _ b: MusicTrack) -> Bool {
        let x = max(1, a.disc), y = max(1, b.disc)
        if x != y { return x < y }
        if a.track != b.track { return a.track == 0 ? false : b.track == 0 ? true : a.track < b.track }
        return a.item.originalName.localizedStandardCompare(b.item.originalName) == .orderedAscending
    }
    static func smart(_ s: Smart, _ all: [MusicTrack]) -> [MusicTrack] {
        switch s {
        case .favorites: all.filter(\.favorite)
        case .mostPlayed: Array(all.filter { $0.plays > 0 }.sorted { $0.plays > $1.plays }.prefix(100))
        case .recentPlayed: Array(all.filter { $0.last != nil }.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) }.prefix(100))
        case .recentAdded: Array(all.sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }.prefix(100))
        case .never: all.filter { $0.plays == 0 }
        case .top: all.filter { $0.stars >= 4 }.sorted { $0.stars > $1.stars }
        case .hires: all.filter(\.hires)
        }
    }
    private func tracks(in s: Scope) -> [MusicTrack] {
        switch s {
        case .album(let k): store.tracks.filter { Self.albumKey($0) == k }.sorted(by: Self.discOrder)
        case .artist(let a): store.tracks.filter { $0.groupArtist == a || $0.artist == a }
        case .genre(let g): store.tracks.filter { g.isEmpty ? $0.genre.isEmpty : MusicText.split(genres: $0.genre).contains(g) }
        case .year(let y): store.tracks.filter { $0.year == y }
        case .folder(let f): store.tracks.filter { $0.folder == f }.sorted(by: Self.discOrder)
        case .playlist(let id): store.playlists.value.first { $0.id == id }.map { store.tracks(of: $0) } ?? []
        case .smart(let s): Self.smart(s, store.tracks)
        }
    }
    private func recompute() {
        var list = path.last.map { tracks(in: $0) } ?? store.tracks
        let words = search.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split(separator: " ")
        if !words.isEmpty { list = list.filter { t in words.allSatisfy { t.search.contains($0) } } }
        if filtering {
            list = list.filter { t in
                (genre.isEmpty || MusicText.split(genres: t.genre).contains(genre)) && (format.isEmpty || t.item.ext == format) && (decade == 0 || t.year / 10 * 10 == decade)
                    && t.stars >= stars && (label == nil || t.label == label) && (!lossless || t.tech.lossless) && (!hires || t.hires)
            }
        }
        // Álbum, pasta, playlist e listas inteligentes têm ordem própria.
        let own: Bool
        switch path.last { case .album, .playlist, .smart, .folder: own = true; default: own = false }
        if !own { list = sorted(list) }
        shown = list
        groups = makeGroups(list)
    }
    private func sorted(_ l: [MusicTrack]) -> [MusicTrack] {
        func text(_ a: String, _ b: String) -> ComparisonResult { a.isEmpty != b.isEmpty ? (a.isEmpty ? .orderedDescending : .orderedAscending) : a.localizedStandardCompare(b) }
        func num<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending }
        let s = sort, down = descending
        return l.sorted { a, b in
            var r: ComparisonResult
            switch s {
            case .title: r = text(a.title, b.title)
            case .artist: r = text(a.artist, b.artist); if r == .orderedSame { r = text(a.album, b.album) }
            case .album: r = text(a.album, b.album)
            case .year: r = num(a.year, b.year); if r == .orderedSame { r = text(a.album, b.album) }
            case .track: r = num(a.track, b.track)
            case .duration: r = num(a.duration, b.duration)
            case .added: r = num(b.added ?? .distantPast, a.added ?? .distantPast)
            case .plays: r = num(b.plays, a.plays)
            case .rating: r = num(b.stars, a.stars)
            case .quality: r = num(b.tech.lossless ? 1e9 + b.tech.sampleRate * Double(b.tech.bitDepth) : Double(b.tech.bitrate), a.tech.lossless ? 1e9 + a.tech.sampleRate * Double(a.tech.bitDepth) : Double(a.tech.bitrate))
            case .folder: r = text(a.folder, b.folder)
            }
            if r == .orderedSame { return Self.discOrder(a, b) }
            return down ? r == .orderedDescending : r == .orderedAscending
        }
    }
    private func makeGroups(_ list: [MusicTrack]) -> [Group] {
        if case .folder(let f) = path.last { return folders(under: f) }
        if case .artist = path.last { return [] }
        guard path.isEmpty else { return [] }
        func cover(_ l: [MusicTrack]) -> String? { l.first { $0.cover != nil }?.cover }
        func by(_ k: (MusicTrack) -> [String], _ make: (String, [MusicTrack]) -> Group) -> [Group] {
            var d: [String: [MusicTrack]] = [:]
            for t in list { for x in k(t) { d[x, default: []].append(t) } }
            return d.map { make($0.key, $0.value) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        switch section {
        case .albums:
            return by({ [Self.albumKey($0)] }) { k, l in
                let artists = Set(l.map(\.groupArtist)), who = artists.count == 1 ? l[0].groupArtist : L("Vários artistas")
                return Group(id: k, title: l[0].albumName, subtitle: who + (l[0].year > 0 ? " · \(l[0].year)" : ""), cover: cover(l), count: l.count, scope: .album(k))
            }
        case .artists: return by({ [$0.groupArtist] }) { k, l in Group(id: k, title: k, subtitle: L("{0} álbum(ns)", Set(l.map(Self.albumKey)).count) + " · " + L("{0} faixa(s)", l.count), cover: cover(l), count: l.count, scope: .artist(k)) }
        case .genres: return by({ let g = MusicText.split(genres: $0.genre); return g.isEmpty ? [""] : g }) { k, l in Group(id: k, title: k.isEmpty ? L("Sem gênero") : k, subtitle: L("{0} faixa(s)", l.count), cover: cover(l), count: l.count, scope: .genre(k)) }
        case .years: return by({ [String($0.year)] }) { k, l in Group(id: k, title: k == "0" ? L("Sem ano") : k, subtitle: L("{0} faixa(s)", l.count), cover: cover(l), count: l.count, scope: .year(Int(k) ?? 0)) }.reversed()
        case .folders: return folders(under: "")
        default: return []
        }
    }
    private func folders(under base: String) -> [Group] {
        let prefix = base.isEmpty ? "" : base + "/"
        var count: [String: Int] = [:], subs: [String: Set<String>] = [:]
        for t in store.tracks where t.folder.hasPrefix(prefix) && t.folder != base {
            let rest = t.folder.dropFirst(prefix.count).split(separator: "/")
            guard let first = rest.first.map(String.init) else { continue }
            count[first, default: 0] += 1
            if rest.count > 1 { subs[first, default: []].insert(String(rest[1])) }
        }
        return count.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { k in
            let s = subs[k]?.count ?? 0
            return Group(id: prefix + k, title: k, subtitle: L("{0} faixa(s)", count[k] ?? 0) + (s > 0 ? " · " + L("{0} subpasta(s)", s) : ""), cover: nil, count: count[k] ?? 0, scope: .folder(prefix + k))
        }
    }
}
