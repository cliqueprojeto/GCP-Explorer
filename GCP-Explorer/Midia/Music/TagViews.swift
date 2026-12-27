import PhotosUI
import SwiftUI

/// Editor de tags, de uma ou várias faixas.
struct TagEditorView: View {
    let tracks: [MusicTrack]
    @ObservedObject private var prefs = MusicStore.shared.prefs
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    /// Só o que foi mexido entra na gravação.
    @State private var common: [AudioTagPatch.Field: String] = [:]
    @State private var each: [UUID: [AudioTagPatch.Field: String]] = [:]
    @State private var cover = AudioTagPatch.Cover.keep
    @State private var photo: PhotosPickerItem?
    @State private var pickFile = false
    @State private var pattern = "{track} - {title}"
    @State private var search = false

    static let labels: [(AudioTagPatch.Field, String)] = [(.title, "Título"), (.artist, "Artista"), (.albumArtist, "Artista do álbum"), (.album, "Álbum"), (.year, "Ano"), (.genre, "Gênero"), (.track, "Faixa nº"), (.disc, "Disco"), (.composer, "Compositor"), (.comment, "Comentário")]
    nonisolated static func value(_ t: MusicTrack, _ f: AudioTagPatch.Field) -> String {
        switch f {
        case .title: t.named ? t.title : ""
        case .artist: t.artist
        case .albumArtist: t.albumArtist
        case .album: t.album
        case .year: t.year > 0 ? String(t.year) : ""
        case .genre: t.genre
        case .track: t.track > 0 ? String(t.track) + (t.trackTotal > 0 ? "/\(t.trackTotal)" : "") : ""
        case .disc: t.disc > 0 ? String(t.disc) : ""
        case .composer: t.composer
        case .comment: t.comment
        }
    }
    private func shared(_ f: AudioTagPatch.Field) -> String? { let s = Set(tracks.map { Self.value($0, f) }); return s.count == 1 ? s.first : nil }
    private func now(_ t: MusicTrack, _ f: AudioTagPatch.Field) -> String { each[t.id]?[f] ?? common[f] ?? Self.value(t, f) }
    private var writable: Bool { tracks.contains { $0.item.folder == nil && AudioTagWriter.canWrite($0.item.ext) } }
    private var many: Bool { tracks.count > 1 }

    var body: some View {
        NavigationStack {
            Form {
                Section("Capa") {
                    HStack(spacing: 14) {
                        Group {
                            if case .set(let d) = cover, let i = UIImage(data: d) { Image(uiImage: i).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 10)) }
                            else { MusicCover(key: cover == .remove ? nil : tracks.first { $0.cover != nil }?.cover, size: 96) }
                        }
                        VStack(alignment: .leading) {
                            PhotosPicker(selection: $photo, matching: .images) { Label("Escolher imagem…", systemImage: "photo") }
                            Button("Escolher do app Arquivos", systemImage: "folder") { pickFile = true }
                            Button("Remover capa", systemImage: "trash") { cover = .remove }
                            if cover != .keep { Button("Manter a atual", systemImage: "arrow.uturn.backward") { cover = .keep } }
                        }.buttonStyle(.borderless)
                    }
                }
                Section(many ? "Campos comuns" : "Metadados") {
                    ForEach(Self.labels, id: \.0) { f, label in
                        if !(many && (f == .title || f == .track)) {
                            LabeledContent(LocalizedStringKey(label)) {
                                TextField(common[f] == nil && shared(f) == nil ? "(vários valores — manter)" : LocalizedStringKey(label), text: Binding(get: { common[f] ?? shared(f) ?? "" }, set: { common[f] = $0; for k in each.keys { each[k]?[f] = nil } }))
                                    .multilineTextAlignment(.trailing).keyboardType(f == .year || f == .disc ? .numberPad : .default)
                            }
                        }
                    }
                }
                Section("Ferramentas") {
                    Button("Buscar álbum na internet", systemImage: "globe") { search = true }
                    Button("Corrigir maiúsculas", systemImage: "textformat") { fix([.title, .artist, .albumArtist, .album], MusicText.titleCase) }
                    Button("Limpar espaços e lixo", systemImage: "wand.and.stars") { fix([.title, .artist, .albumArtist, .album, .genre]) { MusicText.stripJunk(MusicText.fixMojibake($0)) } }
                    if many { Button("Numerar faixas pela ordem", systemImage: "list.number") { for (i, t) in tracks.enumerated() { each[t.id, default: [:]][.track] = "\(i + 1)/\(tracks.count)" } } }
                    HStack { TextField("Padrão do nome do arquivo", text: $pattern).autocorrectionDisabled().textInputAutocapitalization(.never); Button("Aplicar") { fromNames() }.buttonStyle(.borderless) }
                    Text("Tags a partir do nome do arquivo").font(.caption).foregroundStyle(p.dim)
                    Button("Restaurar tags originais do arquivo", systemImage: "arrow.uturn.backward", action: restore)
                }
                if many {
                    Section("Faixas") {
                        ForEach(tracks) { t in
                            HStack {
                                TextField("Nº", text: field(t, .track)).frame(width: 54).multilineTextAlignment(.trailing).font(.body.monospacedDigit())
                                VStack(alignment: .leading) { TextField("Título", text: field(t, .title)); Text(t.item.originalName).font(.caption2).foregroundStyle(p.dim).lineLimit(1) }
                            }
                        }
                    }
                }
                Section {
                    Toggle("Gravar também nos arquivos", isOn: .store(prefs, \.writeFiles)).disabled(!writable)
                    Text(writable ? "As tags são gravadas dentro da cópia do app, sem recomprimir o áudio (MP3, FLAC e M4A). Desmarcado, ou em pastas vinculadas, as alterações ficam só na biblioteca do app." : "Estas faixas estão em pastas vinculadas ou em um formato sem gravação: as alterações ficam na biblioteca do app.").font(.caption).foregroundStyle(p.dim)
                }
            }
            .scrollContentBackground(.hidden).background(p.background)
            .navigationTitle(many ? Text(L("Editor de tags · {0} faixa(s)", tracks.count)) : Text("Editor de tags")).navigationBarTitleDisplayMode(.inline)
            .toolbar { MusicCloseButton(); ToolbarItem(placement: .confirmationAction) { Button("Salvar", action: save).disabled(edits.isEmpty) } }
        }
        .sheet(isPresented: $search) { AlbumSearchView(tracks: tracks).themed().busyOverlay() }
        .onChange(of: photo) { _, x in Task { if let d = try? await x?.loadTransferable(type: Data.self) { setCover(d) } } }
        .fileImporter(isPresented: $pickFile, allowedContentTypes: [.image]) { r in
            guard case .success(let u) = r else { return }
            let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: u) { setCover(d) }
        }
    }
    /// JPEG e PNG vão como estão; outros formatos (HEIC) ou imagens enormes viram JPEG.
    private func setCover(_ d: Data) {
        let plain = d.starts(with: [0xff, 0xd8]) || d.starts(with: [0x89, 0x50])
        if plain, d.count < 3 << 20 { cover = .set(d); return }
        guard let i = UIImage(data: d) else { MediaLibrary.shared.error = MediaFailure.noImage.localizedDescription; return }
        let k = min(1, 1600 / max(i.size.width, i.size.height)), s = CGSize(width: i.size.width * k, height: i.size.height * k), f = UIGraphicsImageRendererFormat(); f.scale = 1
        if let j = UIGraphicsImageRenderer(size: s, format: f).image(actions: { _ in i.draw(in: CGRect(origin: .zero, size: s)) }).jpegData(compressionQuality: 0.9) { cover = .set(j) }
    }
    private func field(_ t: MusicTrack, _ f: AudioTagPatch.Field) -> Binding<String> { Binding(get: { now(t, f) }, set: { each[t.id, default: [:]][f] = $0 }) }
    private func fix(_ fs: [AudioTagPatch.Field], _ g: (String) -> String) {
        for t in tracks { for f in fs { let v = now(t, f), n = g(v); if n != v { each[t.id, default: [:]][f] = n } } }
        // Com o mesmo valor em todas, mostra no campo comum.
        for f in fs where f != .title || !many { let s = Set(tracks.map { now($0, f) }); if s.count == 1, let v = s.first, v != shared(f) { common[f] = v; for k in each.keys { each[k]?[f] = nil } } }
    }
    private func fromNames() {
        let map: [String: AudioTagPatch.Field] = ["title": .title, "artist": .artist, "album": .album, "albumartist": .albumArtist, "year": .year, "genre": .genre, "track": .track, "disc": .disc]
        var n = 0
        for t in tracks {
            let r = MusicText.parseFilename(t.item.originalName, pattern: pattern)
            if !r.isEmpty { n += 1 }
            for (k, v) in r { if let f = map[k] { if many { each[t.id, default: [:]][f] = v } else { common[f] = v } } }
        }
        Busy.shared.say(L("{0} de {1} nomes seguem o padrão", n, tracks.count))
    }
    private var edits: [MusicStore.TagEdit] {
        tracks.compactMap { t in
            var q = AudioTagPatch(); q.cover = cover
            for (f, _) in Self.labels { let v = now(t, f).trimmingCharacters(in: .whitespacesAndNewlines); if v != Self.value(t, f) { q.fields[f] = v } }
            return q.isEmpty ? nil : .init(item: t.item, patch: q)
        }
    }
    private func save() { MusicTagSaver.save(edits) { dismiss() } }
    private func restore() {
        Busy.shared.run("Relendo tags…") { await MusicStore.shared.restore(tracks.map(\.item)); Busy.shared.say(L("Tags originais restauradas em {0} faixa(s)", tracks.count)); dismiss() }
    }
}

@MainActor
enum MusicTagSaver {
    static func save(_ edits: [MusicStore.TagEdit], message: String? = nil, done: @escaping () -> Void) {
        guard !edits.isEmpty else { done(); return }
        let store = MusicStore.shared
        Busy.shared.run("Gravando tags…") {
            let failed = try await store.save(edits, writeFiles: store.prefs.value.writeFiles) { Busy.shared.progress = $0 }
            var s = message ?? L("Tags salvas em {0} faixa(s)", edits.count)
            if failed > 0 { s += "\n" + L("{0} arquivo(s) não puderam ser gravados (tags mantidas na biblioteca)", failed) }
            Busy.shared.say(s); done()
        }
    }
}

/// Busca o álbum nas fontes públicas e aplica o lançamento escolhido, conferindo faixa a faixa.
struct AlbumSearchView: View {
    let tracks: [MusicTrack]
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MusicNet.Release] = []
    @State private var busy = false
    @State private var note: String?
    @State private var chosen: MusicNet.Release?
    @State private var match: [(index: Int, score: Int)?] = []
    @State private var keepTitles = false
    @State private var onlyEmpty = false
    @State private var withCover = true
    @State private var task: Task<Void, Never>?
    @State private var key = ""
    @State private var hasKey = MusicNet.discogsToken != nil

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField("Artista e álbum…", text: $query).textFieldStyle(.roundedBorder).onSubmit(search).submitLabel(.search)
                    Button("Buscar", action: search).buttonStyle(.gcpPrimary).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                }.listRowBackground(Color.clear)
                if busy { ProgressView("Pesquisando na internet…").listRowBackground(Color.clear) }
                if let note { Text(note).foregroundStyle(p.dim).listRowBackground(Color.clear) }
                ForEach(results) { r in
                    Button { open(r) } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: URL(string: r.cover)) { $0.resizable().scaledToFill() } placeholder: { p.surface }.frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(.headline).lineLimit(2)
                                Text(r.artist).font(.subheadline).lineLimit(1)
                                Text([r.year, r.count > 0 ? L("{0} faixa(s)", r.count) : "", r.source, r.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim)
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowBackground(p.surface.opacity(0.5))
                }
                Section("Mais fontes") {
                    Text("O maior acervo colaborativo de discos exige uma chave pessoal (gratuita). Crie a sua na página de desenvolvedor da sua conta, copie o “token” e cole abaixo. Ela fica guardada só neste aparelho.").font(.caption).foregroundStyle(p.dim)
                    if let u = URL(string: "https://www.discogs.com/settings/developers") { Link("Abrir a página para gerar a chave", destination: u) }
                    if hasKey { Button("Remover a chave guardada", role: .destructive) { MusicNet.discogsToken = nil; hasKey = false; Busy.shared.say(L("Fonte adicional desativada")) } }
                    else { HStack { SecureField("Cole aqui sua chave pessoal", text: $key); Button("Salvar") { MusicNet.discogsToken = key; key = ""; hasKey = MusicNet.discogsToken != nil; if hasKey { Busy.shared.say(L("Fonte adicional ativada")) } }.disabled(key.isEmpty) } }
                }.listRowBackground(p.surface.opacity(0.3))
            }.scrollContentBackground(.hidden).background(p.background)
            .navigationTitle("Buscar álbum na internet").navigationBarTitleDisplayMode(.inline).toolbar { MusicCloseButton() }
            .navigationDestination(isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } })) { if let c = chosen { review(c) } }
        }
        .onAppear {
            guard query.isEmpty, let t = tracks.first else { return }
            let g = MusicText.guess(folders: t.item.folder == nil ? [] : t.folder.split(separator: "/").map(String.init))
            let artist = t.albumArtist.isEmpty ? (t.artist.isEmpty ? g.artist : t.artist) : t.albumArtist, album = t.album.isEmpty ? (g.album.isEmpty ? t.title : g.album) : t.album
            query = [artist, album].filter { !$0.isEmpty }.joined(separator: " "); if !query.isEmpty { search() }
        }
        .onDisappear { task?.cancel() }
    }
    private func review(_ r: MusicNet.Release) -> some View {
        let n = match.compactMap { $0 }.count
        return List {
            HStack(alignment: .top) {
                AsyncImage(url: URL(string: r.cover)) { $0.resizable().scaledToFill() } placeholder: { p.surface }.frame(width: 100, height: 100).clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading) { Text(r.title).font(.title3.bold()); Text(r.artist); Text([r.year, r.genre, r.source].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim) }
            }.listRowBackground(Color.clear)
            if busy { ProgressView().listRowBackground(Color.clear) }
            else {
                Section {
                    Text(L("{0} de {1} faixas correspondem", n, tracks.count)).font(.headline)
                    if n * 2 < tracks.count { Label("Correspondência baixa: confira com atenção", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    Toggle("Manter títulos atuais", isOn: $keepTitles); Toggle("Preencher só campos vazios", isOn: $onlyEmpty); Toggle("Usar a capa deste lançamento", isOn: $withCover).disabled(r.cover.isEmpty)
                }.listRowBackground(p.surface.opacity(0.4))
                Section("Confira a correspondência antes de aplicar") {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).lineLimit(1)
                            Picker("Faixa do lançamento", selection: Binding(get: { match.indices.contains(i) ? match[i]?.index ?? -1 : -1 }, set: { v in if match.indices.contains(i) { match[i] = v < 0 ? nil : (v, 100) } })) {
                                Text("Não aplicar").tag(-1)
                                ForEach(Array(r.tracks.enumerated()), id: \.offset) { j, x in Text("\(x.disc > 1 ? "\(x.disc)-" : "")\(x.track). \(x.title) · \(MusicText.time(x.duration))").tag(j) }
                            }.labelsHidden()
                        }
                    }
                }.listRowBackground(p.surface.opacity(0.4))
            }
        }.scrollContentBackground(.hidden).background(p.background).navigationTitle("Aplicar lançamento")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Aplicar") { apply(r) }.disabled(busy || (n == 0 && !(withCover && !r.cover.isEmpty))) } }
    }
    private func search() {
        task?.cancel(); busy = true; note = nil; results = []
        let t = tracks.first, same = t.map { MusicText.norm(query) == MusicText.norm([$0.albumArtist.isEmpty ? $0.artist : $0.albumArtist, $0.album].joined(separator: " ")) } ?? false
        task = Task {
            do {
                let r = try await MusicNet.albums(query, artist: same ? (t?.groupArtist ?? "") : "", album: same ? (t?.album ?? "") : "")
                results = r; if r.isEmpty { note = L("Nenhum lançamento compatível encontrado. Ajuste a busca (artista e nome do álbum).") }
            } catch is CancellationError { return } catch { note = error.localizedDescription }
            busy = false
        }
    }
    private func open(_ r: MusicNet.Release) {
        chosen = r; busy = true; match = Array(repeating: nil, count: tracks.count); task?.cancel()
        task = Task {
            do {
                let d = try await MusicNet.details(r)
                match = MusicText.match(tracks.map { .init(title: $0.title, file: $0.item.originalName, track: $0.track, disc: $0.disc, duration: $0.duration) }, d.tracks)
                chosen = d
            } catch is CancellationError { return } catch { chosen = nil; note = error.localizedDescription }
            busy = false
        }
    }
    private func apply(_ r: MusicNet.Release) {
        let m = match, keep = keepTitles, empty = onlyEmpty, list = tracks, wants = withCover && !r.cover.isEmpty
        Task { @MainActor in
            var image: Data?
            if wants { do { image = try await MusicNet.image(r.cover) } catch { Busy.shared.say(L("A capa não pôde ser baixada; as tags serão aplicadas.")) } }
            var edits: [MusicStore.TagEdit] = []
            for (i, t) in list.enumerated() {
                guard let k = m[i]?.index ?? (m.allSatisfy { $0 == nil } ? -1 : nil) else { continue }
                var q = AudioTagPatch()
                if k >= 0 {
                    let x = r.tracks[k], many = r.tracks.map(\.disc).max() ?? 1
                    func set(_ f: AudioTagPatch.Field, _ v: String) { let cur = TagEditorView.value(t, f); if !v.isEmpty, v != cur, !empty || cur.isEmpty { q.fields[f] = v } }
                    if !keep { set(.title, x.title) }
                    set(.artist, x.artist.isEmpty ? r.artist : x.artist); set(.albumArtist, r.artist); set(.album, r.title); set(.year, r.year); set(.genre, r.genre)
                    set(.track, x.trackTotal > 0 ? "\(x.track)/\(x.trackTotal)" : "\(x.track)"); if many > 1 { set(.disc, "\(x.disc)/\(many)") }
                }
                if let image, !empty || t.cover == nil { q.cover = .set(image) }
                if !q.isEmpty { edits.append(.init(item: t.item, patch: q)) }
            }
            MusicTagSaver.save(edits) { dismiss() }
        }
    }
}

struct MusicRenamerView: View {
    let tracks: [MusicTrack]
    @AppStorage("music.rename.pattern") private var pattern = "{track} - {title}"
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    private struct Row: Identifiable { let id: UUID, item: MediaItem, old: String, new: String, state: Int } // 0 ok, 1 igual, 2 repetido, 3 pasta vinculada
    private var rows: [Row] {
        var used: [String: Int] = [:]
        let l = tracks.map { t -> (MusicTrack, String) in
            let v: [String: String] = ["artist": t.artist, "albumartist": t.albumArtist.isEmpty ? t.artist : t.albumArtist, "album": t.album, "year": t.year > 0 ? String(t.year) : "", "track": t.track > 0 ? String(format: "%02d", t.track) : "", "disc": t.disc > 0 ? String(t.disc) : "", "title": t.title, "genre": t.genre]
            let n = MusicText.renderName(pattern, v)
            used[n.lowercased(), default: 0] += 1
            return (t, n)
        }
        return l.map { t, n in
            let full = n.isEmpty ? t.item.originalName : n + "." + t.item.ext
            let s = t.item.folder != nil ? 3 : full == t.item.originalName ? 1 : used[n.lowercased(), default: 0] > 1 ? 2 : 0
            return Row(id: t.id, item: t.item, old: t.item.originalName, new: full, state: s)
        }
    }
    var body: some View {
        let r = rows, ok = r.filter { $0.state == 0 }
        NavigationStack {
            List {
                Section("Padrão do nome") {
                    TextField("Padrão do nome", text: $pattern).autocorrectionDisabled().textInputAutocapitalization(.never)
                    ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(["{track} - {title}", "{artist} - {title}", "{track} - {artist} - {title}", "{disc}-{track} {title}", "{artist} - {album} - {track} - {title}"], id: \.self) { x in Button(x) { pattern = x }.buttonStyle(.gcp) } } }
                    Text("Use {artist}, {albumartist}, {album}, {year}, {track}, {disc}, {title}, {genre}.").font(.caption).foregroundStyle(p.dim)
                }
                Section("Prévia") {
                    ForEach(r) { x in
                        VStack(alignment: .leading) {
                            Text(x.new).foregroundStyle(x.state == 0 ? p.text : p.dim)
                            HStack { Text(x.old).lineLimit(1); if x.state > 0 { Text(LocalizedStringKey(["", "sem alteração", "Nome repetido", "pasta vinculada: não é alterada"][x.state])).foregroundStyle(x.state == 2 ? .orange : p.dim) } }.font(.caption).foregroundStyle(p.dim)
                        }
                    }
                }
            }.scrollContentBackground(.hidden).background(p.background)
            .navigationTitle("Renomear arquivos").navigationBarTitleDisplayMode(.inline)
            .toolbar { MusicCloseButton(); ToolbarItem(placement: .confirmationAction) { Button(L("Renomear {0} arquivo(s)", ok.count)) { for x in ok { MediaLibrary.shared.rename(x.item, to: x.new) }; Busy.shared.say(L("{0} arquivo(s) renomeado(s)", ok.count)); dismiss() }.disabled(ok.isEmpty) } }
        }
    }
}

struct MoveAlbumView: View {
    let tracks: [MusicTrack]
    @ObservedObject private var store = MusicStore.shared
    @State private var name = ""
    @State private var info = true
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let albums = Dictionary(grouping: store.tracks.filter { !$0.album.isEmpty }, by: MusicLibraryView.albumKey).values.compactMap(\.first).sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        NavigationStack {
            List {
                Section("Álbum de destino (existente ou novo)") { TextField("Digite o nome do álbum…", text: $name); Toggle("Usar também artista do álbum, ano e capa do destino", isOn: $info); Toggle("Gravar nas tags dos arquivos", isOn: .store(store.prefs, \.writeFiles)) }
                Section("Ou escolha um álbum da biblioteca") {
                    ForEach(albums.filter { name.isEmpty || $0.search.contains(name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)) }) { a in
                        Button { name = a.album } label: { HStack { MusicCover(key: a.cover, size: 40); VStack(alignment: .leading) { Text(a.album); Text(a.groupArtist).font(.caption).foregroundStyle(p.dim) }; Spacer(); if a.album == name { Image(systemName: "checkmark") } }.contentShape(Rectangle()) }.buttonStyle(.plain)
                    }
                }
            }.scrollContentBackground(.hidden).background(p.background)
            .navigationTitle(Text(L("Mover {0} faixa(s) para outro álbum", tracks.count))).navigationBarTitleDisplayMode(.inline)
            .toolbar { MusicCloseButton(); ToolbarItem(placement: .confirmationAction) { Button("Mover", action: move).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) } }
        }
    }
    private func move() {
        let n = name.trimmingCharacters(in: .whitespaces), ids = Set(tracks.map(\.id)), to = store.tracks.filter { $0.album == n && !ids.contains($0.id) }, a = to.first
        let art = info ? to.first { $0.cover != nil }?.cover.flatMap { try? Data(contentsOf: store.coverURL($0)) } : nil
        let edits = tracks.map { t -> MusicStore.TagEdit in
            var q = AudioTagPatch(); q.fields[.album] = n
            if info, let a { q.fields[.albumArtist] = a.albumArtist.isEmpty ? a.artist : a.albumArtist; if a.year > 0 { q.fields[.year] = String(a.year) }; if let art { q.cover = .set(art) } }
            return .init(item: t.item, patch: q)
        }
        MusicTagSaver.save(edits, message: L("{0} faixa(s) movida(s) para “{1}”", tracks.count, n)) { dismiss() }
    }
}

// MARK: Diagnóstico

enum MusicDiagnostics {
    enum Kind: String, CaseIterable {
        case mojibake, meta_mismatch, no_title, no_artist, no_album, mixed_album_artist, mixed_album, dup_track, track_gap, duplicate, mixed_year, junk, no_cover, no_year, no_track, no_genre, badcase, low_bitrate
        var high: Bool { [.mojibake, .meta_mismatch, .no_title, .no_artist, .no_album, .mixed_album_artist, .mixed_album, .dup_track].contains(self) }
        var name: String {
            switch self {
            case .no_title: "Sem título"
            case .no_artist: "Sem artista"
            case .no_album: "Sem álbum"
            case .no_year: "Sem ano"
            case .no_track: "Sem número de faixa"
            case .no_cover: "Sem capa"
            case .no_genre: "Sem gênero"
            case .mixed_album_artist: "Pasta com artistas de álbum diferentes"
            case .mixed_album: "Pasta com nomes de álbum diferentes"
            case .mixed_year: "Álbum com anos diferentes"
            case .dup_track: "Número de faixa repetido no álbum"
            case .track_gap: "Faixas faltando na sequência do álbum"
            case .mojibake: "Texto com caracteres corrompidos (codificação)"
            case .junk: "Lixo no texto (sites, “www”, “official video”)"
            case .badcase: "Maiúsculas inconsistentes"
            case .low_bitrate: "Qualidade baixa (taxa de bits)"
            case .duplicate: "Possível faixa duplicada"
            case .meta_mismatch: "Metadados não combinam com a pasta (possível busca errada)"
            }
        }
    }
    struct Hit { let track: MusicTrack; var fix: [AudioTagPatch.Field: String]? }

    static func scan(_ tracks: [MusicTrack]) -> [(Kind, [Hit])] {
        var out: [Kind: [Hit]] = [:]
        func add(_ k: Kind, _ t: MusicTrack, _ f: [AudioTagPatch.Field: String]? = nil) { out[k, default: []].append(Hit(track: t, fix: f)) }
        for t in tracks {
            let text: [(AudioTagPatch.Field, String)] = [(.title, t.named ? t.title : ""), (.artist, t.artist), (.album, t.album), (.albumArtist, t.albumArtist)]
            func fixes(_ bad: (String) -> Bool, _ g: (String) -> String) -> [AudioTagPatch.Field: String]? { let l = text.filter { bad($0.1) }; return l.isEmpty ? nil : Dictionary(l.map { ($0.0, g($0.1)) }, uniquingKeysWith: { a, _ in a }) }
            if !t.named { add(.no_title, t, [.title: t.title]) }
            if t.artist.isEmpty { add(.no_artist, t) }
            if t.album.isEmpty { add(.no_album, t) }
            if t.year == 0 { add(.no_year, t) }
            if t.track == 0 { let n = t.item.originalName.range(of: #"^\d{1,3}(?=[\s.\-_)])"#, options: .regularExpression).flatMap { Int(t.item.originalName[$0]) }; add(.no_track, t, n.map { [.track: String($0)] }) }
            if t.cover == nil { add(.no_cover, t) }
            if t.genre.isEmpty { add(.no_genre, t) }
            if let f = fixes(MusicText.isMojibake, MusicText.fixMojibake) { add(.mojibake, t, f) }
            if let f = fixes(MusicText.hasJunk, MusicText.stripJunk) { add(.junk, t, f) }
            if let f = fixes(MusicText.badCase, MusicText.titleCase) { add(.badcase, t, f) }
            if !t.tech.lossless, t.tech.bitrate > 0, t.tech.bitrate < 128, t.tech.codec != "Opus" { add(.low_bitrate, t) }
            if t.item.folder != nil, !t.album.isEmpty, !t.artist.isEmpty {
                let a = Set(MusicText.norm(t.folder.split(separator: "/").suffix(3).joined(separator: " ")).split(separator: " ").filter { $0.count >= 4 }), b = MusicText.norm(t.album + " " + t.artist + " " + t.albumArtist).split(separator: " ").filter { $0.count >= 4 }
                if a.count >= 2, !b.isEmpty, !b.contains(where: a.contains) { add(.meta_mismatch, t) }
            }
        }
        func mode(_ l: [String]) -> String {
            var count: [String: Int] = [:]
            for x in l where !x.isEmpty { count[x, default: 0] += 1 }
            let top: Int = count.values.max() ?? 0
            return count.filter { $0.value == top }.keys.sorted().first ?? ""
        }
        // Importados não têm pasta: para eles o grupo é o próprio álbum.
        for l in Dictionary(grouping: tracks, by: { $0.item.folder == nil ? "@" + MusicText.norm($0.album) : $0.folder }).values where l.count > 1 && !(l[0].item.folder == nil && l[0].album.isEmpty) {
            let albums = Set(l.map(\.album).filter { !$0.isEmpty })
            if albums.count > 1 { let top = mode(l.map(\.album)), same = Set(albums.map(MusicText.norm)).count == 1; for t in l where !t.album.isEmpty && t.album != top { add(.mixed_album, t, same ? [.album: top] : nil) } }
            let who = Set(l.map(\.albumArtist).filter { !$0.isEmpty })
            if who.count > 1 { let top = mode(l.map(\.albumArtist)); for t in l where t.albumArtist != top { add(.mixed_album_artist, t, [.albumArtist: top]) } }
            let years = l.map { $0.year > 0 ? String($0.year) : "" }
            if albums.count <= 1, Set(years.filter { !$0.isEmpty }).count > 1 { let top = mode(years); for t in l where String(t.year) != top { add(.mixed_year, t, [.year: top]) } }
            let numbered = l.filter { $0.track > 0 }
            for g in Dictionary(grouping: numbered, by: { max(1, $0.disc) * 1000 + $0.track }).values where g.count > 1 { g.forEach { add(.dup_track, $0) } }
            for g in Dictionary(grouping: numbered, by: { max(1, $0.disc) }).values { let n = g.map(\.track), top = n.max() ?? 0; if top <= 60, Set(n).count < top, n.count >= 3 { g.forEach { add(.track_gap, $0) }; break } }
        }
        for g in Dictionary(grouping: tracks.filter(\.named), by: { "\(MusicText.norm($0.artist))|\(MusicText.norm($0.title))|\(Int(($0.duration / 3).rounded()))" }).values where g.count > 1 { g.forEach { add(.duplicate, $0) } }
        return Kind.allCases.compactMap { k in out[k].map { (k, $0) } }
    }
}

struct MusicDiagnosticsView: View {
    @Binding var sheet: MusicSheet?
    let music: MusicQueue
    @ObservedObject private var store = MusicStore.shared
    @Environment(\.palette) private var p
    @State private var found: [(MusicDiagnostics.Kind, [MusicDiagnostics.Hit])] = []
    @State private var scanning = true
    @State private var open: Set<MusicDiagnostics.Kind> = []
    var body: some View {
        let hidden = store.ignored.value
        let list = found.map { k, l in (k, l.filter { !hidden.contains(k.rawValue + "|" + $0.track.id.uuidString) }) }.filter { !$0.1.isEmpty }
        let affected = Set(list.flatMap { $0.1.map(\.track.id) }).count, fixable = list.flatMap { $0.1 }.filter { $0.fix != nil }
        List {
            VStack(alignment: .leading, spacing: 10) {
                Text("Verifica toda a sua coleção e aponta faixas com informações faltando, inconsistentes ou suspeitas.").font(.subheadline).foregroundStyle(p.dim)
                if scanning { ProgressView("Analisando metadados…") }
                else if list.isEmpty { Label("Nenhum problema encontrado. Sua coleção está impecável!", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                else { Text(L("{0} problema(s) em {1} faixa(s)", list.reduce(0) { $0 + $1.1.count }, affected)).font(.headline); ProgressView(value: 1 - Double(affected) / Double(max(1, store.tracks.count))) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        if !fixable.isEmpty { Button("Corrigir automaticamente o que for seguro", systemImage: "wand.and.stars") { fix(fixable) }.buttonStyle(.gcpPrimary) }
                        if !list.isEmpty { Button("Limpar lista") { store.ignored.value.formUnion(list.flatMap { k, l in l.map { k.rawValue + "|" + $0.track.id.uuidString } }) }.buttonStyle(.gcp) }
                        if !hidden.isEmpty { Button(L("Mostrar ocultos ({0})", hidden.count)) { store.ignored.value = [] }.buttonStyle(.gcp) }
                    }
                }
                Toggle("Gravar também nos arquivos", isOn: .store(store.prefs, \.writeFiles)).font(.subheadline)
            }.listRowBackground(Color.clear)
            ForEach(list, id: \.0) { k, l in
                DisclosureGroup(isExpanded: Binding(get: { open.contains(k) }, set: { if $0 { open.insert(k) } else { open.remove(k) } })) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            if l.contains(where: { $0.fix != nil }) { Button("Corrigir") { fix(l.filter { $0.fix != nil }) }.buttonStyle(.gcpPrimary) }
                            Button("Abrir no editor") { sheet = .tags(l.map(\.track)) }.buttonStyle(.gcp)
                            if [.no_album, .no_year, .no_genre, .meta_mismatch, .mixed_album].contains(k) { Button("Buscar álbum na internet") { sheet = .search(l.map(\.track)) }.buttonStyle(.gcp) }
                            if k == .no_cover { Button("Baixar capa e dados") { MusicActions.fetchCovers(l.map(\.track)) }.buttonStyle(.gcp) }
                            Button("Concluído") { hide(k, l) }.buttonStyle(.gcp)
                        }
                    }
                    ForEach(l.prefix(200), id: \.track.id) { h in
                        HStack {
                            VStack(alignment: .leading) { Text(h.track.title).lineLimit(1); Text([h.track.artist, h.track.album, h.track.folder].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim).lineLimit(1) }
                            Spacer()
                            MusicIconButton("Tocar agora", "play") { music.start([h.track]) }
                            MusicIconButton("Abrir no editor", "pencil") { sheet = .tags([h.track]) }
                            MusicIconButton("Marcar como resolvido e tirar da lista", "checkmark") { hide(k, [h]) }
                        }
                    }
                    if l.count > 200 { Text("+\(l.count - 200)").foregroundStyle(p.dim) }
                } label: {
                    HStack { Text(k.high ? "Importante" : "Sugestão").font(.caption2.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(k.high ? Color.orange.opacity(0.3) : p.surface, in: Capsule()); Text(LocalizedStringKey(k.name)); Spacer(); Text("\(l.count)").foregroundStyle(p.dim) }.frame(minHeight: 44)
                }.listRowBackground(p.surface.opacity(0.4))
            }
        }.scrollContentBackground(.hidden)
        .task(id: store.stamp) {
            let t = store.tracks
            let r = await Task.detached(priority: .userInitiated) { MusicDiagnostics.scan(t) }.value
            if !Task.isCancelled { found = r; scanning = false }
        }
    }
    private func hide(_ k: MusicDiagnostics.Kind, _ l: [MusicDiagnostics.Hit]) { store.ignored.value.formUnion(l.map { k.rawValue + "|" + $0.track.id.uuidString }) }
    private func fix(_ l: [MusicDiagnostics.Hit]) {
        var m: [UUID: MusicStore.TagEdit] = [:]
        for h in l { guard let f = h.fix else { continue }; var e = m[h.track.id] ?? .init(item: h.track.item, patch: AudioTagPatch()); e.patch.fields.merge(f) { a, _ in a }; m[h.track.id] = e }
        MusicTagSaver.save(Array(m.values), message: L("{0} correção(ões) aplicada(s)", m.count)) {}
    }
}
