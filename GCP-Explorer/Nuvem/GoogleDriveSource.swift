import Foundation

final class GoogleDriveSource: FileSource, @unchecked Sendable {
    let id: String, title: String, box: TokenBox
    var root: FolderRef { FolderRef(source: id, path: "", name: title) }
    private static let api = "https://www.googleapis.com/drive/v3"
    private static let fields = "id,name,mimeType,size,modifiedTime,parents,thumbnailLink,md5Checksum,shortcutDetails(targetId,targetMimeType)"
    private static let folderMime = "application/vnd.google-apps.folder"
    /// Documentos do Google não têm arquivo próprio: saem no formato do Office.
    static let exports: [String: (mime: String, ext: String)] = [
        "application/vnd.google-apps.document": ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx"),
        "application/vnd.google-apps.spreadsheet": ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx"),
        "application/vnd.google-apps.presentation": ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx"),
        "application/vnd.google-apps.drawing": ("application/pdf", "pdf"),
    ]
    init(id: String, title: String) { self.id = id; self.title = title; box = TokenBox(account: id, kind: .google) }

    private func request(_ url: String, _ q: [String: String] = [:], method: String = "GET", json: [String: Any]? = nil) async throws -> URLRequest {
        var c = URLComponents(string: url)!
        if !q.isEmpty {
            c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var r = URLRequest(url: c.url!); r.httpMethod = method
        r.setValue("Bearer " + (try await box.access()), forHTTPHeaderField: "Authorization")
        if let json { r.httpBody = try JSONSerialization.data(withJSONObject: json); r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type") }
        return r
    }
    static func email(_ token: String) async throws -> String {
        var r = URLRequest(url: URL(string: api + "/about?fields=user(emailAddress)")!)
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return (try await CloudHTTP.json(r)["user"] as? [String: Any])?["emailAddress"] as? String ?? "Google Drive"
    }

    private static func quote(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") }
    private func parentID(_ f: FolderRef) throws -> String {
        switch f.path { case "": throw FileFailure.readOnlyPlace; case "@shared", "@drives": throw FileFailure.readOnlyPlace; case "@my": "root"; default: f.path }
    }

    func list(_ folder: FolderRef) async throws -> [FileEntry] {
        switch folder.path {
        case "":
            return [("@my", L("Meu Drive")), ("@shared", L("Compartilhados comigo")), ("@drives", L("Drives compartilhados"))].map { FileEntry(source: id, path: $0.0, name: $0.1, isFolder: true, parent: "") }
        case "@drives":
            var out: [FileEntry] = [], page: String?
            repeat {
                var q = ["pageSize": "100"]; if let page { q["pageToken"] = page }
                let j = try await CloudHTTP.json(request(Self.api + "/drives", q))
                for d in j["drives"] as? [[String: Any]] ?? [] { if let i = d["id"] as? String { out.append(FileEntry(source: id, path: i, name: d["name"] as? String ?? i, isFolder: true, parent: "@drives")) } }
                page = j["nextPageToken"] as? String
            } while page != nil
            return out
        case "@shared": return try await query("sharedWithMe = true and trashed = false", parent: folder.path)
        default: return try await query("'\(try parentID(folder))' in parents and trashed = false", parent: folder.path)
        }
    }
    private func query(_ text: String, parent: String?, limit: Int = .max) async throws -> [FileEntry] {
        var out: [FileEntry] = [], page: String?
        repeat {
            var q = ["q": text, "pageSize": "1000", "fields": "nextPageToken,files(\(Self.fields))", "supportsAllDrives": "true", "includeItemsFromAllDrives": "true", "corpora": "allDrives"]
            if parent != nil { q["corpora"] = nil }
            if let page { q["pageToken"] = page }
            let j = try await CloudHTTP.json(request(Self.api + "/files", q))
            out += (j["files"] as? [[String: Any]] ?? []).compactMap { entry($0, parent: parent) }
            page = j["nextPageToken"] as? String
        } while page != nil && out.count < limit
        return out
    }
    private func entry(_ f: [String: Any], parent: String?) -> FileEntry? {
        guard var i = f["id"] as? String, var name = f["name"] as? String else { return nil }
        var mime = f["mimeType"] as? String ?? ""
        if let s = f["shortcutDetails"] as? [String: Any], let t = s["targetId"] as? String { i = t; mime = s["targetMimeType"] as? String ?? mime }
        let ex = Self.exports[mime]
        if let ex, (name as NSString).pathExtension.lowercased() != ex.ext { name += "." + ex.ext }
        // Formulários, sites e mapas não têm versão em arquivo.
        if ex == nil, mime.hasPrefix("application/vnd.google-apps"), mime != Self.folderMime { return nil }
        return FileEntry(source: id, path: i, name: name, isFolder: mime == Self.folderMime, size: (f["size"] as? String).flatMap(Int64.init), modified: Self.date(f["modifiedTime"]),
                         parent: (f["parents"] as? [String])?.first ?? parent, thumbnail: (f["thumbnailLink"] as? String).flatMap(URL.init(string:)), exportMime: ex?.mime, revision: f["md5Checksum"] as? String ?? f["modifiedTime"] as? String)
    }
    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601))
    }

    func fetch(_ e: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws {
        let r = if let m = e.exportMime { try await request(Self.api + "/files/\(e.path)/export", ["mimeType": m]) } else { try await request(Self.api + "/files/\(e.path)", ["alt": "media", "supportsAllDrives": "true"]) }
        try await CloudHTTP.download(r, to: target, progress: progress)
    }
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws {
        let q = ["uploadType": "resumable", "supportsAllDrives": "true"], up = "https://www.googleapis.com/upload/drive/v3/files"
        // Devolver um documento do Google como .docx o converteria: grava uma cópia ao lado.
        let start = if let e = replacing, e.exportMime == nil { try await request(up + "/" + e.path, q, method: "PATCH", json: [:]) }
        else { try await request(up, q, method: "POST", json: ["name": name, "parents": [try parentID(folder)]]) }
        let (_, h) = try await CloudHTTP.data(start)
        guard let to = h.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)) else { throw FileFailure.server(h.statusCode, "") }
        var r = URLRequest(url: to); r.httpMethod = "PUT"
        try await CloudHTTP.upload(r, file: file, progress: progress)
    }
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef {
        let j = try await CloudHTTP.json(request(Self.api + "/files", ["supportsAllDrives": "true"], method: "POST", json: ["name": name, "mimeType": Self.folderMime, "parents": [try parentID(folder)]]))
        guard let i = j["id"] as? String else { throw FileFailure.server(200, "") }
        return FolderRef(source: id, path: i, name: name)
    }
    private func editable(_ e: FileEntry) throws { if e.path.hasPrefix("@") || e.parent == "@drives" { throw FileFailure.readOnlyPlace } }
    func rename(_ e: FileEntry, to name: String) async throws {
        try editable(e)
        let n = e.exportMime == nil ? name : (name as NSString).deletingPathExtension
        _ = try await CloudHTTP.data(request(Self.api + "/files/\(e.path)", ["supportsAllDrives": "true"], method: "PATCH", json: ["name": n]))
    }
    func remove(_ e: FileEntry) async throws {
        try editable(e)
        _ = try await CloudHTTP.data(request(Self.api + "/files/\(e.path)", ["supportsAllDrives": "true"], method: "PATCH", json: ["trashed": true]))
    }
    func move(_ e: FileEntry, to folder: FolderRef, name: String) async throws {
        try editable(e)
        var q = ["supportsAllDrives": "true", "addParents": try parentID(folder)]
        if let p = e.parent, !p.hasPrefix("@") { q["removeParents"] = p } else if e.parent == "@my" { q["removeParents"] = "root" }
        let n = e.exportMime == nil ? name : (name as NSString).deletingPathExtension
        _ = try await CloudHTTP.data(request(Self.api + "/files/\(e.path)", q, method: "PATCH", json: ["name": n]))
    }
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]? {
        try await query("name contains '\(Self.quote(text))' and trashed = false", parent: nil, limit: 300)
    }
}
