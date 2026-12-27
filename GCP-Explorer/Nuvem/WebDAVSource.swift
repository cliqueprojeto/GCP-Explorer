import Foundation

/// Nextcloud, ownCloud, Koofr, pCloud, NAS Synology/QNAP e qualquer servidor WebDAV: só endereço, usuário e senha.
final class WebDAVSource: FileSource, @unchecked Sendable {
    let id: String, title: String, base: URL, user: String
    private let password: String
    var root: FolderRef { FolderRef(source: id, path: "", name: title) }
    init(id: String, title: String, base: URL, user: String, password: String) {
        self.id = id; self.title = title; self.user = user; self.password = password
        self.base = base.absoluteString.hasSuffix("/") ? base : URL(string: base.absoluteString + "/") ?? base
    }
    private var auth: ChallengeAnswer { ChallengeAnswer(host: base.host ?? "", user: user, password: password) }

    /// `path` é relativo e decodificado; pastas terminam em "/", como o protocolo pede.
    func url(_ path: String, folder: Bool) -> URL {
        var c = CharacterSet.urlPathAllowed; c.remove(charactersIn: ";:@&=+$,/?#%[]")
        let p = path.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: c) ?? String($0) }.joined(separator: "/")
        return p.isEmpty ? base : URL(string: base.absoluteString + p + (folder ? "/" : "")) ?? base
    }
    private func request(_ u: URL, _ method: String) -> URLRequest {
        var r = URLRequest(url: u); r.httpMethod = method
        if !user.isEmpty { r.setValue("Basic " + Data("\(user):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization") }
        return r
    }
    private func send(_ r: URLRequest) async throws -> Data { try await CloudHTTP.data(r, delegate: TaskWatcher({ _ in }, auth)).0 }

    func list(_ folder: FolderRef) async throws -> [FileEntry] {
        var r = request(url(folder.path, folder: true), "PROPFIND")
        r.setValue("1", forHTTPHeaderField: "Depth"); r.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getetag/></d:prop></d:propfind>"#.utf8)
        let found = try DAVParser.parse(try await send(r))
        let me = Self.plain(url(folder.path, folder: true).path(percentEncoded: true))
        return found.compactMap { i in
            // Alguns servidores devolvem o endereço inteiro; outros, só o caminho.
            let p = Self.plain(URLComponents(string: i.href)?.percentEncodedPath ?? i.href)
            guard p != me, let last = p.split(separator: "/").last.map(String.init) else { return nil }
            return FileEntry(source: id, path: folder.path.isEmpty ? last : folder.path + "/" + last, name: last, isFolder: i.folder, size: i.size, modified: i.date, parent: folder.path, revision: i.etag)
        }
    }
    private static func plain(_ s: String) -> String { let d = s.removingPercentEncoding ?? s; return d.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/") }

    func fetch(_ e: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws {
        try await CloudHTTP.download(request(url(e.path, folder: false), "GET"), to: target, auth: auth, progress: progress)
    }
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws {
        var r = request(url(replacing?.path ?? join(folder, name), folder: false), "PUT")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if replacing == nil { r.setValue("*", forHTTPHeaderField: "If-None-Match") }
        try await CloudHTTP.upload(r, file: file, auth: auth, progress: progress)
    }
    private func join(_ f: FolderRef, _ n: String) -> String { f.path.isEmpty ? n : f.path + "/" + n }
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef {
        let p = join(folder, name); _ = try await send(request(url(p, folder: true), "MKCOL"))
        return FolderRef(source: id, path: p, name: name)
    }
    func rename(_ e: FileEntry, to name: String) async throws { try await move(e, to: FolderRef(source: id, path: e.parent ?? "", name: ""), name: name) }
    func remove(_ e: FileEntry) async throws { _ = try await send(request(url(e.path, folder: e.isFolder), "DELETE")) }
    func move(_ e: FileEntry, to folder: FolderRef, name: String) async throws {
        var r = request(url(e.path, folder: e.isFolder), "MOVE")
        r.setValue(url(join(folder, name), folder: e.isFolder).absoluteString, forHTTPHeaderField: "Destination"); r.setValue("F", forHTTPHeaderField: "Overwrite")
        _ = try await send(r)
    }
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]? { nil }

    /// Serviços conhecidos: a pessoa informa só o que falta.
    struct Preset: Identifiable, Hashable { let id: String, name: String, address: String, hint: String
        static let all = [
            Preset(id: "nextcloud", name: "Nextcloud", address: "https://{servidor}/remote.php/dav/files/{usuario}/", hint: "Use uma senha de app: Configurações › Segurança › Dispositivos e sessões."),
            Preset(id: "owncloud", name: "ownCloud", address: "https://{servidor}/remote.php/webdav/", hint: "Se a conta tem verificação em duas etapas, crie uma senha de app."),
            Preset(id: "koofr", name: "Koofr", address: "https://app.koofr.net/dav/Koofr/", hint: "Crie uma senha de app em Preferências › Senha."),
            Preset(id: "pcloudus", name: "pCloud (EUA)", address: "https://webdav.pcloud.com/", hint: "Use o e-mail e a senha da conta."),
            Preset(id: "pcloudeu", name: "pCloud (Europa)", address: "https://ewebdav.pcloud.com/", hint: "Use o e-mail e a senha da conta."),
            Preset(id: "nas", name: "Synology, QNAP ou outro NAS", address: "https://{servidor}:5006/", hint: "Ative o servidor WebDAV no painel do NAS."),
            Preset(id: "outro", name: "Outro servidor WebDAV", address: "https://{servidor}/", hint: "Cole o endereço completo informado pelo serviço."),
            Preset(id: "ftp", name: "Servidor FTP", address: "ftp://{servidor}/", hint: "FTP não usa criptografia: prefira na sua rede. Pode incluir porta e pasta, como 192.168.0.10:2121/arquivos."),
        ]
    }
    static func address(_ text: String, preset: Preset, user: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        guard preset.address.contains("{servidor}") else { return URL(string: preset.address) }
        guard !t.isEmpty else { return nil }
        if preset.id == "ftp" { return FTPSource.address(t) }
        let full = t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://")
        guard let u = URL(string: full ? t : "https://" + t), let host = u.host, !host.isEmpty else { return nil }
        // Endereço já completo (com caminho próprio) é respeitado.
        if u.path.contains("dav") || preset.id == "outro" { return u }
        var c = CharacterSet.urlPathAllowed; c.remove("/")
        let server = "\(u.scheme ?? "https")://\(host)\(u.port.map { ":\($0)" } ?? "")\(u.path)"
        var out = preset.address.replacingOccurrences(of: "https://{servidor}", with: server).replacingOccurrences(of: "{usuario}", with: user.addingPercentEncoding(withAllowedCharacters: c) ?? user)
        if u.port != nil { out = out.replacingOccurrences(of: server + ":5006", with: server) }
        return URL(string: out)
    }
}

final class DAVParser: NSObject, XMLParserDelegate {
    struct Item { var href = "", folder = false, size: Int64?, date: Date?, etag: String? }
    private var items: [Item] = [], now = Item(), text = ""
    static func parse(_ d: Data) throws -> [Item] {
        let me = DAVParser(), p = XMLParser(data: d); p.shouldProcessNamespaces = true; p.shouldResolveExternalEntities = false; p.delegate = me
        guard p.parse() else { throw LoginFailure(L("O endereço respondeu, mas não é um servidor WebDAV.")) }
        return me.items
    }
    private static let dates: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"; return f }()
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        if e == "response" { now = Item() } else if e == "collection" { now.folder = true }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch e {
        case "href": if now.href.isEmpty { now.href = t }
        case "getcontentlength": now.size = Int64(t)
        case "getlastmodified": now.date = Self.dates.date(from: t)
        case "getetag": now.etag = t
        case "response": items.append(now)
        default: break
        }
        text = ""
    }
}
