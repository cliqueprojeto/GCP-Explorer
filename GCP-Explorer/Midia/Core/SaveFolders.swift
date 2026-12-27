import SwiftUI
import UniformTypeIdentifiers

/// Pastas do app Arquivos (iPad, iCloud Drive, pendrive) para onde vão downloads e stems.
@MainActor
final class SaveFolders: ObservableObject {
    static let shared = SaveFolders()
    enum Kind: String, CaseIterable, Identifiable {
        case videos, music, stems
        var id: String { rawValue }
        var title: String { switch self { case .videos: "Vídeos baixados"; case .music: "Músicas baixadas"; case .stems: "Voz, instrumental e stems" } }
        var icon: String { switch self { case .videos: "film"; case .music: "music.note"; case .stems: "waveform" } }
    }
    @Published private(set) var names: [Kind: String] = [:]
    /// Com pasta escolhida, guarda também uma cópia na biblioteca do app.
    @Published var keep = UserDefaults.standard.object(forKey: "save.keep") as? Bool ?? true { didSet { UserDefaults.standard.set(keep, forKey: "save.keep") } }
    private init() { for k in Kind.allCases { names[k] = UserDefaults.standard.string(forKey: "save.name." + k.rawValue) } }

    func set(_ k: Kind, _ url: URL) throws {
        let ok = url.startAccessingSecurityScopedResource(); defer { if ok { url.stopAccessingSecurityScopedResource() } }
        UserDefaults.standard.set(try url.bookmarkData(), forKey: "save.mark." + k.rawValue)
        // As pastas-raiz têm nome técnico no disco.
        let name = switch url.lastPathComponent {
        case "File Provider Storage": UIDevice.current.userInterfaceIdiom == .pad ? L("No Meu iPad") : L("No Meu iPhone")
        case "com~apple~CloudDocs": "iCloud Drive"
        default: url.lastPathComponent
        }
        UserDefaults.standard.set(name, forKey: "save.name." + k.rawValue)
        names[k] = name
    }
    func clear(_ k: Kind) {
        for p in ["save.mark.", "save.name."] { UserDefaults.standard.removeObject(forKey: p + k.rawValue) }
        names[k] = nil
    }
    private func folder(_ k: Kind) throws -> URL? {
        guard let d = UserDefaults.standard.data(forKey: "save.mark." + k.rawValue) else { return nil }
        var stale = false
        let u = try URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale)
        if stale { try? set(k, u) }
        return u
    }
    struct Failure: LocalizedError { let name: String, why: String; var errorDescription: String? { L("Não foi possível salvar na pasta {0}: {1}", name, why) } }

    /// Copia os arquivos para a pasta escolhida, sem substituir nada. `nil` = nenhuma pasta escolhida.
    func save(_ files: [(url: URL, name: String)], to k: Kind, subfolder: String? = nil) async throws -> [URL]? {
        guard let name = names[k] else { return nil }
        do {
            guard let dir = try folder(k) else { return nil }
            return try await Task.detached(priority: .userInitiated) {
                let ok = dir.startAccessingSecurityScopedResource(); defer { if ok { dir.stopAccessingSecurityScopedResource() } }
                guard (try? dir.checkResourceIsReachable()) == true else { throw CocoaError(.fileNoSuchFile) }
                var out: [URL] = [], problem: NSError?, inner: Error?
                NSFileCoordinator().coordinate(writingItemAt: dir, options: [], error: &problem) { base in
                    do {
                        var to = base
                        if let subfolder { to = base.appendingPathComponent(Self.clean(subfolder), isDirectory: true); try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true) }
                        for f in files {
                            let dest = Self.free(to, Self.clean(f.name))
                            do { try FileManager.default.copyItem(at: f.url, to: dest) } catch { try? FileManager.default.removeItem(at: dest); throw error }
                            out.append(dest)
                        }
                    } catch { inner = error }
                }
                if let e = inner ?? problem { throw e }
                return out
            }.value
        } catch { throw Failure(name: name, why: error.localizedDescription) }
    }
    nonisolated private static func clean(_ s: String) -> String { let c = s.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: " .")); return c.isEmpty ? "audio" : c }
    nonisolated private static func free(_ dir: URL, _ name: String) -> URL {
        var u = dir.appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent("\((name as NSString).deletingPathExtension) \(n).\((name as NSString).pathExtension)"); n += 1 }
        return u
    }
}

/// Linha "Salvar em": mostra e troca a pasta de um tipo de arquivo.
struct SaveFolderRow: View {
    let kind: SaveFolders.Kind
    @ObservedObject private var folders = SaveFolders.shared
    @State private var picking = false
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: kind.icon).foregroundStyle(palette.accent).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L(kind.title)).font(.subheadline)
                Text(folders.names[kind] ?? L("Biblioteca do app")).font(.footnote).foregroundStyle(palette.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            if folders.names[kind] != nil {
                Button { folders.clear(kind) } label: { Image(systemName: "xmark.circle").frame(width: 40, height: 40).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(Text("Voltar para a biblioteca"))
            }
            Button("Escolher") { picking = true }.buttonStyle(.gcp).fixedSize().accessibilityLabel(Text("Escolher pasta")).accessibilityHint(Text(L(kind.title)))
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { r in
            do { try folders.set(kind, try r.get()) } catch { if (error as? CocoaError)?.code != .userCancelled { MediaLibrary.shared.error = error.localizedDescription } }
        }
    }
}
struct SaveFoldersPanel: View {
    var kinds = SaveFolders.Kind.allCases
    @ObservedObject private var folders = SaveFolders.shared
    var body: some View {
        ForEach(kinds) { SaveFolderRow(kind: $0) }
        if kinds.contains(where: { folders.names[$0] != nil }) { Toggle("Guardar também na biblioteca do app", isOn: $folders.keep) }
    }
}
