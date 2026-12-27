import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Todas as entradas de mídia: Arquivos, pasta vinculada, Fotos, colar, soltar, Abrir com/Compartilhar.
@MainActor
final class ImportCenter: ObservableObject {
    static let shared = ImportCenter()
    enum Picker { case files, copyFolder, linkFolder }
    @Published var picker: Picker?
    @Published var photos = false
    @Published var albums = false
    @Published var link = false

    static var types: [UTType] {
        [.image, .movie, .audio, .rawImage] + (Array(MediaKind.videoExt) + Array(MediaKind.audioExt) + Array(MediaKind.rawExt)).sorted().compactMap { UTType(filenameExtension: $0) }
    }
    private var album: UUID? { if case .album(let id) = AppState.shared.section { return id }; return nil }

    func add(_ urls: [URL], cleanup: [URL] = [], open: Bool = false) {
        guard !urls.isEmpty else { return }
        let album = self.album
        Busy.shared.run("Importando mídia…") {
            defer { for c in cleanup { try? FileManager.default.removeItem(at: c) } }
            // Pastas entram com todo o conteúdo reconhecido.
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            let files = await Task.detached { urls.flatMap { Self.expand($0) } }.value
            let r = await MediaLibrary.shared.importFiles(files, album: album) { Busy.shared.progress = $0 }
            Self.report(r.items.count, r.failures)
            if open, r.items.count == 1, let i = r.items.first { AppState.shared.open(i) }
        }
    }
    static func report(_ n: Int, _ failures: [String]) {
        if n > 0 { Busy.shared.say(L("{0} itens importados", n)) }
        if !failures.isEmpty { MediaLibrary.shared.error = failures.prefix(12).joined(separator: "\n") + (failures.count > 12 ? "\n+\(failures.count - 12)" : "") }
    }
    nonisolated static func expand(_ url: URL) -> [URL] {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return [url] }
        let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return (walk?.allObjects as? [URL] ?? []).filter { MediaKind.identify($0) != nil }
    }

    func add(photos picks: [PhotosPickerItem]) {
        let album = self.album
        Busy.shared.run("Importando do Fotos…") {
            var ok = 0, failures: [String] = []
            for (n, p) in picks.enumerated() {
                try Task.checkCancellation()
                do {
                    guard let f = try await p.loadTransferable(type: ImportedPhoto.self) else { throw MediaFailure.noImage }
                    let r = await MediaLibrary.shared.importFiles([f.url], album: album)
                    ok += r.items.count; failures += r.failures
                    try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent())
                } catch { failures.append(error.localizedDescription) }
                Busy.shared.progress = Double(n + 1) / Double(picks.count)
            }
            Self.report(ok, failures)
        }
    }

    static func copy(_ items: [MediaItem]) {
        UIPasteboard.general.itemProviders = items.compactMap { i in
            let p = NSItemProvider(contentsOf: MediaLibrary.shared.file(for: i)); p?.suggestedName = (i.originalName as NSString).deletingPathExtension; return p
        }
        Busy.shared.say(L("Copiado"))
    }
    func paste() {
        let providers = UIPasteboard.general.itemProviders
        guard !providers.isEmpty else { Busy.shared.say(L("Nada para colar.")); return }
        load(providers)
    }
    func load(_ providers: [NSItemProvider]) {
        Task {
            var urls: [URL] = [], dirs: [URL] = []
            for p in providers {
                guard let type = p.registeredTypeIdentifiers.first(where: { t in [UTType.image, .movie, .audio].contains { UTType(t)?.conforms(to: $0) == true } }) else { continue }
                let got: URL? = await withCheckedContinuation { c in
                    p.loadFileRepresentation(forTypeIdentifier: type) { u, _ in
                        guard let u else { c.resume(returning: nil); return }
                        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let ext = u.pathExtension.isEmpty ? (UTType(type)?.preferredFilenameExtension ?? "png") : u.pathExtension
                        let out = dir.appendingPathComponent((p.suggestedName ?? L("Colado")) as String).appendingPathExtension(ext)
                        c.resume(returning: (try? FileManager.default.copyItem(at: u, to: out)) != nil ? out : nil)
                    }
                }
                if let got { urls.append(got); dirs.append(got.deletingLastPathComponent()) }
            }
            if urls.isEmpty { Busy.shared.say(L("Nada para colar.")) } else { add(urls, cleanup: dirs) }
        }
    }

    private var opened: [URL] = [], opening: Task<Void, Never>?
    /// Vários arquivos abertos juntos chegam um a um: junta todos, espera a tarefa atual e abre o primeiro.
    private func openPending() async {
        var first: MediaItem?
        while !opened.isEmpty {
            try? await Task.sleep(for: .milliseconds(250))
            while Busy.shared.title != nil { try? await Task.sleep(for: .milliseconds(300)) }
            let urls = opened; opened = []
            let library = MediaLibrary.shared
            var failures: [String] = []
            for (n, url) in urls.enumerated() {
                if urls.count > 1 || Self.large(url) { Busy.shared.say(L("Abrindo {0}…", url.lastPathComponent)) }
                if let i = await existing(url) { if first == nil { first = i } } else {
                    let r = await library.importFiles([url])
                    if first == nil { first = r.items.first }
                    failures += r.failures
                }
                // Cópia que o sistema deixou para o app (Compartilhar, AirDrop).
                if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
                if shared.remove(url) != nil {
                    try? FileManager.default.removeItem(at: url)
                    let dir = url.deletingLastPathComponent()
                    if !shared.contains(where: { $0.deletingLastPathComponent() == dir }) { try? FileManager.default.removeItem(at: dir) }
                }
                if n == 0, let first { AppState.shared.openExternal(first) }
            }
            if !failures.isEmpty { Self.report(0, failures) }
        }
    }
    nonisolated private static func large(_ url: URL) -> Bool { ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 50_000_000 }
    /// O mesmo arquivo aberto de novo não vira outra cópia na biblioteca.
    private func existing(_ url: URL) async -> MediaItem? {
        let library = MediaLibrary.shared
        let same = library.items.filter { $0.originalName == url.lastPathComponent }.map { ($0, library.file(for: $0)) }
        return await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return same.first { FileManager.default.contentsEqual(atPath: $0.1.path, andPath: url.path) }?.0
        }.value
    }

    private var shared: Set<URL> = []
    /// Mídias e links deixados pela extensão Compartilhar.
    func receiveShared() {
        for dir in ShareInbox.pending() {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
            for f in files where !shared.contains(f) {
                if f.lastPathComponent == ShareInbox.linkFile {
                    if let s = try? String(contentsOf: f, encoding: .utf8), let u = URL(string: s) { DownloadCenter.shared.open(url: u); AppState.shared.go(.downloads) }
                    try? FileManager.default.removeItem(at: dir)
                } else { shared.insert(f); open(f) }
            }
            if files.isEmpty { try? FileManager.default.removeItem(at: dir) }
        }
    }
    /// "Abrir com" e "Compartilhar → Fluid Midia" de outros apps.
    func open(_ url: URL) {
        if url.isFileURL {
            opened.append(url)
            guard opening == nil else { return }
            opening = Task { await openPending(); opening = nil }
        } else if let s = URLComponents(url: url, resolvingAgainstBaseURL: false), s.scheme == "gcpexplorer", s.host == "import" { receiveShared(); return }
        else if let s = URLComponents(url: url, resolvingAgainstBaseURL: false), s.scheme == "gcpexplorer", s.host == "download",
                  let u = s.queryItems?.first(where: { $0.name == "url" })?.value.flatMap(URL.init(string:)), ["http", "https"].contains(u.scheme ?? "") {
            // Só preenche a tela de downloads: outro app não inicia nada sozinho.
            DownloadCenter.shared.open(url: u)
            AppState.shared.go(.downloads)
        }
    }
}

struct ImportButtons: View {
    @ObservedObject var c = ImportCenter.shared
    var body: some View {
        Button("Importar do app Fotos", systemImage: "photo.on.rectangle") { c.photos = true }
        Button("Importar álbum do Fotos", systemImage: "rectangle.stack") { c.albums = true }
        Button("Importar arquivos", systemImage: "doc.badge.plus") { c.picker = .files }
        Button("Importar pasta (copiar)", systemImage: "folder.badge.plus") { c.picker = .copyFolder }
        Button("Vincular pasta ou pendrive", systemImage: "externaldrive.badge.plus") { c.picker = .linkFolder }
        Button("Colar", systemImage: "doc.on.clipboard") { c.paste() }.keyboardShortcut("v", modifiers: [.command, .shift])
    }
}

struct ImportHost: ViewModifier {
    @ObservedObject var c = ImportCenter.shared
    @State private var picks: [PhotosPickerItem] = []
    @State private var mode: ImportCenter.Picker = .files
    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $c.photos, selection: $picks, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: picks) { if !picks.isEmpty { c.add(photos: picks); picks = [] } }
            .onChange(of: c.picker) { if let m = c.picker { mode = m } }
            .fileImporter(isPresented: Binding(get: { c.picker != nil }, set: { if !$0 { c.picker = nil } }),
                          allowedContentTypes: mode == .files && c.picker != .copyFolder && c.picker != .linkFolder ? ImportCenter.types : [.folder], allowsMultipleSelection: true) { r in
                switch r {
                case .success(let urls):
                    if mode == .linkFolder {
                        Busy.shared.run("Lendo a pasta…") {
                            for u in urls { try MediaLibrary.shared.link(folder: u) }
                            await MediaLibrary.shared.refreshFolders()
                            if let f = MediaLibrary.shared.catalog.folders.last { AppState.shared.go(.folder(f.id)) }
                        }
                    } else { c.add(urls) }
                case .failure(let e): MediaLibrary.shared.error = e.localizedDescription
                }
            }
            .sheet(isPresented: $c.albums) { PhotoAlbumsView().themed() }
    }
}

/// Importa álbuns inteiros do Fotos, com os originais (RAW, Live, HEIC) e sem repetir o que já veio.
struct PhotoAlbumsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [(id: String, name: String, count: Int)] = []
    @State private var denied = false
    @AppStorage("photos.imported") private var importedRaw = ""
    var body: some View {
        NavigationStack {
            List {
                if denied {
                    ContentUnavailableView { Label("Sem acesso ao Fotos", systemImage: "lock") } description: { Text("Libere o acesso em Ajustes para importar álbuns. O seletor de fotos funciona sem essa permissão.") } actions: {
                        Button("Abrir Ajustes") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                    }
                }
                ForEach(albums, id: \.id) { a in
                    Button { importAlbum(a.id) } label: { HStack { Label(a.name, systemImage: "rectangle.stack"); Spacer(); Text("\(a.count)").foregroundStyle(.secondary) } }
                }
            }
            .gcpForm().navigationTitle("Álbuns do Fotos").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            .task { await load() }
        }
    }
    private func load() async {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard s == .authorized || s == .limited else { denied = true; return }
        var out: [(id: String, name: String, count: Int)] = []
        for (type, sub) in [(PHAssetCollectionType.smartAlbum, PHAssetCollectionSubtype.any), (.album, .any)] {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: sub, options: nil).enumerateObjects { c, _, _ in
                let n = PHAsset.fetchAssets(in: c, options: nil).count
                if n > 0, c.assetCollectionSubtype != .smartAlbumAllHidden { out.append((c.localIdentifier, c.localizedTitle ?? "—", n)) }
            }
        }
        albums = out
    }
    private func importAlbum(_ id: String) {
        dismiss()
        Busy.shared.run("Importando do Fotos…") {
            guard let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else { return }
            var done = Set(importedRaw.split(separator: "|").map(String.init))
            let list = PHAsset.fetchAssets(in: c, options: nil)
            var ok = 0, failures: [String] = []
            defer { importedRaw = done.joined(separator: "|"); ImportCenter.report(ok, failures) }
            for n in 0..<list.count {
                try Task.checkCancellation()
                let a = list.object(at: n)
                Busy.shared.progress = Double(n) / Double(list.count)
                if done.contains(a.localIdentifier) { continue }
                let all = PHAssetResource.assetResources(for: a)
                guard let res = all.first(where: { [.photo, .video, .audio].contains($0.type) }) ?? all.first else { continue }
                let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: dir) }
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let out = dir.appendingPathComponent(res.originalFilename)
                    let o = PHAssetResourceRequestOptions(); o.isNetworkAccessAllowed = true
                    try await PHAssetResourceManager.default().writeData(for: res, toFile: out, options: o)
                    let r = await MediaLibrary.shared.importFiles([out])
                    if let i = r.items.first {
                        ok += 1; done.insert(a.localIdentifier)
                        MediaLibrary.shared.editDetails(i) { d in
                            if i.kind != .photo, let date = a.creationDate { d.recordedAt = date }
                            if d.location == nil, let l = a.location { d.location = CatalogLocation(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude) }
                            if a.isFavorite, d.stars == 0 { d.stars = 5 }
                        }
                    }
                    failures += r.failures
                } catch { failures.append("\(res.originalFilename): \(error.localizedDescription)") }
            }
        }
    }
}
