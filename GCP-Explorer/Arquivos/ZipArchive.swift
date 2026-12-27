import Compression
import Foundation
import zlib

/// ZIP em fluxo, sem carregar arquivos inteiros na memória. Lê Stored e Deflate, inclusive ZIP64; grava Deflate.
enum ZipArchive {
    struct Item { var name: String; var isFolder: Bool; var method: Int; var packed: UInt64; var size: UInt64; var offset: UInt64; var crc: UInt32; var encrypted: Bool }

    // MARK: Leitura

    static func items(_ file: URL) throws -> [Item] {
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        return try items(h)
    }
    private static func items(_ h: FileHandle) throws -> [Item] {
        let end = try h.seekToEnd()
        let tail = min(end, 65_557 + 20)
        try h.seek(toOffset: end - tail)
        let d = Bytes(try h.readToEnd() ?? Data())
        guard d.count >= 22 else { throw FileFailure.badZip }
        var at = d.count - 22
        while at >= 0, d.u32(at) != 0x06054b50 { at -= 1 }
        guard at >= 0 else { throw FileFailure.badZip }
        var count = UInt64(d.u16(at + 10)), size = UInt64(d.u32(at + 12)), start = UInt64(d.u32(at + 16))
        if count == 0xffff || size == 0xffffffff || start == 0xffffffff, at >= 20, d.u32(at - 20) == 0x07064b50 {
            try h.seek(toOffset: d.u64(at - 12))
            let z = Bytes(try h.read(upToCount: 56) ?? Data())
            guard z.count == 56, z.u32(0) == 0x06064b50 else { throw FileFailure.badZip }
            count = z.u64(32); size = z.u64(40); start = z.u64(48)
        }
        guard start <= end, size <= end - start, size < 512 << 20 else { throw FileFailure.badZip }
        try h.seek(toOffset: start)
        let c = Bytes(try h.read(upToCount: Int(size)) ?? Data())
        var out: [Item] = [], p = 0
        while UInt64(out.count) < count {
            guard p + 46 <= c.count, c.u32(p) == 0x02014b50 else { throw FileFailure.badZip }
            let flags = c.u16(p + 8), nameLen = c.u16(p + 28), extraLen = c.u16(p + 30), comment = c.u16(p + 32)
            guard p + 46 + nameLen + extraLen + comment <= c.count else { throw FileFailure.badZip }
            var i = Item(name: "", isFolder: false, method: c.u16(p + 10), packed: UInt64(c.u32(p + 20)), size: UInt64(c.u32(p + 24)), offset: UInt64(c.u32(p + 42)), crc: UInt32(c.u32(p + 16)), encrypted: flags & 1 == 1)
            let raw = c.slice(p + 46, nameLen)
            // ZIPs antigos do Windows usam CP437/850 sem avisar.
            i.name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatin1.rawValue)))) ?? String(decoding: raw, as: UTF8.self)
            i.name = i.name.replacingOccurrences(of: "\\", with: "/")
            i.isFolder = i.name.hasSuffix("/")
            var e = p + 46 + nameLen; let stop = e + extraLen
            while e + 4 <= stop {
                let id = c.u16(e), n = c.u16(e + 2); e += 4
                guard e + n <= stop else { break }
                if id == 1 {
                    var q = e
                    if i.size == 0xffffffff, q + 8 <= e + n { i.size = c.u64(q); q += 8 }
                    if i.packed == 0xffffffff, q + 8 <= e + n { i.packed = c.u64(q); q += 8 }
                    if i.offset == 0xffffffff, q + 8 <= e + n { i.offset = c.u64(q) }
                }
                e += n
            }
            out.append(i)
            p += 46 + nameLen + extraLen + comment
        }
        return out
    }

    /// Caminho seguro dentro do destino: nada de "..", caminhos absolutos ou lixo do macOS.
    static func cleanPath(_ name: String) -> [String]? {
        let parts = name.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains(".."), parts[0] != "__MACOSX", parts.last != ".DS_Store" else { return nil }
        return parts.map { $0.replacingOccurrences(of: "\0", with: "") }
    }

    static func extract(_ file: URL, to dir: URL, progress: ProgressReport = { _ in }) throws {
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        let all = try items(h)
        guard !all.contains(where: { $0.encrypted || ![0, 8].contains($0.method) }) else { throw FileFailure.encryptedZip }
        let total = max(1, all.reduce(0.0) { $0 + Double($1.size) })
        let free = (try? dir.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? nil
        if let free, free > 0, Double(free) < total { throw CocoaError(.fileWriteOutOfSpace) }
        var done = 0.0
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in all {
            try Task.checkCancellation()
            guard let parts = cleanPath(i.name) else { continue }
            let to = parts.reduce(dir) { $0.appendingPathComponent($1) }
            if i.isFolder { try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true); continue }
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try h.seek(toOffset: i.offset)
            let head = Bytes(try h.read(upToCount: 30) ?? Data())
            guard head.count == 30, head.u32(0) == 0x04034b50 else { throw FileFailure.badZip }
            try h.seek(toOffset: i.offset + 30 + UInt64(head.u16(26) + head.u16(28)))
            guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let out = try FileHandle(forWritingTo: to)
            defer { try? out.close() }
            var crc: uLong = crc32(0, nil, 0), written: UInt64 = 0, left = i.packed
            func put(_ d: Data) throws {
                guard !d.isEmpty else { return }
                written += UInt64(d.count)
                // Um ZIP malicioso pode declarar pouco e expandir sem fim.
                guard written <= i.size else { throw FileFailure.badZip }
                crc = d.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt(d.count)) }
                try out.write(contentsOf: d)
                done += Double(d.count); progress(min(1, done / total))
            }
            func next() throws -> Data? {
                try Task.checkCancellation()
                guard left > 0 else { return nil }
                guard let d = try h.read(upToCount: Int(min(left, 1 << 18))), !d.isEmpty else { throw FileFailure.badZip }
                left -= UInt64(d.count); return d
            }
            if i.method == 0 { while let d = try next() { try put(d) } }
            else if i.size > 0 {
                let f = try InputFilter(.decompress, using: .zlib) { (_: Int) -> Data? in try next() }
                while let d = try f.readData(ofLength: 1 << 18), !d.isEmpty { try autoreleasepool { try put(d) } }
            }
            guard written == i.size, UInt32(truncatingIfNeeded: crc) == i.crc else { throw FileFailure.badZip }
        }
        progress(1)
    }

    // MARK: Gravação

    static func create(_ sources: [URL], to file: URL, progress: ProgressReport = { _ in }) throws {
        var list: [(url: URL, name: String, folder: Bool, size: UInt64, date: Date)] = []
        func add(_ u: URL, _ name: String) throws {
            let v = try u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let dir = v.isDirectory == true
            list.append((u, dir ? name + "/" : name, dir, UInt64(v.fileSize ?? 0), v.contentModificationDate ?? Date()))
            if dir {
                for c in try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where c.lastPathComponent != ".DS_Store" {
                    try add(c, name + "/" + c.lastPathComponent)
                }
            }
        }
        var used: Set<String> = []
        for u in sources { let n = FileNames.free(u.lastPathComponent, taken: used); used.insert(n); try add(u, n) }
        let total = max(1, list.reduce(0.0) { $0 + Double($1.size) })
        var done = 0.0
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: file)
        var ok = false
        defer { try? out.close(); if !ok { try? FileManager.default.removeItem(at: file) } }
        var dir = Data(), offset: UInt64 = 0
        for i in list {
            try Task.checkCancellation()
            let name = Data(i.name.precomposedStringWithCanonicalMapping.utf8), (t, d) = dos(i.date)
            let method = i.folder ? 0 : 8
            // Tamanhos sempre em ZIP64: não se sabe o total antes de comprimir.
            func head(_ crc: UInt32, _ packed: UInt64, _ size: UInt64) -> Data {
                var h = Data(); h.le(0x04034b50, 4); h.le(45, 2); h.le(0x0800, 2); h.le(UInt64(method), 2); h.le(UInt64(t), 2); h.le(UInt64(d), 2); h.le(UInt64(crc), 4)
                h.le(0xffffffff, 4); h.le(0xffffffff, 4); h.le(UInt64(name.count), 2); h.le(20, 2); h.append(name); h.le(1, 2); h.le(16, 2); h.le(size, 8); h.le(packed, 8)
                return h
            }
            let blank = head(0, 0, 0)
            try out.write(contentsOf: blank)
            var crc: uLong = crc32(0, nil, 0), size: UInt64 = 0, packed: UInt64 = 0
            if !i.folder {
                let input = try FileHandle(forReadingFrom: i.url); defer { try? input.close() }
                let f = try OutputFilter(.compress, using: .zlib) { (d: Data?) in if let d { packed += UInt64(d.count); try out.write(contentsOf: d) } }
                while let d = try input.read(upToCount: 1 << 18), !d.isEmpty {
                    try Task.checkCancellation()
                    crc = d.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt(d.count)) }
                    size += UInt64(d.count)
                    try autoreleasepool { try f.write(d) }
                    done += Double(d.count); progress(min(1, done / total))
                }
                try f.finalize()
            }
            let c32 = UInt32(truncatingIfNeeded: crc)
            try out.seek(toOffset: offset); try out.write(contentsOf: head(c32, packed, size)); try out.seekToEnd()
            dir.le(0x02014b50, 4); dir.le(0x031e, 2); dir.le(45, 2); dir.le(0x0800, 2); dir.le(UInt64(method), 2); dir.le(UInt64(t), 2); dir.le(UInt64(d), 2); dir.le(UInt64(c32), 4)
            dir.le(0xffffffff, 4); dir.le(0xffffffff, 4); dir.le(UInt64(name.count), 2); dir.le(28, 2); dir.le(0, 2); dir.le(0, 2); dir.le(0, 2)
            dir.le(i.folder ? 0x41ed0010 : 0x81a40000, 4); dir.le(0xffffffff, 4); dir.append(name)
            dir.le(1, 2); dir.le(24, 2); dir.le(size, 8); dir.le(packed, 8); dir.le(offset, 8)
            offset += UInt64(blank.count) + packed
        }
        try out.write(contentsOf: dir)
        var e = Data(); let n = UInt64(list.count), end = offset + UInt64(dir.count)
        e.le(0x06064b50, 4); e.le(44, 8); e.le(45, 2); e.le(45, 2); e.le(0, 4); e.le(0, 4); e.le(n, 8); e.le(n, 8); e.le(UInt64(dir.count), 8); e.le(offset, 8)
        e.le(0x07064b50, 4); e.le(0, 4); e.le(end, 8); e.le(1, 4)
        e.le(0x06054b50, 4); e.le(0, 4); e.le(min(n, 0xffff), 2); e.le(min(n, 0xffff), 2); e.le(min(UInt64(dir.count), 0xffffffff), 4); e.le(min(offset, 0xffffffff), 4); e.le(0, 2)
        try out.write(contentsOf: e)
        ok = true
        progress(1)
    }
    private static func dos(_ date: Date) -> (Int, Int) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let y = min(127, max(0, (c.year ?? 1980) - 1980))
        return ((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2, y << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
    }

    private struct Bytes {
        let b: [UInt8]; init(_ d: Data) { b = [UInt8](d) }
        var count: Int { b.count }
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
        func slice(_ i: Int, _ n: Int) -> Data { Data(b[i..<i + n]) }
    }
}
private extension Data {
    mutating func le(_ v: UInt64, _ n: Int) { for k in 0..<n { append(UInt8(truncatingIfNeeded: v >> (8 * UInt64(k)))) } }
}
