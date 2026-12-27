import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Pasta em qualquer lugar: no iPad, em uma pasta vinculada ou em uma conta de nuvem.
struct FolderRef: Hashable, Codable, Sendable, Identifiable {
    var source: String
    /// Caminho relativo (local e WebDAV) ou identificador do serviço. Vazio = raiz.
    var path: String
    var name: String
    var id: String { source + "|" + path }
    static func == (a: Self, b: Self) -> Bool { a.source == b.source && a.path == b.path }
    func hash(into h: inout Hasher) { h.combine(source); h.combine(path) }
}

struct FileEntry: Identifiable, Hashable, Sendable {
    var source: String
    var path: String
    var name: String
    var isFolder: Bool
    var size: Int64?
    var modified: Date?
    /// Só em fontes locais.
    var url: URL?
    var parent: String?
    var thumbnail: URL?
    /// Documento do Google: baixado neste tipo de arquivo.
    var exportMime: String?
    /// Muda quando o conteúdo muda; separa as cópias em cache.
    var revision: String?

    var id: String { source + "|" + path }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var folder: FolderRef { FolderRef(source: source, path: path, name: name) }
    var kind: FileKind { isFolder ? .folder : FileKind.of(ext) }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.name == b.name && a.size == b.size && a.modified == b.modified }
    func hash(into h: inout Hasher) { h.combine(source); h.combine(path) }
}

enum FileKind: String, CaseIterable, Identifiable {
    case folder, pdf, image, video, audio, document, sheet, slides, text, archive, other
    var id: Self { self }
    var icon: String {
        switch self {
        case .folder: "folder.fill"; case .pdf: "doc.richtext.fill"; case .image: "photo.fill"; case .video: "film.fill"; case .audio: "music.note"
        case .document: "doc.text.fill"; case .sheet: "tablecells.fill"; case .slides: "rectangle.on.rectangle.angled.fill"; case .text: "text.alignleft"
        case .archive: "doc.zipper"; case .other: "doc.fill"
        }
    }
    var color: Color {
        switch self {
        case .folder: Color(hex: 0x4c9ffe); case .pdf: Color(hex: 0xff5a52); case .image: Color(hex: 0x34c7a0); case .video: Color(hex: 0xff9f0a); case .audio: Color(hex: 0xe060c8)
        case .document: Color(hex: 0x3f86f7); case .sheet: Color(hex: 0x2fb457); case .slides: Color(hex: 0xf2773a); case .text: Color(hex: 0x8b9cff); case .archive: Color(hex: 0xc79a4b); case .other: Color(hex: 0x8a93a6)
        }
    }
    var label: String {
        switch self {
        case .folder: "Pastas"; case .pdf: "PDF"; case .image: "Imagens"; case .video: "Vídeos"; case .audio: "Áudio"; case .document: "Documentos"
        case .sheet: "Planilhas"; case .slides: "Apresentações"; case .text: "Texto e código"; case .archive: "Compactados"; case .other: "Outros"
        }
    }
    static let textExt: Set<String> = ["txt", "md", "markdown", "json", "xml", "csv", "tsv", "log", "yml", "yaml", "toml", "ini", "conf", "swift", "js", "mjs", "ts", "tsx", "jsx", "css", "scss", "py", "rb", "go", "rs", "java", "kt", "c", "h", "cpp", "hpp", "m", "cs", "php", "sh", "zsh", "bash", "bat", "ps1", "sql", "srt", "vtt", "lrc", "tex", "plist", "env", "gitignore", "dart", "lua", "r", "pl"]
    private static let known = KindCache()
    /// A consulta ao sistema é cara e se repete a cada desenho da lista.
    static func of(_ ext: String) -> FileKind { known.get(ext) { find(ext) } }
    private final class KindCache: @unchecked Sendable {
        private var map: [String: FileKind] = [:]; private let lock = NSLock()
        func get(_ k: String, _ make: () -> FileKind) -> FileKind { if let v = lock.withLock({ map[k] }) { return v }; let v = make(); lock.withLock { map[k] = v }; return v }
    }
    private static func find(_ ext: String) -> FileKind {
        if textExt.contains(ext) { return .text }
        switch ext {
        case "pdf": return .pdf
        case "doc", "docx", "odt", "rtf", "rtfd", "pages", "epub", "html", "htm", "webarchive", "gdoc": return .document
        case "xls", "xlsx", "xlsm", "ods", "numbers", "gsheet": return .sheet
        case "ppt", "pptx", "odp", "key", "gslides": return .slides
        case _ where Archive.ext.contains(ext): return .archive
        case "": return .other
        default: break
        }
        switch MediaKind.identify(URL(fileURLWithPath: "a." + ext)) {
        case .photo: return .image
        case .video: return .video
        case .audio: return .audio
        case nil: return .other
        }
    }
}

typealias ProgressReport = @Sendable (Double) -> Void

enum FileFailure: LocalizedError {
    case unavailable(String), readOnlyPlace, exists(String), badName, server(Int, String), signIn, notConfigured(String), encryptedZip, badZip, tooLarge
    var errorDescription: String? {
        switch self {
        case .unavailable(let n): L("“{0}” não está disponível. Confira a conexão ou vincule de novo.", n)
        case .readOnlyPlace: L("Este local não aceita arquivos. Abra uma pasta dentro dele.")
        case .exists(let n): L("Já existe um item chamado “{0}”.", n)
        case .badName: L("Use um nome sem barras e que não comece com ponto.")
        case .server(let c, let m): c == 401 || c == 403 ? L("O servidor recusou o acesso ({0}). {1}", c, m) : L("O servidor respondeu com erro {0}. {1}", c, m)
        case .signIn: L("O login expirou. Conecte a conta de novo.")
        case .notConfigured(let n): L("Falta o cadastro do aplicativo em {0}. Abra Ajustes › Cadastros de nuvem.", n)
        case .encryptedZip: L("Este ZIP tem senha ou usa um método que o app não abre.")
        case .badZip: L("O arquivo ZIP está incompleto ou danificado.")
        case .tooLarge: L("O arquivo é grande demais para esta operação.")
        }
    }
}

/// O que toda origem de arquivos sabe fazer. Uma nova nuvem só precisa implementar isto.
protocol FileSource: Sendable {
    var id: String { get }
    var root: FolderRef { get }
    func list(_ folder: FolderRef) async throws -> [FileEntry]
    func fetch(_ entry: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef
    func rename(_ entry: FileEntry, to name: String) async throws
    func remove(_ entry: FileEntry) async throws
    /// Move dentro da própria fonte.
    func move(_ entry: FileEntry, to folder: FolderRef, name: String) async throws
    /// `nil`: a fonte não tem busca própria.
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]?
}

enum FileNames {
    static func valid(_ s: String) throws -> String {
        let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !n.contains("/"), !n.hasPrefix("."), n.utf8.count < 250 else { throw FileFailure.badName }
        return n
    }
    /// Nome vindo de fora (ZIP, nuvem, rede) reduzido a um único componente seguro.
    static func safe(_ s: String) -> String {
        let c = s.components(separatedBy: CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let t = String(c.drop { $0 == "." })
        return t.isEmpty ? L("Sem nome") : String(t.prefix(200))
    }
    /// "Nota.txt" → "Nota 2.txt" quando já existe.
    static func free(_ name: String, taken: Set<String>) -> String {
        let used = Set(taken.map { $0.lowercased() })
        guard used.contains(name.lowercased()) else { return name }
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let c = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !used.contains(c.lowercased()) { return c }
            n += 1
        }
    }
    static func free(in dir: URL, _ name: String) -> URL {
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        return dir.appendingPathComponent(free(name, taken: taken))
    }
}
