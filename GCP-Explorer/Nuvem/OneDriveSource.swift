import Foundation

final class OneDriveSource: FileSource, @unchecked Sendable {
    let id: String, title: String, box: TokenBox
    var root: FolderRef { FolderRef(source: id, path: "", name: title) }
    private static let api = "https://graph.microsoft.com/v1.0/me/drive"
    init(id: String, title: String) { self.id = id; self.title = title; box = TokenBox(account: id, kind: .onedrive) }

    private func request(_ url: String, method: String = "GET", json: [String: Any]? = nil) async throws -> URLRequest {
        guard let u = URL(string: url) else { throw FileFailure.badName }
        var r = URLRequest(url: u); r.httpMethod = method
        r.setValue("Bearer " + (try await box.access()), forHTTPHeaderField: "Authorization")
        if let json { r.httpBody = try JSONSerialization.data(withJSONObject: json); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    static func email(_ token: String) async throws -> String {
        var r = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me")!); r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let j = try await CloudHTTP.json(r)
        return j["mail"] as? String ?? j["userPrincipalName"] as? String ?? "OneDrive"
    }
    private static func enc(_ s: String) -> String { var c = CharacterSet.alphanumerics; c.insert(charactersIn: "-._~"); return s.addingPercentEncoding(withAllowedCharacters: c) ?? s }
    private func item(_ path: String) -> String { path.isEmpty ? Self.api + "/root" : Self.api + "/items/" + path }

    func list(_ folder: FolderRef) async throws -> [FileEntry] { try await pages(item(folder.path) + "/children?$top=200&$expand=thumbnails", parent: folder.path) }
    private func pages(_ first: String, parent: String?, limit: Int = .max) async throws -> [FileEntry] {
        var out: [FileEntry] = [], next: String? = first
        while let u = next, out.count < limit {
            let j = try await CloudHTTP.json(request(u))
            for f in j["value"] as? [[String: Any]] ?? [] {
                guard let i = f["id"] as? String, let n = f["name"] as? String else { continue }
                let t = ((f["thumbnails"] as? [[String: Any]])?.first?["medium"] as? [String: Any])?["url"] as? String
                out.append(FileEntry(source: id, path: i, name: n, isFolder: f["folder"] != nil, size: (f["size"] as? NSNumber)?.int64Value, modified: GoogleDriveSource.date(f["lastModifiedDateTime"]),
                                     parent: parent ?? (f["parentReference"] as? [String: Any])?["id"] as? String, thumbnail: t.flatMap(URL.init(string:)), revision: f["cTag"] as? String ?? f["eTag"] as? String))
            }
            next = j["@odata.nextLink"] as? String
        }
        return out
    }
    func fetch(_ e: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws {
        try await CloudHTTP.download(request(item(e.path) + "/content"), to: target, progress: progress)
    }
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws {
        let base = replacing.map { item($0.path) } ?? "\(item(folder.path)):/\(Self.enc(name)):"
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if size < 4 << 20 {
            try await CloudHTTP.upload(request(base + "/content", method: "PUT"), file: file, progress: progress); return
        }
        let j = try await CloudHTTP.json(request(base + "/createUploadSession", method: "POST", json: ["item": ["@microsoft.graph.conflictBehavior": replacing == nil ? "fail" : "replace"]]))
        guard let u = (j["uploadUrl"] as? String).flatMap(URL.init(string:)) else { throw FileFailure.server(200, "") }
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        var at = 0
        while at < size {
            try Task.checkCancellation()
            guard let part = try h.read(upToCount: 320 * 1024 * 32), !part.isEmpty else { throw CocoaError(.fileReadUnknown) }
            var r = URLRequest(url: u); r.httpMethod = "PUT"; r.httpBody = part
            r.setValue("bytes \(at)-\(at + part.count - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            _ = try await CloudHTTP.data(r)
            at += part.count; progress(Double(at) / Double(size))
        }
    }
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef {
        let j = try await CloudHTTP.json(request(item(folder.path) + "/children", method: "POST", json: ["name": name, "folder": [String: Any](), "@microsoft.graph.conflictBehavior": "fail"]))
        guard let i = j["id"] as? String else { throw FileFailure.server(200, "") }
        return FolderRef(source: id, path: i, name: name)
    }
    func rename(_ e: FileEntry, to name: String) async throws { _ = try await CloudHTTP.data(request(item(e.path), method: "PATCH", json: ["name": name])) }
    func remove(_ e: FileEntry) async throws { _ = try await CloudHTTP.data(request(item(e.path), method: "DELETE")) }
    func move(_ e: FileEntry, to folder: FolderRef, name: String) async throws {
        var to = folder.path
        if to.isEmpty { to = try await CloudHTTP.json(request(item("") + "?$select=id"))["id"] as? String ?? "" }
        _ = try await CloudHTTP.data(request(item(e.path), method: "PATCH", json: ["name": name, "parentReference": ["id": to]]))
    }
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]? {
        try await pages(item(folder.path) + "/search(q='\(Self.enc(text.replacingOccurrences(of: "'", with: "''")))')?$top=200", parent: nil, limit: 300)
    }
}
