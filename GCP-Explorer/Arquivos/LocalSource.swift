import Foundation

/// Pasta real do aparelho: o espaço do app, iCloud Drive, pendrive ou servidor montado no app Arquivos.
final class LocalSource: FileSource, @unchecked Sendable {
    let id: String
    let base: URL
    let title: String
    var root: FolderRef { FolderRef(source: id, path: "", name: title) }
    static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .localizedNameKey]

    init(id: String, base: URL, title: String) { self.id = id; self.base = base.standardizedFileURL; self.title = title }

    func url(_ path: String) -> URL { path.isEmpty ? base : base.appendingPathComponent(path) }
    func url(_ f: FolderRef) -> URL { url(f.path) }
    /// Caminho relativo à raiz, ou `nil` se o arquivo estiver fora dela.
    func relative(_ u: URL) -> String? {
        let a = base.resolvingSymlinksInPath().path, b = u.resolvingSymlinksInPath().path
        if a == b { return "" }
        return b.hasPrefix(a + "/") ? String(b.dropFirst(a.count + 1)) : nil
    }

    func entry(_ u: URL, parent: String) -> FileEntry? {
        guard let v = try? u.resourceValues(forKeys: Set(Self.keys)) else { return nil }
        var name = u.lastPathComponent
        // Arquivo do iCloud ainda não baixado: ".nome.ext.icloud".
        if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) } else if name.hasPrefix(".") { return nil }
        let real = u.deletingLastPathComponent().appendingPathComponent(name)
        return FileEntry(source: id, path: parent.isEmpty ? name : parent + "/" + name, name: name, isFolder: v.isDirectory == true && v.isPackage != true,
                         size: v.fileSize.map(Int64.init), modified: v.contentModificationDate, url: real, parent: parent)
    }

    func list(_ folder: FolderRef) async throws -> [FileEntry] {
        let dir = url(folder)
        return try await Task.detached(priority: .userInitiated) { [self] in
            guard FileManager.default.fileExists(atPath: dir.path) else { throw FileFailure.unavailable(folder.name) }
            return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Self.keys).compactMap { entry($0, parent: folder.path) }
        }.value
    }

    func fetch(_ entry: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws {
        guard let u = entry.url else { throw FileFailure.unavailable(entry.name) }
        try await Task.detached { try Self.read(u) { try FileManager.default.copyItem(at: $0, to: target) } }.value
        progress(1)
    }
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws {
        let to = url(folder).appendingPathComponent(name)
        try await Task.detached {
            try Self.write(to, replacing: replacing != nil) { dest in
                if replacing != nil, FileManager.default.fileExists(atPath: dest.path) {
                    // Troca atômica: uma falha no meio não perde o original.
                    let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dest, create: true)
                    defer { try? FileManager.default.removeItem(at: dir) }
                    let tmp = dir.appendingPathComponent(dest.lastPathComponent)
                    try FileManager.default.copyItem(at: file, to: tmp)
                    _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
                } else { try FileManager.default.copyItem(at: file, to: dest) }
            }
        }.value
        progress(1)
    }
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef {
        let u = url(folder).appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: u.path) else { throw FileFailure.exists(name) }
        try Self.write(u) { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }
        return FolderRef(source: id, path: folder.path.isEmpty ? name : folder.path + "/" + name, name: name)
    }
    func rename(_ entry: FileEntry, to name: String) async throws {
        try await move(entry, to: FolderRef(source: id, path: entry.parent ?? "", name: ""), name: name)
    }
    func move(_ entry: FileEntry, to folder: FolderRef, name: String) async throws {
        guard let from = entry.url else { throw FileFailure.unavailable(entry.name) }
        let to = url(folder).appendingPathComponent(name)
        guard from.path != to.path else { return }
        // Trocar só maiúsculas aponta para o mesmo arquivo em discos que não as diferenciam.
        guard from.path.lowercased() == to.path.lowercased() || !FileManager.default.fileExists(atPath: to.path) else { throw FileFailure.exists(name) }
        try await Task.detached {
            var outer: NSError?, inner: Error?
            NSFileCoordinator().coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &outer) { a, b in
                do { try FileManager.default.moveItem(at: a, to: b) } catch { inner = error }
            }
            if let e = inner ?? outer { throw e }
        }.value
    }
    func remove(_ entry: FileEntry) async throws {
        guard let u = entry.url else { return }
        if id == Places.appID { try FileTrash.shared.put(u, original: entry.path); return }
        try await Task.detached { try Self.write(u, deleting: true) { try FileManager.default.removeItem(at: $0) } }.value
    }
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]? {
        let dir = url(folder)
        return await Task.detached(priority: .userInitiated) { [self] in
            var out: [FileEntry] = []
            guard let walk = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: Self.keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return out }
            while let u = walk.nextObject() as? URL {
                if Task.isCancelled || out.count >= 500 { break }
                guard u.lastPathComponent.localizedStandardContains(text), let p = relative(u.deletingLastPathComponent()), let e = entry(u, parent: p) else { continue }
                out.append(e)
            }
            return out
        }.value
    }

    /// Leitura coordenada: baixa do iCloud quando o arquivo ainda está só na nuvem.
    static func read<T>(_ u: URL, _ body: (URL) throws -> T) throws -> T {
        var outer: NSError?, result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: u, options: [], error: &outer) { url in result = Result { try body(url) } }
        if let outer { throw outer }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
    static func write(_ u: URL, replacing: Bool = false, deleting: Bool = false, _ body: (URL) throws -> Void) throws {
        var outer: NSError?, inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: u, options: deleting ? .forDeleting : replacing ? .forReplacing : [], error: &outer) { url in
            do { try body(url) } catch { inner = error }
        }
        if let e = inner ?? outer { throw e }
    }
}

/// Lixeira do espaço do app. Os itens somem sozinhos depois de 30 dias.
final class FileTrash: @unchecked Sendable {
    static let shared = FileTrash()
    struct Item: Codable, Identifiable, Hashable { var id: UUID; var name: String; var original: String; var date: Date }
    let dir: URL
    private let lock = NSLock()
    private var index: URL { dir.appendingPathComponent("indice.json") }
    init(dir: URL = URL.applicationSupportDirectory.appendingPathComponent("Lixeira", isDirectory: true)) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    func items() -> [Item] { lock.withLock { read() } }
    private func read() -> [Item] { (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? [] }
    private func save(_ i: [Item]) throws { try JSONEncoder().encode(i).write(to: index, options: .atomic) }
    func file(_ i: Item) -> URL { dir.appendingPathComponent(i.id.uuidString).appendingPathComponent(i.name) }

    func put(_ u: URL, original: String) throws {
        try lock.withLock {
            let i = Item(id: UUID(), name: u.lastPathComponent, original: original, date: Date())
            try FileManager.default.createDirectory(at: file(i).deletingLastPathComponent(), withIntermediateDirectories: true)
            try LocalSource.write(u, deleting: true) { try FileManager.default.moveItem(at: $0, to: file(i)) }
            try save([i] + read())
        }
    }
    func restore(_ i: Item, base: URL) throws {
        try lock.withLock {
            let parent = base.appendingPathComponent(i.original).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file(i), to: FileNames.free(in: parent, i.name))
            try? FileManager.default.removeItem(at: file(i).deletingLastPathComponent())
            try save(read().filter { $0.id != i.id })
        }
    }
    func erase(_ list: [Item]) throws {
        try lock.withLock {
            for i in list { try? FileManager.default.removeItem(at: file(i).deletingLastPathComponent()) }
            let gone = Set(list.map(\.id))
            try save(read().filter { !gone.contains($0.id) })
        }
    }
    func purge() { try? erase(items().filter { $0.date < Date(timeIntervalSinceNow: -30 * 86400) }) }
}
