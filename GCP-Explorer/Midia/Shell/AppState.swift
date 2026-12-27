import SwiftUI

enum LibrarySection: Hashable {
    case all, recent, days, map, people, music, storage, trash, downloads
    case type(TypeFilter), album(UUID), folder(UUID)
}
enum TypeFilter: String, CaseIterable, Identifiable, Hashable {
    case photo, video, audio, raw, gif, screenshot
    var id: Self { self }
    var label: String {
        switch self { case .photo: "Fotos"; case .video: "Vídeos"; case .audio: "Músicas"; case .raw: "RAW"; case .gif: "GIFs"; case .screenshot: "Capturas de tela" }
    }
    var icon: String {
        switch self { case .photo: "photo"; case .video: "video"; case .audio: "music.note"; case .raw: "camera.aperture"; case .gif: "square.stack.3d.forward.dottedline"; case .screenshot: "iphone" }
    }
    var color: Color {
        switch self { case .photo: Color(hex: 0x8b9cff); case .video: Color(hex: 0xff9f0a); case .audio: Color(hex: 0x30d158); case .raw: Color(hex: 0xffd60a); case .gif: Color(hex: 0xbf5af2); case .screenshot: Color(hex: 0x64d2ff) }
    }
    static func of(_ i: MediaItem) -> TypeFilter {
        switch i.kind {
        case .video: return .video
        case .audio: return .audio
        case .photo: return i.isRaw ? .raw : i.isAnimated ? .gif : i.isScreenshot ? .screenshot : .photo
        }
    }
}

struct GalleryFilter: Equatable {
    var text = ""
    var stars = 0
    var flag: String = "" // "", pick, reject, unflagged
    var label: ColorLabel?
    var kind: TypeFilter?
    var month: String?
    var person: UUID?
    var place: Set<UUID>?
    var active: Bool { self != GalleryFilter() }
}

enum GallerySort: String, CaseIterable, Identifiable {
    case date = "Data", name = "Nome", size = "Tamanho", stars = "Estrelas"
    var id: Self { self }
}

/// Ferramentas abertas em tela cheia ou folha.
enum Tool: Identifiable {
    case converter([MediaItem]), audioStudio(MediaItem?), collage([MediaItem]), qr, print([MediaItem]), contactSheet([MediaItem])
    case organizer, assistant, settings, slideshow([MediaItem], Int), catalogs([MediaItem]), info(MediaItem), separate(MediaItem?), tuner
    case share([URL]), edit(MediaItem), permissions, audioFile(URL)
    var id: String { String(describing: self).prefix(24) + "" }
    var fullScreen: Bool {
        switch self { case .audioStudio, .audioFile, .collage, .slideshow, .edit, .converter, .print, .contactSheet, .separate: true; default: false }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    enum Tab: Hashable { case library, music, film, tools }
    @Published var tab: Tab = .library
    /// Player de música em tela cheia.
    @Published var showPlayer = false
    @Published var section: LibrarySection = .all { didSet { if section != oldValue { selection = []; filter.month = nil; filter.person = nil; filter.place = nil } } }
    @Published var filter = GalleryFilter()
    @Published var selection: Set<UUID> = []
    @Published var selecting = false
    /// Itens visíveis na galeria, na ordem da tela.
    @Published var visible: [MediaItem] = []
    @Published var viewing: MediaItem? { didSet { if viewing == nil { loose = [] } } }
    /// Mídias da pasta aberta no Explorer, para passar de uma para outra.
    @Published var loose: [MediaItem] = []
    @Published var tool: Tool?
    @Published var undoRemoval: [TrashEntry] = []

    var selectedItems: [MediaItem] { visible.filter { selection.contains($0.id) } + selection.subtracting(visible.map(\.id)).compactMap { MediaLibrary.shared.item($0) } }

    func go(_ s: LibrarySection) {
        viewing = nil
        switch s {
        case .music: tab = .music
        default: tab = .library; section = s
        }
    }

    func open(_ item: MediaItem) {
        if item.kind == .audio { play([item], from: item) } else { viewing = item }
    }
    /// Mídia aberta de fora (Arquivos, Compartilhar): fecha o que estiver por cima e mostra o item.
    /// Ferramentas abertas podem ter trabalho em andamento: espera a pessoa fechar.
    func openExternal(_ item: MediaItem) {
        external?.cancel()
        external = Task {
            // Telas sem trabalho em andamento podem fechar sozinhas.
            switch tool { case .permissions, .settings, .info, .catalogs, .slideshow: tool = nil; try? await Task.sleep(for: .milliseconds(700)); default: break }
            if tool != nil { Busy.shared.say(L("Importado. Abre quando você fechar esta tela.")) }
            while tool != nil { try? await Task.sleep(for: .milliseconds(300)); if Task.isCancelled { return } }
            if item.kind == .audio ? viewing != nil : showPlayer {
                viewing = nil; showPlayer = false
                try? await Task.sleep(for: .milliseconds(700)); if Task.isCancelled { return }
            }
            if item.kind == .audio { play([item], from: item); showPlayer = true } else { viewing = item }
        }
    }
    private var external: Task<Void, Never>?
    func play(_ items: [MediaItem], from: MediaItem) {
        let entries = items.filter { $0.kind == .audio }.map { MusicQueue.Entry(item: $0, url: MediaLibrary.shared.file(for: $0)) }
        guard let first = entries.first(where: { $0.id == from.id }) else { return }
        do { try MusicQueue.shared.start(entries, from: first) } catch { MediaLibrary.shared.error = error.localizedDescription }
    }

    func remove(_ items: [MediaItem]) {
        undoRemoval = MediaLibrary.shared.remove(items)
        selection.subtract(undoRemoval.map(\.id))
        if let v = viewing, undoRemoval.contains(where: { $0.id == v.id }) { viewing = nil }
        let ids = undoRemoval.map(\.id)
        Task {
            try? await Task.sleep(for: .seconds(8))
            if undoRemoval.map(\.id) == ids { undoRemoval = [] }
        }
    }
    func undoRemove() { MediaLibrary.shared.restore(undoRemoval); undoRemoval = [] }

    /// Arquivos com o nome original (os internos têm nome de UUID), prontos para compartilhar.
    func share(_ items: [MediaItem]) {
        do {
            let dir = URL.temporaryDirectory.appendingPathComponent("share-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var urls: [URL] = []
            for (n, i) in items.enumerated() {
                var out = dir.appendingPathComponent(i.originalName)
                if FileManager.default.fileExists(atPath: out.path) { out = dir.appendingPathComponent("\(n + 1)-" + i.originalName) }
                let src = MediaLibrary.shared.file(for: i)
                do { try FileManager.default.linkItem(at: src, to: out) } catch { try FileManager.default.copyItem(at: src, to: out) }
                urls.append(out)
            }
            tool = .share(urls)
        } catch { MediaLibrary.shared.error = error.localizedDescription }
    }

    func list(for s: LibrarySection, library: MediaLibrary) -> [MediaItem] {
        switch s {
        case .recent:
            return Array(library.items.sorted { (library.details(for: $0).importedAt ?? .distantPast) > (library.details(for: $1).importedAt ?? .distantPast) }.prefix(60))
        case .type(let t):
            return library.items.filter { t == .audio ? $0.kind == .audio : t == .video ? $0.kind == .video : TypeFilter.of($0) == t }
        case .album(let id): return library.items.filter { library.catalog.details[$0.id]?.albumIDs.contains(id) == true }
        case .folder(let id): return library.items.filter { $0.folder == id }
        default: return library.items
        }
    }

    func title(_ s: LibrarySection, library: MediaLibrary) -> String {
        switch s {
        case .all: L("Todas as mídias")
        case .recent: L("Recentes")
        case .days: L("Linha do tempo")
        case .map: L("Mapa")
        case .people: L("Pessoas")
        case .music: L("Músicas")
        case .storage: L("Armazenamento")
        case .trash: L("Lixeira")
        case .downloads: L("Baixar e Separar")
        case .type(let t): L(t.label)
        case .album(let id): library.catalog.albums.first { $0.id == id }?.name ?? L("Catálogo")
        case .folder(let id): library.catalog.folders.first { $0.id == id }?.name ?? L("Pasta")
        }
    }

    static func passes(_ item: MediaItem, _ d: MediaDetails, _ f: GalleryFilter, persons: [UUID: Person]) -> Bool {
        if f.stars > 0 && d.stars < f.stars { return false }
        switch f.flag {
        case "pick": if d.flag != .pick { return false }
        case "reject": if d.flag != .reject { return false }
        case "unflagged": if d.flag != nil { return false }
        default: break
        }
        if let l = f.label, d.label != l { return false }
        if let k = f.kind, TypeFilter.of(item) != k { return false }
        if let p = f.person, !d.faces.contains(where: { $0.person == p }) { return false }
        if let ids = f.place, !ids.contains(item.id) { return false }
        if let m = f.month, !Self.dayKey(d.recordedAt ?? d.importedAt).hasPrefix(m) { return false }
        if !f.text.isEmpty {
            var fields: [String] = [item.originalName, d.caption] + d.people
            for face in d.faces { if let p = persons[face.person] { fields.append(p.name); fields += p.tags } }
            if let t = d.tags { fields += [t.title, t.artist, t.album, t.genre].compactMap { $0 } }
            if !fields.contains(where: { $0.localizedStandardContains(f.text) }) { return false }
        }
        return true
    }
    static func dayKey(_ date: Date?) -> String {
        guard let date else { return "" }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    /// "2026", "2026-12" ou "2026-12-26" no idioma do app.
    static func dayLabel(_ key: String) -> String {
        guard !key.isEmpty else { return L("Sem data") }
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count > 1, let date = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p.count > 2 ? p[2] : 1)) else { return key }
        let style: Date.FormatStyle = p.count > 2 ? .dateTime.day().month(.abbreviated).year() : .dateTime.month(.wide).year()
        let s = date.formatted(style.locale(AppLanguage.locale))
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
