import Foundation

final class DropboxSource: FileSource, @unchecked Sendable {
    let id: String, title: String, box: TokenBox
    var root: FolderRef { FolderRef(source: id, path: "", name: title) }
    init(id: String, title: String) { self.id = id; self.title = title; box = TokenBox(account: id, kind: .dropbox) }

    private func rpc(_ name: String, _ body: [String: Any]?) async throws -> [String: Any] { try await Self.rpc(name, body, token: box.access()) }
    private static func rpc(_ name: String, _ body: [String: Any]?, token: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/" + name)!); r.httpMethod = "POST"
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return try await CloudHTTP.json(r)
    }
    static func email(_ token: String) async throws -> String { try await rpc("users/get_current_account", nil, token: token)["email"] as? String ?? "Dropbox" }

    /// Os argumentos vão em um cabeçalho, que só aceita ASCII.
    private func content(_ name: String, _ arg: [String: Any]) async throws -> URLRequest {
        var r = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/files/" + name)!); r.httpMethod = "POST"
        r.setValue("Bearer " + (try await box.access()), forHTTPHeaderField: "Authorization")
        let j = String(decoding: try JSONSerialization.data(withJSONObject: arg, options: .withoutEscapingSlashes), as: UTF8.self)
        r.setValue(j.utf16.map { $0 < 127 ? String(UnicodeScalar(UInt8($0))) : String(format: "\\u%04x", $0) }.joined(), forHTTPHeaderField: "Dropbox-API-Arg")
        return r
    }
    private func entry(_ f: [String: Any]) -> FileEntry? {
        guard let p = f["path_display"] as? String ?? f["path_lower"] as? String, let n = f["name"] as? String, f[".tag"] as? String != "deleted" else { return nil }
        let up = (p as NSString).deletingLastPathComponent
        return FileEntry(source: id, path: p, name: n, isFolder: f[".tag"] as? String == "folder", size: (f["size"] as? NSNumber)?.int64Value, modified: GoogleDriveSource.date(f["server_modified"]), parent: up == "/" ? "" : up, revision: f["rev"] as? String)
    }
    func list(_ folder: FolderRef) async throws -> [FileEntry] {
        var j = try await rpc("files/list_folder", ["path": folder.path, "limit": 1000]), out: [FileEntry] = []
        while true {
            out += (j["entries"] as? [[String: Any]] ?? []).compactMap(entry)
            guard j["has_more"] as? Bool == true, let c = j["cursor"] as? String else { return out }
            j = try await rpc("files/list_folder/continue", ["cursor": c])
        }
    }
    func fetch(_ e: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws {
        var r = try await content("download", ["path": e.path]); r.httpBody = Data()
        try await CloudHTTP.download(r, to: target, progress: progress)
    }
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let commit: [String: Any] = ["path": replacing?.path ?? folder.path + "/" + name, "mode": replacing == nil ? "add" : "overwrite", "autorename": false]
        if size < 100 << 20 {
            var r = try await content("upload", commit); r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            try await CloudHTTP.upload(r, file: file, progress: progress); return
        }
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        var session = "", at = 0
        while at < size {
            try Task.checkCancellation()
            guard let part = try h.read(upToCount: 16 << 20), !part.isEmpty else { throw CocoaError(.fileReadUnknown) }
            let last = at + part.count >= size, cursor: [String: Any] = ["session_id": session, "offset": at]
            var r = if session.isEmpty { try await content("upload_session/start", ["close": false]) }
            else if last { try await content("upload_session/finish", ["cursor": cursor, "commit": commit]) }
            else { try await content("upload_session/append_v2", ["cursor": cursor, "close": false]) }
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type"); r.httpBody = part
            let j = try await CloudHTTP.json(r)
            if session.isEmpty { session = j["session_id"] as? String ?? ""; if session.isEmpty { throw FileFailure.server(200, "") } }
            at += part.count; progress(Double(at) / Double(size))
        }
    }
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef {
        let p = folder.path + "/" + name
        _ = try await rpc("files/create_folder_v2", ["path": p, "autorename": false])
        return FolderRef(source: id, path: p, name: name)
    }
    func rename(_ e: FileEntry, to name: String) async throws { try await move(e, to: FolderRef(source: id, path: e.parent ?? "", name: ""), name: name) }
    func remove(_ e: FileEntry) async throws { _ = try await rpc("files/delete_v2", ["path": e.path]) }
    func move(_ e: FileEntry, to folder: FolderRef, name: String) async throws { _ = try await rpc("files/move_v2", ["from_path": e.path, "to_path": folder.path + "/" + name, "autorename": false]) }
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]? {
        let j = try await rpc("files/search_v2", ["query": text, "options": ["path": folder.path, "max_results": 300, "filename_only": true]])
        return (j["matches"] as? [[String: Any]] ?? []).compactMap { ($0["metadata"] as? [String: Any])?["metadata"] as? [String: Any] }.compactMap(entry)
    }
}
