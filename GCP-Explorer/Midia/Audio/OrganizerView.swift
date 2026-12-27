import SwiftUI
import UniformTypeIdentifiers

enum MediaOrganizePattern: String, CaseIterable, Identifiable, Sendable { case artist, date, type; var id: Self { self } }
struct MediaOrganizeEntry: Identifiable, Sendable { let id: UUID; let source: URL; let folder: String; let name: String; let bytes: Int }

/// Organizador de pastas: monta o plano e copia sem nunca sobrescrever.
enum MediaOrganizer {
    struct Input: Sendable { let id: UUID, source: URL, name: String, kind: MediaKind, artist: String?, album: String?, date: Date? }
    enum Outcome: Sendable { case copied(String), same }

    static func segment(_ s: String, _ fallback: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let t = String(s.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines)).prefix(60)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? fallback : t
    }
    static func plan(_ list: [Input], _ p: MediaOrganizePattern) async -> [MediaOrganizeEntry] {
        var out: [MediaOrganizeEntry] = []
        for i in list {
            let v = try? i.source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let type = i.kind == .audio ? "Musicas" : i.kind == .video ? "Videos" : "Fotos"
            var folder = type
            switch p {
            case .type: break
            case .date:
                let c = Calendar.current.dateComponents([.year, .month], from: i.date ?? v?.contentModificationDate ?? Date())
                folder = String(format: "%04d/%02d", c.year ?? 1970, c.month ?? 1)
            case .artist where i.kind == .audio:
                var artist = i.artist, album = i.album
                if artist == nil || album == nil { let t = await AudioTags.read(i.source); artist = artist ?? t.albumArtist ?? t.artist; album = album ?? t.album }
                folder = segment(artist ?? "", "Artista Desconhecido") + "/" + segment(album ?? "", "Sem Álbum")
            case .artist: break
            }
            out.append(MediaOrganizeEntry(id: i.id, source: i.source, folder: folder, name: AudioPaths.safe(i.name), bytes: v?.fileSize ?? 0))
        }
        return out
    }
    static func freeSpace(_ dir: URL) -> Int64? {
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let n = v?.volumeAvailableCapacityForImportantUsage, n > 0 { return n }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }
    /// Copia um arquivo por blocos (com progresso) para um nome provisório e só então dá o nome final.
    static func copy(_ e: MediaOrganizeEntry, to root: URL, progress: (Int) -> Void) throws -> Outcome {
        let fm = FileManager.default, dir = e.folder.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: true) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = dir.appendingPathComponent(e.name)
        if fm.fileExists(atPath: first.path), same(first, e.source) { progress(e.bytes); return .same }
        let part = dir.appendingPathComponent(".gcp-\(UUID().uuidString.prefix(8)).part")
        do {
            guard fm.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteNoPermission) }
            let i = try FileHandle(forReadingFrom: e.source), o = try FileHandle(forWritingTo: part)
            defer { try? i.close(); try? o.close() }
            var more = true
            while more {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let d = try i.read(upToCount: 1 << 20), !d.isEmpty else { more = false; return }
                    try o.write(contentsOf: d); progress(d.count)
                }
            }
            try o.synchronize()
            if e.bytes > 0, MediaConvertBatch.bytes(part) != MediaConvertBatch.bytes(e.source) { throw CocoaError(.fileWriteUnknown) }
            if let d = (try? fm.attributesOfItem(atPath: e.source.path))?[.modificationDate] { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: part.path) }
            let final = MediaConvertBatch.free(first)
            try fm.moveItem(at: part, to: final)
            return .copied(final.lastPathComponent)
        } catch { try? fm.removeItem(at: part); throw error }
    }
    private static func same(_ a: URL, _ b: URL) -> Bool { MediaConvertBatch.bytes(a) == MediaConvertBatch.bytes(b) && FileManager.default.contentsEqual(atPath: a.path, andPath: b.path) }
}

/// Envia mídias para uma pasta do app Arquivos (pen drive, HD, iCloud Drive) já organizadas.
struct OrganizerView: View {
    @ObservedObject private var library: MediaLibrary
    @State private var items: [MediaItem]
    @State private var pattern = MediaOrganizePattern.artist
    @State private var move = false
    @State private var folder: URL?
    @State private var plan: [MediaOrganizeEntry] = []
    @State private var free: Int64?
    @State private var building = false
    @State private var picking = false
    @State private var choosing = false
    @State private var confirming = false
    @State private var progress: Double?
    @State private var job: Task<Void, Never>?
    @State private var report: String?
    @State private var failures: [String] = []
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    init(library: MediaLibrary, items: [MediaItem] = []) { _library = ObservedObject(wrappedValue: library); _items = State(initialValue: items) }

    private var total: Int64 { plan.reduce(0) { $0 + Int64($1.bytes) } }
    private var lacking: Bool { free.map { $0 < total } ?? false }
    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("Organize {0} arquivo(s) em subpastas limpas automaticamente.", items.count)).foregroundStyle(palette.dim)
                HStack {
                    Button("Escolher arquivos…", systemImage: "plus") { picking = true }
                    Button("Toda a biblioteca") { items = library.items }
                    if !items.isEmpty { Button("Limpar lista") { items = [] } }
                }.buttonStyle(.gcp)
                PanelSection("Estrutura das pastas") { ChoiceChips(options: [(MediaOrganizePattern.artist, "Artista / Álbum"), (.date, "Ano / Mês"), (.type, "Tipo de mídia")], selection: $pattern) }
                PanelSection("Ação") {
                    ChoiceChips(options: [(false, "Copiar (seguro)"), (true, "Mover arquivos")], selection: $move)
                    if move { Text("Depois de copiar e conferir, os itens vão para a lixeira do app (30 dias).").font(.caption).foregroundStyle(palette.dim) }
                }
                PanelSection("Destino") {
                    Button { choosing = true } label: { Label(folder?.lastPathComponent ?? L("Escolher pasta de destino…"), systemImage: "externaldrive") }.buttonStyle(.gcp)
                    Text("Pen drive, HD, cartão ou iCloud Drive: tudo que aparece no app Arquivos.").font(.caption).foregroundStyle(palette.dim)
                    if let free { Label("Livre: \(size(free)) · Necessário: \(size(total))", systemImage: lacking ? "exclamationmark.triangle.fill" : "checkmark.circle").font(.footnote).foregroundStyle(lacking ? .red : palette.dim) }
                }
                if let report { Label(report, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                ForEach(failures, id: \.self) { Text($0).font(.footnote).foregroundStyle(.red) }
                PanelSection("Prévia") {
                    if building { ProgressView() } else if plan.isEmpty { Text("Escolha os arquivos para ver como as pastas vão ficar.").font(.footnote).foregroundStyle(palette.dim) }
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(folders, id: \.self) { f in
                            let l = plan.filter { $0.folder == f }
                            DisclosureGroup { ForEach(l) { e in Text(e.name).font(.footnote).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8) } } label: { Label("\(f) (\(l.count))", systemImage: "folder").frame(minHeight: 36) }
                        }
                    }
                }
            }.padding(14).disabled(progress != nil)
        }
        .background(palette.background)
        .navigationTitle("Organizar pastas").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { job?.cancel(); dismiss() } } }
        .safeAreaInset(edge: .bottom) {
            VStack {
                if let p = progress {
                    HStack { ProgressView(value: p); Button("Cancelar") { job?.cancel() }.buttonStyle(.gcp) }
                } else {
                    Button { if move { confirming = true } else { start() } } label: { Text(L("Organizar {0} arquivo(s)", plan.count)).frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary).disabled(plan.isEmpty || folder == nil || lacking || building)
                }
            }.padding(12).background(.bar)
        }
        .sheet(isPresented: $picking) { AudioLibraryPicker(library: library, kinds: Set(MediaKind.allCases)) { l in items += l.filter { i in !items.contains { $0.id == i.id } } }.themed() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { r in do { folder = try r.get(); measure() } catch { library.error = error.localizedDescription } }
        .confirmationDialog("Mover arquivos", isPresented: $confirming, titleVisibility: .visible) { Button("Mover arquivos", role: .destructive, action: start) } message: { Text("Cada arquivo só sai da biblioteca depois de copiado por inteiro. Ele fica 30 dias na lixeira do app.") }
        .task(id: "\(pattern.rawValue)\(items.map(\.id))") { await build() }
        .onDisappear { job?.cancel() }
    }
    private var folders: [String] { Array(Set(plan.map(\.folder))).sorted() }
    private func measure() {
        guard let folder else { return }
        let on = folder.startAccessingSecurityScopedResource()
        free = MediaOrganizer.freeSpace(folder)
        if on { folder.stopAccessingSecurityScopedResource() }
    }
    private func build() async {
        building = true; report = nil; failures = []
        let input = items.map { i -> MediaOrganizer.Input in
            let d = library.details(for: i)
            return .init(id: i.id, source: library.file(for: i), name: i.originalName, kind: i.kind, artist: d.tags?.albumArtist ?? d.tags?.artist, album: d.tags?.album, date: d.recordedAt ?? d.importedAt)
        }, p = pattern
        let r = await Task.detached { await MediaOrganizer.plan(input, p) }.value
        if !Task.isCancelled { plan = r; building = false }
    }
    private func start() {
        guard let folder else { return }
        progress = 0; report = nil; failures = []
        let list = plan, all = max(1, Double(total)), moving = move
        job = Task {
            let on = folder.startAccessingSecurityScopedResource()
            UIApplication.shared.isIdleTimerDisabled = true
            defer { if on { folder.stopAccessingSecurityScopedResource() }; progress = nil; UIApplication.shared.isIdleTimerDisabled = false; measure() }
            var done = 0, skipped = 0, bytes = 0.0
            for e in list {
                if Task.isCancelled { break }
                let base = bytes
                do {
                    let r = try await audioDetached { () -> MediaOrganizer.Outcome in
                        var sent = 0
                        return try MediaOrganizer.copy(e, to: folder) { n in sent += n; let v = (base + Double(sent)) / all; Task { @MainActor in if progress != nil { progress = min(1, v) } } }
                    }
                    if case .same = r { skipped += 1 } else { done += 1 }
                    if moving, let i = library.item(e.id) { library.remove(i) }
                } catch { if error is CancellationError { break }; failures.append("\(e.name): \(error.localizedDescription)") }
                bytes += Double(e.bytes)
            }
            report = L("{0} arquivo(s) organizados com sucesso", done) + (skipped > 0 ? " · " + L("{0} já estavam lá", skipped) : "")
            if moving { items = items.filter { library.item($0.id) != nil } }
        }
    }
}
