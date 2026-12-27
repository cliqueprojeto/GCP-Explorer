import SwiftUI
import Vision

@MainActor enum PeopleStore {
    static func key(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespaces) }

    static func findOrCreate(_ name: String, tags: [String] = [], library: MediaLibrary) -> UUID? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        if let i = library.catalog.persons.firstIndex(where: { key($0.name) == key(n) }) {
            library.editCatalog { c in for t in tags where !c.persons[i].tags.contains(where: { key($0) == key(t) }) { c.persons[i].tags.append(t) } }
            return library.catalog.persons[i].id
        }
        let p = Person(name: n, tags: tags)
        library.editCatalog { $0.persons.append(p) }
        return p.id
    }
    static func merge(_ from: UUID, into to: UUID, library: MediaLibrary) {
        guard from != to else { return }
        library.editCatalog { c in
            for (id, d) in c.details where d.faces.contains(where: { $0.person == from }) {
                var d = d
                for i in d.faces.indices where d.faces[i].person == from { d.faces[i].person = to }
                c.details[id] = d
            }
            if let a = c.persons.first(where: { $0.id == from }), let i = c.persons.firstIndex(where: { $0.id == to }) {
                c.persons[i].tags += a.tags.filter { t in !c.persons[i].tags.contains { key($0) == key(t) } }
            }
            c.persons.removeAll { $0.id == from }
        }
    }
    static func delete(_ id: UUID, library: MediaLibrary) {
        library.editCatalog { c in
            for (k, d) in c.details where d.faces.contains(where: { $0.person == id }) { var d = d; d.faces.removeAll { $0.person == id }; c.details[k] = d }
            c.persons.removeAll { $0.id == id }
        }
    }
    static func items(_ id: UUID, library: MediaLibrary) -> [MediaItem] { library.items.filter { library.details(for: $0).faces.contains { $0.person == id } } }

    /// Rostos em coordenadas 0…1 com origem no alto à esquerda.
    nonisolated static func detect(_ url: URL) async throws -> [CGRect] {
        try await Task.detached(priority: .userInitiated) {
            guard let img = ThumbStore.image(url, max: 2000) else { throw MediaFailure.noImage }
            let r = VNDetectFaceRectanglesRequest()
            #if targetEnvironment(simulator)
            r.usesCPUOnly = true
            #endif
            try VNImageRequestHandler(cgImage: img).perform([r])
            return (r.results ?? []).map { o in let b = o.boundingBox; return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height) }
        }.value
    }
}

/// Marcação de rostos sobre a foto: detecta no aparelho, toque nomeia, arrastar cria uma região.
struct FaceTagOverlay: View {
    let item: MediaItem
    @ObservedObject var library: MediaLibrary
    @Environment(\.palette) private var p
    @State private var found: [CGRect] = []
    @State private var pending: CGRect?
    @State private var drag: CGRect?
    @State private var editing: FaceTag?
    @State private var status: String?

    var body: some View {
        let d = library.details(for: item)
        GeometryReader { g in
            let r = fit(CGSize(width: d.width ?? 1, height: d.height ?? 1), in: g.size)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 12).onChanged { v in
                    drag = norm(CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y), width: abs(v.translation.width), height: abs(v.translation.height)), r)
                }.onEnded { _ in if let d = drag, d.width > 0.015, d.height > 0.015 { pending = d }; drag = nil })
                ForEach(found.indices, id: \.self) { i in
                    if !d.faces.contains(where: { $0.rect.intersection(found[i]).width > found[i].width * 0.4 }) {
                        box(found[i], r, L("Quem é?"), p.dim) { pending = found[i] }
                    }
                }
                ForEach(d.faces) { f in box(f.rect, r, library.catalog.persons.first { $0.id == f.person }?.name ?? "?", p.accent) { editing = f } }
                if let drag { box(drag, r, "", p.accent) {} }
            }
        }
        .overlay(alignment: .top) { Text(status ?? L("Toque num rosto para dar nome, ou arraste para marcar uma região.")).font(.caption).padding(8).background(.ultraThinMaterial, in: Capsule()).padding(8) }
        .task(id: item.id) {
            found = []; status = L("Procurando rostos…")
            do { found = try await PeopleStore.detect(library.file(for: item)); status = nil } catch { status = error.localizedDescription }
        }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            PersonPicker(library: library, title: "Quem é?") { id in
                if let r = pending { library.editDetails(item) { $0.faces.append(FaceTag(person: id, x: r.minX, y: r.minY, w: r.width, h: r.height)) } }
                pending = nil
            }.themed()
        }
        .confirmationDialog("Rosto marcado", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { f in
            Button("Trocar pessoa") { library.editDetails(item) { $0.faces.removeAll { $0.id == f.id } }; pending = f.rect }
            Button("Usar como avatar") { library.editCatalog { c in if let i = c.persons.firstIndex(where: { $0.id == f.person }) { c.persons[i].avatarItem = item.id; c.persons[i].avatarFace = f.id } } }
            Button("Remover marcação", role: .destructive) { library.editDetails(item) { $0.faces.removeAll { $0.id == f.id } } }
        }
    }
    private func fit(_ s: CGSize, in b: CGSize) -> CGRect {
        let k = min(b.width / max(1, s.width), b.height / max(1, s.height))
        return CGRect(x: (b.width - s.width * k) / 2, y: (b.height - s.height * k) / 2, width: s.width * k, height: s.height * k)
    }
    private func norm(_ v: CGRect, _ r: CGRect) -> CGRect {
        CGRect(x: (v.minX - r.minX) / r.width, y: (v.minY - r.minY) / r.height, width: v.width / r.width, height: v.height / r.height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    private func box(_ f: CGRect, _ r: CGRect, _ name: String, _ color: Color, _ tap: @escaping () -> Void) -> some View {
        let w = max(20, f.width * r.width), h = max(20, f.height * r.height)
        return Button(action: tap) {
            RoundedRectangle(cornerRadius: 6).stroke(color, lineWidth: 2).background(.black.opacity(0.001)).frame(width: w, height: h)
                .overlay(alignment: .bottom) { if !name.isEmpty { Text(name).font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(p.panel, in: Capsule()).fixedSize().offset(y: 26) } }
        }.buttonStyle(.plain).offset(x: r.minX + f.minX * r.width, y: r.minY + f.minY * r.height).accessibilityLabel(name)
    }
}

struct PersonPicker: View {
    @ObservedObject var library: MediaLibrary
    let title: String
    let pick: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var tags = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nome", text: $name)
                    TextField("Tags (Família, Trabalho…)", text: $tags)
                    Button("Adicionar pessoa", systemImage: "plus") {
                        if let id = PeopleStore.findOrCreate(name, tags: PeopleView.split(tags), library: library) { pick(id); dismiss() }
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                let list = library.catalog.persons.filter { name.isEmpty || $0.name.localizedStandardContains(name) }.sorted { $0.name < $1.name }
                if !list.isEmpty { Section("Pessoas") { ForEach(list) { p in Button { pick(p.id); dismiss() } label: { HStack { PersonAvatar(person: p, library: library, size: 36); Text(p.name) } } } } }
            }
            .gcpForm().navigationTitle(L(title)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
    }
}

struct PersonAvatar: View {
    let person: Person
    @ObservedObject var library: MediaLibrary
    var size: CGFloat = 86
    @State private var image: CGImage?
    @Environment(\.palette) private var p
    var body: some View {
        Circle().fill(p.surface).overlay {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Text(person.name.prefix(1).uppercased()).font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(p.accent) }
        }
        .frame(width: size, height: size).clipShape(Circle()).overlay(Circle().stroke(p.accent.opacity(0.6), lineWidth: 1.5))
        .task(id: person) {
            var pair: (MediaItem, FaceTag)?
            if let i = person.avatarItem.flatMap({ library.item($0) }), let f = library.details(for: i).faces.first(where: { $0.id == person.avatarFace }) { pair = (i, f) }
            if pair == nil { for i in library.items { if let f = library.details(for: i).faces.first(where: { $0.person == person.id }) { pair = (i, f); break } } }
            guard let (item, face) = pair else { image = nil; return }
            let url = library.file(for: item), r = face.rect
            image = await Task.detached { () -> CGImage? in
                guard let img = ThumbStore.image(url, max: 1400) else { return nil }
                let w = CGFloat(img.width), h = CGFloat(img.height), side = max(r.width * w, r.height * h) * 1.35
                return img.cropping(to: CGRect(x: r.midX * w - side / 2, y: r.midY * h - side / 2, width: side, height: side))
            }.value
        }
    }
}

struct PeopleView: View {
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var app = AppState.shared
    @Environment(\.palette) private var p
    @State private var search = ""
    @State private var editing: Person?
    @State private var scan: [(MediaItem, Int)]?
    static func split(_ s: String) -> [String] { s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    var body: some View {
        let list = library.catalog.persons.filter { search.isEmpty || $0.name.localizedStandardContains(search) || $0.tags.contains { $0.localizedStandardContains(search) } }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Pessoas").font(.title2.bold()); Spacer()
                    Button("Procurar rostos", systemImage: "faceid") { findFaces() }.buttonStyle(.gcpPrimary)
                }
                let tags = Array(Set(library.catalog.persons.flatMap(\.tags))).sorted()
                if !tags.isEmpty { ChoiceChips(options: [("", "Todas")] + tags.map { ($0, $0) }, selection: $search) }
                if list.isEmpty { ContentUnavailableView("Ninguém marcado ainda", systemImage: "person.2", description: Text("Abra uma foto, toque em Pessoas e dê nome aos rostos. A detecção acontece só no aparelho.")) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 16)], spacing: 18) {
                    ForEach(list) { person in
                        Button { app.section = .all; app.filter.person = person.id } label: {
                            VStack(spacing: 6) {
                                PersonAvatar(person: person, library: library)
                                Text(person.name).font(.subheadline.bold()).lineLimit(1)
                                Text(L("{0} fotos", PeopleStore.items(person.id, library: library).count)).font(.caption).foregroundStyle(p.dim)
                            }
                        }.buttonStyle(.plain)
                        .contextMenu {
                            Button("Editar nome e tags", systemImage: "pencil") { editing = person }
                            Menu("Mesclar com…", systemImage: "arrow.triangle.merge") { ForEach(library.catalog.persons.filter { $0.id != person.id }) { o in Button(o.name) { PeopleStore.merge(person.id, into: o.id, library: library) } } }
                            Button("Excluir pessoa", systemImage: "trash", role: .destructive) { PeopleStore.delete(person.id, library: library) }
                        }
                    }
                }
                if let scan {
                    Text("Fotos com rostos sem nome").font(.headline)
                    if scan.isEmpty { Text("Nenhum rosto novo encontrado.").foregroundStyle(p.dim) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                        ForEach(scan, id: \.0.id) { i, n in
                            Button { app.viewing = i } label: { MediaThumbnail(item: i, url: library.file(for: i)).aspectRatio(1, contentMode: .fit).overlay(alignment: .bottomTrailing) { Text("\(n)").font(.caption.bold()).padding(5).background(p.accent, in: Circle()).foregroundStyle(p.background).padding(5) }.clipShape(RoundedRectangle(cornerRadius: 8)) }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding()
        }
        .background(p.background).searchable(text: $search, prompt: "Nome ou tag")
        .sheet(item: $editing) { PersonEditor(person: $0, library: library).themed() }
    }
    private func findFaces() {
        Busy.shared.run("Procurando rostos…") {
            let photos = library.items.filter { $0.kind == .photo && !$0.isScreenshot }
            var out: [(MediaItem, Int)] = []
            for (n, i) in photos.enumerated() {
                try Task.checkCancellation()
                let named = library.details(for: i).faces.count
                if let f = try? await PeopleStore.detect(library.file(for: i)), f.count > named { out.append((i, f.count - named)) }
                Busy.shared.progress = Double(n + 1) / Double(photos.count)
                scan = out
            }
            scan = out
        }
    }
}

private struct PersonEditor: View {
    let person: Person
    @ObservedObject var library: MediaLibrary
    init(person: Person, library: MediaLibrary) { self.person = person; self.library = library }
    @State private var name = ""
    @State private var tags = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form { TextField("Nome", text: $name); TextField("Tags separadas por vírgula", text: $tags) }
                .gcpForm().navigationTitle("Pessoa").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Salvar") {
                            library.editCatalog { c in if let i = c.persons.firstIndex(where: { $0.id == person.id }) { if !name.isEmpty { c.persons[i].name = name }; c.persons[i].tags = PeopleView.split(tags) } }
                            dismiss()
                        }
                    }
                }.onAppear { name = person.name; tags = person.tags.joined(separator: ", ") }
        }.presentationDetents([.medium])
    }
}
