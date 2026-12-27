import AVFoundation
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case photo, video, audio

    var id: Self { self }
    var label: String {
        switch self {
        case .photo: "Fotos"
        case .video: "Vídeos"
        case .audio: "Áudio"
        }
    }
    var icon: String {
        switch self {
        case .photo: "photo"
        case .video: "film"
        case .audio: "music.note"
        }
    }

    static let videoExt: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "ogv", "3gp", "wmv", "flv", "mts", "m2ts", "ts", "mpg", "mpeg", "vob"]
    static let audioExt: Set<String> = ["mp3", "flac", "wav", "ogg", "oga", "opus", "m4a", "m4b", "aac", "wma", "aiff", "aif", "alac", "amr", "mp2", "ape", "wv", "mpc", "caf", "ac3", "mka", "spx"]
    static let rawExt: Set<String> = ["dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "erf", "kdc", "mef", "mos", "mrw", "rwl", "raw"]

    static func identify(_ url: URL) -> Self? {
        let ext = url.pathExtension.lowercased()
        if videoExt.contains(ext) { return .video }
        if audioExt.contains(ext) { return .audio }
        if rawExt.contains(ext) { return .photo }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true { return .photo }
        if type?.conforms(to: .audio) == true { return .audio }
        if type?.conforms(to: .movie) == true { return .video }
        return nil
    }
}

struct MediaItem: Codable, Identifiable, Hashable {
    let id: UUID
    let filename: String
    let originalName: String
    let kind: MediaKind
    /// Itens de pasta vinculada: ficam no lugar de origem (filename vazio).
    var folder: UUID? = nil
    var path: String? = nil

    var ext: String { (originalName as NSString).pathExtension.lowercased() }
    var isRaw: Bool { kind == .photo && MediaKind.rawExt.contains(ext) }
    var isAnimated: Bool { ["gif", "apng"].contains(ext) }
    var isScreenshot: Bool {
        kind == .photo && originalName.range(of: "screenshot|screen shot|captura de|captura_|print_", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

struct ImportedPhoto: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie, shouldAttemptToOpenInPlace: false) { file in
            try stage(file.file, fallbackExtension: "mov")
        }
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { file in
            try stage(file.file, fallbackExtension: "jpg")
        }
    }

    private static func stage(_ source: URL, fallbackExtension: String) throws -> Self {
        let ext = source.pathExtension.isEmpty ? fallbackExtension : source.pathExtension
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = source.deletingPathExtension().lastPathComponent
        let target = directory.appendingPathComponent(name.isEmpty ? "Mídia" : name)
            .appendingPathExtension(ext)
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return Self(url: target)
    }
}

enum MediaFailure: LocalizedError {
    case unsupported(String), noVideo, invalidRange, noExport, noImage

    var errorDescription: String? {
        switch self {
        case .unsupported(let name): "Formato não reconhecido: \(name)."
        case .noVideo: "Selecione pelo menos um clipe com vídeo."
        case .invalidRange: "O trecho selecionado está fora da duração da mídia."
        case .noExport: "O dispositivo não conseguiu criar um arquivo de saída nesse formato."
        case .noImage: "O iPhone ou iPad não conseguiu decodificar esta imagem."
        }
    }
}

/// Biblioteca local. Originais nunca são alterados: importar copia, editar gera cópia nova.
@MainActor
final class MediaLibrary: ObservableObject {
    static let shared = MediaLibrary()

    @Published private(set) var items: [MediaItem] = []
    @Published private(set) var film = FilmProject()
    @Published private(set) var catalog = MediaCatalog()
    @Published var error: String?

    let root: URL
    private var folderURLs: [UUID: URL] = [:]
    private var index: [UUID: MediaItem] = [:]
    private let writer = DispatchQueue(label: "gcp.library.writer", qos: .utility)
    private var libraryFile: URL { root.appendingPathComponent("library.json") }
    private var catalogFile: URL { root.appendingPathComponent("catalog.json") }
    private var projectFile: URL { root.appendingPathComponent("film.json") }
    private var trashFolder: URL { root.appendingPathComponent("Trash", isDirectory: true) }

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("MediaLibrary", isDirectory: true)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        items = read([MediaItem].self, libraryFile) ?? []
        film = read(FilmProject.self, projectFile) ?? FilmProject()
        catalog = read(MediaCatalog.self, catalogFile) ?? MediaCatalog()
        index = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for folder in catalog.folders { resolve(folder) }
        purgeTrash()
    }

    /// JSON ilegível é preservado ao lado (.corrompido) antes de a biblioteca seguir vazia.
    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
        catch {
            let copy = url.appendingPathExtension("corrompido-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.copyItem(at: url, to: copy)
            self.error = L("Não foi possível ler {0}. Uma cópia foi guardada.", url.lastPathComponent)
            return nil
        }
    }

    // MARK: Acesso

    func file(for item: MediaItem) -> URL {
        if let l = loose[item.id] { return l.url }
        if let folder = item.folder, let path = item.path {
            return (folderURLs[folder] ?? root.appendingPathComponent("indisponivel")).appendingPathComponent(path)
        }
        return root.appendingPathComponent(item.filename)
    }
    func item(_ id: UUID) -> MediaItem? { index[id] ?? loose[id]?.item }
    func file(for id: UUID) -> URL? { item(id).map { file(for: $0) } }

    func details(for item: MediaItem) -> MediaDetails {
        if let l = loose[item.id] { if let d = looseDetails[item.id] { return d }; let d = MediaDetails.read(from: l.url, kind: item.kind, importedAt: nil); looseDetails[item.id] = d; return d }
        return catalog.details[item.id] ?? MediaDetails()
    }

    // MARK: Arquivos das pastas

    /// Mídia aberta direto de uma pasta do Explorer: não entra na biblioteca, e o que for editado volta para a mesma pasta.
    private var loose: [UUID: (item: MediaItem, url: URL, entry: FileEntry)] = [:], looseDetails: [UUID: MediaDetails] = [:]
    func open(_ url: URL, _ entry: FileEntry) -> MediaItem? {
        if let l = loose.values.first(where: { $0.url == url }) { looseDetails[l.item.id] = nil; return l.item }
        guard let kind = MediaKind.identify(url) else { return nil }
        let i = MediaItem(id: UUID(), filename: "", originalName: entry.name, kind: kind); loose[i.id] = (i, url, entry); return i
    }
    func entry(_ item: MediaItem) -> FileEntry? { loose[item.id]?.entry }
    /// Texto do botão que grava: diz para onde o resultado vai.
    func saveTitle(_ from: MediaItem?) -> String { L(from.flatMap { loose[$0.id] } != nil ? "Salvar na mesma pasta" : "Salvar na biblioteca") }
    /// Aviso depois de gravar um resultado.
    func savedText(_ from: MediaItem?) -> String { L(from.flatMap { loose[$0.id] } != nil ? "Salvo na mesma pasta" : "Salvo na biblioteca") }
    private func keep(_ file: URL, _ name: String, beside e: FileEntry) throws -> MediaItem? {
        let folder = FolderRef(source: e.source, path: e.parent ?? "", name: "")
        if let u = e.url {
            let dir = u.deletingLastPathComponent(), to = FileNames.free(in: dir, FileNames.safe(name)); try LocalSource.read(file) { try FileManager.default.copyItem(at: $0, to: to) }
            Explorer.shared.changed(folder); guard let s = Places.shared.sources[e.source] as? LocalSource, let n = s.entry(to, parent: e.parent ?? "") else { return nil }; return open(to, n)
        }
        let tmp = try TempFolder.make().appendingPathComponent(FileNames.safe(name)); try FileManager.default.copyItem(at: file, to: tmp)
        Transfers.shared.save([tmp], to: folder, title: tmp.lastPathComponent); return open(tmp, FileEntry(source: Places.appID, path: "", name: tmp.lastPathComponent, isFolder: false, size: nil, modified: Date(), url: tmp, parent: ""))
    }

    // MARK: Importação

    @discardableResult
    func importFile(_ source: URL) throws -> MediaItem {
        let allowed = source.startAccessingSecurityScopedResource()
        defer { if allowed { source.stopAccessingSecurityScopedResource() } }
        guard let kind = MediaKind.identify(source) else {
            throw MediaFailure.unsupported(source.lastPathComponent)
        }
        let id = UUID()
        let filename = id.uuidString + "." + source.pathExtension.lowercased()
        let destination = root.appendingPathComponent(filename)
        let item = MediaItem(id: id, filename: filename, originalName: source.lastPathComponent, kind: kind)
        var coordinationError: NSError?
        var transactionError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do { try FileManager.default.copyItem(at: url, to: destination) }
            catch {
                try? FileManager.default.removeItem(at: destination)
                transactionError = error
            }
        }
        if let error = coordinationError ?? transactionError { throw error }
        catalog.details[id] = MediaDetails.read(from: destination, kind: kind, importedAt: Date())
        insert([item])
        saveCatalog()
        return item
    }

    /// Importa vários arquivos (cópia fora da thread da interface). Devolve itens e falhas.
    func importFiles(_ sources: [URL], album: UUID? = nil, progress: ((Double) -> Void)? = nil) async -> (items: [MediaItem], failures: [String]) {
        var added: [MediaItem] = [], failures: [String] = []
        let root = self.root
        for (n, source) in sources.enumerated() {
            if Task.isCancelled { break }
            do {
                let (item, details) = try await Task.detached(priority: .userInitiated) { () throws -> (MediaItem, MediaDetails) in
                    let allowed = source.startAccessingSecurityScopedResource()
                    defer { if allowed { source.stopAccessingSecurityScopedResource() } }
                    guard let kind = MediaKind.identify(source) else { throw MediaFailure.unsupported(source.lastPathComponent) }
                    let id = UUID()
                    let item = MediaItem(id: id, filename: id.uuidString + "." + source.pathExtension.lowercased(), originalName: source.lastPathComponent, kind: kind)
                    let target = root.appendingPathComponent(item.filename)
                    var outer: NSError?, inner: Error?
                    NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &outer) { url in
                        do { try FileManager.default.copyItem(at: url, to: target) }
                        catch { try? FileManager.default.removeItem(at: target); inner = error }
                    }
                    if let e = outer ?? inner { throw e }
                    return (item, MediaDetails.read(from: target, kind: kind, importedAt: Date()))
                }.value
                var d = details
                if let album { d.albumIDs.insert(album) }
                catalog.details[item.id] = d
                added.append(item)
                if added.count % 20 == 0 { insert(Array(added.suffix(20))) }
            } catch { failures.append("\(source.lastPathComponent): \(error.localizedDescription)") }
            progress?(Double(n + 1) / Double(sources.count))
        }
        insert(added.filter { index[$0.id] == nil })
        saveCatalog()
        return (added, failures)
    }

    /// Guarda um resultado gerado pelo app (edição, exportação, gravação) como item novo.
    @discardableResult
    func addExport(_ file: URL, name: String? = nil, from original: MediaItem? = nil) throws -> MediaItem {
        if let original, let home = loose[original.id] {
            guard let i = try keep(file, name.map { ($0 as NSString).pathExtension.isEmpty ? $0 + "." + file.pathExtension : $0 } ?? file.lastPathComponent, beside: home.entry) else { throw MediaFailure.unsupported(file.lastPathComponent) }
            if AppState.shared.viewing != nil, !AppState.shared.loose.isEmpty { AppState.shared.loose.append(i) }; return i
        }
        var source = file
        var staged: URL?
        if let name, name != file.lastPathComponent {
            let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            source = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
            try FileManager.default.copyItem(at: file, to: source)
            staged = dir
        }
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        let item = try importFile(source)
        if let original {
            let from = details(for: original)
            editDetails(item) { $0.albumIDs = from.albumIDs; if $0.location == nil { $0.location = from.location } }
        }
        return item
    }

    private func insert(_ new: [MediaItem]) {
        guard !new.isEmpty else { return }
        for i in new { index[i.id] = i }
        items = new.reversed() + items
        saveItems()
    }

    // MARK: Pastas vinculadas

    private func resolve(_ folder: LinkedFolder) {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &stale) else { return }
        _ = url.startAccessingSecurityScopedResource()
        folderURLs[folder.id] = url
        if stale, let data = try? url.bookmarkData(), let i = catalog.folders.firstIndex(where: { $0.id == folder.id }) {
            catalog.folders[i].bookmark = data
            saveCatalog()
        }
    }
    func available(_ folder: LinkedFolder) -> Bool {
        folderURLs[folder.id].map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    func link(folder url: URL) throws {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        guard !folderURLs.values.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else { return }
        let folder = LinkedFolder(name: url.lastPathComponent, bookmark: try url.bookmarkData())
        catalog.folders.append(folder)
        resolve(folder)
        saveCatalog()
    }

    func unlink(_ folder: LinkedFolder) {
        let gone = Set(items.filter { $0.folder == folder.id }.map(\.id))
        items.removeAll { gone.contains($0.id) }
        for id in gone { index[id] = nil; catalog.details[id] = nil }
        catalog.folders.removeAll { $0.id == folder.id }
        catalog.hidden = catalog.hidden.filter { !$0.hasPrefix(folder.id.uuidString) }
        folderURLs[folder.id]?.stopAccessingSecurityScopedResource()
        folderURLs[folder.id] = nil
        saveItems(); saveCatalog()
    }

    /// Relê as pastas vinculadas: inclui novos e tira os que sumiram. Pasta indisponível (pen drive fora) é mantida.
    func refreshFolders() async {
        for folder in catalog.folders {
            guard let base = folderURLs[folder.id], available(folder) else { continue }
            let hidden = catalog.hidden, fid = folder.id
            let known = Dictionary(items.filter { $0.folder == fid }.map { ($0.path ?? "", $0.id) }, uniquingKeysWith: { a, _ in a })
            let scan = await Task.detached(priority: .utility) { () -> (seen: Set<String>, new: [(MediaItem, MediaDetails)]) in
                var seen = Set<String>(), new: [(MediaItem, MediaDetails)] = []
                let prefix = base.standardizedFileURL.path + "/"
                let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let url = walker?.nextObject() as? URL {
                    guard let kind = MediaKind.identify(url) else { continue }
                    var path = url.standardizedFileURL.path
                    if path.hasPrefix(prefix) { path.removeFirst(prefix.count) }
                    seen.insert(path)
                    if known[path] != nil || hidden.contains(fid.uuidString + "/" + path) { continue }
                    let item = MediaItem(id: UUID(), filename: "", originalName: url.lastPathComponent, kind: kind, folder: fid, path: path)
                    new.append((item, MediaDetails.read(from: url, kind: kind, importedAt: Date())))
                }
                return (seen, new)
            }.value
            let gone = Set(known.filter { !scan.seen.contains($0.key) }.values)
            if !gone.isEmpty {
                items.removeAll { gone.contains($0.id) }
                for id in gone { index[id] = nil; catalog.details[id] = nil }
                saveItems()
            }
            for (item, d) in scan.new { catalog.details[item.id] = d }
            insert(scan.new.map(\.0))
            if !gone.isEmpty || !scan.new.isEmpty { saveCatalog() }
        }
    }

    // MARK: Marcações

    func editDetails(_ item: MediaItem, change: (inout MediaDetails) -> Void) { editDetails([item.id], change: change) }
    func editDetails(_ ids: some Sequence<UUID>, change: (inout MediaDetails) -> Void) {
        var next = catalog
        for id in ids where loose[id] != nil { if let i = item(id) { var d = details(for: i); change(&d); looseDetails[id] = d; objectWillChange.send() } }
        for id in ids where index[id] != nil {
            var d = next.details[id] ?? MediaDetails()
            change(&d)
            next.details[id] = d
        }
        catalog = next
        saveCatalog()
    }
    /// Alterações livres no catálogo (pessoas, ordem dos catálogos…).
    func editCatalog(_ change: (inout MediaCatalog) -> Void) {
        var next = catalog
        change(&next)
        catalog = next
        saveCatalog()
    }

    @discardableResult
    func addAlbum(_ name: String, color: String? = nil, icon: String? = nil) -> UUID? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if let same = catalog.albums.first(where: { $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) { return same.id }
        let used = Set(catalog.albums.compactMap(\.color))
        let album = MediaAlbum(id: UUID(), name: String(cleaned.prefix(60)),
                               color: color ?? MediaAlbum.colors.first { !used.contains($0) } ?? MediaAlbum.colors[catalog.albums.count % MediaAlbum.colors.count],
                               icon: icon ?? "bookmark.fill")
        catalog.albums.append(album)
        saveCatalog()
        return album.id
    }

    func findDuplicates() async throws -> [[MediaItem]] {
        try await groups { try DuplicateScan.find($0) }
    }
    func findSimilar(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [[MediaItem]] {
        try await groups { try DuplicateScan.similar($0, progress: progress) }
    }
    private func groups(_ find: @escaping @Sendable ([DuplicateCandidate]) throws -> [[UUID]]) async throws -> [[MediaItem]] {
        let candidates = items.map { i in
            let d = catalog.details[i.id]
            return DuplicateCandidate(id: i.id, url: file(for: i), photo: i.kind == .photo, pixels: (d?.width ?? 0) * (d?.height ?? 0))
        }.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        let scan = Task.detached(priority: .userInitiated) { try find(candidates) }
        let found = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
        // Maior resolução primeiro: é a que fica.
        return found.map { g in
            g.compactMap { index[$0] }.sorted {
                let a = catalog.details[$0.id], b = catalog.details[$1.id]
                let pa = (a?.width ?? 0) * (a?.height ?? 0), pb = (b?.width ?? 0) * (b?.height ?? 0)
                return pa != pb ? pa > pb : (a?.size ?? 0) > (b?.size ?? 0)
            }
        }.filter { $0.count > 1 }
    }

    // MARK: Remoção

    /// Conteúdo dos projetos de filme (aberto e salvos): cita o UUID de toda mídia usada.
    private func filmTexts() -> [String] {
        let saved = (try? FileManager.default.contentsOfDirectory(at: dataFile("Films"), includingPropertiesForKeys: nil)) ?? []
        return saved.filter { $0.pathExtension == "json" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) } + [(try? JSONEncoder().encode(film)).map { String(decoding: $0, as: UTF8.self) } ?? ""]
    }

    func remove(_ item: MediaItem) { remove([item]) }

    /// Cópias internas vão para a Lixeira do app; itens de pasta vinculada só saem da biblioteca.
    @discardableResult
    func remove(_ list: [MediaItem]) -> [TrashEntry] {
        let films = filmTexts(), used = Set(list.map(\.id).filter { id in films.contains { $0.localizedCaseInsensitiveContains(id.uuidString) } })
        let blocked = list.filter { used.contains($0.id) }
        if !blocked.isEmpty { error = L("Retire esta mídia do projeto antes de removê-la da biblioteca.") }
        try? FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        var entries: [TrashEntry] = []
        for item in list where !used.contains(item.id) && index[item.id] != nil {
            if item.folder == nil {
                do { try FileManager.default.moveItem(at: file(for: item), to: trashFolder.appendingPathComponent(item.filename)) }
                catch CocoaError.fileNoSuchFile {}
                catch { self.error = error.localizedDescription; continue }
            } else if let f = item.folder, let p = item.path {
                catalog.hidden.insert(f.uuidString + "/" + p)
            }
            entries.append(TrashEntry(item: item, details: details(for: item), date: Date()))
        }
        let gone = Set(entries.map(\.id))
        items.removeAll { gone.contains($0.id) }
        for id in gone { index[id] = nil; catalog.details[id] = nil }
        catalog.trash = entries + catalog.trash
        saveItems(); saveCatalog()
        return entries
    }

    func restore(_ entries: [TrashEntry]) {
        var back: [MediaItem] = []
        for e in entries where catalog.trash.contains(where: { $0.id == e.id }) {
            if let f = e.item.folder, let p = e.item.path { catalog.hidden.remove(f.uuidString + "/" + p) }
            else {
                do { try FileManager.default.moveItem(at: trashFolder.appendingPathComponent(e.item.filename), to: file(for: e.item)) }
                catch { self.error = error.localizedDescription; continue }
            }
            catalog.details[e.id] = e.details
            back.append(e.item)
        }
        let ids = Set(back.map(\.id))
        catalog.trash.removeAll { ids.contains($0.id) }
        insert(back)
        saveCatalog()
    }

    /// Definitivo. Nunca toca em arquivos de pastas vinculadas.
    func deleteForever(_ entries: [TrashEntry]) {
        let ids = Set(entries.map(\.id))
        for e in entries where e.item.folder == nil && !e.item.filename.isEmpty {
            try? FileManager.default.removeItem(at: trashFolder.appendingPathComponent(e.item.filename))
        }
        catalog.trash.removeAll { ids.contains($0.id) }
        saveCatalog()
    }

    private func purgeTrash() {
        let old = catalog.trash.filter { $0.date < Date().addingTimeInterval(-30 * 86400) }
        if !old.isEmpty { deleteForever(old) }
    }

    /// Troca o nome mostrado (o arquivo interno não muda).
    func rename(_ item: MediaItem, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard item.folder == nil, !clean.isEmpty, let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        let full = (clean as NSString).pathExtension.lowercased() == item.ext ? clean : clean + "." + item.ext
        let updated = MediaItem(id: item.id, filename: item.filename, originalName: full, kind: item.kind)
        items[i] = updated
        index[item.id] = updated
        saveItems()
    }

    // MARK: Persistência

    func save(_ updated: FilmProject) {
        film = updated
        write(updated, to: projectFile)
    }
    private func saveItems() { write(items, to: libraryFile) }
    private func saveCatalog() { write(catalog, to: catalogFile) }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        writer.async {
            do { try JSONEncoder().encode(value).write(to: url, options: .atomic) }
            catch { Task { @MainActor in self.error = error.localizedDescription } }
        }
    }
    /// Espera as gravações pendentes (ao ir para segundo plano e nos testes).
    func flush() { writer.sync {} }

    /// Pasta para dados de outros módulos (letras, cifras, projetos…).
    func dataFile(_ name: String) -> URL { root.appendingPathComponent(name) }
}

/// Estado Codable de um módulo, gravado em Application Support/MediaLibrary/<nome>.
@MainActor
final class JSONStore<Value: Codable>: ObservableObject {
    @Published var value: Value { didSet { schedule() } }
    private let url: URL
    private var pending: Task<Void, Never>?
    init(_ name: String, default initial: Value) {
        url = MediaLibrary.shared.dataFile(name)
        if let data = try? Data(contentsOf: url) {
            if let v = try? JSONDecoder().decode(Value.self, from: data) { value = v }
            else {
                try? data.write(to: url.appendingPathExtension("corrompido"))
                value = initial
            }
        } else { value = initial }
        NotificationCenter.default.addObserver(forName: .gcpFlush, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }
    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.flush() }
        }
    }
    func flush() {
        pending?.cancel(); pending = nil
        do { try JSONEncoder().encode(value).write(to: url, options: .atomic) }
        catch { MediaLibrary.shared.error = error.localizedDescription }
    }
}
extension Notification.Name {
    static let gcpFlush = Notification.Name("gcp.flush")
    /// Pede ao player de música que pause (outra tela vai tocar ou gravar).
    static let gcpPauseMusic = Notification.Name("gcp.pauseMusic")
}
