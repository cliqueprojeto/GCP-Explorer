import Foundation
import SwiftUI

/// Estado de um painel de arquivos: pasta atual, histórico, seleção e ordem.
@MainActor
final class Pane: ObservableObject, Identifiable {
    enum Sort: String, CaseIterable, Identifiable { case name = "Nome", date = "Data", size = "Tamanho", kind = "Tipo"; var id: Self { self } }
    let id = UUID()
    @Published private(set) var trail: [FolderRef]
    @Published private(set) var entries: [FileEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published var selection: Set<String> = []
    @Published var selecting = false { didSet { if !selecting { selection = [] } } }
    @Published var query = "" { didSet { if query != oldValue { find() } } }
    @Published private(set) var found: [FileEntry]?
    @Published private(set) var searching = false
    @Published var filter: FileKind?
    /// Só itens com alguma destas etiquetas.
    @Published var tagFilter: Set<String> = []
    @Published var sort = Sort(rawValue: UserDefaults.standard.string(forKey: "ex.sort") ?? "") ?? .name { didSet { UserDefaults.standard.set(sort.rawValue, forKey: "ex.sort") } }
    @Published var ascending = UserDefaults.standard.object(forKey: "ex.asc") as? Bool ?? true { didSet { UserDefaults.standard.set(ascending, forKey: "ex.asc") } }
    private var back: [[FolderRef]] = [], ahead: [[FolderRef]] = []
    private var loader: Task<Void, Never>?, finder: Task<Void, Never>?, watcher: DispatchSourceFileSystemObject?

    var folder: FolderRef { trail.last ?? Places.shared.app.root }
    var canBack: Bool { !back.isEmpty }
    var canAhead: Bool { !ahead.isEmpty }
    var canUp: Bool { trail.count > 1 }

    init(_ f: FolderRef) { trail = [f] }

    func open(_ f: FolderRef) { go(trail + [f]) }
    func reset(_ f: FolderRef) { go(Self.trail(to: f)) }
    func up() { if canUp { go(Array(trail.dropLast())) } }
    func jump(_ i: Int) { if i < trail.count - 1 { go(Array(trail.prefix(i + 1))) } }
    private func go(_ t: [FolderRef]) { guard t != trail else { return }; back.append(trail); ahead = []; show(t) }
    func goBack() { if let t = back.popLast() { ahead.append(trail); show(t) } }
    func goAhead() { if let t = ahead.popLast() { back.append(trail); show(t) } }
    private func show(_ t: [FolderRef]) { trail = t; entries = []; selecting = false; query = ""; filter = nil; tagFilter = []; reload() }

    /// Caminhos legíveis viram trilha completa; em nuvens por identificador, só raiz e pasta.
    static func trail(to f: FolderRef) -> [FolderRef] {
        guard let s = Places.shared.sources[f.source], !f.path.isEmpty else { return [f] }
        guard s is LocalSource || s is WebDAVSource || s is DropboxSource else { return [s.root, f] }
        var out = [s.root], path = ""
        for p in f.path.split(separator: "/") { path = path.isEmpty && !f.path.hasPrefix("/") ? String(p) : path + "/" + p; out.append(FolderRef(source: f.source, path: path, name: String(p))) }
        return out
    }

    func reload() {
        loader?.cancel()
        let f = folder; loading = true; error = nil
        loader = Task {
            do {
                let l = try await Places.shared.source(f.source).list(f)
                guard !Task.isCancelled, folder == f else { return }
                entries = l; selection.formIntersection(l.map(\.id))
            } catch { guard !Task.isCancelled, folder == f else { return }; if !(error is CancellationError) { entries = []; self.error = error.localizedDescription } }
            loading = false; watch()
        }
    }
    private func watch() {
        watcher?.cancel(); watcher = nil
        guard let s = Places.shared.sources[folder.source] as? LocalSource else { return }
        let fd = Darwin.open(s.url(folder).path, O_EVTONLY); guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        w.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.later() } }
        w.setCancelHandler { close(fd) }
        w.resume(); watcher = w
    }
    private var pending: Task<Void, Never>?
    private func later() { pending?.cancel(); pending = Task { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { reload() } } }

    private func find() {
        finder?.cancel(); found = nil
        let q = query.trimmingCharacters(in: .whitespaces), f = folder
        guard q.count > 1 else { searching = false; return }
        searching = true
        finder = Task {
            try? await Task.sleep(for: .milliseconds(350)); if Task.isCancelled { return }
            do {
                let r = try await Places.shared.source(f.source).search(q, in: f)
                if !Task.isCancelled { found = r; searching = false }
            } catch { if !Task.isCancelled { searching = false; Busy.shared.say(error.localizedDescription) } }
        }
    }

    var shown: [FileEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var l = q.isEmpty ? entries : found ?? entries.filter { $0.name.localizedStandardContains(q) }
        if let filter { l = l.filter { $0.kind == filter } }
        if !tagFilter.isEmpty { let t = Places.shared.tags; l = l.filter { !tagFilter.isDisjoint(with: t[$0.id] ?? []) } }
        // A raiz do Google Drive tem ordem própria.
        if folder.path.isEmpty, Places.shared.sources[folder.source] is GoogleDriveSource { return l }
        let up = ascending
        func less(_ a: FileEntry, _ b: FileEntry) -> Bool {
            let n = a.name.localizedStandardCompare(b.name) == .orderedAscending
            switch sort {
            case .name: return up ? n : b.name.localizedStandardCompare(a.name) == .orderedAscending
            case .date: let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast; return x == y ? n : up ? x < y : x > y
            case .size: let x = a.size ?? 0, y = b.size ?? 0; return x == y ? n : up ? x < y : x > y
            case .kind: return a.ext == b.ext ? n : up ? a.ext < b.ext : a.ext > b.ext
            }
        }
        return l.sorted { $0.isFolder == $1.isFolder ? less($0, $1) : $0.isFolder }
    }
    var picked: [FileEntry] { shown.filter { selection.contains($0.id) } }
}

/// Telas do app e ações sobre arquivos.
@MainActor
final class Explorer: ObservableObject {
    static let shared = Explorer()
    enum Section: Hashable { case home, files, tagged(String), trash, pdf, browser, wifi, media, transfers, accounts, settings, tools, space }
    enum Screen: Identifiable {
        case pdf(FileEntry, URL), text(FileEntry, URL), player(FileEntry, URL), look(FileEntry, URL, [FileEntry]), scan(FolderRef)
        var id: String { switch self { case .pdf(let e, _): "p" + e.id; case .text(let e, _): "t" + e.id; case .player(let e, _): "v" + e.id; case .look(let e, _, _): "l" + e.id; case .scan(let f): "s" + f.id } }
    }
    enum Sheet: Identifiable {
        case share([URL]), info(FileEntry), tags, folderLook([FileEntry]), pdfTool(PDFTool, [URL]), connect, pickFolder(String, (FolderRef) -> Void), rename([FileEntry]), compress([FileEntry]), archive(FileEntry, URL), assistant([FileEntry], DocTask?), arrived([FileEntry]), certificate([FileEntry]), signatures(URL)
        var id: String { switch self { case .share: "share"; case .info(let e): "i" + e.id; case .tags: "tags"; case .folderLook: "pasta"; case .pdfTool(let t, _): t.rawValue; case .connect: "c"; case .pickFolder: "f"; case .rename: "r"; case .compress: "z"; case .archive(let e, _): "a" + e.id; case .assistant: "ia"; case .arrived: "novo"; case .certificate: "cert"; case .signatures: "ass" } }
    }
    @Published var section: Section = .home
    @Published var screen: Screen?
    @Published var sheet: Sheet?
    @Published var linking = false
    /// Assistente aberto ao lado dos arquivos.
    @Published var assistant = false
    /// O arquivo aberto tem alterações que se perderiam ao trocar de tela.
    var unsaved = false
    /// Pede o nome de uma nova pasta no painel ativo.
    @Published var naming = false
    @Published var dual = UserDefaults.standard.bool(forKey: "ex.dual") { didSet { UserDefaults.standard.set(dual, forKey: "ex.dual"); if !dual { active = left } } }
    @Published var grid = UserDefaults.standard.object(forKey: "ex.grid") as? Bool ?? true { didSet { UserDefaults.standard.set(grid, forKey: "ex.grid") } }
    @Published private(set) var clip: (items: [FileEntry], cut: Bool)?
    let left: Pane, right: Pane
    @Published var active: Pane
    /// Itens em arrasto dentro do app.
    var dragging: [FileEntry] = []

    private init() { left = Pane(Places.shared.app.root); right = Pane(Places.shared.app.root); active = left }
    private var panes: [Pane] { [left, right] }

    func show(_ f: FolderRef) { active.reset(f); section = .files }
    func changed(_ f: FolderRef) { for p in panes where p.folder == f { p.reload() } }
    func refresh() { Places.shared.reconnect(); for p in panes where !p.loading { p.reload() } }
    func sourceGone(_ id: String) { for p in panes where p.folder.source == id { p.reset(Places.shared.app.root) } }
    /// Pasta que recebe resultados de ferramentas: a aberta, se aceitar arquivos.
    var output: FolderRef {
        let f = active.folder
        if Places.shared.sources[f.source] is GoogleDriveSource, ["", "@shared", "@drives"].contains(f.path) { return Places.shared.app.root }
        return Places.shared.sources[f.source] == nil ? Places.shared.app.root : f
    }

    // MARK: Abrir

    func open(_ e: FileEntry, among list: [FileEntry] = []) {
        if e.isFolder { active.open(e.folder); section = .files; return }
        local(e) { u in
            Places.shared.touch(e)
            let o = Openers.shared.choice(e); if o != Opener.usual(e) { self.show(e, u, o, list); return }
            if [.image, .audio, .video].contains(e.kind), self.showMedia(e, u, list) { return }
            switch e.kind {
            case .pdf: self.screen = .pdf(e, u)
            case .text: self.screen = .text(e, u)
            case .audio, .video:
                if ["mp4", "m4v", "mov", "mp3", "m4a", "aac", "wav", "aiff", "aif", "caf", "flac", "m4b", "3gp"].contains(e.ext) { self.screen = .player(e, u) } else { self.toMedia([e]) }
            case .archive: self.sheet = .archive(e, u)
            default: self.screen = .look(e, u, e.kind == .image ? list.filter { $0.kind == .image && $0.url != nil } : [])
            }
        }
    }
    /// Abre com a tela pedida, sem mudar o padrão.
    func open(_ e: FileEntry, with o: Opener) { local(e) { u in Places.shared.touch(e); self.show(e, u, o, []) } }
    private func show(_ e: FileEntry, _ u: URL, _ o: Opener, _ list: [FileEntry]) {
        let lib = MediaLibrary.shared, app = AppState.shared
        switch o {
        case .viewer: if !showMedia(e, u, list) { toMedia([e]) }
        case .player: screen = .player(e, u)
        case .photo: if let i = lib.open(u, e) { app.tool = .edit(i) } else { screen = .look(e, u, []) }
        case .audio: app.tool = lib.open(u, e).map { .audioStudio($0) } ?? .audioFile(u)
        case .reader: PDFSession.start = nil; screen = .pdf(e, u)
        case .pdfEdit: PDFSession.start = .edit; screen = .pdf(e, u)
        case .pdfInk: PDFSession.start = .pen; screen = .pdf(e, u)
        case .text: screen = .text(e, u)
        case .archive: sheet = .archive(e, u)
        case .assistant: sheet = .assistant([e], nil)
        case .look: screen = .look(e, u, [])
        case .other: OtherApps.shared.open(u)
        }
    }
    /// Fotos, vídeos e músicas abrem no visualizador do app, junto com os vizinhos da pasta.
    private func showMedia(_ e: FileEntry, _ u: URL, _ list: [FileEntry]) -> Bool {
        let lib = MediaLibrary.shared, app = AppState.shared
        guard let i = lib.open(u, e) else { return false }
        let near = list.filter { $0.id != e.id || e.url == nil }.isEmpty || e.url == nil ? [i] : list.compactMap { x in x.id == e.id ? i : x.url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? lib.open($0, x) : nil } }
        if i.kind == .audio { app.play(near, from: i); app.showPlayer = true } else { app.loose = near.filter { $0.kind != .audio }; app.viewing = i }
        return true
    }
    private var arrivals: [URL] = [], arriving: Task<Void, Never>?
    /// Arquivo vindo de outro app (Abrir com, Compartilhar, Atalhos): junta os que chegam em sequência e mostra as ações.
    func arrived(_ url: URL) {
        guard url.isFileURL else { ImportCenter.shared.open(url); return }
        arrivals.append(url); _ = url.startAccessingSecurityScopedResource(); arriving?.cancel()
        arriving = Task {
            try? await Task.sleep(for: .milliseconds(450)); guard !Task.isCancelled else { return }
            let l = arrivals; arrivals = []; let e = l.compactMap { u in defer { u.stopAccessingSecurityScopedResource() }; return keep(u) }
            guard !e.isEmpty else { return }
            // Com outra tela aberta, nada é fechado: pode haver trabalho sem salvar.
            if screen != nil || sheet != nil || AppState.shared.viewing != nil || AppState.shared.tool != nil { Busy.shared.say(L("Recebido na pasta Recebidos")) } else { sheet = .arrived(e) }
        }
    }
    /// Baixa se for preciso, mostrando o progresso, e entrega o arquivo local.
    func local(_ e: FileEntry, _ then: @escaping @MainActor (URL) -> Void) { locals([e]) { if let u = $0.first { then(u) } } }
    func locals(_ list: [FileEntry], _ then: @escaping @MainActor ([URL]) -> Void) {
        let files = list.filter { !$0.isFolder }
        if files.allSatisfy({ $0.url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }) { then(files.compactMap(\.url)); return }
        Busy.shared.run("Abrindo…") {
            var out: [URL] = []
            for (n, e) in files.enumerated() {
                out.append(try await CloudCache.local(e) { p in Task { @MainActor in if Busy.shared.title != nil { Busy.shared.progress = (Double(n) + p) / Double(files.count) } } })
                try Task.checkCancellation()
            }
            then(out)
        }
    }
    /// Devolve ao lugar de origem um arquivo editado no app.
    func save(_ file: URL, over e: FileEntry) async throws {
        let s = try Places.shared.source(e.source)
        if let u = e.url, u.path == file.path { changed(FolderRef(source: e.source, path: e.parent ?? "", name: "")); return }
        try await s.store(file, name: e.name, in: FolderRef(source: e.source, path: e.parent ?? "", name: ""), replacing: e, progress: { _ in })
        changed(FolderRef(source: e.source, path: e.parent ?? "", name: ""))
    }

    // MARK: Ações

    func share(_ list: [FileEntry]) { locals(list) { if !$0.isEmpty { self.sheet = .share($0) } else { Busy.shared.say(L("Compacte a pasta para compartilhar.")) } } }
    func copy(_ list: [FileEntry], cut: Bool) { clip = (list, cut); Busy.shared.say(L(cut ? "Pronto para mover. Abra o destino e toque em Colar." : "Copiado. Abra o destino e toque em Colar.")) }
    func paste(in f: FolderRef) { guard let c = clip else { return }; Transfers.shared.transfer(c.items, to: f, move: c.cut); if c.cut { clip = nil } }
    func duplicate(_ list: [FileEntry]) { if let e = list.first { Transfers.shared.transfer(list, to: FolderRef(source: e.source, path: e.parent ?? "", name: ""), move: false) } }
    func newFolder(_ name: String, in f: FolderRef) {
        Busy.shared.run("Criando pasta…") { _ = try await Places.shared.source(f.source).makeFolder(FileNames.valid(name), in: f); self.changed(f) }
    }
    func newText(_ name: String, in f: FolderRef) {
        Busy.shared.run("Criando arquivo…") {
            var n = try FileNames.valid(name); if (n as NSString).pathExtension.isEmpty { n += ".txt" }
            let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
            let u = d.appendingPathComponent(n); try Data().write(to: u)
            try await Transfers.store([u], to: f)
        }
    }
    func rename(_ e: FileEntry, _ name: String) async throws {
        let n = try FileNames.valid(name); guard n != e.name else { return }
        let s = try Places.shared.source(e.source)
        try await s.rename(e, to: n)
        var new = e; new.name = n
        if !(s is GoogleDriveSource || s is OneDriveSource) { let p = e.parent ?? ""; new.path = p.isEmpty && !e.path.hasPrefix("/") ? n : p + "/" + n }
        Places.shared.moved(e, to: new)
        changed(FolderRef(source: e.source, path: e.parent ?? "", name: ""))
    }
    /// Aviso certo para cada lugar: o que vai para a lixeira e o que some de vez.
    func removalNote(_ list: [FileEntry]) -> String {
        guard let e = list.first, let s = Places.shared.sources[e.source] else { return "" }
        if e.source == Places.appID { return L("Vai para a Lixeira do app por 30 dias.") }
        return s is LocalSource || s is WebDAVSource || s is FTPSource ? L("A exclusão neste local é definitiva.") : L("Vai para a lixeira do serviço.")
    }
    func remove(_ list: [FileEntry]) {
        guard let first = list.first else { return }
        Busy.shared.run("Excluindo…") {
            defer { self.active.selecting = false; self.changed(FolderRef(source: first.source, path: first.parent ?? "", name: "")) }
            let s = try Places.shared.source(first.source)
            for (n, e) in list.enumerated() { try Task.checkCancellation(); try await s.remove(e); Places.shared.moved(e, to: nil); Busy.shared.progress = Double(n + 1) / Double(list.count) }
        }
    }
    func compress(_ list: [FileEntry], name base: String, format: Archive.Format, password: String) {
        guard let first = list.first else { return }
        let to = FolderRef(source: first.source, path: first.parent ?? "", name: ""), name = FileNames.safe(base) + "." + format.ext
        Transfers.shared.add(L("Compactar") + " · " + name, icon: "doc.zipper") { job in
            let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
            var urls: [URL] = []
            for e in list { if let u = e.url { urls.append(u) } else { urls.append(try await Self.gather(e, in: d.appendingPathComponent("o"), job: job)) } }
            let out = d.appendingPathComponent(name), all = urls, r = job.report(0.3, 0.6)
            let t = Task.detached { for u in all { try LocalSource.read(u) { _ in } }; try Archive.create(all, to: out, format: format, password: password, progress: r) }
            try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
            try await Transfers.store([out], to: to)
        }
        active.selecting = false
    }
    /// Baixa uma pasta inteira da nuvem para uma pasta temporária.
    private static func gather(_ e: FileEntry, in dir: URL, job: Transfers.Job) async throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = FileNames.free(in: dir, FileNames.safe(e.name)), s = try Places.shared.source(e.source)
        job.detail = e.name
        guard e.isFolder else { try await s.fetch(e, to: to, progress: { _ in }); return to }
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        for k in try await s.list(e.folder) { _ = try await gather(k, in: to, job: job) }
        return to
    }
    func extract(_ e: FileEntry, password: String = "", only: Set<String>? = nil) {
        let to = FolderRef(source: e.source, path: e.parent ?? "", name: "")
        Transfers.shared.add(L("Extrair") + " · " + e.name, icon: "arrow.up.bin") { job in
            let u = try await CloudCache.local(e, progress: job.report(0, 0.3))
            let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
            let out = d.appendingPathComponent(FileNames.safe((e.name as NSString).deletingPathExtension)), r = job.report(0.3, 0.6)
            let t = Task.detached { try LocalSource.read(u) { f in
                // ZIP comum usa o leitor próprio, que confere cada arquivo; o resto vai para a biblioteca do sistema.
                if e.ext == "zip", password.isEmpty, only == nil { do { try ZipArchive.extract(f, to: out, progress: r); return } catch FileFailure.encryptedZip { try? FileManager.default.removeItem(at: out) } }
                try Archive.extract(f, to: out, password: password, only: only, progress: r)
            } }
            try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
            // Um único item dentro não precisa de outra pasta em volta.
            let inside = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
            guard !inside.isEmpty else { throw FileFailure.badZip }
            try await Transfers.store(inside.count == 1 ? inside : [out], to: to, job: nil)
        }
        Busy.shared.say(L("Extraindo {0}…", e.name))
    }
    /// Entrega os arquivos às ferramentas de mídia, que trabalham sobre a biblioteca do app.
    func withMedia(_ list: [FileEntry], _ then: @escaping ([MediaItem]) -> Void) { locals(list) { self.withMedia(urls: $0, then) } }
    func withMedia(urls: [URL], _ then: @escaping ([MediaItem]) -> Void) {
        guard !urls.isEmpty else { return }
        Task {
            while Busy.shared.title != nil { try? await Task.sleep(for: .milliseconds(100)) }
            Busy.shared.run("Preparando…") {
                let on = urls.filter { $0.startAccessingSecurityScopedResource() }; defer { on.forEach { $0.stopAccessingSecurityScopedResource() } }
                let r = await MediaLibrary.shared.importFiles(urls)
                if let f = r.failures.first { MediaLibrary.shared.error = f }
                if !r.items.isEmpty { Task { while Busy.shared.title != nil { try? await Task.sleep(for: .milliseconds(100)) }; then(r.items) } }
            }
        }
    }
    func editPDF(_ e: FileEntry?, _ t: PDFSession.Tool) {
        guard let e else { Importer.shared.ask([.pdf]) { if let u = $0.first { PDFSession.start = t; self.receive(u) } }; return }
        local(e) { u in Places.shared.touch(e); PDFSession.start = t; self.screen = .pdf(e, u) }
    }
    /// Nota pronta para escrever, com data no nome.
    func newNote() {
        let f = output, n = L("Nota") + " " + Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))h\(minute: .twoDigits)", timeZone: .current, calendar: .current)) + ".md"
        Busy.shared.run("Criando arquivo…") {
            let d = try TempFolder.make(); defer { try? FileManager.default.removeItem(at: d) }
            let u = d.appendingPathComponent(n); try Data().write(to: u); let s = try Places.shared.source(f.source)
            let name = FileNames.free(n, taken: Set(try await s.list(f).map(\.name))); try await s.store(u, name: name, in: f, replacing: nil, progress: { _ in })
            self.changed(f); if let e = try await s.list(f).first(where: { $0.name == name }) { self.open(e) }
        }
    }
    /// Leva fotos, vídeos e músicas para a biblioteca de mídia do app.
    func toMedia(_ list: [FileEntry]) {
        locals(list.filter { [.image, .video, .audio].contains($0.kind) }) { urls in
            guard !urls.isEmpty else { return }
            self.section = .media; AppState.shared.go(.all)
            // Espera o aviso de download sair antes de começar outra tarefa.
            Task { while Busy.shared.title != nil { try? await Task.sleep(for: .milliseconds(100)) }; ImportCenter.shared.add(urls, open: urls.count == 1) }
        }
    }
    /// Arquivo vindo de outro app ("Abrir com", AirDrop, Compartilhar).
    func receive(_ url: URL) {
        guard url.isFileURL else { ImportCenter.shared.open(url); return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let e = keep(url) { open(e) }
    }
    /// Usa o arquivo no lugar, se ele já está em um local conhecido; senão guarda em Recebidos.
    private func keep(_ url: URL) -> FileEntry? {
        for s in Places.shared.sources.values.compactMap({ $0 as? LocalSource }) {
            if let r = s.relative(url), !r.isEmpty, !r.hasPrefix("Inbox/"), let e = s.entry(url, parent: (r as NSString).deletingLastPathComponent) { return e }
        }
        do {
            let s = Places.shared.app, dir = s.url(L("Recebidos"))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let to = FileNames.free(in: dir, FileNames.safe(url.lastPathComponent))
            try LocalSource.read(url) { try FileManager.default.copyItem(at: $0, to: to) }
            if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
            show(FolderRef(source: s.id, path: L("Recebidos"), name: L("Recebidos"))); return s.entry(to, parent: L("Recebidos"))
        } catch { MediaLibrary.shared.error = error.localizedDescription; return nil }
    }
}
