import SwiftUI

/// Criar, editar, ordenar catálogos e aplicar a um grupo de itens.
struct CatalogsSheet: View {
    let items: [MediaItem]
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var editing: MediaAlbum?
    @State private var creating = false
    var body: some View {
        NavigationStack {
            List {
                if !items.isEmpty { Section { Text(L("{0} itens selecionados. Toque para pôr ou tirar.", items.count)).font(.footnote) } }
                ForEach(library.catalog.albums) { a in
                    let n = items.filter { library.details(for: $0).albumIDs.contains(a.id) }.count
                    Button {
                        if items.isEmpty { editing = a } else { library.editDetails(items.map(\.id)) { if n == items.count { $0.albumIDs.remove(a.id) } else { $0.albumIDs.insert(a.id) } } }
                    } label: {
                        HStack {
                            Label(a.name, systemImage: a.icon ?? "bookmark.fill").foregroundStyle(Color(css: a.color ?? "#8b9cff")); Spacer()
                            if !items.isEmpty { Image(systemName: n == 0 ? "circle" : n == items.count ? "checkmark.circle.fill" : "minus.circle.fill") }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .swipeActions { Button("Excluir", role: .destructive) { delete(a) }; Button("Editar") { editing = a } }
                    .contextMenu { Button("Editar", systemImage: "pencil") { editing = a }; Button("Duplicar", systemImage: "plus.square.on.square") { duplicate(a) }; Button("Excluir catálogo", systemImage: "trash", role: .destructive) { delete(a) } }
                }.onMove { f, t in library.editCatalog { $0.albums.move(fromOffsets: f, toOffset: t) } }
                Button("Novo catálogo", systemImage: "plus") { creating = true }
            }
            .gcpForm().navigationTitle("Catálogos").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { EditButton() }; ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } }
            .sheet(item: $editing) { CatalogEditor(album: $0, library: library).themed() }
            .sheet(isPresented: $creating) { CatalogEditor(album: nil, library: library, items: items).themed() }
        }
    }
    private func delete(_ a: MediaAlbum) {
        library.editCatalog { c in c.albums.removeAll { $0.id == a.id }; for k in c.details.keys where c.details[k]?.albumIDs.contains(a.id) == true { c.details[k]?.albumIDs.remove(a.id) } }
        if AppState.shared.section == .album(a.id) { AppState.shared.section = .all }
    }
    private func duplicate(_ a: MediaAlbum) {
        guard let id = library.addAlbum(a.name + " 2", icon: a.icon) else { return }
        library.editDetails(library.items.filter { library.details(for: $0).albumIDs.contains(a.id) }.map(\.id)) { $0.albumIDs.insert(id) }
    }
}

struct CatalogEditor: View {
    let album: MediaAlbum?
    @ObservedObject var library: MediaLibrary
    var items: [MediaItem] = []
    init(album: MediaAlbum?, library: MediaLibrary, items: [MediaItem] = []) { self.album = album; self.library = library; self.items = items }
    @State private var name = ""
    @State private var color = MediaAlbum.colors[0]
    @State private var icon = MediaAlbum.icons[0]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    var body: some View {
        NavigationStack {
            Form {
                TextField("Nome do catálogo", text: $name)
                Section("Cor") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) { ForEach(MediaAlbum.colors, id: \.self) { c in Button { color = c } label: { Circle().fill(Color(css: c)).frame(width: 34, height: 34).overlay(Circle().stroke(p.bright, lineWidth: color == c ? 3 : 0)).frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel(c) } }
                }
                Section("Ícone") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) { ForEach(MediaAlbum.icons, id: \.self) { i in Button { icon = i } label: { Image(systemName: i).font(.title3).foregroundStyle(Color(css: color)).frame(width: 44, height: 44).background(icon == i ? p.selection : .clear, in: RoundedRectangle(cornerRadius: 9)) }.buttonStyle(.plain).accessibilityLabel(i) } }
                }
            }
            .gcpForm().navigationTitle(album == nil ? "Novo catálogo" : "Editar catálogo").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        if let album { library.editCatalog { c in if let i = c.albums.firstIndex(where: { $0.id == album.id }) { c.albums[i].name = name; c.albums[i].color = color; c.albums[i].icon = icon } } }
                        else if let id = library.addAlbum(name, color: color, icon: icon) { library.editDetails(items.map(\.id)) { $0.albumIDs.insert(id) } }
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { if let a = album { name = a.name; color = a.color ?? color; icon = a.icon ?? icon } }
        }
    }
}
