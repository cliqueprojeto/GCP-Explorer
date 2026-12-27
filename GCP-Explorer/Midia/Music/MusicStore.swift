import Combine
import CryptoKit
import SwiftUI
import UIKit

/// O que foi lido de cada arquivo.
struct TrackInfo: Codable, Equatable {
    var version = 0, modified = 0.0, size = 0
    var title = "", artist = "", album = "", albumArtist = "", genre = "", year = "", track = "", trackTotal = "", disc = "", discTotal = ""
    var composer = "", comment = "", lyrics = ""
    var rg = AudioReplayGain()
    var tech = AudioTech()
    var cover: String?
    var failed: Bool?
}
/// Campos editáveis que o TrackTags do catálogo não tem.
struct TrackExtra: Codable, Equatable {
    var composer: String?, comment: String?, trackTotal: String?
    /// nil = a do arquivo; "" = sem capa.
    var cover: String?
}
struct TrackStats: Codable, Equatable { var plays = 0; var last: Date? }

struct LyricsDoc: Codable, Equatable {
    var synced = "", plain = "", offset = 0.0
    var translations: [String: [String]] = [:]
    var lines: [LyricLine] { synced.isEmpty ? [] : LyricText.parse(synced) }
    var plainLines: [String] { ChordTheory.lines(plain.trimmingCharacters(in: .newlines)) }
    var isEmpty: Bool { synced.isEmpty && plain.isEmpty }
}
struct ChordDoc: Codable, Equatable {
    var text = ""
    var shift = 0, capo = 0, simplified = false, columns = false, lefty = false, font = 15.0, speed = 30.0, follow = false
    var instrument = "guitar"
    /// Posição escolhida por "instrumento|acorde".
    var shapes: [String: [Int]] = [:]
}
struct MusicPlaylist: Codable, Identifiable, Equatable { var id = UUID(); var name: String; var items: [UUID] = [] }

struct MusicPrefs: Codable, Equatable {
    enum Gain: String, Codable, CaseIterable { case off, track, album }
    enum Repeat: String, Codable { case off, all, one }
    var volume = 0.9, eqOn = false, eq = [Double](repeating: 0, count: 10), karaoke = KaraokeParams()
    var hifi = false, gapless = true, crossfade = 0.0, gain = Gain.off
    var tempo = 1.0, semitones = 0.0
    var shuffle = false, repeats = Repeat.off
    var autoLyrics = true, translateTo = "pt", writeFiles = false
    var tuner = TunerPrefs()
    struct TunerPrefs: Codable, Equatable { var instrument = "guitar", tuning = "standard", tone = TunerDSP.Tone.acoustic, a4 = 440.0, auto = true }
    var dsp: MusicDSPSettings { MusicDSPSettings(volume: Float(volume), eqOn: eqOn, eq: eq, karaoke: karaoke, hifi: hifi) }
}
struct MusicQueueState: Codable, Equatable { var items: [UUID] = [], original: [UUID] = [], index = 0, position = 0.0 }

/// Faixa com os dados que valem: edição do usuário por cima do que está no arquivo.
struct MusicTrack: Identifiable, Hashable {
    let item: MediaItem
    var id: UUID { item.id }
    var title = "", artist = "", album = "", albumArtist = "", genre = "", composer = "", comment = ""
    var year = 0, track = 0, trackTotal = 0, disc = 0
    var duration = 0.0, stars = 0, favorite = false, rejected = false, label: ColorLabel?
    var plays = 0, last: Date?, added: Date?, cover: String?, tech = AudioTech(), rg = AudioReplayGain()
    var folder = "", named = false
    /// Chave de busca sem acentos.
    var search = ""
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.search == b.search && a.stars == b.stars && a.favorite == b.favorite && a.label == b.label && a.plays == b.plays && a.cover == b.cover && a.track == b.track && a.disc == b.disc && a.year == b.year && a.duration == b.duration && a.title == b.title && a.artist == b.artist && a.album == b.album && a.genre == b.genre && a.rejected == b.rejected && a.composer == b.composer && a.comment == b.comment && a.albumArtist == b.albumArtist }
    func hash(into h: inout Hasher) { h.combine(id) }

    var artistName: String { artist.isEmpty ? L("Artista desconhecido") : artist }
    var albumName: String { album.isEmpty ? L("Álbum desconhecido") : album }
    var groupArtist: String { albumArtist.isEmpty ? artistName : albumArtist }
    var hires: Bool { tech.lossless && (tech.sampleRate > 48000 || tech.bitDepth > 16) }
    var quality: String {
        var p = [tech.codec.isEmpty ? item.ext.uppercased() : tech.codec]
        if tech.lossless { if tech.bitDepth > 0 { p.append("\(tech.bitDepth)/\(MusicTrack.khz(tech.sampleRate))") } } else if tech.bitrate > 0 { p.append("\(tech.bitrate) kbps") }
        return p.joined(separator: " ")
    }
    static func khz(_ r: Double) -> String { r.truncatingRemainder(dividingBy: 1000) == 0 ? String(Int(r / 1000)) : String(format: "%.1f", r / 1000) }
    var song: MusicText.Song { .init(title: title, artist: artist, duration: duration) }
}

/// Dados de música do app: índice de tags, capas, listas, estatísticas, letras e cifras.
@MainActor
final class MusicStore: ObservableObject {
    static let shared = MusicStore()
    let library = MediaLibrary.shared

    @Published private(set) var tracks: [MusicTrack] = []
    /// Cresce a cada mudança em `tracks`.
    private(set) var stamp = 0
    /// (lidas, total) enquanto o índice é montado.
    @Published private(set) var indexing: (Int, Int)?
    let prefs = JSONStore<MusicPrefs>("music-prefs.json", default: .init())
    let playlists = JSONStore<[MusicPlaylist]>("music-playlists.json", default: [])
    let stats = JSONStore<[UUID: TrackStats]>("music-stats.json", default: [:])
    let lyrics = JSONStore<[UUID: LyricsDoc]>("music-lyrics.json", default: [:])
    let chords = JSONStore<[UUID: ChordDoc]>("music-chords.json", default: [:])
    let extras = JSONStore<[UUID: TrackExtra]>("music-extras.json", default: [:])
    let ignored = JSONStore<Set<String>>("music-diagnostics.json", default: [])
    let queueState = JSONStore<MusicQueueState>("music-queue.json", default: .init())
    private let index = JSONStore<[UUID: TrackInfo]>("music-index.json", default: [:])

    nonisolated private static let version = 1
    private var byID: [UUID: MusicTrack] = [:]
    private var bag: Set<AnyCancellable> = []
    private var scan: Task<Void, Never>?
    private var attempted: Set<UUID> = []
    private let coverDir: URL
    private let thumbs = NSCache<NSString, UIImage>()

    private init() {
        coverDir = MediaLibrary.shared.dataFile("MusicCovers")
        try? FileManager.default.createDirectory(at: coverDir, withIntermediateDirectories: true)
        thumbs.totalCostLimit = 60 << 20
        rebuild()
        // Junta rajadas de alterações numa só reconstrução.
        let changes: [AnyPublisher<Void, Never>] = [library.$items.map { _ in }.eraseToAnyPublisher(), library.$catalog.map { _ in }.eraseToAnyPublisher(),
            index.$value.map { _ in }.eraseToAnyPublisher(), stats.$value.map { _ in }.eraseToAnyPublisher(), extras.$value.map { _ in }.eraseToAnyPublisher()]
        Publishers.MergeMany(changes).debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.rebuild(); self?.startIndexing() }.store(in: &bag)
        for p in [prefs.objectWillChange, playlists.objectWillChange, lyrics.objectWillChange, chords.objectWillChange, ignored.objectWillChange] {
            p.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        }
    }

    // MARK: Faixas

    func track(_ id: UUID) -> MusicTrack? { byID[id] }
    func track(for item: MediaItem) -> MusicTrack { byID[item.id] ?? make(item) }
    func info(_ id: UUID) -> TrackInfo? { index.value[id] }

    private func make(_ item: MediaItem) -> MusicTrack {
        let i = index.value[item.id] ?? TrackInfo(), d = library.catalog.details[item.id], t = d?.tags, x = extras.value[item.id]
        var m = MusicTrack(item: item)
        let own = t?.title ?? i.title
        m.named = !own.isEmpty
        m.title = own.isEmpty ? (item.originalName as NSString).deletingPathExtension : own
        m.artist = t?.artist ?? i.artist; m.album = t?.album ?? i.album; m.albumArtist = t?.albumArtist ?? i.albumArtist
        m.genre = t?.genre ?? i.genre; m.year = t?.year ?? Int(i.year) ?? 0; m.track = t?.track ?? Int(i.track) ?? 0; m.disc = t?.disc ?? Int(i.disc) ?? 0
        m.composer = x?.composer ?? i.composer; m.comment = x?.comment ?? i.comment; m.trackTotal = Int(x?.trackTotal ?? i.trackTotal) ?? 0
        m.cover = x?.cover ?? i.cover; if m.cover == "" { m.cover = nil }
        m.duration = i.tech.duration; m.tech = i.tech; m.rg = i.rg
        m.stars = d?.stars ?? 0; m.favorite = d?.flag == .pick; m.rejected = d?.flag == .reject; m.label = d?.label; m.added = d?.importedAt
        if let s = stats.value[item.id] { m.plays = s.plays; m.last = s.last }
        if let f = item.folder, let p = item.path {
            let name = library.catalog.folders.first { $0.id == f }?.name ?? ""
            m.folder = ([name] + (p as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)).joined(separator: "/")
        } else { m.folder = L("Importadas") }
        m.search = [m.title, m.artist, m.album, m.albumArtist, m.genre, m.year > 0 ? String(m.year) : "", m.composer, item.originalName].joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return m
    }
    private func rebuild() {
        let list = library.items.filter { $0.kind == .audio }.map(make)
        byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if list != tracks { tracks = list; stamp += 1 }
    }

    // MARK: Índice

    func startIndexing() {
        guard scan == nil else { return }
        let todo = library.items.filter { $0.kind == .audio && index.value[$0.id]?.version != Self.version && !attempted.contains($0.id) }
        guard !todo.isEmpty else { return }
        attempted.formUnion(todo.map(\.id))
        let jobs = todo.map { ($0.id, library.file(for: $0)) }, dir = coverDir, thumbs = library.dataFile("DownloadThumbs")
        scan = Task { [weak self] in
            var batch: [UUID: TrackInfo] = [:], n = 0
            for (id, url) in jobs {
                let info = await Task.detached(priority: .utility) { await Self.read(url, covers: dir, art: thumbs.appendingPathComponent(id.uuidString + ".jpg")) }.value
                batch[id] = info; n += 1
                if batch.count >= 25 || n == jobs.count {
                    guard let self else { return }
                    self.index.value.merge(batch) { _, b in b }
                    self.indexing = n == jobs.count ? nil : (n, jobs.count)
                    batch = [:]
                }
            }
            self?.scan = nil
        }
    }
    /// Garante os dados de um arquivo antes de tocar (ReplayGain, taxa).
    func ensure(_ item: MediaItem) async -> TrackInfo {
        if let i = index.value[item.id], i.version == Self.version { return i }
        return await reread(item)
    }
    @discardableResult
    func reread(_ item: MediaItem) async -> TrackInfo {
        let url = library.file(for: item), dir = coverDir, art = library.dataFile("DownloadThumbs").appendingPathComponent(item.id.uuidString + ".jpg")
        let info = await Task.detached(priority: .userInitiated) { await Self.read(url, covers: dir, art: art) }.value
        index.value[item.id] = info
        return info
    }
    nonisolated private static func read(_ url: URL, covers: URL, art: URL) async -> TrackInfo {
        var i = TrackInfo(); i.version = version
        let r = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        i.modified = r?.contentModificationDate?.timeIntervalSince1970 ?? 0; i.size = r?.fileSize ?? 0
        guard r != nil else { i.version = -1; return i } // fora do ar (pen drive): tenta de novo ao abrir o app
        let t = await AudioTagReader.read(url)
        i.title = t.title; i.artist = t.artist; i.album = t.album; i.albumArtist = t.albumArtist; i.genre = t.genre; i.year = t.year
        i.track = Int(t.track).map(String.init) ?? t.track; i.trackTotal = t.trackTotal; i.disc = t.disc; i.discTotal = t.discTotal
        i.composer = t.composer; i.comment = t.comment; i.lyrics = t.lyrics; i.rg = t.rg
        if let tech = t.tech { i.tech = tech } else { i.failed = true }
        // Sem capa embutida, vale a que veio junto com o download.
        if let c = t.cover ?? (try? Data(contentsOf: art)) { i.cover = storeCover(c, in: covers) }
        return i
    }

    // MARK: Capas

    /// Guarda uma miniatura de 600 px e devolve sua chave.
    nonisolated static func storeCover(_ data: Data, in dir: URL) -> String? {
        let key = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined(), url = dir.appendingPathComponent(key + ".jpg")
        if FileManager.default.fileExists(atPath: url.path) { return key }
        let opt: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opt as CFDictionary),
              let jpg = UIImage(cgImage: img).jpegData(compressionQuality: 0.88) else { return nil }
        do { try jpg.write(to: url, options: .atomic); return key } catch { return nil }
    }
    func addCover(_ data: Data) async -> String? { let dir = coverDir; return await Task.detached { Self.storeCover(data, in: dir) }.value }
    func coverURL(_ key: String) -> URL { coverDir.appendingPathComponent(key + ".jpg") }
    func cachedCover(_ key: String, small: Bool) -> UIImage? { thumbs.object(forKey: (small ? "s" : "l") + key as NSString) }
    func cover(_ key: String, small: Bool) async -> UIImage? {
        if let c = cachedCover(key, small: small) { return c }
        let url = coverURL(key)
        let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let opt: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: small ? 160 : 600]
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateThumbnailAtIndex(s, 0, opt as CFDictionary) else { return nil }
            return UIImage(cgImage: i)
        }.value
        if let img { thumbs.setObject(img, forKey: (small ? "s" : "l") + key as NSString, cost: small ? 100_000 : 1_440_000) }
        return img
    }

    // MARK: Gravação de tags

    struct TagEdit { let item: MediaItem; var patch: AudioTagPatch }
    /// Aplica as edições. Com `writeFiles`, grava dentro da cópia interna (nunca em pastas vinculadas);
    /// o que não puder ser gravado fica no catálogo. Devolve quantos arquivos falharam.
    func save(_ edits: [TagEdit], writeFiles: Bool, progress: (Double) -> Void = { _ in }) async throws -> Int {
        var failed = 0
        for (n, e) in edits.enumerated() where !e.patch.isEmpty {
            try Task.checkCancellation()
            var patch = e.patch
            // O total de faixas não pode sumir quando só o número muda.
            if let t = patch.fields[.track], !t.isEmpty, !t.contains("/"), let total = track(e.item.id)?.trackTotal, total > 0 { patch.fields[.track] = "\(t)/\(total)" }
            let inFile = writeFiles && e.item.folder == nil && AudioTagWriter.canWrite(e.item.ext)
            if inFile {
                let url = library.file(for: e.item), p = patch
                do {
                    try await Task.detached(priority: .userInitiated) { try AudioTagWriter.write(p, to: url) }.value
                    clearOverlay(e.item, patch)
                    await reread(e.item)
                } catch is CancellationError { throw CancellationError() }
                catch { failed += 1; await overlay(e.item, patch) }
            } else {
                if writeFiles { failed += 1 }
                await overlay(e.item, patch)
            }
            progress(Double(n + 1) / Double(edits.count))
        }
        return failed
    }
    private func overlay(_ item: MediaItem, _ p: AudioTagPatch) async {
        library.editDetails(item) { d in
            var t = d.tags ?? TrackTags()
            func num(_ s: String) -> Int { Int(s.split(separator: "/").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0 }
            for (k, v) in p.fields {
                switch k {
                case .title: t.title = v
                case .artist: t.artist = v
                case .album: t.album = v
                case .albumArtist: t.albumArtist = v
                case .genre: t.genre = v
                case .year: t.year = num(String(v.prefix(4)))
                case .track: t.track = num(v)
                case .disc: t.disc = num(v)
                case .composer, .comment: break
                }
            }
            d.tags = t
        }
        var x = extras.value[item.id] ?? TrackExtra()
        if let v = p.fields[.composer] { x.composer = v }
        if let v = p.fields[.comment] { x.comment = v }
        if let v = p.fields[.track], let s = v.firstIndex(of: "/") { x.trackTotal = String(v[v.index(after: s)...]) }
        switch p.cover { case .keep: break; case .remove: x.cover = ""; case .set(let d): x.cover = await addCover(d) ?? x.cover }
        if x != TrackExtra() { extras.value[item.id] = x }
    }
    private func clearOverlay(_ item: MediaItem, _ p: AudioTagPatch) {
        library.editDetails(item) { d in
            guard var t = d.tags else { return }
            for k in p.fields.keys {
                switch k {
                case .title: t.title = nil
                case .artist: t.artist = nil
                case .album: t.album = nil
                case .albumArtist: t.albumArtist = nil
                case .genre: t.genre = nil
                case .year: t.year = nil
                case .track: t.track = nil
                case .disc: t.disc = nil
                default: break
                }
            }
            d.tags = t == TrackTags() ? nil : t
        }
        if var x = extras.value[item.id] {
            if p.fields[.composer] != nil { x.composer = nil }
            if p.fields[.comment] != nil { x.comment = nil }
            if p.fields[.track] != nil { x.trackTotal = nil }
            if p.cover != .keep { x.cover = nil }
            extras.value[item.id] = x == TrackExtra() ? nil : x
        }
    }
    /// Descarta as edições do app e volta ao que está no arquivo.
    func restore(_ items: [MediaItem]) async {
        library.editDetails(items.map(\.id)) { $0.tags = nil }
        for i in items { extras.value[i.id] = nil; await reread(i) }
    }

    // MARK: Marcações, listas e estatísticas

    func toggleFavorite(_ ids: [UUID]) {
        let on = !ids.allSatisfy { track($0)?.favorite == true }
        library.editDetails(ids) { $0.flag = on ? .pick : nil }
    }
    func rate(_ ids: [UUID], _ stars: Int) { library.editDetails(ids) { $0.stars = stars } }
    func label(_ ids: [UUID], _ l: ColorLabel?) { library.editDetails(ids) { $0.label = l } }
    func played(_ id: UUID) { var s = stats.value[id] ?? TrackStats(); s.plays += 1; s.last = Date(); stats.value[id] = s }

    @discardableResult
    func addPlaylist(_ name: String, _ ids: [UUID] = []) -> UUID? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let p = MusicPlaylist(name: String(n.prefix(80)), items: ids)
        playlists.value.append(p)
        return p.id
    }
    func add(_ ids: [UUID], to playlist: UUID) {
        guard let i = playlists.value.firstIndex(where: { $0.id == playlist }) else { return }
        let new = ids.filter { !playlists.value[i].items.contains($0) }
        playlists.value[i].items += new
        Busy.shared.say(L("{0} faixa(s) adicionada(s) a “{1}”", new.count, playlists.value[i].name))
    }
    func tracks(of p: MusicPlaylist) -> [MusicTrack] { p.items.compactMap { byID[$0] } }

    func m3u(_ list: [MusicTrack]) -> String {
        "#EXTM3U\n" + list.map { t in
            let path = t.item.path.map { t.folder.split(separator: "/").first.map { "\($0)/" + (t.item.path ?? "") } ?? $0 } ?? t.item.originalName
            return "#EXTINF:\(Int(t.duration.rounded())),\(t.artist.isEmpty ? t.title : t.artist + " - " + t.title)\n\(path)"
        }.joined(separator: "\n") + "\n"
    }
    /// Casa cada linha pelo caminho mais longo em comum; sem isso, pelo nome do arquivo.
    func importM3U(_ url: URL) throws -> Int {
        let ok = url.startAccessingSecurityScopedResource(); defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let paths = MusicText.parseM3U(text)
        var names: [String: [MusicTrack]] = [:]
        for t in tracks { names[t.item.originalName.lowercased(), default: []].append(t) }
        let ids: [UUID] = paths.compactMap { p in
            let parts = p.split(separator: "/").map { $0.lowercased() }
            guard let last = parts.last, let c = names[last] else { return nil }
            func common(_ t: MusicTrack) -> Int {
                let mine: [String] = t.folder.lowercased().split(separator: "/").map(String.init).reversed(), theirs: [String] = parts.dropLast().reversed()
                var n = 0
                while n < min(mine.count, theirs.count), mine[n] == theirs[n] { n += 1 }
                return n
            }
            return c.max { common($0) < common($1) }?.id
        }
        guard !ids.isEmpty else { throw MusicStoreError.emptyPlaylist }
        addPlaylist(url.deletingPathExtension().lastPathComponent, ids)
        return ids.count
    }
}
enum MusicStoreError: LocalizedError {
    case emptyPlaylist, noText
    var errorDescription: String? {
        switch self {
        case .emptyPlaylist: L("Nenhuma faixa desta playlist está na biblioteca.")
        case .noText: L("O arquivo não tem texto legível.")
        }
    }
}

extension Binding {
    /// Liga um campo de um JSONStore a um controle.
    @MainActor static func store<Root>(_ s: JSONStore<Root>, _ k: WritableKeyPath<Root, Value>) -> Binding<Value> {
        Binding(get: { s.value[keyPath: k] }, set: { s.value[keyPath: k] = $0 })
    }
}
