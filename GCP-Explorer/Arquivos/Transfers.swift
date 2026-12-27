import Foundation
import SwiftUI

/// Copia e move entre quaisquer locais (iPad, pendrive, nuvens), em fila e em segundo plano na interface.
@MainActor
final class Transfers: ObservableObject {
    static let shared = Transfers()
    @MainActor final class Job: ObservableObject, Identifiable {
        enum State: Equatable { case waiting, running, done, failed(String), cancelled }
        let id = UUID(), title: String, icon: String
        @Published var state: State = .waiting
        @Published var progress = 0.0
        @Published var detail = ""
        fileprivate var task: Task<Void, Never>?
        fileprivate let work: @MainActor (Job) async throws -> Void
        fileprivate init(_ t: String, _ i: String, _ w: @escaping @MainActor (Job) async throws -> Void) { title = t; icon = i; work = w }
        var active: Bool { state == .waiting || state == .running }
        func cancel() { if state == .waiting { state = .cancelled }; task?.cancel() }
        nonisolated func report(_ base: Double = 0, _ span: Double = 1) -> ProgressReport { { p in Task { @MainActor in let v = base + p * span; if v > self.progress { self.progress = v } } } }
    }
    @Published private(set) var jobs: [Job] = []
    var running: Int { jobs.filter(\.active).count }
    private var pumping = false

    @discardableResult
    func add(_ title: String, icon: String, _ work: @escaping @MainActor (Job) async throws -> Void) -> Job {
        let j = Job(title, icon, work); jobs.insert(j, at: 0); pump(); return j
    }
    func clear() { jobs.removeAll { !$0.active } }
    func cancelAll() { jobs.forEach { $0.cancel() } }
    /// Uma por vez: evita disputas por nomes e por banda.
    private func pump() {
        guard !pumping else { return }; pumping = true
        Task {
            // Pede tempo extra ao sistema para terminar ao sair do app.
            let bg = UIApplication.shared.beginBackgroundTask(withName: "transferencias")
            while let j = jobs.last(where: { $0.state == .waiting }) {
                j.state = .running
                let t = Task { do { try await j.work(j); j.state = .done; j.progress = 1 } catch is CancellationError { j.state = .cancelled } catch let e as URLError where e.code == .cancelled { j.state = .cancelled } catch { j.state = .failed(error.localizedDescription) } }
                j.task = t; await t.value
                objectWillChange.send()
                if case .failed(let m) = j.state { Busy.shared.say(j.title + ": " + m) }
            }
            pumping = false
            UIApplication.shared.endBackgroundTask(bg)
        }
    }

    func transfer(_ list: [FileEntry], to folder: FolderRef, move: Bool) {
        let list = list.filter { !(move && $0.source == folder.source && ($0.parent ?? "?") == folder.path) }
        guard !list.isEmpty else { return }
        if list.contains(where: { $0.isFolder && $0.source == folder.source && ($0.path == folder.path || folder.path.hasPrefix($0.path + "/")) }) {
            Busy.shared.say(L("Não dá para colocar uma pasta dentro dela mesma.")); return
        }
        let title = list.count == 1 ? list[0].name : L("{0} itens", list.count)
        add((move ? L("Mover") : L("Copiar")) + " · " + title, icon: move ? "arrow.right.doc.on.clipboard" : "doc.on.doc") { job in
            let to = try Places.shared.source(folder.source)
            var taken = Set(try await to.list(folder).map(\.name))
            defer { Explorer.shared.changed(folder); for p in Set(list.compactMap { e in e.parent.map { FolderRef(source: e.source, path: $0, name: "") } }) { Explorer.shared.changed(p) } }
            for (n, e) in list.enumerated() {
                try Task.checkCancellation()
                job.detail = e.name
                let from = try Places.shared.source(e.source), name = FileNames.free(FileNames.safe(e.name), taken: taken)
                let base = Double(n) / Double(list.count), span = 1 / Double(list.count)
                if move, e.source == folder.source { try await from.move(e, to: folder, name: name) }
                else {
                    try await Self.copy(e, from, to, folder, name, job: job, base, span)
                    // O original só sai depois de a cópia inteira ter dado certo.
                    if move { try await from.remove(e) }
                }
                if move {
                    var new = e; new.source = folder.source; new.path = folder.path.isEmpty ? name : folder.path + "/" + name; new.name = name
                    if to is LocalSource || to is WebDAVSource || to is DropboxSource { Places.shared.moved(e, to: new) } else if e.source != folder.source { Places.shared.moved(e, to: nil) }
                }
                taken.insert(name); job.progress = max(job.progress, base + span)
            }
        }
    }
    private static func copy(_ e: FileEntry, _ from: any FileSource, _ to: any FileSource, _ folder: FolderRef, _ name: String, job: Job, _ base: Double, _ span: Double) async throws {
        try Task.checkCancellation()
        // Entre pastas do aparelho o sistema copia tudo de uma vez.
        if from is LocalSource, to is LocalSource, let u = e.url { try await to.store(u, name: name, in: folder, replacing: nil, progress: job.report(base, span)); return }
        if e.isFolder {
            let new = try await to.makeFolder(name, in: folder), kids = try await from.list(e.folder)
            var taken: Set<String> = []
            for (n, k) in kids.enumerated() {
                job.detail = k.name
                let kn = FileNames.free(FileNames.safe(k.name), taken: taken); taken.insert(kn)
                try await copy(k, from, to, new, kn, job: job, base + span * Double(n) / Double(kids.count), span / Double(kids.count))
            }
            return
        }
        if let u = e.url { try await LocalReader.with(u) { try await to.store($0, name: name, in: folder, replacing: nil, progress: job.report(base, span)) }; return }
        let dir = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent(FileNames.safe(e.name))
        try await from.fetch(e, to: tmp, progress: job.report(base, span / 2))
        try await to.store(tmp, name: name, in: folder, replacing: nil, progress: job.report(base + span / 2, span / 2))
    }

    /// Grava arquivos prontos (ferramentas, câmera, navegador) sem sobrescrever nada.
    func save(_ files: [URL], to folder: FolderRef, title: String, cleanup: URL? = nil) {
        add(title, icon: "square.and.arrow.down") { job in
            defer { if let cleanup { try? FileManager.default.removeItem(at: cleanup) } }
            try await Self.store(files, to: folder, job: job)
        }
    }
    static func store(_ files: [URL], to folder: FolderRef, job: Job? = nil) async throws {
        let to = try Places.shared.source(folder.source)
        var taken = Set(try await to.list(folder).map(\.name))
        defer { Explorer.shared.changed(folder) }
        for (n, u) in files.enumerated() {
            let name = FileNames.free(FileNames.safe(u.lastPathComponent), taken: taken); taken.insert(name)
            job?.detail = name
            let r = job?.report(Double(n) / Double(files.count), 1 / Double(files.count)) ?? { _ in }
            if to is LocalSource { try await to.store(u, name: name, in: folder, replacing: nil, progress: r); continue }
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { try await sendFolder(u, name, to, folder, job) }
            else { try await to.store(u, name: name, in: folder, replacing: nil, progress: r) }
        }
    }
    private static func sendFolder(_ u: URL, _ name: String, _ to: any FileSource, _ folder: FolderRef, _ job: Job?) async throws {
        let new = try await to.makeFolder(name, in: folder)
        for c in try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
            try Task.checkCancellation(); job?.detail = c.lastPathComponent
            if (try? c.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { try await sendFolder(c, c.lastPathComponent, to, new, job) }
            else { try await to.store(c, name: c.lastPathComponent, in: new, replacing: nil, progress: { _ in }) }
        }
    }
}

enum TempFolder {
    static func make() throws -> URL {
        let d = URL.temporaryDirectory.appendingPathComponent("ex-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d
    }
    /// Sobras de uma execução anterior que foi encerrada no meio.
    static func sweep() {
        for u in (try? FileManager.default.contentsOfDirectory(at: URL.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix("ex-") { try? FileManager.default.removeItem(at: u) }
    }
}
enum LocalReader {
    /// Garante o arquivo no aparelho (iCloud) antes de enviá-lo.
    static func with<T>(_ u: URL, _ body: (URL) async throws -> T) async throws -> T {
        try await Task.detached { try LocalSource.read(u) { _ in } }.value
        return try await body(u)
    }
}

/// Cópias locais de arquivos da nuvem, reaproveitadas enquanto a versão for a mesma.
enum CloudCache {
    static let dir = URL.cachesDirectory.appendingPathComponent("Nuvem", isDirectory: true)
    static func file(_ e: FileEntry) -> URL {
        var h = Hasher64(); h.add(e.id); h.add(e.revision ?? "\(e.modified?.timeIntervalSince1970 ?? 0)-\(e.size ?? 0)")
        return dir.appendingPathComponent(h.hex, isDirectory: true).appendingPathComponent(FileNames.safe(e.name))
    }
    static func local(_ e: FileEntry, progress: @escaping ProgressReport = { _ in }) async throws -> URL {
        if let u = e.url { try await Task.detached { try LocalSource.read(u) { _ in } }.value; return u }
        let to = file(e)
        // Sem data nem versão (favorito antigo) não há como saber se mudou: baixa de novo.
        if FileManager.default.fileExists(atPath: to.path), e.revision != nil || e.modified != nil { return to }
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await Places.shared.source(e.source).fetch(e, to: to, progress: progress)
        return to
    }
    static func size() -> Int64 { FolderSize.of(dir) }
    static func clear() { try? FileManager.default.removeItem(at: dir) }
    private struct Hasher64 { var v: UInt64 = 0xcbf29ce484222325; mutating func add(_ s: String) { for b in s.utf8 { v = (v ^ UInt64(b)) &* 0x100000001b3 }; v = (v ^ 0xff) &* 0x100000001b3 }; var hex: String { String(v, radix: 16) } }
}
enum FolderSize {
    static func of(_ u: URL) -> Int64 {
        var n: Int64 = 0
        guard let w = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        for case let f as URL in w { n += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
        return n
    }
}
