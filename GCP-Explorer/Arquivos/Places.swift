import Foundation
import SwiftUI

/// Tudo o que aparece na barra lateral: espaço do app, pastas vinculadas, contas, favoritos, etiquetas e recentes.
@MainActor
final class Places: ObservableObject {
    nonisolated static let appID = "app"
    static let shared = Places()

    struct Linked: Codable, Identifiable, Hashable { var id: String; var name: String; var bookmark: Data }
    struct Mark: Codable, Hashable, Identifiable {
        var source: String, path: String, name: String, folder: Bool, date: Date
        var id: String { source + "|" + path }
        init(_ e: FileEntry) { source = e.source; path = e.path; name = e.name; folder = e.isFolder; date = Date() }
        var ref: FolderRef { FolderRef(source: source, path: path, name: name) }
    }
    @Published private(set) var linked: [Linked] = [] { didSet { save(linked, "locais.pastas") } }
    @Published private(set) var favorites: [Mark] = [] { didSet { save(favorites, "locais.favoritos") } }
    @Published private(set) var recents: [Mark] = [] { didSet { save(recents, "locais.recentes") } }
    @Published private(set) var tags: [String: [String]] = [:] { didSet { save(tags, "locais.etiquetas") } }
    @Published private(set) var tagged: [Mark] = [] { didSet { save(tagged, "locais.etiquetados") } }
    /// Etiquetas existentes, na ordem do usuário.
    @Published private(set) var tagList: [FileTag] = [] { didSet { save(tagList, "locais.listaEtiquetas") } }
    @Published private(set) var looks: [String: FolderLook] = [:] { didSet { save(looks, "locais.visual") } }
    @Published private(set) var sources: [String: any FileSource] = [:]
    let app = LocalSource(id: Places.appID, base: URL.documentsDirectory, title: UIDevice.current.userInterfaceIdiom == .pad ? L("Meu iPad") : L("Meu iPhone"))

    private init() {
        linked = load([Linked].self, "locais.pastas") ?? []; favorites = load([Mark].self, "locais.favoritos") ?? []; recents = load([Mark].self, "locais.recentes") ?? []
        tagList = load([FileTag].self, "locais.listaEtiquetas") ?? FileTag.standard; looks = load([String: FolderLook].self, "locais.visual") ?? [:]
        // Até a 2.0.0 cada item tinha uma só etiqueta.
        tags = load([String: [String]].self, "locais.etiquetas") ?? load([String: String].self, "locais.etiquetas")?.mapValues { [$0] } ?? [:]; tagged = load([Mark].self, "locais.etiquetados") ?? []
        sources[app.id] = app
        for f in linked { resolve(f) }
    }
    private func save<T: Encodable>(_ v: T, _ k: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: k) }
    private func load<T: Decodable>(_ t: T.Type, _ k: String) -> T? { UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode(t, from: $0) } }

    func register(_ s: any FileSource) { sources[s.id] = s }
    func unregister(_ id: String) {
        sources[id] = nil
        favorites.removeAll { $0.source == id }; recents.removeAll { $0.source == id }; tagged.removeAll { $0.source == id }
        tags = tags.filter { !$0.key.hasPrefix(id + "|") }; looks = looks.filter { !$0.key.hasPrefix(id + "|") }
        Explorer.shared.sourceGone(id)
    }
    func source(_ id: String) throws -> any FileSource {
        if let s = sources[id] { return s }
        throw FileFailure.unavailable(linked.first { $0.id == id }?.name ?? L("Local"))
    }
    func title(_ id: String) -> String { sources[id]?.root.name ?? linked.first { $0.id == id }?.name ?? "" }
    func icon(_ id: String) -> String {
        if id == Self.appID { return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
        return CloudAccounts.shared.list.first { $0.id == id }?.kind.icon ?? "externaldrive.fill"
    }

    // MARK: Pastas do app Arquivos

    private func resolve(_ f: Linked) {
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: f.bookmark, bookmarkDataIsStale: &stale) else { return }
        // O acesso fica aberto enquanto o app estiver em uso: as leituras acontecem fora desta tela.
        _ = u.startAccessingSecurityScopedResource()
        if stale, let d = try? u.bookmarkData(), let i = linked.firstIndex(where: { $0.id == f.id }) { linked[i].bookmark = d }
        sources[f.id] = LocalSource(id: f.id, base: u, title: f.name)
    }
    @discardableResult
    func link(_ u: URL) throws -> FolderRef {
        _ = u.startAccessingSecurityScopedResource()
        if let s = sources.values.compactMap({ $0 as? LocalSource }).first(where: { $0.base.resolvingSymlinksInPath().path == u.resolvingSymlinksInPath().path }) { return s.root }
        let name = switch u.lastPathComponent { case "File Provider Storage": L("No Meu iPad"); case "com~apple~CloudDocs": "iCloud Drive"; default: u.lastPathComponent }
        let f = Linked(id: UUID().uuidString, name: name, bookmark: try u.bookmarkData())
        linked.append(f); let s = LocalSource(id: f.id, base: u, title: name); sources[f.id] = s
        return s.root
    }
    /// Reconecta pendrives e servidores que voltaram.
    func reconnect() { for f in linked { if let s = sources[f.id] as? LocalSource, (try? s.base.checkResourceIsReachable()) == true { continue }; resolve(f) } }
    func reachable(_ f: Linked) -> Bool { (sources[f.id] as? LocalSource).map { (try? $0.base.checkResourceIsReachable()) == true } ?? false }
    func unlink(_ f: Linked) {
        (sources[f.id] as? LocalSource)?.base.stopAccessingSecurityScopedResource()
        linked.removeAll { $0.id == f.id }; unregister(f.id)
    }
    func rename(_ f: Linked, _ name: String) {
        guard let i = linked.firstIndex(of: f) else { return }
        linked[i].name = name
        if let s = sources[f.id] as? LocalSource { sources[f.id] = LocalSource(id: f.id, base: s.base, title: name) }
    }

    // MARK: Favoritos, recentes e etiquetas

    func isFavorite(_ e: FileEntry) -> Bool { favorites.contains { $0.id == e.id } }
    func toggleFavorite(_ e: FileEntry) { if isFavorite(e) { favorites.removeAll { $0.id == e.id } } else { favorites.append(Mark(e)) } }
    func removeFavorite(_ m: Mark) { favorites.removeAll { $0.id == m.id } }
    func touch(_ e: FileEntry) { recents = Array(([Mark(e)] + recents.filter { $0.id != e.id }).prefix(40)) }
    func clearRecents() { recents = [] }
    func removeRecent(_ m: Mark) { recents.removeAll { $0.id == m.id } }
    func tags(of id: String) -> [FileTag] { guard let l = tags[id] else { return [] }; return tagList.filter { l.contains($0.id) } }
    func tag(_ id: String) -> FileTag? { tagList.first { $0.id == id } }
    func count(_ id: String) -> Int { tags.values.reduce(0) { $0 + ($1.contains(id) ? 1 : 0) } }
    func all(_ list: [FileEntry], have id: String) -> Bool { !list.isEmpty && list.allSatisfy { tags[$0.id]?.contains(id) == true } }
    func toggle(_ id: String, _ list: [FileEntry]) { set(id, list, !all(list, have: id)) }
    func set(_ id: String, _ list: [FileEntry], _ on: Bool) {
        var t = tags, m = tagged
        for e in list {
            var l = (t[e.id] ?? []).filter { $0 != id }; if on { l.append(id) }
            t[e.id] = l.isEmpty ? nil : l
            if l.isEmpty { m.removeAll { $0.id == e.id } } else if !m.contains(where: { $0.id == e.id }) { m.append(Mark(e)) }
        }
        tags = t; tagged = m
    }
    func clearTags(_ list: [FileEntry]) { let i = Set(list.map(\.id)); tags = tags.filter { !i.contains($0.key) }; tagged.removeAll { i.contains($0.id) } }
    @discardableResult func addTag(_ name: String = "", _ hex: UInt32? = nil) -> String {
        let free = FileTag.palette.first { h in !tagList.contains { $0.hex == h } } ?? FileTag.palette[tagList.count % FileTag.palette.count], t = FileTag(id: UUID().uuidString, name: name.isEmpty ? L("Nova etiqueta") : name, hex: hex ?? free); tagList.append(t); return t.id
    }
    func rename(_ id: String, _ name: String) { if let i = tagList.firstIndex(where: { $0.id == id }), tagList[i].title != name { tagList[i].name = String(name.prefix(40)) } }
    func recolor(_ id: String, _ hex: UInt32) { if let i = tagList.firstIndex(where: { $0.id == id }) { tagList[i].hex = hex } }
    func moveTags(_ f: IndexSet, _ to: Int) { tagList.move(fromOffsets: f, toOffset: to) }
    func removeTag(_ id: String) {
        tagList.removeAll { $0.id == id }; tags = tags.compactMapValues { let l = $0.filter { $0 != id }; return l.isEmpty ? nil : l }; tagged.removeAll { tags[$0.id] == nil }
        for p in [Explorer.shared.left, Explorer.shared.right] { p.tagFilter.remove(id) }
        if Explorer.shared.section == .tagged(id) { Explorer.shared.section = .files }
    }
    func resetTags() { let mine = tagList.filter { t in !FileTag.standard.contains { $0.id == t.id } }; tagList = FileTag.standard + mine }

    // MARK: Visual das pastas

    func setLook(_ list: [FileEntry], _ k: FolderLook) { var l = looks; for e in list where e.isFolder { l[e.id] = k.plain ? nil : k }; looks = l }
    /// Cor escolhida; sem ela, a da primeira etiqueta; sem etiqueta, o azul do app.
    func folderColor(_ id: String, custom: Bool = true) -> Color { (custom ? looks[id]?.hex : nil).map { Color(hex: $0) } ?? tags(of: id).first?.color ?? FileKind.folder.color }
    /// Um item renomeado ou movido leva junto favoritos, etiquetas e recentes.
    func moved(_ old: FileEntry, to new: FileEntry?) {
        func fix(_ m: Mark) -> Mark? {
            guard m.source == old.source, m.path == old.path || m.path.hasPrefix(old.path + "/") else { return m }
            guard let new, !(new.path.isEmpty) else { return nil }
            var n = m; n.source = new.source; n.path = new.path + m.path.dropFirst(old.path.count); if m.path == old.path { n.name = new.name }
            return n
        }
        favorites = favorites.compactMap(fix); recents = recents.compactMap(fix)
        var t = tags
        for m in tagged where fix(m) != m { let v = t.removeValue(forKey: m.id); if let n = fix(m) { t[n.id] = v } }
        tagged = tagged.compactMap(fix); tags = t
        let k = old.id, inside = looks.filter { $0.key == k || $0.key.hasPrefix(k + "/") }
        if !inside.isEmpty { var l = looks; for (i, v) in inside { l[i] = nil; if let new { l[new.id + i.dropFirst(k.count)] = v } }; looks = l }
    }

    /// Reencontra um item guardado; locais são conferidos no disco.
    func entry(_ m: Mark) -> FileEntry? {
        if let s = sources[m.source] as? LocalSource { return s.entry(s.url(m.path), parent: (m.path as NSString).deletingLastPathComponent) }
        guard sources[m.source] != nil else { return nil }
        return FileEntry(source: m.source, path: m.path, name: m.name, isFolder: m.folder)
    }
}
