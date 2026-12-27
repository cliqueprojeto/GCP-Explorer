import Charts
import MapKit
import SwiftUI

struct PhotoMap: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var app = AppState.shared
    @State private var region: MKCoordinateRegion?
    @State private var camera: MapCameraPosition = .automatic
    @Environment(\.palette) private var p
    struct Cluster: Identifiable { let id: String; let at: CLLocationCoordinate2D; let items: [MediaItem] }

    private var clusters: [Cluster] {
        let cell = max(0.0005, (region?.span.longitudeDelta ?? 60) / 8)
        var out: [String: (Double, Double, [MediaItem])] = [:]
        for i in library.items {
            guard let l = library.details(for: i).location else { continue }
            let k = "\(Int((l.latitude / cell).rounded())),\(Int((l.longitude / cell).rounded()))"
            var v = out[k] ?? (0, 0, [])
            v.0 += l.latitude; v.1 += l.longitude; v.2.append(i); out[k] = v
        }
        return out.map { Cluster(id: $0, at: .init(latitude: $1.0 / Double($1.2.count), longitude: $1.1 / Double($1.2.count)), items: $1.2) }
    }
    var body: some View {
        let cs = clusters
        Group {
            if cs.isEmpty { ContentUnavailableView("Nenhuma foto com localização", systemImage: "map", description: Text("O mapa usa as coordenadas gravadas nas fotos (GPS EXIF).")) } else {
                Map(position: $camera) {
                    ForEach(cs) { c in
                        Annotation("", coordinate: c.at) {
                            Button { app.section = .all; app.filter.place = Set(c.items.map(\.id)) } label: {
                                MediaThumbnail(item: c.items[0], url: library.file(for: c.items[0])).frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
                                    .overlay(alignment: .topTrailing) { Text("\(c.items.count)").font(.caption2.bold()).padding(5).background(p.accent, in: Capsule()).foregroundStyle(p.background).offset(x: 8, y: -8) }
                            }.buttonStyle(.plain).accessibilityLabel(L("{0} fotos", c.items.count))
                        }
                    }
                }.onMapCameraChange(frequency: .onEnd) { region = $0.region }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(p.background)
    }
}

struct StorageView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var app = AppState.shared
    @Environment(\.palette) private var p
    @State private var tab = 0
    @State private var groups: [[MediaItem]]?
    @State private var chosen: Set<UUID> = []
    @State private var similar = true
    struct Slice: Identifiable { let id: String; let label: String; let color: Color; let bytes: Int; let count: Int; var go: LibrarySection? = nil }

    private func size(_ i: MediaItem) -> Int { library.details(for: i).size ?? 0 }
    private func text(_ b: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Armazenamento").font(.title2.bold())
                Picker("Seção", selection: $tab) { Text("Visão geral").tag(0); Text("Maiores arquivos").tag(1); Text("Duplicadas").tag(2) }.pickerStyle(.segmented)
                switch tab { case 0: overview; case 1: largest; default: duplicates }
            }.padding()
        }.background(p.background)
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty && tab > 0 {
                let items = chosen.compactMap { library.item($0) }
                Button(L("Mover para a lixeira: {0} · {1}", items.count, text(items.map(size).reduce(0, +))), systemImage: "trash", role: .destructive) {
                    app.remove(items); chosen = []
                    groups = groups?.map { $0.filter { library.item($0.id) != nil } }.filter { $0.count > 1 }
                }.buttonStyle(.gcpPrimary).padding()
            }
        }
        .onChange(of: tab) { chosen = [] }
    }

    @ViewBuilder private var overview: some View {
        let all = library.items, total = all.map(size).reduce(0, +)
        let types = Dictionary(grouping: all, by: TypeFilter.of).map { Slice(id: $0.rawValue, label: L($0.label), color: $0.color, bytes: $1.map(size).reduce(0, +), count: $1.count, go: .type($0)) }.sorted { $0.bytes > $1.bytes }
        card("Por tipo") {
            Chart(types) { SectorMark(angle: .value("Bytes", $0.bytes), innerRadius: .ratio(0.62), angularInset: 1.5).foregroundStyle($0.color) }
                .frame(height: 190).chartBackground { _ in VStack { Text(text(total)).font(.title3.bold()); Text(L("{0} itens", all.count)).font(.caption).foregroundStyle(p.dim) } }
            bars(types, total)
        }
        let cats = library.catalog.albums.map { a -> Slice in
            let l = all.filter { library.details(for: $0).albumIDs.contains(a.id) }
            return Slice(id: a.id.uuidString, label: a.name, color: Color(css: a.color ?? "#8b9cff"), bytes: l.map(size).reduce(0, +), count: l.count, go: .album(a.id))
        }.filter { $0.count > 0 }.sorted { $0.bytes > $1.bytes }
        if !cats.isEmpty { card("Por catálogo") { bars(cats, total) } }
        let folders = Dictionary(grouping: all, by: \.folder).map { f, l in Slice(id: f?.uuidString ?? "app", label: library.catalog.folders.first { $0.id == f }?.name ?? L("Cópias no app"), color: p.accent, bytes: l.map(size).reduce(0, +), count: l.count, go: f.map { .folder($0) }) }.sorted { $0.bytes > $1.bytes }
        card("Por pasta") { bars(folders, total) }
        let years = Dictionary(grouping: all) { String(AppState.dayKey(library.details(for: $0).recordedAt).prefix(4)) }.map { Slice(id: $0, label: $0.isEmpty ? L("Sem data") : $0, color: p.accent, bytes: $1.map(size).reduce(0, +), count: $1.count) }.sorted { $0.id > $1.id }
        card("Por ano") { bars(years, total) }
        if let v = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]), let free = v.volumeAvailableCapacityForImportantUsage {
            card("Aparelho") {
                LabeledContent("Espaço livre", value: text(Int(free)))
                LabeledContent("Lixeira", value: text(library.catalog.trash.filter { $0.item.folder == nil }.compactMap(\.details.size).reduce(0, +)))
                Button("Limpar miniaturas e temporários", systemImage: "sparkles") { clean() }.buttonStyle(.gcp)
            }
        }
    }
    private func clean() {
        ThumbStore.clear()
        let tmp = (try? FileManager.default.contentsOfDirectory(at: URL.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for u in tmp { try? FileManager.default.removeItem(at: u) }
        Busy.shared.say(L("Pronto"))
    }
    private func card<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) { Text(L(title)).font(.headline); c() }.padding().frame(maxWidth: .infinity, alignment: .leading).background(p.surface, in: RoundedRectangle(cornerRadius: 14))
    }
    private func bars(_ s: [Slice], _ total: Int) -> some View {
        ForEach(s) { x in
            Button { if let g = x.go { app.go(g) } } label: {
                VStack(spacing: 4) {
                    HStack { Text(x.label).lineLimit(1); Spacer(); Text("\(x.count) · \(text(x.bytes))").foregroundStyle(p.dim).monospacedDigit() }.font(.subheadline)
                    GeometryReader { g in Capsule().fill(p.text.opacity(0.1)).overlay(alignment: .leading) { Capsule().fill(x.color).frame(width: g.size.width * CGFloat(x.bytes) / CGFloat(max(1, total))) } }.frame(height: 6)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(x.go == nil)
        }
    }
    private var largest: some View {
        LazyVStack(spacing: 6) { ForEach(library.items.sorted { size($0) > size($1) }.prefix(50)) { pickRow($0) } }
    }
    private func pickRow(_ i: MediaItem, note: String? = nil) -> some View {
        HStack(spacing: 12) {
            Button { if chosen.remove(i.id) == nil { chosen.insert(i.id) } } label: { Image(systemName: chosen.contains(i.id) ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(p.accent).frame(width: 40, height: 44) }.accessibilityLabel("Selecionar")
            Button { app.open(i) } label: {
                HStack {
                    MediaThumbnail(item: i, url: library.file(for: i)).frame(width: 60, height: 46).clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading) {
                        Text(i.originalName).font(.subheadline).lineLimit(1)
                        Text([library.details(for: i).width.map { w in "\(w) × \(library.details(for: i).height ?? 0)" }, note].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim)
                    }
                    Spacer(); Text(text(size(i))).font(.subheadline.monospacedDigit()).foregroundStyle(p.dim)
                }
            }
        }.buttonStyle(.plain).padding(8).background(p.surface, in: RoundedRectangle(cornerRadius: 10))
    }
    @ViewBuilder private var duplicates: some View {
        Toggle("Incluir fotos parecidas (análise visual)", isOn: $similar)
        Button("Procurar duplicadas", systemImage: "doc.on.doc") {
            Busy.shared.run("Procurando duplicadas…") {
                var g = try await library.findDuplicates()
                if similar {
                    let exact = Set(g.flatMap { $0.map(\.id) })
                    let s = try await library.findSimilar { v in Task { @MainActor in Busy.shared.progress = v } }
                    g += s.filter { !Set($0.map(\.id)).isSubset(of: exact) }
                }
                groups = g
                chosen = Set(g.flatMap { $0.dropFirst().map(\.id) })
            }
        }.buttonStyle(.gcpPrimary)
        if let groups {
            if groups.isEmpty { ContentUnavailableView("Nenhuma duplicada", systemImage: "checkmark.circle") } else {
                Text("A de maior resolução fica desmarcada em cada grupo. Confira antes de apagar.").font(.caption).foregroundStyle(p.dim)
                ForEach(groups, id: \.first?.id) { g in card("Grupo") { ForEach(Array(g.enumerated()), id: \.element.id) { n, i in pickRow(i, note: n == 0 ? L("manter") : nil) } } }
            }
        }
    }
}

struct TrashView: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.palette) private var p
    @State private var confirm = false
    var body: some View {
        List {
            if library.catalog.trash.isEmpty { ContentUnavailableView("Lixeira vazia", systemImage: "trash") } else {
                Section { Text("Itens ficam aqui por 30 dias. Arquivos de pastas vinculadas nunca são apagados: só saem da biblioteca.").font(.footnote).foregroundStyle(p.dim) }
                ForEach(library.catalog.trash) { e in
                    HStack {
                        Image(systemName: e.item.kind.icon).foregroundStyle(p.accent)
                        VStack(alignment: .leading) { Text(e.item.originalName).lineLimit(1); Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(p.dim) }
                        Spacer(); Button("Restaurar") { library.restore([e]) }.buttonStyle(.gcp)
                    }.swipeActions { Button("Apagar", role: .destructive) { library.deleteForever([e]) } }
                }
            }
        }
        .scrollContentBackground(.hidden).background(p.background)
        .toolbar {
            if !library.catalog.trash.isEmpty {
                ToolbarItem { Button("Restaurar tudo") { library.restore(library.catalog.trash) } }
                ToolbarItem { Button("Esvaziar", role: .destructive) { confirm = true } }
            }
        }
        .confirmationDialog("Apagar definitivamente todos os itens da lixeira?", isPresented: $confirm, titleVisibility: .visible) { Button("Apagar definitivamente", role: .destructive) { library.deleteForever(library.catalog.trash) } }
    }
}
