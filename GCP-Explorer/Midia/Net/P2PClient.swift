import Compression
import CryptoKit
import Foundation
import Network

// Protocolo aberto de compartilhamento entre usuários (port de p2p.js): servidor central,
// conexões diretas e indiretas, busca, pastas e transferências com retomada.

struct P2PFile: Codable, Hashable {
    var file: String
    var size: Int64
    var bitrate = 0
    var duration = 0
    var vbr = false
    var sampleRate = 0
    var bitDepth = 0

    var name: String { P2PNames.base(file) }
    var folder: String { P2PNames.dir(file) }
    var ext: String { (name as NSString).pathExtension.lowercased() }
}
struct P2PHit: Hashable, Identifiable {
    var item: P2PFile
    var user: String
    var free = false
    var speed = 0
    var queue = 0
    var id: String { user + "\u{0}" + item.file }
}
struct P2PFolder: Hashable { var dir: String; var files: [P2PFile] }

struct P2PTransfer: Codable, Identifiable, Hashable {
    enum State: String, Codable { case connecting, queued, starting, downloading, done, error, cancelled }
    var id = UUID()
    var user: String
    var file: String
    var size: Int64
    var done: Int64 = 0
    var state = State.connecting
    var speed = 0.0
    var place: Int?
    var error = ""
    /// Arquivos pedidos juntos (vídeo e suas legendas).
    var group = UUID()
    var itemID: UUID?
    var name: String { P2PNames.base(file) }
    var finished: Bool { [.done, .error, .cancelled].contains(state) }
}

enum P2PNames {
    static func parts(_ p: String) -> [String] { p.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init) }
    static func base(_ p: String) -> String { parts(p).last ?? p }
    static func dir(_ p: String) -> String { p.lastIndex { $0 == "\\" || $0 == "/" }.map { String(p[..<$0]) } ?? "" }
    static let subtitles: Set<String> = ["srt", "ass", "ssa", "vtt"]
    static func wanted(_ ext: String) -> Bool { NetMedia.isMedia(ext) || subtitles.contains(ext) }
}

struct P2PWriter {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u32(_ v: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ v: Int64) { withUnsafeBytes(of: UInt64(max(0, v)).littleEndian) { data.append(contentsOf: $0) } }
    mutating func str(_ s: String) { let b = Data(s.utf8); u32(b.count); data.append(b) }
    static func make(_ f: (inout P2PWriter) -> Void) -> Data { var w = P2PWriter(); f(&w); return w.data }
    /// Servidor e usuários: tamanho (4) + código (4) + dados.
    static func frame32(_ code: Int, _ payload: Data = Data()) -> Data { make { $0.u32(payload.count + 4); $0.u32(code); $0.data.append(payload) } }
    /// Abertura de conexão: tamanho (4) + código (1) + dados.
    static func frame8(_ code: UInt8, _ payload: Data = Data()) -> Data { make { $0.u32(payload.count + 1); $0.u8(code); $0.data.append(payload) } }
}
struct P2PReader {
    struct Short: Error {}
    private let d: Data
    private var o: Int
    init(_ data: Data) { d = data; o = data.startIndex }
    var left: Int { d.endIndex - o }
    private mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, n <= left else { throw Short() }
        defer { o += n }
        return d[o..<o + n]
    }
    mutating func u8() throws -> UInt8 { try take(1).first ?? 0 }
    mutating func u32() throws -> Int { try take(4).reversed().reduce(0) { $0 << 8 | Int($1) } }
    mutating func u64() throws -> Int64 { Int64(clamping: try take(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) }
    mutating func str() throws -> String {
        let raw = try take(try u32())
        return String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
    }
    mutating func ip() throws -> String { try take(4).reversed().map(String.init).joined(separator: ".") }
    mutating func file() throws -> P2PFile {
        _ = try u8()
        var f = P2PFile(file: try str(), size: try u64())
        _ = try str()
        for _ in 0..<(try u32()) {
            let type = try u32(), v = try u32()
            switch type { case 0: f.bitrate = v; case 1: f.duration = v; case 2: f.vbr = v != 0; case 4: f.sampleRate = v; case 5: f.bitDepth = v; default: break }
        }
        return f
    }
}

enum P2PZlib {
    static func inflate(_ d: Data, limit: Int = 200 << 20) throws -> Data {
        guard d.count > 6 else { throw P2PReader.Short() }
        let body = d.subdata(in: (d.startIndex + 2)..<(d.endIndex - 4))
        var at = 0, out = Data()
        let filter = try InputFilter(.decompress, using: .zlib) { (n: Int) -> Data? in
            guard at < body.count else { return nil }
            defer { at += n }
            return body.subdata(in: at..<min(body.count, at + n))
        }
        while let page = try filter.readData(ofLength: 1 << 16), !page.isEmpty {
            out.append(page)
            guard out.count <= limit else { throw P2PReader.Short() }
        }
        return out
    }
    static func deflate(_ d: Data) throws -> Data {
        var a: UInt32 = 1, b: UInt32 = 0
        for x in d { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        var out = Data([0x78, 0x9C])
        out.append(try (d as NSData).compressed(using: .zlib) as Data)
        withUnsafeBytes(of: (b << 16 | a).bigEndian) { out.append(contentsOf: $0) }
        return out
    }
}

/// Conexão TCP com divisão em mensagens. Tudo acontece na fila do cliente.
private final class P2PConn {
    enum Mode { case opening, messages, raw }
    let net: NWConnection
    var user = ""
    var mode: Mode
    var onMessage: (Int, Data) -> Void = { _, _ in }
    var onRaw: (Data) -> Void = { _ in }
    var onReady: () -> Void = {}
    var onClose: () -> Void = {}
    private(set) var open = true
    private(set) var ready = false
    private var buffer = Data()
    private let queue: DispatchQueue
    private var idle: DispatchWorkItem?
    /// Fecha sozinha se ficar parada (0 = nunca).
    var idleLimit = 120.0

    init(_ net: NWConnection, mode: Mode, queue: DispatchQueue) { self.net = net; self.mode = mode; self.queue = queue }

    func start(timeout: Double = 12) {
        net.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready: if !self.ready { self.ready = true; self.touch(); self.onReady(); self.read() }
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        net.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in if let self, !self.ready { self.close() } }
    }
    private func touch() {
        idle?.cancel()
        guard idleLimit > 0 else { return }
        let w = DispatchWorkItem { [weak self] in self?.close() }
        idle = w
        queue.asyncAfter(deadline: .now() + idleLimit, execute: w)
    }
    private func read() {
        net.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self] data, _, complete, error in
            guard let self, self.open else { return }
            self.touch()
            if let data, !data.isEmpty { self.buffer.append(data); self.drain() }
            if complete || error != nil { self.close() } else if self.open { self.read() }
        }
    }
    func drain() {
        while open {
            if mode == .raw {
                guard !buffer.isEmpty else { return }
                let d = buffer; buffer = Data()
                onRaw(d); return
            }
            let head = mode == .messages ? 8 : 5
            guard buffer.count >= head else { return }
            var r = P2PReader(buffer)
            guard let length = try? r.u32(), length <= 64 << 20, length >= head - 4 else { close(); return }
            guard buffer.count >= 4 + length else { return }
            let code = mode == .messages ? (try? r.u32()) ?? 0 : Int((try? r.u8()) ?? 0)
            let start = buffer.startIndex
            let body = buffer.subdata(in: (start + head)..<(start + 4 + length))
            buffer = buffer.subdata(in: (start + 4 + length)..<buffer.endIndex)
            onMessage(code, body)
        }
    }
    func send(_ d: Data) { guard open else { return }; touch(); net.send(content: d, completion: .contentProcessed { _ in }) }
    func close() {
        guard open else { return }
        open = false; idle?.cancel()
        net.cancel()
        let end = onClose
        onClose = {}; onMessage = { _, _ in }; onReady = {}
        end()
    }
}

final class P2PClient: @unchecked Sendable {
    enum State: String { case offline, connecting, online }
    enum Event { case state(State), hits(Int, [P2PHit]), transfer(P2PTransfer), relogged }
    /// Resultado do login: nil = entrou.
    typealias LoginDone = (String?) -> Void

    private let host: NWEndpoint.Host, port: NWEndpoint.Port, folder: URL, ports: ClosedRange<UInt16>
    private let queue = DispatchQueue(label: "gcp.p2p")
    var onEvent: (Event) -> Void = { _ in }

    private var server: P2PConn?, listener: NWListener?, listenPort = 0, user = "", ping: DispatchSourceTimer?
    private var state = State.offline { didSet { if state != oldValue { onEvent(.state(state)) } } }
    private var token = Int.random(in: 1..<(1 << 30))
    private var searches: [Int: (video: Bool, count: Int)] = [:]
    private var peers: [String: P2PConn] = [:]
    private var loose: [ObjectIdentifier: P2PConn] = [:]        // conexões ainda sem dono
    private var waiting: [String: [(P2PConn?) -> Void]] = [:]
    private var indirect: [Int: String] = [:]
    private var transfers: [UUID: P2PTransfer] = [:]
    private var tokens: [UUID: Int] = [:]
    private var links: [UUID: P2PConn] = [:]
    private var browsing: [String: [([P2PFolder]?) -> Void]] = [:]

    init(folder: URL, host: String = "server.slsknet.org", port: UInt16 = 2242, ports: ClosedRange<UInt16> = 2234...2260) {
        self.folder = folder; self.host = .init(host); self.port = .init(rawValue: port) ?? 2242; self.ports = ports
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func partial(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".part") }

    private func nextToken() -> Int { token = (token + 1) % (1 << 31); return token }
    private static var parameters: NWParameters {
        let t = NWProtocolTCP.Options()
        t.enableKeepalive = true; t.keepaliveIdle = 30; t.noDelay = true
        return NWParameters(tls: nil, tcp: t)
    }

    // MARK: Servidor

    func login(_ user: String, _ password: String, done: @escaping LoginDone) {
        queue.async { [self] in
            drop()
            self.user = user
            state = .connecting
            listen { [self] in
                let c = P2PConn(NWConnection(host: host, port: port, using: Self.parameters), mode: .messages, queue: queue)
                c.idleLimit = 0
                server = c
                var answer: LoginDone? = done
                func finish(_ e: String?) { let a = answer; answer = nil; a?(e) }
                c.onReady = { [weak c] in
                    let hash = Insecure.MD5.hash(data: Data((user + password).utf8)).map { String(format: "%02x", $0) }.joined()
                    c?.send(P2PWriter.frame32(1, P2PWriter.make { $0.str(user); $0.str(password); $0.u32(160); $0.str(hash); $0.u32(1) }))
                }
                c.onClose = { [weak self, weak c] in
                    finish("connection")
                    guard let self, self.server === c else { return }
                    self.server = nil; self.ping?.cancel(); self.ping = nil
                    self.state = .offline
                }
                c.onMessage = { [weak self, weak c] code, body in
                    guard let self, let c else { return }
                    var r = P2PReader(body)
                    guard code == 1 else { try? self.fromServer(code, &r); return }
                    guard (try? r.u8()) == 1 else {
                        finish((try? r.str()) ?? "login")
                        c.close(); return
                    }
                    c.send(P2PWriter.frame32(2, P2PWriter.make { $0.u32(self.listenPort) }))
                    c.send(P2PWriter.frame32(28, P2PWriter.make { $0.u32(2) }))
                    c.send(P2PWriter.frame32(35, P2PWriter.make { $0.u32(0); $0.u32(0) }))   // nada compartilhado
                    c.send(P2PWriter.frame32(71, P2PWriter.make { $0.u8(1) }))               // fora da rede distribuída
                    let t = DispatchSource.makeTimerSource(queue: self.queue)
                    t.schedule(deadline: .now() + 300, repeating: 300)
                    t.setEventHandler { [weak c] in c?.send(P2PWriter.frame32(32)) }
                    t.resume(); self.ping = t
                    self.state = .online
                    finish(nil)
                }
                c.start(timeout: 20)
                queue.asyncAfter(deadline: .now() + 20) { [weak c] in if answer != nil { finish("timeout"); c?.close() } }
            }
        }
    }
    func logout() { queue.async { self.drop() } }
    private func drop() {
        ping?.cancel(); ping = nil
        let s = server
        server = nil; s?.close()
        Array(peers.values).forEach { $0.close() }; Array(loose.values).forEach { $0.close() }; Array(links.values).forEach { $0.close() }
        peers = [:]; loose = [:]; indirect = [:]
        listener?.cancel(); listener = nil
        state = .offline
    }

    private func fromServer(_ code: Int, _ r: inout P2PReader) throws {
        switch code {
        case 3:   // endereço de um usuário
            let name = try r.str(), ip = try r.ip(), port = try r.u32()
            guard waiting[name] != nil, port > 0, port < 65536, ip != "0.0.0.0" else { return }
            dial(ip, port) { [self] c in
                if peers[name] != nil { c.close(); return }
                c.send(P2PWriter.frame8(1, P2PWriter.make { $0.str(user); $0.str("P"); $0.u32(0) }))
                adopt(c, name, "P")
            } fail: {}
        case 18:  // outro usuário pede que a conexão parta daqui
            let name = try r.str(), type = try r.str(), ip = try r.ip(), port = try r.u32(), token = try r.u32()
            guard port > 0, port < 65536 else { return }
            dial(ip, port) { [self] c in
                c.send(P2PWriter.frame8(0, P2PWriter.make { $0.u32(token) }))
                adopt(c, name, type)
            } fail: { [self] in server?.send(P2PWriter.frame32(1001, P2PWriter.make { $0.u32(token); $0.str(name) })) }
        case 41: drop(); onEvent(.relogged)
        default: break
        }
    }

    // MARK: Conexões entre usuários

    private func listen(_ done: @escaping () -> Void) {
        listenPort = 0
        func attempt(_ p: UInt16) {
            guard p <= ports.upperBound, let port = NWEndpoint.Port(rawValue: p), let l = try? NWListener(using: Self.parameters, on: port) else { done(); return }
            var settled = false
            l.newConnectionHandler = { [weak self] in self?.incoming($0) }
            l.stateUpdateHandler = { [weak self] s in
                switch s {
                case .ready: if !settled { settled = true; self?.listener = l; self?.listenPort = Int(p); done() }
                case .failed, .waiting: if !settled { settled = true; l.cancel(); attempt(p + 1) }
                default: break
                }
            }
            l.start(queue: queue)
        }
        attempt(ports.lowerBound)
    }
    private func incoming(_ n: NWConnection) {
        let c = P2PConn(n, mode: .opening, queue: queue), id = ObjectIdentifier(c)
        loose[id] = c
        c.onClose = { [weak self] in self?.loose[id] = nil }
        c.onMessage = { [weak self, weak c] code, body in
            guard let self, let c else { return }
            var r = P2PReader(body)
            if code == 1, let name = try? r.str(), let type = try? r.str() { self.adopt(c, name, type) }
            else if code == 0, let t = try? r.u32(), let name = self.indirect.removeValue(forKey: t) { self.adopt(c, name, "P") }
            else { c.close() }
        }
        c.start()
    }
    private func dial(_ ip: String, _ port: Int, ok: @escaping (P2PConn) -> Void, fail: @escaping () -> Void) {
        guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else { return }
        let c = P2PConn(NWConnection(host: .init(ip), port: p, using: Self.parameters), mode: .messages, queue: queue), id = ObjectIdentifier(c)
        loose[id] = c
        c.onClose = { [weak self] in self?.loose[id] = nil; fail() }
        c.onReady = { [weak c] in if let c { ok(c) } }
        c.start()
    }
    /// P = mensagens; F = arquivo.
    private func adopt(_ c: P2PConn, _ name: String, _ type: String) {
        loose[ObjectIdentifier(c)] = nil
        c.user = name
        c.onClose = {}
        if type == "F" { fileConnection(c); return }
        guard type == "P" else { c.close(); return }
        c.mode = .messages
        peers[name] = c
        c.onClose = { [weak self, weak c] in
            guard let self, self.peers[name] === c else { return }
            self.peers[name] = nil
            self.browsing.removeValue(forKey: name)?.forEach { $0(nil) }
        }
        c.onMessage = { [weak self, weak c] code, body in if let self, let c { try? self.fromPeer(c, code, body) } }
        waiting.removeValue(forKey: name)?.forEach { $0(c) }
    }
    /// Conexão com um usuário: direta e indireta ao mesmo tempo, a primeira que abrir vale.
    private func peer(_ name: String, _ then: @escaping (P2PConn?) -> Void) {
        if let c = peers[name], c.open { then(c); return }
        guard state == .online, let server else { then(nil); return }
        if waiting[name] != nil { waiting[name]?.append(then); return }
        waiting[name] = [then]
        let t = nextToken()
        indirect[t] = name
        server.send(P2PWriter.frame32(18, P2PWriter.make { $0.u32(t); $0.str(name); $0.str("P") }))
        server.send(P2PWriter.frame32(3, P2PWriter.make { $0.str(name) }))
        queue.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self else { return }
            self.indirect[t] = nil
            if self.peers[name] == nil { self.waiting.removeValue(forKey: name)?.forEach { $0(nil) } }
        }
    }

    private func fromPeer(_ c: P2PConn, _ code: Int, _ body: Data) throws {
        var r = P2PReader(body)
        func find(_ file: String) -> P2PTransfer? { transfers.values.first { $0.user == c.user && $0.file == file && !$0.finished } }
        switch code {
        case 9:
            var z = P2PReader(try P2PZlib.inflate(body, limit: 32 << 20))
            let from = try z.str(), token = try z.u32(), count = try z.u32()
            guard let s = searches[token], s.count < 4000 else { return }
            var files: [P2PFile] = []
            for _ in 0..<count { guard z.left > 0 else { break }; files.append(try z.file()) }
            let free = (try? z.u8()) ?? 1, speed = (try? z.u32()) ?? 0, queue = (try? z.u32()) ?? 0
            let hits = files.filter { s.video ? NetMedia.isVideo($0.ext) || P2PNames.subtitles.contains($0.ext) : NetMedia.isAudio($0.ext) }
                .map { P2PHit(item: $0, user: from.isEmpty ? c.user : from, free: free != 0, speed: speed, queue: queue) }
            guard !hits.isEmpty else { return }
            searches[token]?.count += hits.count
            onEvent(.hits(token, hits))
        case 40:
            let direction = try r.u32(), t = try r.u32(), file = try r.str()
            func refuse(_ why: String) { c.send(P2PWriter.frame32(41, P2PWriter.make { $0.u32(t); $0.u8(0); $0.str(why) })) }
            guard direction == 1 else { refuse("Not shared."); return }   // o app não envia arquivos
            guard var x = find(file) else { refuse("Cancelled"); return }
            if let size = try? r.u64(), size > 0 { x.size = size }
            x.state = .starting
            tokens[x.id] = t
            put(x)
            c.send(P2PWriter.frame32(41, P2PWriter.make { $0.u32(t); $0.u8(1) }))
        case 44:
            let file = try r.str(), place = try r.u32()
            if var x = find(file), x.state != .downloading { x.place = place; x.state = .queued; put(x) }
        case 46, 50:
            let file = try r.str()
            if var x = find(file), x.state != .downloading { x.state = .error; x.error = code == 50 ? (try? r.str()) ?? "" : ""; put(x) }
        case 5:
            let raw = try? P2PZlib.inflate(body)
            let list = raw.map(Self.shares)
            browsing.removeValue(forKey: c.user)?.forEach { $0(list) }
        case 4: c.send(P2PWriter.frame32(5, try P2PZlib.deflate(P2PWriter.make { $0.u32(0); $0.u32(0); $0.u32(0) })))
        case 15: c.send(P2PWriter.frame32(16, P2PWriter.make { $0.str("GCP Explorer"); $0.u8(0); $0.u32(1); $0.u32(0); $0.u8(1) }))
        default: break
        }
    }
    /// Lista truncada: usa o que foi lido.
    static func shares(_ raw: Data) -> [P2PFolder] {
        var r = P2PReader(raw), out: [P2PFolder] = []
        guard let n = try? r.u32() else { return out }
        for _ in 0..<n {
            guard let dir = try? r.str(), let count = try? r.u32() else { break }
            var files: [P2PFile] = []
            for _ in 0..<count {
                guard var f = try? r.file() else { break }
                f.file = dir + (dir.contains("\\") || !dir.contains("/") ? "\\" : "/") + P2PNames.base(f.file)
                if P2PNames.wanted(f.ext) { files.append(f) }
            }
            if files.contains(where: { NetMedia.isMedia($0.ext) }) { out.append(P2PFolder(dir: dir, files: files)) }
        }
        return out
    }

    // MARK: Arquivos

    private func put(_ t: P2PTransfer) { transfers[t.id] = t; onEvent(.transfer(t)) }

    private func fileConnection(_ c: P2PConn) {
        var id: UUID?, head = Data(), out: FileHandle?, mark = Date(), markBytes: Int64 = 0
        func end() {
            try? out?.close()
            guard let id, links[id] === c || links[id] == nil, var t = transfers[id] else { return }
            links[id] = nil; tokens[id] = nil
            guard t.state == .downloading else { return }
            t.speed = 0
            if t.size > 0, t.done >= t.size { t.state = .done } else { t.state = .error; t.error = "interrupted" }
            put(t)
        }
        c.onClose = end
        c.onRaw = { [weak self, weak c] chunk in
            guard let self, let c else { return }
            var data = chunk
            if id == nil {
                head.append(data)
                guard head.count >= 4 else { return }
                var r = P2PReader(head)
                let token = (try? r.u32()) ?? 0
                // Dois usuários podem usar o mesmo número: o nome desempata.
                guard var t = self.transfers.values.first(where: { self.tokens[$0.id] == token && $0.user == c.user && !$0.finished }) else { c.close(); return }
                let file = self.partial(t.id)
                if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
                do {
                    let h = try FileHandle(forWritingTo: file)
                    t.done = Int64(try h.seekToEnd())
                    // Parcial maior que o arquivo: não é dele, recomeça.
                    if t.size > 0, t.done >= t.size { try h.truncate(atOffset: 0); t.done = 0 }
                    out = h
                } catch { t.state = .error; t.error = error.localizedDescription; self.put(t); c.close(); return }
                id = t.id; markBytes = t.done
                t.state = .downloading; t.place = nil
                self.links[t.id] = c
                self.put(t)
                c.send(P2PWriter.make { $0.u64(t.done) })
                data = head.count > 4 ? head.subdata(in: (head.startIndex + 4)..<head.endIndex) : Data()
                if data.isEmpty { return }
            }
            guard let key = id, var t = self.transfers[key], t.state == .downloading else { c.close(); return }
            if t.size > 0, Int64(data.count) > t.size - t.done { data = data.prefix(Int(t.size - t.done)) }
            do { try out?.write(contentsOf: data) }
            catch { t.state = .error; t.error = error.localizedDescription; self.put(t); c.close(); return }
            t.done += Int64(data.count)
            let dt = Date().timeIntervalSince(mark)
            if dt > 0.5 {
                t.speed = Double(t.done - markBytes) / dt; mark = Date(); markBytes = t.done
                self.put(t)
            } else { self.transfers[key] = t }
            if t.size > 0, t.done >= t.size { c.close() }
        }
        c.mode = .raw
    }

    // MARK: Ações

    func search(_ query: String, video: Bool, done: @escaping (Int?) -> Void) {
        queue.async { [self] in
            guard state == .online, let server else { done(nil); return }
            let t = nextToken()
            searches = [t: (video, 0)]
            done(t)
            server.send(P2PWriter.frame32(26, P2PWriter.make { $0.u32(t); $0.str(query) }))
        }
    }
    func browse(_ name: String, done: @escaping ([P2PFolder]?) -> Void) {
        queue.async { [self] in
            peer(name) { [self] c in
                guard let c else { done(nil); return }
                var answer: (([P2PFolder]?) -> Void)? = done
                func finish(_ r: [P2PFolder]?) { let a = answer; answer = nil; a?(r) }
                browsing[name, default: []].append(finish)
                c.send(P2PWriter.frame32(4))
                queue.asyncAfter(deadline: .now() + 120) { finish(nil) }
            }
        }
    }
    /// Pede o arquivo; se já houver parte baixada com o mesmo id, continua dela.
    func download(_ transfer: P2PTransfer) {
        queue.async { [self] in
            var t = transfer
            t.state = .connecting; t.error = ""; t.speed = 0; t.place = nil
            t.done = ((try? FileManager.default.attributesOfItem(atPath: partial(t.id).path))?[.size] as? Int64) ?? 0
            put(t)
            peer(t.user) { [self] c in
                guard var now = transfers[t.id], !now.finished else { return }
                guard let c else { now.state = .error; now.error = "peer-offline"; put(now); return }
                if now.state == .connecting { now.state = .queued; put(now) }
                c.send(P2PWriter.frame32(43, P2PWriter.make { $0.str(t.file) }))
                c.send(P2PWriter.frame32(51, P2PWriter.make { $0.str(t.file) }))
            }
        }
    }
    func askPlaces() {
        queue.async { [self] in
            for t in transfers.values where t.state == .queued { peers[t.user]?.send(P2PWriter.frame32(51, P2PWriter.make { $0.str(t.file) })) }
        }
    }
    /// `keep`: guarda a parte baixada para continuar depois.
    func cancel(_ id: UUID, keep: Bool = false) {
        queue.async { [self] in
            if var t = transfers[id], !t.finished { t.state = keep ? .error : .cancelled; t.error = keep ? "interrupted" : ""; t.speed = 0; put(t) }
            links.removeValue(forKey: id)?.close()
            tokens[id] = nil
            if !keep { transfers[id] = nil; try? FileManager.default.removeItem(at: partial(id)) }
        }
    }
    func forget(_ id: UUID) { queue.async { self.transfers[id] = nil; try? FileManager.default.removeItem(at: self.partial(id)) } }
}
