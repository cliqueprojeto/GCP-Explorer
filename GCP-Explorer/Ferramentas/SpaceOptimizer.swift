import Charts
import CryptoKit
import SwiftUI

/// Medição de uma pasta: arquivos, subpastas com o total de cada uma e quem está dentro de quem.
struct SpaceScan: Sendable {
    enum Cat: String, CaseIterable, Identifiable, Sendable {
        case video, photo, audio, pdf, document, archive, other
        var id: Self { self }
        var label: String { switch self { case .video: "Vídeos"; case .photo: "Imagens"; case .audio: "Áudio"; case .pdf: "PDF"; case .document: "Documentos"; case .archive: "Compactados"; case .other: "Outros" } }
        var icon: String { switch self { case .video: "film.fill"; case .photo: "photo.fill"; case .audio: "music.note"; case .pdf: "doc.richtext.fill"; case .document: "doc.text.fill"; case .archive: "doc.zipper"; case .other: "doc.fill" } }
        /// Cores conferidas para daltonismo, em claro e escuro.
        var color: Color {
            let (l, d): (UInt32, UInt32) = switch self { case .video: (0x257de0, 0x338ced); case .photo: (0xf47230, 0xe76624); case .audio: (0x00b894, 0x00a888); case .pdf: (0xf2a600, 0xd28e05); case .document: (0xee7fac, 0xe24d8b); case .archive: (0x008a17, 0x0aac23); case .other: (0x8a93a6, 0x7c8496) }
            return Color(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? d : l)) })
        }
        static func of(_ e: FileEntry) -> Cat { switch e.kind { case .video: .video; case .image: .photo; case .audio: .audio; case .pdf: .pdf; case .document, .sheet, .slides, .text: .document; case .archive: .archive; default: .other } }
    }
    struct File: Identifiable, Hashable, Sendable { let entry: FileEntry, bytes: Int64; var media: UUID?; var id: String { entry.id }; var cat: Cat { Cat.of(entry) } }
    var files: [File] = [], folders: [FileEntry] = [], total: Int64 = 0
    /// Conteúdo direto de cada pasta, pelo código dela.
    var kids: [String: [FileEntry]] = [:]

    static func local(_ s: LocalSource, _ f: FolderRef) async -> SpaceScan {
        let t = Task.detached(priority: .userInitiated) { () -> SpaceScan in
            var o = SpaceScan(), sums: [String: Int64] = [:], dirs: [FileEntry] = []; let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
            guard let w = FileManager.default.enumerator(at: s.url(f), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return o }
            while let u = w.nextObject() as? URL {
                if Task.isCancelled { break }
                guard let p = s.relative(u.deletingLastPathComponent()), var e = s.entry(u, parent: p) else { continue }
                if e.isFolder { dirs.append(e); continue }
                // Espaço ocupado de fato; arquivo que está só na nuvem conta zero.
                let v = try? u.resourceValues(forKeys: Set(keys)), b = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0); e.size = b
                o.files.append(File(entry: e, bytes: b)); o.total += b; o.kids[s.id + "|" + p, default: []].append(e)
                var at = p; while true { sums[at, default: 0] += b; if at.isEmpty || at == f.path { break }; at = (at as NSString).deletingLastPathComponent }
            }
            for var d in dirs { d.size = sums[d.path] ?? 0; o.folders.append(d); o.kids[s.id + "|" + (d.parent ?? ""), default: []].append(d) }
            return o
        }
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }
    /// Nuvens não informam o total das pastas: é preciso percorrer uma a uma.
    static func cloud(_ s: any FileSource, _ f: FolderRef, limit: Int = 4000, step: @escaping @MainActor (Int) -> Void) async throws -> SpaceScan {
        var o = SpaceScan(), todo = [f], up: [String: String] = [:], sums: [String: Int64] = [:], seen: Set<String> = [f.id]
        while !todo.isEmpty, o.files.count < limit {
            try Task.checkCancellation(); let d = todo.removeFirst()
            for e in try await s.list(d) {
                o.kids[d.id, default: []].append(e); up[e.id] = d.id
                if e.isFolder { if seen.insert(e.id).inserted { o.folders.append(e); todo.append(e.folder) }; continue }
                let b = e.size ?? 0; o.files.append(File(entry: e, bytes: b)); o.total += b; var at: String? = d.id, n = 0; while let k = at, n < 100 { sums[k, default: 0] += b; at = up[k]; n += 1 }
            }
            await step(o.files.count)
        }
        o.folders = o.folders.map { var e = $0; e.size = sums[$0.id] ?? 0; return e }; o.kids = o.kids.mapValues { $0.map { var e = $0; if e.isFolder { e.size = sums[$0.id] ?? 0 }; return e } }
        return o
    }
    /// Arquivos com o mesmo conteúdo, do grupo que mais ocupa para o que menos ocupa.
    static func duplicates(_ l: [File]) async -> [[File]] {
        let t = Task.detached(priority: .userInitiated) { () -> [[File]] in
            func sum(_ u: URL, _ max: Int) -> Data? {
                guard let h = try? FileHandle(forReadingFrom: u) else { return nil }; defer { try? h.close() }
                var s = SHA256(), n = 0; while n < max, let b = try? h.read(upToCount: 1 << 18), !b.isEmpty { if Task.isCancelled { return nil }; s.update(data: b); n += b.count }; return Data(s.finalize())
            }
            var out: [[File]] = []
            for (_, same) in Dictionary(grouping: l.filter { $0.bytes > 0 && $0.entry.url != nil }, by: { (try? $0.entry.url?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }) where same.count > 1 {
                for (k, a) in Dictionary(grouping: same, by: { sum($0.entry.url!, 1 << 16) }) where k != nil && a.count > 1 {
                    for (k, g) in Dictionary(grouping: a, by: { sum($0.entry.url!, .max) }) where k != nil && g.count > 1 { out.append(g.sorted { ($0.entry.modified ?? .distantFuture) < ($1.entry.modified ?? .distantFuture) }) }
                }
                if Task.isCancelled { return [] }
            }
            return out.sorted { $0[0].bytes * Int64($0.count - 1) > $1[0].bytes * Int64($1.count - 1) }
        }
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }
    /// Divide a área em retângulos proporcionais, o mais quadrados possível.
    static func squares(_ v: [Double], _ r: CGRect) -> [CGRect] {
        let sum = v.reduce(0, +); guard sum > 0, r.width > 0, r.height > 0 else { return v.map { _ in .zero } }
        let k = Double(r.width * r.height) / sum, a = v.map { $0 * k }; var out: [CGRect] = [], left = r, i = 0
        while i < a.count {
            let side = Double(min(left.width, left.height)); var n = 1, s = a[i]
            func worst(_ n: Int, _ s: Double) -> Double { let row = a[i..<(i + n)]; let w = s / side; return row.map { x in let h = x / w; return max(w / h, h / w) }.max() ?? .infinity }
            while i + n < a.count, worst(n + 1, s + a[i + n]) <= worst(n, s) { s += a[i + n]; n += 1 }
            let w = s / max(side, 0.001); var at = 0.0
            for x in a[i..<(i + n)] { let h = x / max(w, 0.001); out.append(left.width >= left.height ? CGRect(x: Double(left.minX), y: Double(left.minY) + at, width: w, height: h) : CGRect(x: Double(left.minX) + at, y: Double(left.minY), width: h, height: w)); at += h }
            if left.width >= left.height { left = CGRect(x: left.minX + w, y: left.minY, width: max(0, left.width - w), height: left.height) } else { left = CGRect(x: left.minX, y: left.minY + w, width: left.width, height: max(0, left.height - w)) }
            i += n
        }
        return out
    }
}

@MainActor
final class SpaceModel: ObservableObject {
    static let shared = SpaceModel()
    @Published private(set) var scan = SpaceScan()
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    @Published private(set) var step = 0
    @Published private(set) var twins: [[SpaceScan.File]]?
    @Published private(set) var cache: Int64 = 0
    @Published private(set) var trash: Int64 = 0
    @Published private(set) var free: Int64 = 0
    @Published private(set) var size: Int64 = 1
    @Published private(set) var error: String?
    /// Vazio = tudo no aparelho.
    @Published var scope = "" { didSet { if scope != oldValue { trail = []; chosen = []; start() } } }
    @Published var chosen: Set<String> = []
    @Published var trail: [FileEntry] = []
    @Published var only: SpaceScan.Cat?
    private var task: Task<Void, Never>?
    /// Tipo que mais ocupa em cada pasta.
    private var leads: [String: SpaceScan.Cat] = [:]
    func main(_ e: FileEntry) -> SpaceScan.Cat {
        guard e.isFolder else { return SpaceScan.Cat.of(e) }; if let c = leads[e.id] { return c }
        var sums: [SpaceScan.Cat: Int64] = [:], todo = [e.id], n = 0
        while let k = todo.popLast(), n < 400 { n += 1; for c in scan.kids[k] ?? [] { if c.isFolder { todo.append(c.id) } else { sums[SpaceScan.Cat.of(c), default: 0] += c.size ?? 0 } } }
        let c = sums.max { $0.value < $1.value }?.key ?? .other; leads[e.id] = c; return c
    }
    static let mediaID = "midia"
    var cloud: Bool { !scope.isEmpty && scope != Self.mediaID && Places.shared.sources[scope] is LocalSource == false }

    func start() {
        task?.cancel(); busy = true; error = nil; twins = nil; step = 0; measure()
        task = Task {
            do {
                let p = Places.shared; var all = SpaceScan(), top: [FileEntry] = []
                @MainActor func add(_ id: String, _ s: SpaceScan) { all.files += s.files; all.folders += s.folders; all.total += s.total; all.kids.merge(s.kids) { $1 }; top.append(FileEntry(source: id, path: "", name: p.title(id), isFolder: true, size: s.total)) }
                if cloud { let f = FolderRef(source: scope, path: "", name: ""), s = try p.source(scope); add(scope, try await SpaceScan.cloud(s, f) { self.step = $0 }) } else {
                    for (id, s) in p.sources.sorted(by: { $0.key == Places.appID && $1.key != Places.appID }) where scope.isEmpty || scope == id { if let l = s as? LocalSource { add(id, await SpaceScan.local(l, l.root)); step = all.files.count } }
                    if scope.isEmpty || scope == Self.mediaID { let m = media(); all.files += m; let b = m.reduce(0) { $0 + $1.bytes }; all.total += b; if b > 0 { top.append(FileEntry(source: Self.mediaID, path: "", name: L("Biblioteca de mídia"), isFolder: true, size: b)); all.kids[Self.mediaID + "|"] = m.map(\.entry) } }
                }
                try Task.checkCancellation(); 
                // Um nível a mais na abertura: poucos locais fariam um mapa vazio de informação.
                all.kids["|"] = top.count > 5 ? top : top.flatMap { t in let k = all.kids[t.id] ?? []; return k.isEmpty ? [t] : k }
                let raw = all; scan = await Task.detached(priority: .userInitiated) { var o = raw; o.files.sort { $0.bytes > $1.bytes }; o.folders.sort { ($0.size ?? 0) > ($1.size ?? 0) }; return o }.value; leads = [:]; try Task.checkCancellation(); ready = true; busy = false
                let ids = Set(all.files.map(\.id)).union(all.folders.map(\.id)); chosen.formIntersection(ids)
                trail = trail.filter { t in t.path.isEmpty || ids.contains(t.id) }
                let t = cloud ? [] : await SpaceScan.duplicates(all.files); if !Task.isCancelled { twins = t }
            } catch is CancellationError {} catch { self.error = error.localizedDescription; busy = false; ready = true }
        }
    }
    /// Cópias guardadas na biblioteca de mídia do app; as de pastas vinculadas já aparecem nas pastas.
    private func media() -> [SpaceScan.File] {
        let l = MediaLibrary.shared
        return l.items.filter { $0.folder == nil }.compactMap { i in
            let u = l.file(for: i), v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .contentModificationDateKey]); guard let b = v?.totalFileAllocatedSize else { return nil }
            var n = i.originalName; if (n as NSString).pathExtension.isEmpty { n += "." + u.pathExtension }
            return SpaceScan.File(entry: FileEntry(source: Self.mediaID, path: i.id.uuidString, name: n, isFolder: false, size: Int64(b), modified: l.details(for: i).recordedAt.map { $0 } ?? v?.contentModificationDate, url: u, parent: ""), bytes: Int64(b), media: i.id)
        }
    }
    func measure() {
        let v = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]); free = v?.volumeAvailableCapacityForImportantUsage ?? 0; size = Int64(v?.volumeTotalCapacity ?? 1)
        Task { let r = await Task.detached { (CloudCache.size() + FolderSize.of(URL.cachesDirectory) + FolderSize.of(URL.temporaryDirectory), FolderSize.of(FileTrash.shared.dir) + FolderSize.of(URL.applicationSupportDirectory.appendingPathComponent("MediaLibrary/Trash"))) }.value; cache = r.0; trash = r.1 }
    }

    // MARK: Seleção

    /// Itens escolhidos sem repetir o que já está dentro de uma pasta escolhida.
    var picked: [(entry: FileEntry, bytes: Int64, media: UUID?)] {
        guard !chosen.isEmpty else { return [] }
        let dirs = scan.folders.filter { chosen.contains($0.id) }, tops = dirs.filter { d in !dirs.contains { $0.id != d.id && inside(d, $0) } }
        return tops.map { ($0, $0.size ?? 0, nil) } + scan.files.filter { f in chosen.contains(f.id) && !tops.contains { inside(f.entry, $0) } }.map { ($0.entry, $0.bytes, $0.media) }
    }
    private func inside(_ e: FileEntry, _ d: FileEntry) -> Bool {
        if e.source != d.source { return false }
        if Places.shared.sources[e.source] is LocalSource { return e.path.hasPrefix(d.path + "/") }
        var todo = [d.id], n = 0; while let k = todo.popLast(), n < 5000 { n += 1; for c in scan.kids[k] ?? [] { if c.id == e.id { return true }; if c.isFolder { todo.append(c.id) } } }; return false
    }
    func toggle(_ id: String) { if chosen.remove(id) == nil { chosen.insert(id) } }

    // MARK: Sugestões

    var large: [SpaceScan.File] { scan.files.filter { $0.bytes >= 100_000_000 } }
    var old: [SpaceScan.File] { let d = Date(timeIntervalSinceNow: -365 * 86400); return scan.files.filter { $0.bytes >= 5_000_000 && ($0.entry.modified ?? .distantFuture) < d } }
    var spare: [SpaceScan.File] { (twins ?? []).flatMap { $0.dropFirst() } }
    /// Compactados cuja pasta extraída está ao lado.
    var opened: [SpaceScan.File] { let dirs = Set(scan.folders.map(\.id)); return scan.files.filter { $0.cat == .archive && dirs.contains($0.entry.source + "|" + ($0.entry.path as NSString).deletingPathExtension) } }

    func clean() {
        Busy.shared.run("Limpando…") {
            ThumbStore.clear()
            await Task.detached { CloudCache.clear(); for d in [URL.temporaryDirectory, URL.cachesDirectory] { for u in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: u) } } }.value
            self.measure(); Busy.shared.say(L("Pronto"))
        }
    }
    func emptyTrash() { Busy.shared.run("Esvaziando a Lixeira…") { try await Task.detached { try FileTrash.shared.erase(FileTrash.shared.items()) }.value; MediaLibrary.shared.deleteForever(MediaLibrary.shared.catalog.trash); self.measure() } }
    /// Apaga a seleção. `now` pula a Lixeira do app, para o espaço voltar na hora.
    func remove(now: Bool) {
        let l = picked, lib = MediaLibrary.shared; let total = l.reduce(0) { $0 + $1.bytes }
        Busy.shared.run("Excluindo…") {
            defer { self.chosen = []; self.start(); Explorer.shared.refresh() }
            let m = l.compactMap(\.media).compactMap { lib.item($0) }; if !m.isEmpty { let had = Set(lib.catalog.trash.map(\.item.id)); AppState.shared.remove(m); if now { AppState.shared.undoRemoval = []; lib.deleteForever(lib.catalog.trash.filter { !had.contains($0.item.id) }) } }
            for (n, x) in l.enumerated() where x.media == nil {
                try Task.checkCancellation()
                if now, x.entry.source == Places.appID, let u = x.entry.url { try await Task.detached { try LocalSource.write(u, deleting: true) { try FileManager.default.removeItem(at: $0) } }.value } else { try await Places.shared.source(x.entry.source).remove(x.entry) }
                Places.shared.moved(x.entry, to: nil); Busy.shared.progress = Double(n + 1) / Double(l.count)
            }
            Busy.shared.say(now || self.cloud ? L("{0} liberados", SpacePage.text(total)) : L("Na Lixeira. O espaço volta quando ela for esvaziada."))
        }
    }
}

struct SpacePage: View {
    @StateObject private var m = SpaceModel.shared
    @ObservedObject private var places = Places.shared
    @ObservedObject private var accounts = CloudAccounts.shared
    @Environment(\.palette) private var p
    @Environment(\.horizontalSizeClass) private var width
    @State private var angle: Int64?
    @State private var tab = 0
    @State private var asking = false
    @State private var shown = 40
    @State private var emptying = false
    static func text(_ b: Int64) -> String { b.formatted(.byteCount(style: .file)) }
    private func share(_ b: Int64, _ t: Int64) -> String { t > 0 ? (Double(b) / Double(t)).formatted(.percent.precision(.fractionLength(Double(b) / Double(t) < 0.1 ? 1 : 0))) : "0%" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                device
                if !m.ready { VStack(spacing: 12) { ProgressView().controlSize(.large); Text(m.step > 0 ? L("{0} arquivos analisados", m.step) : L("Analisando…")).foregroundStyle(p.dim) }.frame(maxWidth: .infinity, minHeight: 220) }
                else if let e = m.error { ContentUnavailableView("Não foi possível analisar", systemImage: "exclamationmark.triangle", description: Text(e)) }
                else if m.scan.files.isEmpty { ContentUnavailableView("Nenhum arquivo aqui", systemImage: "tray") }
                else {
                    advice
                    if width == .regular { HStack(alignment: .top, spacing: 18) { types.frame(maxWidth: .infinity); map.frame(maxWidth: .infinity) } } else { types; map }
                    ranking
                }
                Text("O iPadOS não deixa um app medir nem apagar outros programas. Para isso, abra Ajustes, Geral e Armazenamento.").font(.footnote).foregroundStyle(p.dim)
            }.padding(width == .regular ? 24 : 16).padding(.bottom, 70)
        }
        .background(p.background).navigationTitle("Armazenamento").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Analisar", selection: $m.scope) {
                        Label("Tudo no aparelho", systemImage: "ipad").tag("")
                        ForEach(places.sources.keys.sorted().filter { places.sources[$0] is LocalSource }, id: \.self) { Label(places.title($0), systemImage: places.icon($0)).tag($0) }
                        Label("Biblioteca de mídia", systemImage: "photo.stack").tag(SpaceModel.mediaID)
                        ForEach(accounts.list) { a in Label(a.title, systemImage: places.icon(a.id)).tag(a.id) }
                    }
                } label: { HStack(spacing: 5) { Text(m.scope.isEmpty ? L("Tudo no aparelho") : m.scope == SpaceModel.mediaID ? L("Biblioteca de mídia") : places.title(m.scope)).lineLimit(1); Image(systemName: "chevron.down").font(.caption.bold()) } }
            }
            ToolbarItem(placement: .primaryAction) { if m.busy, m.ready { ProgressView() } else { Button("Analisar de novo", systemImage: "arrow.clockwise") { m.start() } } }
        }
        .safeAreaInset(edge: .bottom) { if !m.chosen.isEmpty { total.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .animation(.snappy, value: m.chosen.isEmpty)
        .task { if !m.ready || !m.busy { m.start() } }
        .confirmationDialog(L("Excluir {0} itens?", m.picked.count), isPresented: $asking, titleVisibility: .visible) {
            let b = m.picked.reduce(0) { $0 + $1.bytes }, bin = m.picked.contains { $0.entry.source == Places.appID || $0.media != nil }
            if bin { Button("Mover para a Lixeira") { m.remove(now: false) } }
            Button(L("Excluir agora e liberar {0}", Self.text(b)), role: .destructive) { m.remove(now: true) }
        } message: { Text(m.cloud ? "Os itens vão para a lixeira do serviço, quando ele tem uma." : "Excluir agora é definitivo. Na Lixeira do app, os itens ficam 30 dias e o espaço só volta quando ela for esvaziada. Em pastas vinculadas a exclusão é sempre definitiva.") }
        .confirmationDialog("Esvaziar a Lixeira? Não dá para desfazer.", isPresented: $emptying, titleVisibility: .visible) { Button(L("Esvaziar e liberar {0}", Self.text(m.trash)), role: .destructive) { m.emptyTrash() } }
    }
    private func card<C: View>(_ t: String, _ note: String = "", @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) { VStack(alignment: .leading, spacing: 3) { Text(L(t)).font(.title3.bold()); if !note.isEmpty { Text(L(note)).font(.footnote).foregroundStyle(p.dim) } }; c() }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(p.surface, in: RoundedRectangle(cornerRadius: 24))
    }

    // MARK: Aparelho

    private var device: some View {
        let used = max(0, m.size - m.free), mine = m.cloud ? 0 : min(used, m.scan.total + m.cache + m.trash), rest = used - mine, gain = m.chosen.isEmpty ? 0 : m.picked.reduce(0) { $0 + $1.bytes }
        return card(UIDevice.current.userInterfaceIdiom == .pad ? "Este iPad" : "Este iPhone") {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.text(m.free)).font(.system(size: 40, weight: .bold, design: .rounded)).contentTransition(.numericText()); Text(L("livres de {0}", Self.text(m.size))).foregroundStyle(p.dim)
                Spacer(); if gain > 0, !m.cloud { Label(L("ficaria com {0}", Self.text(m.free + gain)), systemImage: "arrow.up.right").font(.subheadline.weight(.semibold)).foregroundStyle(p.accent) }
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach([(mine - min(gain, mine), p.accent), (min(gain, mine), p.accent.opacity(0.35)), (rest, p.dim.opacity(0.55)), (m.free, p.text.opacity(0.09))].enumerated().filter { $0.element.0 > 0 }, id: \.offset) { _, x in Rectangle().fill(x.1).frame(width: max(3, (g.size.width - 6) * CGFloat(Double(x.0) / Double(max(1, m.size))))) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 20).clipShape(RoundedRectangle(cornerRadius: 7)).animation(.snappy, value: gain).accessibilityHidden(true)
            HStack(spacing: 20) { key(p.accent, L("Explorer"), mine); key(p.dim.opacity(0.55), L("Outros apps e sistema"), rest); key(p.text.opacity(0.14), L("Livre"), m.free) }
        }
    }
    private func key(_ c: Color, _ t: String, _ b: Int64) -> some View { HStack(spacing: 7) { RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 11, height: 11); VStack(alignment: .leading, spacing: 1) { Text(t).font(.caption).foregroundStyle(p.dim); Text("\(Self.text(b)) · \(share(b, m.size))").font(.subheadline.weight(.semibold).monospacedDigit()) } }.accessibilityElement(children: .combine) }

    // MARK: Sugestões

    private struct Tip: Identifiable { let id: String, icon: String, note: String, bytes: Int64, count: Int, button: String, act: () -> Void }
    private var advice: some View {
        func pick(_ l: [SpaceScan.File]) -> () -> Void { { withAnimation { m.chosen.formUnion(l.map(\.id)) } } }
        func sum(_ l: [SpaceScan.File]) -> Int64 { l.reduce(0) { $0 + $1.bytes } }
        let tips = [
            Tip(id: "Cache e temporários", icon: "sparkles", note: "Miniaturas e cópias de nuvem. O app refaz quando precisar.", bytes: m.cache, count: 0, button: "Limpar") { m.clean() },
            Tip(id: "Lixeira", icon: "trash.fill", note: "Itens excluídos nos últimos 30 dias.", bytes: m.trash, count: 0, button: "Esvaziar") { emptying = true },
            Tip(id: "Duplicados", icon: "doc.on.doc.fill", note: "Conteúdo idêntico. A cópia mais antiga fica.", bytes: sum(m.spare), count: m.spare.count, button: "Selecionar", act: pick(m.spare)),
            Tip(id: "Já extraídos", icon: "doc.zipper", note: "Compactados com a pasta aberta ao lado.", bytes: sum(m.opened), count: m.opened.count, button: "Selecionar", act: pick(m.opened)),
            Tip(id: "Arquivos grandes", icon: "externaldrive.fill", note: "Com mais de 100 MB.", bytes: sum(m.large), count: m.large.count, button: "Ver") { tab = 0; m.only = nil },
            Tip(id: "Sem uso há um ano", icon: "clock.arrow.circlepath", note: "Mais de 5 MB, sem alterações desde então.", bytes: sum(m.old), count: m.old.count, button: "Ver") { tab = 3 },
        ].filter { $0.bytes > 0 && !(m.cloud && ["Lixeira", "Cache e temporários"].contains($0.id)) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Dá para liberar").font(.title3.bold()); if m.twins == nil, !m.cloud { ProgressView().controlSize(.small); Text("Procurando duplicados…").font(.caption).foregroundStyle(p.dim) } }
            if tips.isEmpty { Label("Nada a limpar por aqui.", systemImage: "checkmark.circle.fill").foregroundStyle(p.dim) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(tips) { t in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Image(systemName: t.icon).font(.subheadline.weight(.bold)).foregroundStyle(p.accent).frame(width: 34, height: 34).background(p.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10)); Spacer(); Text(Self.text(t.bytes)).font(.title3.bold().monospacedDigit()) }
                        Text(L(t.id) + (t.count > 0 ? " · \(t.count)" : "")).font(.subheadline.weight(.semibold)); Text(L(t.note)).font(.caption).foregroundStyle(p.dim).lineLimit(2, reservesSpace: true)
                        Button(L(t.button), action: t.act).buttonStyle(.gcp)
                    }.padding(15).frame(maxWidth: .infinity, alignment: .leading).background(p.surface, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
    }

    // MARK: Por tipo

    private struct Slice: Identifiable { let id: SpaceScan.Cat, bytes: Int64, count: Int }
    private var slices: [Slice] { let g = Dictionary(grouping: m.scan.files, by: \.cat); return SpaceScan.Cat.allCases.compactMap { c in g[c].map { Slice(id: c, bytes: $0.reduce(0) { $0 + $1.bytes }, count: $0.count) } }.filter { $0.bytes > 0 } }
    private var types: some View {
        let l = slices, sel = m.only.flatMap { o in l.first { $0.id == o } }
        return card("Por tipo", "Toque em uma cor para ver só esse tipo na lista.") {
            Chart(l) { s in SectorMark(angle: .value("Bytes", s.bytes), innerRadius: .ratio(0.66), outerRadius: .ratio(m.only == s.id ? 1 : 0.94), angularInset: 1.2).cornerRadius(4).foregroundStyle(s.id.color).opacity(m.only == nil || m.only == s.id ? 1 : 0.35).accessibilityLabel(L(s.id.label)).accessibilityValue("\(Self.text(s.bytes)), \(share(s.bytes, m.scan.total))") }
                .chartAngleSelection(value: $angle).frame(height: 230)
                .chartBackground { _ in VStack(spacing: 2) { Text(Self.text(sel?.bytes ?? m.scan.total)).font(.title2.bold()); Text(sel.map { L($0.id.label) + " · " + share($0.bytes, m.scan.total) } ?? L("{0} arquivos", m.scan.files.count)).font(.caption).foregroundStyle(p.dim) } }
                .onChange(of: angle) { guard let angle else { return }; var a: Int64 = 0; for s in l { a += s.bytes; if angle <= a { withAnimation(.snappy) { m.only = m.only == s.id ? nil : s.id; tab = 0 }; break } } }
            VStack(spacing: 0) {
                ForEach(l.sorted { $0.bytes > $1.bytes }) { s in
                    Button { withAnimation(.snappy) { m.only = m.only == s.id ? nil : s.id; tab = 0 } } label: {
                        HStack(spacing: 10) { RoundedRectangle(cornerRadius: 4).fill(s.id.color).frame(width: 13, height: 13); Text(L(s.id.label)).font(.subheadline.weight(m.only == s.id ? .bold : .regular)); Text("\(s.count)").font(.caption.monospacedDigit()).foregroundStyle(p.dim); Spacer(); Text(share(s.bytes, m.scan.total)).font(.caption.monospacedDigit()).foregroundStyle(p.dim); Text(Self.text(s.bytes)).font(.subheadline.weight(.semibold).monospacedDigit()).frame(minWidth: 78, alignment: .trailing) }.frame(minHeight: 38).contentShape(Rectangle())
                    }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityAddTraits(m.only == s.id ? .isSelected : [])
                }
            }
        }
    }

    // MARK: Mapa

    private var map: some View {
        let here = m.trail.last?.id ?? "|", all = (m.scan.kids[here] ?? []).filter { ($0.size ?? 0) > 0 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) }, top = Array(all.prefix(24)), sum = all.reduce(0) { $0 + ($1.size ?? 0) }, rest = sum - top.reduce(0) { $0 + ($1.size ?? 0) }
        return card("Mapa do espaço", "Quanto maior o bloco, mais espaço ele ocupa. Toque em uma pasta para entrar e em um arquivo para selecionar.") {
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { crumb(L("Tudo"), 0); ForEach(Array(m.trail.enumerated()), id: \.offset) { n, e in Image(systemName: "chevron.right").font(.caption2).foregroundStyle(p.dim); crumb(e.name, n + 1) } } }
            GeometryReader { g in
                let r = SpaceScan.squares(top.map { Double($0.size ?? 0) } + (rest > 0 ? [Double(rest)] : []), CGRect(origin: .zero, size: g.size))
                ZStack(alignment: .topLeading) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { n, e in tile(e, r[n], sum) }
                    if rest > 0, let q = r.last { RoundedRectangle(cornerRadius: 6).fill(p.text.opacity(0.1)).overlay { if q.width > 54, q.height > 30 { Text(L("mais {0}", all.count - top.count)).font(.caption2).foregroundStyle(p.dim) } }.frame(width: max(0, q.width - 2), height: max(0, q.height - 2)).offset(x: q.minX, y: q.minY) }
                }
            }.frame(height: 500)
        }
    }
    private func crumb(_ t: String, _ n: Int) -> some View { Button { withAnimation(.snappy) { m.trail = Array(m.trail.prefix(n)) } } label: { Text(verbatim: t).font(.subheadline.weight(n == m.trail.count ? .bold : .regular)).lineLimit(1).frame(minHeight: 32) }.buttonStyle(.plain).foregroundStyle(n == m.trail.count ? p.text : p.accent) }
    private func main(_ e: FileEntry) -> SpaceScan.Cat { m.main(e) }
    private func tile(_ e: FileEntry, _ r: CGRect, _ sum: Int64) -> some View {
        let on = m.chosen.contains(e.id), c = main(e)
        return Button { withAnimation(.snappy) { if e.isFolder { m.trail.append(e) } else { m.toggle(e.id) } } } label: {
            RoundedRectangle(cornerRadius: 6).fill(c.color.gradient).overlay(alignment: .topLeading) {
                if r.width > 58, r.height > 34 {
                    VStack(alignment: .leading, spacing: 2) { HStack(spacing: 4) { Image(systemName: e.isFolder ? "folder.fill" : c.icon).font(.caption2); if r.width > 76 { Text(verbatim: e.name).font(.caption.weight(.semibold)).lineLimit(r.height > 62 ? 2 : 1).multilineTextAlignment(.leading) } }; if r.height > 48 { Text(r.width > 100 ? "\(Self.text(e.size ?? 0)) · \(share(e.size ?? 0, sum))" : Self.text(e.size ?? 0)).font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7) } }.foregroundStyle(.white).shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5).padding(7)
                }
            }
            .overlay { if on { RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.35)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 3)); Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white) } }
            .frame(width: max(0, r.width - 2), height: max(0, r.height - 2)).contentShape(Rectangle())
        }.buttonStyle(.plain).hoverEffect(.highlight).contextMenu { menu(e) }.offset(x: r.minX, y: r.minY).accessibilityLabel(e.name).accessibilityValue(Self.text(e.size ?? 0)).accessibilityAddTraits(on ? .isSelected : [])
    }
    @ViewBuilder private func menu(_ e: FileEntry) -> some View {
        if !e.path.isEmpty { Button(m.chosen.contains(e.id) ? "Tirar da seleção" : "Selecionar", systemImage: m.chosen.contains(e.id) ? "minus.circle" : "checkmark.circle") { withAnimation { m.toggle(e.id) } } }
        if e.source != SpaceModel.mediaID {
            Button("Abrir", systemImage: "arrow.up.forward.square") { Explorer.shared.open(e) }
            if !e.path.isEmpty { if !e.isFolder { Button("Mostrar na pasta", systemImage: "folder") { let q = e.parent ?? ""; Explorer.shared.show(FolderRef(source: e.source, path: q, name: q.isEmpty ? places.title(e.source) : (q as NSString).lastPathComponent)) } }; Button("Informações", systemImage: "info.circle") { Explorer.shared.sheet = .info(e) }; Button("Compactar", systemImage: "doc.zipper") { Explorer.shared.sheet = .compress([e]) } }
        } else if let u = UUID(uuidString: e.path), let i = MediaLibrary.shared.item(u) { Button("Abrir", systemImage: "arrow.up.forward.square") { AppState.shared.open(i) } }
    }

    // MARK: Ranking

    private var ranking: some View {
        let files = m.scan.files.filter { m.only == nil || $0.cat == m.only }
        return card("Classificação", "Marque um ou vários para ver quanto seria liberado.") {
            Picker("Lista", selection: $tab) { Text("Arquivos").tag(0); Text("Pastas").tag(1); Text("Duplicados").tag(2); Text("Sem uso").tag(3) }.pickerStyle(.segmented).onChange(of: tab) { shown = 40 }
            if tab == 0, let o = m.only { Button { withAnimation { m.only = nil } } label: { HStack { Circle().fill(o.color).frame(width: 10, height: 10); Text(L(o.label)); Image(systemName: "xmark").font(.caption2.bold()) } }.buttonStyle(.gcp) }
            switch tab {
            case 0: rows(files.map(\.entry))
            case 1: rows(m.scan.folders.filter { ($0.size ?? 0) > 0 })
            case 2:
                if let t = m.twins { if t.isEmpty { empty("Nenhum arquivo duplicado") } else { LazyVStack(alignment: .leading, spacing: 14) { ForEach(t.prefix(shown), id: \.first?.id) { g in VStack(alignment: .leading, spacing: 4) { Text(L("{0} cópias iguais · sobram {1}", g.count, Self.text(g[0].bytes * Int64(g.count - 1)))).font(.footnote.weight(.semibold)).foregroundStyle(p.dim); ForEach(Array(g.enumerated()), id: \.element.id) { n, f in row(f.entry, g[0].bytes, n == 0 ? L("original") : nil) } } } } } } else { ProgressView().frame(maxWidth: .infinity).padding(30) }
            default: let l = m.old.map(\.entry); if l.isEmpty { empty("Nada parado há mais de um ano") } else { rows(l) }
            }
        }
    }
    private func empty(_ t: String) -> some View { Label(L(t), systemImage: "checkmark.circle.fill").foregroundStyle(p.dim).frame(maxWidth: .infinity).padding(30) }
    private func rows(_ l: [FileEntry]) -> some View {
        let big = l.first?.size ?? 1
        return LazyVStack(spacing: 2) { ForEach(l.prefix(shown)) { row($0, big, nil) }; if l.count > shown { Button(L("Mostrar mais {0}", min(60, l.count - shown))) { shown += 60 }.buttonStyle(.gcp).padding(.top, 8) } }
    }
    private func row(_ e: FileEntry, _ big: Int64, _ note: String?) -> some View {
        let on = m.chosen.contains(e.id), b = e.size ?? 0, place = e.source == SpaceModel.mediaID ? L("Biblioteca de mídia") : places.title(e.source) + (places.sources[e.source] is LocalSource && e.parent?.isEmpty == false ? " / " + e.parent! : "")
        return Button { withAnimation(.snappy) { m.toggle(e.id) } } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? p.accent : p.dim)
                FileIcon(entry: e, size: 38)
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text(verbatim: e.name).font(.subheadline.weight(.medium)).lineLimit(1); if let note { Text(note).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2).background(p.text.opacity(0.08), in: Capsule()) } }
                    GeometryReader { g in Capsule().fill(p.text.opacity(0.07)).overlay(alignment: .leading) { Capsule().fill(main(e).color).frame(width: max(4, g.size.width * CGFloat(Double(b) / Double(max(1, big))))) } }.frame(height: 5)
                    Text(verbatim: ([place] + (e.isFolder ? [] : [e.modified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? ""])).filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim).lineLimit(1)
                }
                VStack(alignment: .trailing, spacing: 2) { Text(Self.text(b)).font(.subheadline.weight(.semibold).monospacedDigit()); Text(share(b, m.scan.total)).font(.caption.monospacedDigit()).foregroundStyle(p.dim) }.frame(minWidth: 72, alignment: .trailing)
            }.padding(.vertical, 8).padding(.horizontal, 10).background(on ? p.accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
        }.buttonStyle(.plain).hoverEffect(.highlight).contextMenu { menu(e) }.accessibilityAddTraits(on ? .isSelected : [])
    }
    private var total: some View {
        let l = m.picked, b = l.reduce(0) { $0 + $1.bytes }
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 1) { Text(L("Liberaria {0}", Self.text(b))).font(.title3.bold().monospacedDigit()).contentTransition(.numericText()); Text(L("{0} itens · {1} do que foi analisado", l.count, share(b, m.scan.total))).font(.caption).foregroundStyle(p.dim) }
            Spacer(minLength: 0)
            Button("Limpar seleção") { withAnimation { m.chosen = [] } }.buttonStyle(.gcp); Button("Excluir…", systemImage: "trash") { asking = true }.buttonStyle(.gcpPrimary)
        }.padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22)).overlay(RoundedRectangle(cornerRadius: 22).stroke(p.accent.opacity(0.4))).shadow(color: .black.opacity(0.2), radius: 16, y: 6).padding(.horizontal, 20).padding(.trailing, width == .regular ? 160 : 0).padding(.bottom, width == .regular ? 14 : 70)
    }
}
