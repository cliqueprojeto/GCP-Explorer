import Darwin
import Foundation

/// RAR, RAR5, 7z, TAR, GZ, BZ2, XZ, ISO, CAB e outros, pela libarchive que já vem no iPadOS.
/// As funções são buscadas em tempo de execução: se o sistema mudar, só este recurso deixa de funcionar.
enum Archive {
    struct Item: Identifiable, Hashable, Sendable { var id: String { name }; let name: String, isFolder: Bool, size: Int64 }
    static let ext: Set<String> = ["zip", "cbz", "rar", "cbr", "7z", "cb7", "tar", "tgz", "tbz", "tbz2", "txz", "gz", "bz2", "xz", "lzma", "z", "iso", "cab", "lha", "lzh", "cpio", "ar", "deb", "jar", "xar", "pkg"]
    enum Failure: LocalizedError {
        case missing, password, encryptedKind, damaged(String), empty
        var errorDescription: String? {
            switch self {
            case .missing: L("Este iPadOS não oferece o leitor de arquivos compactados.")
            case .password: L("Informe a senha correta deste arquivo.")
            case .encryptedKind: L("RAR e 7z com senha não são abertos por aqui. ZIP com senha funciona.")
            case .damaged(let m): L("O arquivo está incompleto, danificado ou dividido em partes. {0}", m)
            case .empty: L("Não há nada para extrair.")
            }
        }
    }
    private typealias P = OpaquePointer
    private struct Lib: @unchecked Sendable {
        let h: UnsafeMutableRawPointer
        func f<T>(_ n: String, _: T.Type) throws -> T { guard let s = dlsym(h, n) else { throw Failure.missing }; return unsafeBitCast(s, to: T.self) }
        func new(_ n: String) throws -> P { guard let p = try f(n, (@convention(c) () -> P?).self)() else { throw Failure.missing }; return p }
        @discardableResult func one(_ n: String, _ a: P) throws -> Int32 { try f(n, (@convention(c) (P) -> Int32).self)(a) }
        @discardableResult func text(_ n: String, _ a: P, _ s: String) throws -> Int32 { try f(n, (@convention(c) (P, UnsafePointer<CChar>) -> Int32).self)(a, s) }
        func error(_ a: P) -> String { ((try? f("archive_error_string", (@convention(c) (P) -> UnsafePointer<CChar>?).self)(a)) ?? nil).map { String(cString: $0) } ?? "" }
    }
    private static let lib: Lib? = (dlopen("/usr/lib/libarchive.2.dylib", RTLD_NOW) ?? dlopen("/usr/lib/libarchive.dylib", RTLD_NOW)).map { Lib(h: $0) }
    static var available: Bool { lib != nil }

    /// A libarchive converte nomes pela localidade da linha de execução: sem UTF‑8, acentos se perdem.
    private static func utf8<T>(_ f: () throws -> T) rethrows -> T {
        let l = newlocale(LC_CTYPE_MASK, "UTF-8", nil) ?? newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil), old = l.map { uselocale($0) }
        defer { if let l { _ = uselocale(old ?? nil); freelocale(l) } }
        return try f()
    }
    /// Percorre as entradas; `body` devolve o destino de cada arquivo ou `nil` para pular.
    private static func walk(_ file: URL, password: String?, progress: ProgressReport, _ body: (Item) throws -> URL?) throws {
        guard let l = lib else { throw Failure.missing }
        try utf8 {
            let a = try l.new("archive_read_new"); defer { _ = try? l.one("archive_read_free", a) }
            try l.one("archive_read_support_filter_all", a); try l.one("archive_read_support_format_all", a)
            let single = ["gz", "bz2", "xz", "lzma", "z"].contains(file.pathExtension.lowercased())
            if single { try l.one("archive_read_support_format_raw", a) }
            if let password, !password.isEmpty { try l.text("archive_read_add_passphrase", a, password) }
            let open = try l.f("archive_read_open_filename", (@convention(c) (P, UnsafePointer<CChar>, Int) -> Int32).self)
            guard open(a, file.path, 1 << 17) == 0 else { throw Failure.damaged(l.error(a)) }
            let next = try l.f("archive_read_next_header", (@convention(c) (P, UnsafeMutablePointer<P?>) -> Int32).self), name8 = try l.f("archive_entry_pathname_utf8", (@convention(c) (P) -> UnsafePointer<CChar>?).self), name = try l.f("archive_entry_pathname", (@convention(c) (P) -> UnsafePointer<CChar>?).self)
            let kind = try l.f("archive_entry_filetype", (@convention(c) (P) -> mode_t).self), size = try l.f("archive_entry_size", (@convention(c) (P) -> Int64).self), secret = try l.f("archive_entry_is_encrypted", (@convention(c) (P) -> Int32).self)
            let read = try l.f("archive_read_data", (@convention(c) (P, UnsafeMutableRawPointer, Int) -> Int).self), at = try l.f("archive_filter_bytes", (@convention(c) (P, Int32) -> Int64).self)
            let whole = Double(max(1, (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1)); var buf = [UInt8](repeating: 0, count: 1 << 18)
            while true {
                try Task.checkCancellation()
                var e: P?; let r = next(a, &e)
                if r == 1 { break }
                guard r == 0 || r == -20, let e else { let m = l.error(a); throw m.localizedCaseInsensitiveContains("encrypt") || m.localizedCaseInsensitiveContains("passphrase") ? (["zip", "cbz", "jar"].contains(file.pathExtension.lowercased()) ? Failure.password : Failure.encryptedKind) : Failure.damaged(m) }
                var n = (name8(e) ?? name(e)).map { String(cString: $0) } ?? ""
                if single, n == "data" || n.isEmpty { n = file.deletingPathExtension().lastPathComponent }
                let k = kind(e) & S_IFMT, folder = k == S_IFDIR || n.hasSuffix("/")
                // Atalhos e dispositivos não são recriados: poderiam apontar para fora da pasta.
                guard folder || k == S_IFREG || k == 0 else { continue }
                n = n.replacingOccurrences(of: "\\", with: "/"); while n.hasSuffix("/") { n.removeLast() }
                guard let to = try body(Item(name: n, isFolder: folder, size: size(e))), !folder else { continue }
                if secret(e) != 0, password?.isEmpty != false { throw Failure.password }
                guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                let out = try FileHandle(forWritingTo: to); defer { try? out.close() }
                while true {
                    try Task.checkCancellation()
                    let c = buf.withUnsafeMutableBytes { read(a, $0.baseAddress!, $0.count) }
                    if c == 0 { break }
                    guard c > 0 else { let m = l.error(a); throw m.localizedCaseInsensitiveContains("passphrase") || secret(e) != 0 ? Failure.password : Failure.damaged(m) }
                    try autoreleasepool { try out.write(contentsOf: Data(buf[0..<c])) }
                    progress(min(1, Double(at(a, -1)) / whole))
                }
            }
        }
    }
    static func items(_ file: URL, password: String? = nil) throws -> [Item] {
        var out: [Item] = []; try walk(file, password: password, progress: { _ in }) { if ZipArchive.cleanPath($0.name) != nil { out.append($0) }; return nil }; return out
    }
    /// `only`: nomes escolhidos; pastas incluem o conteúdo.
    static func extract(_ file: URL, to dir: URL, password: String? = nil, only: Set<String>? = nil, progress: ProgressReport = { _ in }) throws {
        let fm = FileManager.default; try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let free = (try? dir.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? nil
        var total: Int64 = 0, n = 0
        try walk(file, password: password, progress: progress) { i in
            if let only, !only.contains(where: { i.name == $0 || i.name.hasPrefix($0 + "/") }) { return nil }
            guard let parts = ZipArchive.cleanPath(i.name) else { return nil }
            total += max(0, i.size); if let free, free > 0, total > free { throw CocoaError(.fileWriteOutOfSpace) }
            let to = parts.reduce(dir) { $0.appendingPathComponent($1) }; n += 1
            try fm.createDirectory(at: i.isFolder ? to : to.deletingLastPathComponent(), withIntermediateDirectories: true); return to
        }
        if n == 0 { throw Failure.empty }
        progress(1)
    }

    enum Format: String, CaseIterable, Identifiable { case zip, zipSecret, sevenZip; var id: Self { self }; var name: String { switch self { case .zip: "ZIP"; case .zipSecret: "ZIP com senha (AES‑256)"; case .sevenZip: "7z" } }; var ext: String { self == .sevenZip ? "7z" : "zip" } }
    static func create(_ sources: [URL], to file: URL, format: Format, password: String = "", progress: ProgressReport = { _ in }) throws {
        if format == .zip { try ZipArchive.create(sources, to: file, progress: progress); return }
        guard let l = lib else { throw Failure.missing }
        var list: [(URL, String, Bool, Int64)] = [], used: Set<String> = []
        func add(_ u: URL, _ n: String) throws {
            let v = try u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]), d = v.isDirectory == true; list.append((u, n, d, Int64(v.fileSize ?? 0)))
            if d { for c in try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where c.lastPathComponent != ".DS_Store" { try add(c, n + "/" + c.lastPathComponent) } }
        }
        for u in sources { let n = FileNames.free(u.lastPathComponent, taken: used); used.insert(n); try add(u, n) }
        let total = Double(max(1, list.reduce(0) { $0 + $1.3 })); var done = 0.0, ok = false
        defer { if !ok { try? FileManager.default.removeItem(at: file) } }
        try utf8 {
            let a = try l.new("archive_write_new"); defer { _ = try? l.one("archive_write_free", a) }
            func check(_ r: Int32) throws { if r < -20 { throw Failure.damaged(l.error(a)) } }
            try check(l.one(format == .sevenZip ? "archive_write_set_format_7zip" : "archive_write_set_format_zip", a))
            if format == .zipSecret { guard !password.isEmpty else { throw Failure.password }; guard try l.text("archive_write_set_options", a, "zip:encryption=aes256") == 0, try l.text("archive_write_set_passphrase", a, password) == 0 else { throw Failure.damaged(l.error(a)) } }
            try check(l.text("archive_write_open_filename", a, file.path))
            let setSize = try l.f("archive_entry_set_size", (@convention(c) (P, Int64) -> Void).self), setKind = try l.f("archive_entry_set_filetype", (@convention(c) (P, UInt32) -> Void).self), setPerm = try l.f("archive_entry_set_perm", (@convention(c) (P, mode_t) -> Void).self), setName = try l.f("archive_entry_set_pathname_utf8", (@convention(c) (P, UnsafePointer<CChar>) -> Void).self), setDate = try l.f("archive_entry_set_mtime", (@convention(c) (P, time_t, Int) -> Void).self)
            let head = try l.f("archive_write_header", (@convention(c) (P, P) -> Int32).self), write = try l.f("archive_write_data", (@convention(c) (P, UnsafeRawPointer, Int) -> Int).self), drop = try l.f("archive_entry_free", (@convention(c) (P) -> Void).self)
            for (u, n, d, s) in list {
                try Task.checkCancellation()
                let e = try l.new("archive_entry_new"); defer { drop(e) }
                setName(e, n.precomposedStringWithCanonicalMapping); setKind(e, UInt32(d ? S_IFDIR : S_IFREG)); setPerm(e, d ? 0o755 : 0o644); setSize(e, d ? 0 : s)
                setDate(e, time_t(((try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()).timeIntervalSince1970), 0)
                try check(head(a, e)); if d { continue }
                let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }
                while let b = try h.read(upToCount: 1 << 18), !b.isEmpty { try Task.checkCancellation(); guard b.withUnsafeBytes({ write(a, $0.baseAddress!, $0.count) }) >= 0 else { throw Failure.damaged(l.error(a)) }; done += Double(b.count); progress(min(1, done / total)) }
            }
            try check(l.one("archive_write_close", a))
        }
        ok = true; progress(1)
    }
}
