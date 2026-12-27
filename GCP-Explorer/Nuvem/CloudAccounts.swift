import Foundation

struct CloudAccount: Codable, Identifiable, Hashable { var id: String; var kind: CloudKind; var title: String; var user: String; var server: String?; var preset: String? }

/// Contas conectadas. Senhas e acessos ficam no Keychain deste aparelho.
@MainActor
final class CloudAccounts: ObservableObject {
    static let shared = CloudAccounts()
    @Published private(set) var list: [CloudAccount] = [] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "nuvem.contas") } }
    private let login = CloudLogin()
    private init() {
        if let d = UserDefaults.standard.data(forKey: "nuvem.contas"), let l = try? JSONDecoder().decode([CloudAccount].self, from: d) { list = l; l.forEach(open) }
    }
    private func open(_ a: CloudAccount) {
        let s: FileSource? = switch a.kind {
        case .google: GoogleDriveSource(id: a.id, title: a.title)
        case .onedrive: OneDriveSource(id: a.id, title: a.title)
        case .dropbox: DropboxSource(id: a.id, title: a.title)
        case .webdav: a.server.flatMap(URL.init(string:)).map { WebDAVSource(id: a.id, title: a.title, base: $0, user: a.user, password: Keychain.get("nuvem.senha." + a.id) ?? "") }
        case .ftp: a.server.flatMap(URL.init(string:)).map { FTPSource(id: a.id, title: a.title, base: $0, user: a.user, password: Keychain.get("nuvem.senha." + a.id) ?? "") }
        }
        if let s { Places.shared.register(s) }
    }
    @discardableResult
    func connect(_ k: CloudKind) async throws -> CloudAccount {
        let t = try await login.signIn(k)
        let mail = switch k { case .google: try await GoogleDriveSource.email(t.access); case .onedrive: try await OneDriveSource.email(t.access); default: try await DropboxSource.email(t.access) }
        // Entrar de novo na mesma conta renova o acesso, sem duplicar.
        let a = list.first { $0.kind == k && $0.user == mail } ?? CloudAccount(id: UUID().uuidString, kind: k, title: mail, user: mail)
        try TokenBox.save(t, a.id)
        if !list.contains(a) { list.append(a) }
        open(a); return a
    }
    @discardableResult
    func connectWebDAV(name: String, server: URL, user: String, password: String, preset: String) async throws -> CloudAccount {
        let ftp = preset == "ftp"
        let a = CloudAccount(id: UUID().uuidString, kind: ftp ? .ftp : .webdav, title: name.isEmpty ? server.host ?? "WebDAV" : name, user: user, server: server.absoluteString, preset: preset)
        let s: any FileSource = ftp ? FTPSource(id: a.id, title: a.title, base: server, user: user, password: password) : WebDAVSource(id: a.id, title: a.title, base: server, user: user, password: password)
        _ = try await s.list(s.root)
        try Keychain.set("nuvem.senha." + a.id, password)
        list.append(a); Places.shared.register(s); return a
    }
    func rename(_ a: CloudAccount, _ name: String) { if let i = list.firstIndex(of: a) { list[i].title = name; open(list[i]) } }
    func remove(_ a: CloudAccount) {
        for p in ["nuvem.senha.", "nuvem.conta."] { try? Keychain.set(p + a.id, nil) }
        list.removeAll { $0.id == a.id }; Places.shared.unregister(a.id)
    }
}
