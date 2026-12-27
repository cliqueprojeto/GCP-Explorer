import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// Capa da faixa, do cache de miniaturas.
struct MusicCover: View {
    let key: String?
    var size: CGFloat?
    var symbol = "music.note"
    @Environment(\.palette) private var p
    @State private var image: UIImage?
    var body: some View {
        let small = (size ?? 999) <= 64
        ZStack {
            Rectangle().fill(p.surface)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: symbol).font(.system(size: (size ?? 160) * 0.34)).foregroundStyle(p.dim) }
        }
        .frame(width: size, height: size).aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: small ? 6 : 12))
        .accessibilityHidden(true)
        .task(id: key) {
            guard let key else { image = nil; return }
            image = MusicStore.shared.cachedCover(key, small: small)
            if image == nil { image = await MusicStore.shared.cover(key, small: small) }
        }
    }
}

struct MusicStars: View {
    let value: Int
    var action: ((Int) -> Void)?
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: action == nil ? 1 : 0) {
            ForEach(1...5, id: \.self) { i in
                let star = Image(systemName: i <= value ? "star.fill" : "star").foregroundStyle(i <= value ? p.accent : p.dim.opacity(0.5))
                if let action {
                    Button { action(i == value ? 0 : i) } label: { star.frame(width: 40, height: 40).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel(Text(L("Avaliar") + " \(i)"))
                } else { star.font(.system(size: 9)) }
            }
        }
        .accessibilityElement(children: action == nil ? .ignore : .contain)
        .accessibilityLabel(Text(L("Avaliação") + " \(value)"))
    }
}

/// Escolha da saída (AirPlay, Bluetooth, USB), do próprio sistema.
struct RoutePickerButton: UIViewRepresentable {
    @Environment(\.palette) private var p
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        v.accessibilityLabel = L("Saída de áudio")
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) { v.tintColor = UIColor(p.text); v.activeTintColor = UIColor(p.accent) }
}

/// Espectro em tempo real do que está saindo.
struct MusicSpectrum: View {
    @ObservedObject var music: MusicQueue
    var bars = 40
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !music.playing || still)) { _ in
            let v = music.spectrum(bars)
            Canvas { c, size in
                let w = size.width / CGFloat(bars)
                for i in 0..<bars {
                    let h = max(2, CGFloat(i < v.count ? v[i] : 0) * size.height)
                    c.fill(Path(roundedRect: CGRect(x: CGFloat(i) * w + 1, y: size.height - h, width: max(1, w - 2), height: h), cornerRadius: 1.5), with: .color(p.accent.opacity(0.35 + 0.65 * Double(h / size.height))))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MusicIconButton: View {
    let title: String, icon: String
    var on = false, size: CGFloat = 17
    let action: () -> Void
    @Environment(\.palette) private var p
    init(_ title: String, _ icon: String, on: Bool = false, size: CGFloat = 17, action: @escaping () -> Void) { self.title = title; self.icon = icon; self.on = on; self.size = size; self.action = action }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                .foregroundStyle(on ? p.accent : p.text)
        }
        .buttonStyle(.plain).accessibilityLabel(Text(L(title))).accessibilityAddTraits(on ? .isSelected : []).help(Text(L(title)))
    }
}

struct MusicTrackRow: View {
    let track: MusicTrack
    var current = false, playing = false, number = false, selected: Bool? = nil, showCover = true
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 12) {
            if let selected { Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(selected ? p.accent : p.dim) }
            if number { Text(track.track > 0 ? "\(track.track)" : "–").font(.subheadline.monospacedDigit()).foregroundStyle(p.dim).frame(width: 28) }
            else if showCover { MusicCover(key: track.cover, size: 44) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if current { Image(systemName: playing ? "speaker.wave.2.fill" : "speaker.fill").font(.caption).foregroundStyle(p.accent) }
                    Text(track.title).font(.body.weight(current ? .semibold : .regular)).foregroundStyle(current ? p.accent : p.text).lineLimit(1)
                }
                Text(track.album.isEmpty ? track.artistName : track.artistName + " · " + track.album).font(.caption).foregroundStyle(p.dim).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let l = track.label { Circle().fill(Color(hex: l.hex)).frame(width: 9, height: 9).accessibilityLabel(Text(L(l.name))) }
            if track.favorite { Image(systemName: "heart.fill").font(.caption).foregroundStyle(p.accent).accessibilityLabel(Text("Favorita")) }
            VStack(alignment: .trailing, spacing: 2) {
                Text(track.duration > 0 ? MusicText.time(track.duration) : "").font(.caption.monospacedDigit()).foregroundStyle(p.dim)
                if track.stars > 0 { MusicStars(value: track.stars) } else { Text(track.quality).font(.system(size: 9)).foregroundStyle(track.hires ? p.accent : p.dim) }
            }
        }
        .frame(minHeight: 48).contentShape(Rectangle())
    }
}

/// O que uma folha aberta a partir de faixas mostra.
enum MusicSheet: Identifiable {
    case tags([MusicTrack]), search([MusicTrack]), rename([MusicTrack]), album([MusicTrack]), lyrics(MusicTrack), stems(MusicTrack), share([URL]), tuner
    var id: String {
        switch self {
        case .tags(let t): "tags\(t.count)"
        case .search: "search"
        case .rename: "rename"
        case .album: "album"
        case .lyrics(let t): "lyr\(t.id)"
        case .stems(let t): "stems\(t.id)"
        case .share: "share"
        case .tuner: "tuner"
        }
    }
    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .tags(let t): TagEditorView(tracks: t)
        case .search(let t): AlbumSearchView(tracks: t)
        case .rename(let t): MusicRenamerView(tracks: t)
        case .album(let t): MoveAlbumView(tracks: t)
        case .lyrics(let t): LyricsSearchView(track: t)
        case .stems(let t): NavigationStack { VocalSeparationView(item: t.item, library: .shared).toolbar { MusicCloseButton() } }
        case .share(let u): ShareSheet(items: u)
        case .tuner: NavigationStack { TunerView().toolbar { MusicCloseButton() } }
        }
    }
}
struct MusicCloseButton: ToolbarContent {
    @Environment(\.dismiss) private var dismiss
    var body: some ToolbarContent { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
}

/// Ações de uma ou várias faixas, iguais no menu de contexto, na seleção e no player.
struct MusicTrackActions: View {
    let tracks: [MusicTrack]
    let music: MusicQueue
    @Binding var sheet: MusicSheet?
    var playlist: UUID?
    var openAlbum: ((MusicTrack) -> Void)?
    var openArtist: ((MusicTrack) -> Void)?
    var newPlaylist: ([UUID]) -> Void
    @ObservedObject private var store = MusicStore.shared

    private var ids: [UUID] { tracks.map(\.id) }
    private var items: [MediaItem] { tracks.map(\.item) }
    var body: some View {
        Button("Tocar agora", systemImage: "play") { music.start(tracks) }
        Button("Tocar em seguida", systemImage: "text.line.first.and.arrowtriangle.forward") { music.playNext(items) }
        Button("Adicionar à fila", systemImage: "text.append") { music.enqueue(items) }
        Menu("Adicionar à playlist", systemImage: "music.note.list") {
            Button("Nova playlist com a seleção…", systemImage: "plus") { newPlaylist(ids) }
            ForEach(store.playlists.value) { l in Button(l.name) { store.add(ids, to: l.id) } }
        }
        if let playlist {
            Button("Remover da playlist", systemImage: "minus.circle") {
                guard let i = store.playlists.value.firstIndex(where: { $0.id == playlist }) else { return }
                let gone = Set(ids)
                store.playlists.value[i].items.removeAll { gone.contains($0) }
            }
        }
        Divider()
        let fav = tracks.allSatisfy(\.favorite)
        Button(fav ? "Remover das favoritas" : "Favorita", systemImage: fav ? "heart.slash" : "heart") { store.toggleFavorite(ids) }
        Menu("Avaliar", systemImage: "star") {
            ForEach(0...5, id: \.self) { n in Button(n == 0 ? "–" : String(repeating: "★", count: n)) { store.rate(ids, n) } }
        }
        Menu("Etiqueta de cor", systemImage: "tag") {
            Button("Nenhuma") { store.label(ids, nil) }
            ForEach(ColorLabel.allCases) { l in Button(LocalizedStringKey(l.name)) { store.label(ids, l) } }
        }
        Divider()
        if let t = tracks.first, tracks.count == 1 {
            if let openAlbum, !t.album.isEmpty { Button("Abrir álbum", systemImage: "square.stack") { openAlbum(t) } }
            if let openArtist, !t.artist.isEmpty { Button("Ver artista", systemImage: "music.mic") { openArtist(t) } }
            Button("Pesquisar letra", systemImage: "quote.bubble") { sheet = .lyrics(t) }
            Button("Separar voz e instrumental", systemImage: "waveform.path.badge.minus") { sheet = .stems(t) }
        }
        Button("Editor de tags", systemImage: "tag.square") { sheet = .tags(tracks) }
        Button("Buscar álbum na internet", systemImage: "globe") { sheet = .search(tracks) }
        Button("Baixar capa e dados", systemImage: "photo.badge.arrow.down") { MusicActions.fetchCovers(tracks) }
        Button("Mover para outro álbum", systemImage: "square.stack.3d.up") { sheet = .album(tracks) }
        Button("Renomear arquivos", systemImage: "character.cursor.ibeam") { sheet = .rename(tracks) }
        Button("Reler tags do arquivo", systemImage: "arrow.clockwise") { MusicActions.reread(tracks) }
        Button("Compartilhar", systemImage: "square.and.arrow.up") { MusicActions.share(tracks) { sheet = .share($0) } }
        Button("Excluir", systemImage: "trash", role: .destructive) { MusicActions.delete(tracks, music) }
    }
}

@MainActor
enum MusicActions {
    static func reread(_ t: [MusicTrack]) {
        Busy.shared.run("Relendo tags…") {
            for (n, x) in t.enumerated() { try Task.checkCancellation(); await MusicStore.shared.reread(x.item); Busy.shared.progress = Double(n + 1) / Double(t.count) }
        }
    }
    /// Copia para uma pasta temporária com o nome mostrado (o arquivo interno usa um código).
    static func share(_ t: [MusicTrack], _ done: @escaping ([URL]) -> Void) {
        let files = t.map { (MediaLibrary.shared.file(for: $0.item), $0.item.originalName) }
        Busy.shared.run("Preparando arquivos…") {
            done(try await Task.detached {
                let dir = URL.temporaryDirectory.appendingPathComponent("share-" + UUID().uuidString)
                var out: [URL] = []
                for (n, f) in files.enumerated() {
                    let d = dir.appendingPathComponent("\(n)")
                    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                    let u = d.appendingPathComponent(f.1)
                    try FileManager.default.copyItem(at: f.0, to: u)
                    out.append(u)
                }
                return out
            }.value)
        }
    }
    static func shareText(_ text: String, name: String) throws -> URL {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
        try Data(text.utf8).write(to: u)
        return u
    }
    static func readText(_ url: URL) throws -> String {
        let ok = url.startAccessingSecurityScopedResource(); defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let d = try Data(contentsOf: url)
        guard d.count < 4 << 20, let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .utf16) ?? String(data: d, encoding: .isoLatin1) else { throw MusicStoreError.noText }
        return s
    }
    static func delete(_ t: [MusicTrack], _ music: MusicQueue) {
        let ids = Set(t.map(\.id))
        for e in music.queue where ids.contains(e.id) { music.remove(e) }
        let gone = MediaLibrary.shared.remove(t.map(\.item))
        if !gone.isEmpty { Busy.shared.say(L("{0} faixa(s) na Lixeira do app", gone.count)) }
    }
    /// Capas (e álbum/ano/gênero que faltarem), um pedido por álbum, só com correspondência confiável.
    static func fetchCovers(_ tracks: [MusicTrack]) {
        let groups = Dictionary(grouping: tracks.filter { $0.named && !$0.artist.isEmpty }) { MusicText.norm($0.groupArtist) + "|" + MusicText.norm($0.album.isEmpty ? $0.title : $0.album) }
        guard !groups.isEmpty else { Busy.shared.say(L("Preencha artista e álbum para buscar a capa certa.")); return }
        let store = MusicStore.shared
        Busy.shared.run("Pesquisando na internet…") {
            var done = 0, n = 0, failure: Error?
            for g in groups.values {
                try Task.checkCancellation()
                guard let t = g.first else { continue }
                do {
                    if let (data, r) = try await MusicNet.cover(artist: t.albumArtist.isEmpty ? t.artist : t.albumArtist, album: t.album, title: t.title) {
                        let edits = g.map { x -> MusicStore.TagEdit in
                            var p = AudioTagPatch(); p.cover = .set(data)
                            if x.album.isEmpty == false {
                                if x.year == 0, !r.year.isEmpty { p.fields[.year] = r.year }
                                if x.genre.isEmpty, !r.genre.isEmpty { p.fields[.genre] = r.genre }
                            }
                            return .init(item: x.item, patch: p)
                        }
                        _ = try await store.save(edits, writeFiles: false)
                        done += g.count
                    }
                } catch is CancellationError { throw CancellationError() } catch { failure = error }
                n += 1; Busy.shared.progress = Double(n) / Double(groups.count)
            }
            if done == 0, let failure { throw failure }
            Busy.shared.say(done > 0 ? L("Metadados e capas atualizados em {0} faixa(s)", done) : L("Nenhuma correspondência confiável encontrada para esta faixa."))
        }
    }
}

/// Barra do player, para ficar no rodapé de todas as telas.
struct MiniPlayerBar: View {
    @ObservedObject var music: MusicQueue
    let openPlayer: () -> Void
    @Environment(\.palette) private var p
    @AppStorage("music.bar.hidden") private var hidden = false
    var body: some View {
        if let t = music.track {
            if hidden {
                HStack { Spacer(); MusicIconButton("Expandir o player", "chevron.up") { hidden = false }.background(p.surface, in: Circle()) }.padding(.horizontal, 12)
            } else {
                VStack(spacing: 0) {
                    MiniProgress(clock: music.clock, duration: music.duration)
                    HStack(spacing: 4) {
                        Button(action: openPlayer) {
                            HStack(spacing: 10) {
                                MusicCover(key: t.cover, size: 44)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(t.artistName).font(.caption).foregroundStyle(p.dim).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityHint(Text("Expandir Player Premium"))
                        Group {
                            HStack(spacing: 0) { transport; MusicIconButton("Recolher o player", "chevron.down") { hidden = true }; MusicIconButton("Fechar o player (para a música)", "xmark", size: 14) { music.stop() } }
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 6)
                }
                .background(p.panel)
            }
        }
    }
    @ViewBuilder private var transport: some View {
        MusicIconButton("Anterior", "backward.fill", size: 15) { music.previous() }
        if music.loading { ProgressView().frame(width: 44, height: 44) }
        else { MusicIconButton(music.playing ? "Pausar" : "Tocar", music.playing ? "pause.fill" : "play.fill", size: 21) { try? music.toggle() } }
        MusicIconButton("Próxima", "forward.fill", size: 15) { music.next() }
    }
    private struct MiniProgress: View {
        @ObservedObject var clock: MusicClock
        let duration: Double
        @Environment(\.palette) private var p
        var body: some View {
            GeometryReader { g in Rectangle().fill(p.accent).frame(width: g.size.width * CGFloat(duration > 0 ? min(1, clock.position / duration) : 0)) }
                .frame(height: 2).background(p.text.opacity(0.1)).accessibilityHidden(true)
        }
    }
}
