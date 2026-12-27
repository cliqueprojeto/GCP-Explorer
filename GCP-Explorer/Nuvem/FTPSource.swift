import Foundation
import Network

/// Servidor FTP: endereço, usuário e senha. Modo passivo, uma conexão por operação.
final class FTPSource: FileSource, @unchecked Sendable {
    let id: String, title: String, base: URL, user: String
    private let password: String
    var root: FolderRef { FolderRef(source: id, path: "", name: title) }
    init(id: String, title: String, base: URL, user: String, password: String) { self.id = id; self.title = title; self.base = base; self.user = user; self.password = password }
    static func address(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines), u = URL(string: t.lowercased().hasPrefix("ftp://") ? t : "ftp://" + t)
        guard let u, u.scheme?.lowercased() == "ftp", u.host?.isEmpty == false, !t.dropFirst(6).contains("://") , !t.lowercased().hasPrefix("http") else { return nil }; return u
    }
    private func full(_ p: String) throws -> String {
        // Quebra de linha viraria outro comando no servidor.
        guard !p.contains(where: { $0.isNewline || $0 == "\0" }) else { throw FileFailure.badName }
        let b = base.path.split(separator: "/").joined(separator: "/"); return "/" + [b, p].filter { !$0.isEmpty }.joined(separator: "/")
    }
    private func join(_ f: FolderRef, _ n: String) -> String { f.path.isEmpty ? n : f.path + "/" + n }
    private func with<T>(_ f: (FTPLink) async throws -> T) async throws -> T {
        let l = try await FTPLink.open(base.host ?? "", UInt16(base.port ?? 21), user.isEmpty ? "anonymous" : user, password); defer { l.close() }
        return try await withTaskCancellationHandler { try await f(l) } onCancel: { l.close() }
    }
    func list(_ folder: FolderRef) async throws -> [FileEntry] { try await with { try await self.list($0, folder.path) } }
    private func list(_ l: FTPLink, _ path: String) async throws -> [FileEntry] {
        // Entrar na pasta antes evita problemas com espaços no LIST de servidores antigos.
        _ = try await l.ask("CWD " + full(path), 200..<300)
        var lines: [FTPLine] = []
        if let d = try? await l.pull("MLSD") { lines = FTPLine.mlsd(l.text(d)) } else { lines = FTPLine.list(l.text(try await l.pull("LIST"))) }
        return lines.filter { ![".", ".."].contains($0.name) && !$0.name.hasPrefix(".") }.map { FileEntry(source: id, path: path.isEmpty ? $0.name : path + "/" + $0.name, name: $0.name, isFolder: $0.folder, size: $0.folder ? nil : $0.size, modified: $0.date, parent: path, revision: $0.size.map(String.init)) }
    }
    func fetch(_ e: FileEntry, to target: URL, progress: @escaping ProgressReport) async throws {
        let p = try full(e.path)
        try await with { l in
            guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let h = try FileHandle(forWritingTo: target); var n: Int64 = 0; let all = Double(max(1, e.size ?? 1)); defer { try? h.close() }
            do { try await l.pull("RETR " + p) { d in try h.write(contentsOf: d); n += Int64(d.count); progress(min(1, Double(n) / all)) } } catch { try? FileManager.default.removeItem(at: target); throw error }
            if let s = e.size, s > 0, n < s { try? FileManager.default.removeItem(at: target); throw FileFailure.server(426, L("A transferência foi interrompida.")) }
        }
    }
    func store(_ file: URL, name: String, in folder: FolderRef, replacing: FileEntry?, progress: @escaping ProgressReport) async throws {
        let p = try full(replacing?.path ?? join(folder, name)), tmp = replacing == nil ? p : p + ".parte"
        try await with { l in
            try await l.push("STOR " + tmp, file, progress)
            // Substituição: só troca o original depois do envio completo.
            if replacing != nil { _ = try await l.ask("DELE " + p, 200..<300); _ = try await l.ask("RNFR " + tmp, 300..<400); _ = try await l.ask("RNTO " + p, 200..<300) }
        }
    }
    func makeFolder(_ name: String, in folder: FolderRef) async throws -> FolderRef { let p = join(folder, name), f = try full(p); try await with { _ = try await $0.ask("MKD " + f, 200..<300) }; return FolderRef(source: id, path: p, name: name) }
    func rename(_ e: FileEntry, to name: String) async throws { try await move(e, to: FolderRef(source: id, path: e.parent ?? "", name: ""), name: name) }
    func move(_ e: FileEntry, to folder: FolderRef, name: String) async throws {
        let a = try full(e.path), b = try full(join(folder, name))
        try await with { l in
            if try await self.list(l, folder.path).contains(where: { $0.name == name }) { throw FileFailure.exists(name) }
            _ = try await l.ask("RNFR " + a, 300..<400); _ = try await l.ask("RNTO " + b, 200..<300)
        }
    }
    func remove(_ e: FileEntry) async throws { try await with { try await self.erase($0, e) } }
    private func erase(_ l: FTPLink, _ e: FileEntry) async throws {
        try Task.checkCancellation()
        guard e.isFolder else { _ = try await l.ask("DELE " + full(e.path), 200..<300); return }
        for c in try await list(l, e.path) { try await erase(l, c) }
        _ = try await l.ask("CWD /", 200..<300); _ = try await l.ask("RMD " + full(e.path), 200..<300)
    }
    func search(_ text: String, in folder: FolderRef) async throws -> [FileEntry]? { nil }
}

struct FTPLine {
    var name: String, folder: Bool, size: Int64?, date: Date?
    private static func format(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TimeZone(identifier: "GMT"); d.dateFormat = f; return d }
    static func mlsd(_ t: String) -> [FTPLine] {
        let f = format("yyyyMMddHHmmss")
        return t.split(whereSeparator: \.isNewline).compactMap { l in
            guard let s = l.firstIndex(of: " ") else { return nil }
            var k: [String: String] = [:]; for p in l[..<s].split(separator: ";") { let v = p.split(separator: "=", maxSplits: 1); if v.count == 2 { k[v[0].lowercased()] = String(v[1]) } }
            let type = k["type"]?.lowercased() ?? ""; guard !["cdir", "pdir"].contains(type) else { return nil }
            return FTPLine(name: String(l[l.index(after: s)...]), folder: type == "dir", size: k["size"].flatMap(Int64.init), date: k["modify"].flatMap { f.date(from: String($0.prefix(14))) })
        }
    }
    /// Listagem no estilo Unix ou Windows.
    static func list(_ t: String) -> [FTPLine] {
        let year = format("MMM d yyyy"), hour = format("yyyy MMM d HH:mm"), dos = format("MM-dd-yy hh:mma"), now = Calendar.current.component(.year, from: Date())
        return t.split(whereSeparator: \.isNewline).compactMap { l in
            let w = l.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if let c = l.first, "-dl".contains(c), w.count >= 9 {
                var rest = l[...]; for _ in 0..<8 { rest = rest.drop { $0 == " " }; rest = rest.drop { $0 != " " } }
                var n = String(rest.dropFirst()); if c == "l", let r = n.range(of: " -> ") { n = String(n[..<r.lowerBound]) }
                var d = w[7].contains(":") ? hour.date(from: "\(now) \(w[5]) \(w[6]) \(w[7])") : year.date(from: "\(w[5]) \(w[6]) \(w[7])")
                if w[7].contains(":"), let x = d, x > Date(timeIntervalSinceNow: 86400 * 2) { d = Calendar.current.date(byAdding: .year, value: -1, to: x) }
                return FTPLine(name: n, folder: c == "d", size: Int64(w[4]), date: d)
            }
            guard w.count >= 4, w[0].count == 8, w[0].contains("-") else { return nil }
            var rest = l[...]; for _ in 0..<3 { rest = rest.drop { $0 == " " }; rest = rest.drop { $0 != " " } }
            return FTPLine(name: String(rest.drop { $0 == " " }), folder: w[2] == "<DIR>", size: Int64(w[2]), date: dos.date(from: w[0] + " " + w[1]))
        }
    }
}

final class FTPLink: @unchecked Sendable {
    private let host: String, c: NWConnection
    private var buf = Data(), unicode = true
    private init(_ h: String, _ c: NWConnection) { host = h; self.c = c }
    func text(_ d: Data) -> String { String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? "" }
    func close() { c.cancel() }

    static func open(_ host: String, _ port: UInt16, _ user: String, _ pass: String) async throws -> FTPLink {
        let l = FTPLink(host, try await connect(host, port))
        do {
            _ = try await l.reply(200..<300)
            guard !(user + pass).contains(where: \.isNewline) else { throw FileFailure.badName }
            let r = try await l.ask("USER " + user, 200..<400); if r.0 >= 300 { _ = try await l.ask("PASS " + pass, 200..<300) }
            _ = try? await l.ask("OPTS UTF8 ON", 200..<600); _ = try await l.ask("TYPE I", 200..<300); return l
        } catch { l.close(); throw error }
    }
    private static func connect(_ host: String, _ port: UInt16) async throws -> NWConnection {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw URLError(.badURL) }
        let o = NWProtocolTCP.Options(); o.connectionTimeout = 15; let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: nil, tcp: o)), once = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { k in
                c.stateUpdateHandler = { s in
                    switch s { case .ready: if once.first() { k.resume(returning: c) }; case .failed(let e), .waiting(let e): if once.first() { c.cancel(); k.resume(throwing: e) }; case .cancelled: if once.first() { k.resume(throwing: CancellationError()) }; default: break }
                }
                c.start(queue: DispatchQueue(label: "gcp.ftp"))
            }
        } onCancel: { c.cancel() }
    }
    private final class Once: @unchecked Sendable { private var done = false; private let l = NSLock(); func first() -> Bool { l.withLock { if done { return false }; done = true; return true } } }
    private static func read(_ c: NWConnection) async throws -> Data? { try await withCheckedThrowingContinuation { k in c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { d, _, end, e in if let d, !d.isEmpty { k.resume(returning: d) } else if case .posix(.ENODATA)? = e { k.resume(returning: nil) } else if let e { k.resume(throwing: e) } else { k.resume(returning: end ? nil : Data()) } } } }
    private static func write(_ c: NWConnection, _ d: Data?, end: Bool = false) async throws { try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in c.send(content: d, contentContext: end ? .finalMessage : .defaultMessage, isComplete: end, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } }) } }

    private func line() async throws -> String {
        while true {
            if let n = buf.firstIndex(of: 10) { let s = text(Data(buf[buf.startIndex..<n])).trimmingCharacters(in: .newlines); buf = Data(buf[(n + 1)...]); return s }
            guard buf.count < 1 << 16, let d = try await Self.read(c) else { throw FileFailure.server(421, L("O servidor encerrou a conexão.")) }; buf.append(d)
        }
    }
    private func reply(_ ok: Range<Int>) async throws -> (Int, String) {
        var l = try await line(); let code = String(l.prefix(3))
        if l.dropFirst(3).first == "-" { repeat { l = try await line() } while !l.hasPrefix(code + " ") }
        guard let n = Int(code) else { throw FileFailure.server(500, L("Este endereço não é um servidor FTP.")) }
        guard ok.contains(n) else { if n == 530 { throw LoginFailure(L("Usuário ou senha incorretos.")) }; throw FileFailure.server(n, String(l.dropFirst(4))) }
        return (n, l)
    }
    func ask(_ s: String, _ ok: Range<Int>) async throws -> (Int, String) { try await Self.write(c, Data((s + "\r\n").utf8)); return try await reply(ok) }
    private func channel() async throws -> NWConnection {
        if let r = try? await ask("EPSV", 229..<230), let m = r.1.range(of: "\\|(\\d+)\\|\\)", options: .regularExpression), let p = UInt16(r.1[m].filter(\.isNumber)) { return try await Self.connect(host, p) }
        let r = try await ask("PASV", 227..<228), n = r.1.dropFirst(4).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.suffix(2)
        guard n.count == 2, let a = n.first, let b = n.last, a < 256, b < 256 else { throw FileFailure.server(227, r.1) }
        // O endereço informado pelo servidor é ignorado: atrás de roteador ele costuma vir errado.
        return try await Self.connect(host, UInt16(a * 256 + b))
    }
    func pull(_ s: String) async throws -> Data { var o = Data(); try await pull(s) { o.append($0); if o.count > 64 << 20 { throw FileFailure.tooLarge } }; return o }
    func pull(_ s: String, _ f: (Data) throws -> Void) async throws {
        let d = try await channel(); defer { d.cancel() }
        _ = try await ask(s, 100..<200); while let b = try await Self.read(d) { try Task.checkCancellation(); try f(b) }
        _ = try await reply(200..<300)
    }
    func push(_ s: String, _ file: URL, _ progress: ProgressReport) async throws {
        let d = try await channel(); defer { d.cancel() }
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        let all = Double(max(1, (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1)); var n = 0
        _ = try await ask(s, 100..<200)
        while let b = try h.read(upToCount: 1 << 17), !b.isEmpty { try Task.checkCancellation(); try await Self.write(d, b); n += b.count; progress(min(1, Double(n) / all)) }
        try await Self.write(d, nil, end: true); _ = try await reply(200..<300)
    }
}
