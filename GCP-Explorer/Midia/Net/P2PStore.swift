import Foundation
import Security
import SwiftUI

/// Conta da rede P2P, só no Keychain deste aparelho.
enum P2PAccount {
    private static let service = "br.com.gestaoculturalpro.p2p"
    private static func base() -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] }
    static func load() -> (user: String, password: String)? {
        var q = base(), out: AnyObject?
        q[kSecReturnData as String] = true; q[kSecReturnAttributes as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? [String: Any],
              let user = d[kSecAttrAccount as String] as? String, let raw = d[kSecValueData as String] as? Data else { return nil }
        return (user, String(decoding: raw, as: UTF8.self))
    }
    static func save(_ user: String, _ password: String) throws {
        forget()
        var q = base()
        q[kSecAttrAccount as String] = user; q[kSecValueData as String] = Data(password.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let s = SecItemAdd(q as CFDictionary, nil)
        guard s == errSecSuccess else { throw NetError.message(L("Não foi possível guardar a senha no Keychain ({0}).", Int(s))) }
    }
    static func forget() { SecItemDelete(base() as CFDictionary) }
    /// Nome e senha aleatórios para quem não quer inventar uma conta (a rede cria no primeiro login).
    static func suggestion() -> (user: String, password: String) {
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        func random(_ n: Int) -> String { String((0..<n).map { _ in letters[Int.random(in: 0..<letters.count)] }) }
        return ("gcpfluid_" + random(8), random(16))
    }
}

/// Pasta compartilhada em árvore.
final class P2PNode: Identifiable {
    let name: String, path: [String]
    var kids: [String: P2PNode] = [:], files: [P2PFile] = [], count = 0, size: Int64 = 0
    var id: String { path.joined(separator: "\\") }
    init(_ name: String, _ path: [String]) { self.name = name; self.path = path }
    var folders: [P2PNode] { kids.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    var all: [P2PFile] { files + folders.flatMap(\.all) }

    static func tree(_ dirs: [P2PFolder]) -> P2PNode {
        let root = P2PNode("", [])
        for d in dirs {
            var node = root
            for p in P2PNames.parts(d.dir) {
                let next = node.kids[p] ?? P2PNode(p, node.path + [p])
                node.kids[p] = next; node = next
            }
            node.files = d.files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        root.sum()
        return root
    }
    private func sum() {
        count = files.filter { NetMedia.isMedia($0.ext) }.count; size = files.reduce(0) { $0 + $1.size }
        for k in kids.values { k.sum(); count += k.count; size += k.size }
    }
}

enum P2PQuality {
    static let lossless: Set<String> = ["flac", "wav", "aiff", "aif", "alac", "ape", "wv", "dsf", "dff"]
    static func label(_ f: P2PFile) -> String {
        let e = f.ext.uppercased()
        if NetMedia.isVideo(f.ext) { let r = resolution(f.file); return r > 0 ? "\(e) \(r)p" : e }
        if lossless.contains(f.ext) { return e + (f.bitDepth > 0 ? " \(f.bitDepth)" : "") + (f.sampleRate > 0 ? String(format: "/%g", (Double(f.sampleRate) / 100).rounded() / 10) : "") }
        return e + (f.bitrate > 0 ? " \(f.bitrate)" + (f.vbr ? " VBR" : "") : "")
    }
    static func score(_ f: P2PFile) -> Double {
        if NetMedia.isVideo(f.ext) { return Double(resolution(f.file)) + min(1, Double(f.size) / 1e11) }
        if lossless.contains(f.ext) { return 2000 + Double(f.bitDepth > 0 ? f.bitDepth : 16) * 10 + Double(f.sampleRate > 0 ? f.sampleRate : 44100) / 1000 }
        return Double(f.bitrate > 0 ? f.bitrate : 128)
    }
    static func resolution(_ name: String) -> Int {
        guard let r = name.range(of: "(2160|1080|720|576|480|360)[pi]", options: [.regularExpression, .caseInsensitive]) else { return 0 }
        return Int(name[r].dropLast()) ?? 0
    }
}

struct P2PAlbum: Identifiable { let id: String; let user: String; let dir: String; var tracks: [P2PHit]; var best: P2PHit
    var size: Int64 { tracks.reduce(0) { $0 + $1.item.size } }
}

@MainActor
final class P2PStore: ObservableObject {
    enum Sort: String, CaseIterable { case quality = "Melhor qualidade", speed = "Mais rápidos", size = "Maiores", name = "Nome" }
    enum Format: Hashable { case all, lossless, mp3 }
    static let shared = P2PStore(library: .shared)

    @Published private(set) var state = P2PClient.State.offline
    @Published private(set) var user = ""
    @Published private(set) var savedUser: String?
    @Published private(set) var results: [P2PHit] = [] { didSet { refilter() } }
    @Published private(set) var shown: [P2PHit] = []
    @Published private(set) var transfers: [P2PTransfer] = []
    @Published private(set) var searchedAt: Date?
    @Published private(set) var tree: P2PNode?
    @Published private(set) var browseUser = ""
    @Published private(set) var browsing = false
    @Published private(set) var browseFailed = false
    @Published var path: [String] = []
    @Published var format = Format.all { didSet { refilter() } }
    @Published var freeOnly = false { didSet { refilter() } }
    @Published var sort = Sort.quality { didSet { refilter() } }
    @Published private(set) var video = false
    @Published var notice: String?

    let library: MediaLibrary
    private let client: P2PClient, store: URL
    private var token = -1, incoming: [P2PHit] = [], flush: Task<Void, Never>?, saving: Task<Void, Never>?
    private var wanted = false, keepAlive = UIBackgroundTaskIdentifier.invalid
    private let observe: Bool
    private var waitingSubs: [UUID: [(Data, String, String)]] = [:]

    init(library: MediaLibrary, client: P2PClient? = nil, observe: Bool = true) {
        self.library = library; self.observe = observe
        self.client = client ?? P2PClient(folder: library.dataFile("P2PWork"))
        store = library.dataFile("p2p.json")
        if let d = try? Data(contentsOf: store), var list = try? JSONDecoder().decode([P2PTransfer].self, from: d) {
            for i in list.indices where !list[i].finished { list[i].state = .error; list[i].error = "interrupted"; list[i].speed = 0 }
            transfers = list
        }
        self.client.onEvent = { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(e) } } }
        guard observe else { return }
        savedUser = P2PAccount.load()?.user
        let n = NotificationCenter.default
        n.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.background() } }
        n.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.foreground() } }
    }

    // MARK: Conta

    func login(user: String, password: String, remember: Bool = true) async -> Bool {
        let u = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty, !password.isEmpty else { notice = L("Informe nome e senha ou use Conectar"); return false }
        let c = client
        let error: String? = await withCheckedContinuation { k in c.login(u, password) { k.resume(returning: $0) } }
        if let error {
            wanted = false
            notice = error == "INVALIDPASS" ? L("Senha incorreta para este nome (ou o nome já pertence a outra pessoa)")
                : L("Não foi possível conectar") + (["connection", "timeout"].contains(error) ? ". " + L("Falha de conexão. Verifique a internet e tente de novo.") : ": " + error)
            return false
        }
        self.user = u; wanted = true
        if remember { do { try P2PAccount.save(u, password); savedUser = u } catch { notice = error.localizedDescription } }
        for t in transfers where t.state == .error && t.error == "interrupted" { retry(t.id) }
        return true
    }
    func connectSaved() async -> Bool {
        guard let a = P2PAccount.load() else { notice = L("Informe nome e senha ou use Conectar"); return false }
        return await login(user: a.user, password: a.password, remember: false)
    }
    func logout() {
        wanted = false
        for t in transfers where !t.finished { client.cancel(t.id, keep: true) }
        client.logout()
    }
    func forget() { logout(); P2PAccount.forget(); savedUser = nil }

    // MARK: Busca

    func search(_ query: String, video: Bool) async {
        let q = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard q.count >= 3 else { notice = L("Digite pelo menos 3 letras"); return }
        self.video = video
        incoming = []; results = []; token = -1
        let c = client
        let t: Int? = await withCheckedContinuation { k in c.search(q, video: video) { k.resume(returning: $0) } }
        guard let t else { notice = L("Conecte-se à rede P2P primeiro"); return }
        token = t; searchedAt = Date()
        let at = searchedAt
        Task { try? await Task.sleep(for: .seconds(6)); if searchedAt == at { objectWillChange.send() } }
    }
    var waitingResults: Bool { searchedAt.map { Date().timeIntervalSince($0) < 6 } ?? false }
    var userCount: Int { Set(results.map(\.user)).count }

    private func refilter() {
        var list = results.filter { h in
            if P2PNames.subtitles.contains(h.item.ext) || (freeOnly && !h.free) { return false }
            switch format { case .all: return true; case .lossless: return video || P2PQuality.lossless.contains(h.item.ext); case .mp3: return video || h.item.ext == "mp3" }
        }
        func ready(_ a: P2PHit, _ b: P2PHit) -> Bool { a.free != b.free ? a.free : a.speed > b.speed }
        switch sort {
        case .quality:
            let ranked = list.map { ($0, P2PQuality.score($0.item)) }
            list = ranked.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : ready($0.0, $1.0) }.map(\.0)
        case .speed: list.sort(by: ready)
        case .size: list.sort { $0.item.size > $1.item.size }
        case .name: list.sort { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        }
        shown = list
    }
    /// Agrupa por pasta de cada usuário, na ordem escolhida.
    var albums: [P2PAlbum] {
        var order: [String] = [], map: [String: P2PAlbum] = [:]
        for h in shown {
            let k = h.user + "\u{0}" + h.item.folder
            if map[k] == nil { order.append(k); map[k] = P2PAlbum(id: k, user: h.user, dir: h.item.folder, tracks: [h], best: h) } else { map[k]?.tracks.append(h) }
        }
        var list = order.compactMap { map[$0] }
        for i in list.indices { list[i].tracks.sort { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending } }
        if sort == .size { list.sort { $0.size > $1.size } }
        if sort == .name { list.sort { Self.albumName($0.dir).localizedStandardCompare(Self.albumName($1.dir)) == .orderedAscending } }
        return Array(list.prefix(200))
    }
    static func albumName(_ dir: String) -> String {
        let p = P2PNames.parts(dir), last = p.last ?? ""
        return p.count > 1 && last.range(of: "^(cd|disc|disco|disk)\\s*\\d+$", options: [.regularExpression, .caseInsensitive]) != nil ? p[p.count - 2] + "/" + last : last
    }

    // MARK: Pastas

    func explore(_ name: String, at file: String? = nil) async {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        guard state == .online else { notice = L("Conecte-se à rede P2P primeiro"); return }
        browseUser = n; browsing = true; browseFailed = false; tree = nil; path = []
        let c = client
        let dirs: [P2PFolder]? = await withCheckedContinuation { k in c.browse(n) { k.resume(returning: $0) } }
        guard browseUser == n else { return }
        browsing = false
        guard let dirs else { browseFailed = true; return }
        let root = await Task.detached { P2PNode.tree(dirs) }.value
        tree = root
        var node = root, at: [String] = []
        if let file { for p in P2PNames.parts(P2PNames.dir(file)) { guard let k = node.kids[p] else { break }; at.append(p); node = k } }
        else { while node.kids.count == 1, node.files.isEmpty, let k = node.kids.first { at.append(k.key); node = k.value } }
        path = at
    }
    var node: P2PNode? { path.reduce(tree) { $0?.kids[$1] ?? $0 } }

    // MARK: Transferências

    func download(_ h: P2PHit) {
        var files = [h.item]
        if NetMedia.isVideo(h.item.ext) { files += subtitles(for: h) }
        queue(files, from: h.user, group: UUID())
    }
    /// Legendas da mesma pasta (ou Subs/Legendas), do mesmo usuário.
    func subtitles(for h: P2PHit) -> [P2PFile] {
        func home(_ f: P2PFile) -> String { f.folder.range(of: "[\\\\/](subs?|legendas?|subtitles?)$", options: [.regularExpression, .caseInsensitive]) == nil ? f.folder : P2PNames.dir(f.folder) }
        let near = results.filter { $0.user == h.user && P2PNames.subtitles.contains($0.item.ext) && home($0.item) == h.item.folder }.map(\.item)
        let alone = results.filter { $0.user == h.user && NetMedia.isVideo($0.item.ext) && $0.item.folder == h.item.folder }.count == 1
        let stem = (h.item.name as NSString).deletingPathExtension.lowercased()
        return alone ? near : near.filter { $0.name.lowercased().hasPrefix(stem) }
    }
    func queue(_ files: [P2PFile], from user: String, group: UUID? = nil) {
        guard state == .online else { notice = L("Conecte-se à rede P2P primeiro"); return }
        let need = files.reduce(0) { $0 + $1.size }
        if let free = NetDisk.free(library.root), need + 100_000_000 > free {
            notice = L("Espaço insuficiente: precisa de {0} e há {1} livres.", NetMedia.bytes(need), NetMedia.bytes(free)); return
        }
        var n = 0
        for f in files where !transfers.contains(where: { $0.user == user && $0.file == f.file && !$0.finished }) {
            var t = P2PTransfer(user: user, file: f.file, size: f.size)
            if let group { t.group = group }
            transfers.insert(t, at: 0); client.download(t); n += 1
        }
        if n > 0 { notice = n == 1 ? L("Na fila: {0}", files[0].name) : L("{0} arquivo(s) na fila", n) }
        save(); updateKeepAlive()
    }
    func cancel(_ id: UUID) { client.cancel(id); change(id) { $0.state = .cancelled; $0.speed = 0 } }
    func pause(_ id: UUID) { client.cancel(id, keep: true); change(id) { $0.state = .error; $0.error = "paused"; $0.speed = 0 } }
    func retry(_ id: UUID) {
        guard state == .online || wanted else { notice = L("Conecte-se à rede P2P primeiro"); return }
        guard let t = transfers.first(where: { $0.id == id }) else { return }
        change(id) { $0.state = .connecting; $0.error = "" }
        client.download(t)
    }
    func clearFinished() {
        for t in transfers where t.finished { client.forget(t.id) }
        transfers.removeAll(where: \.finished); save()
    }
    private func change(_ id: UUID, _ f: (inout P2PTransfer) -> Void) {
        if let i = transfers.firstIndex(where: { $0.id == id }) { f(&transfers[i]); save() }
    }

    private func handle(_ e: P2PClient.Event) {
        switch e {
        case .state(let s):
            state = s
            if s == .offline { updateKeepAlive() }
        case .relogged: wanted = false; notice = L("Esta conta entrou em outro lugar e foi desconectada aqui")
        case .hits(let t, let hits):
            guard t == token || token == -1 else { return }
            incoming += hits
            // Os resultados chegam aos milhares: a lista é refeita no máximo 3 vezes por segundo.
            guard flush == nil else { return }
            flush = Task {
                try? await Task.sleep(for: .milliseconds(300))
                flush = nil
                let new = incoming; incoming = []
                var seen = Set(results.map(\.id))
                results += new.filter { seen.insert($0.id).inserted }
            }
        case .transfer(let t):
            guard let i = transfers.firstIndex(where: { $0.id == t.id }), transfers[i].state != .cancelled, transfers[i].state != .done else { return }
            if transfers[i].error == "paused", t.state != .connecting { return }
            var next = t
            next.itemID = transfers[i].itemID
            transfers[i] = next
            save()
            if t.state == .done { Task { await finished(next) } }
            updateKeepAlive()
        }
    }

    private func finished(_ t: P2PTransfer) async {
        let part = client.partial(t.id), ext = (t.name as NSString).pathExtension.lowercased()
        defer { client.forget(t.id) }
        do {
            if P2PNames.subtitles.contains(ext) {
                let raw = try Data(contentsOf: part), lang = Self.language(t.name)
                let isText = ext == "srt" || ext == "vtt"
                let cues = isText ? NetSubs.parse(String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? "") : []
                let data = cues.isEmpty ? raw : Data(NetSubs.srt(cues).utf8), kind = cues.isEmpty ? ext : "srt"
                if let item = transfers.first(where: { $0.group == t.group && $0.itemID != nil })?.itemID { try NetSubtitleStore.add(data, language: lang, ext: kind, to: item, in: library) }
                else { waitingSubs[t.group, default: []].append((data, lang, kind)) }
                return
            }
            let stage = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stage) }
            let name = t.name as NSString
            let named = stage.appendingPathComponent(NetMedia.cleanName(name.deletingPathExtension) + "." + ext)
            try FileManager.default.moveItem(at: part, to: named)
            if observe {
                let sent = await DownloadCenter.deliver(named)
                if !sent.note.isEmpty { notice = sent.note }
                if sent.done { return }
            }
            let r = await library.importFiles([named])
            guard let item = r.items.first else { throw NetError.message(r.failures.first ?? L("Falha no download.")) }
            change(t.id) { $0.itemID = item.id }
            for s in waitingSubs.removeValue(forKey: t.group) ?? [] { try NetSubtitleStore.add(s.0, language: s.1, ext: s.2, to: item.id, in: library) }
            notice = L("Baixado: {0}", t.name)
        } catch { change(t.id) { $0.state = .error; $0.error = error.localizedDescription } }
    }
    static func language(_ name: String) -> String {
        let s = " " + name.lowercased().replacingOccurrences(of: "[._\\[\\]()-]+", with: " ", options: .regularExpression) + " "
        for (re, l) in [(" (pt ?br|pob|brazil\\w*) ", "pt-BR"), (" (pt|por|portugu\\w*) ", "pt"), (" (en|eng|english) ", "en"), (" (es|spa|esp|spanish|espa[nñ]ol) ", "es"), (" (fr|fre|fra|french) ", "fr"), (" (it|ita|italian) ", "it"), (" (de|ger|deu|german) ", "de"), (" (ja|jpn|japanese) ", "ja")] where s.range(of: re, options: .regularExpression) != nil { return l }
        return "und"
    }

    // MARK: Segundo plano

    private var busy: Bool { transfers.contains { !$0.finished } }
    /// O iPadOS suspende conexões de rede próprias: há cerca de 30 s para terminar, depois a parte baixada fica guardada.
    private func background() { updateKeepAlive() }
    private func updateKeepAlive() {
        guard observe else { return }
        if busy, UIApplication.shared.applicationState == .background, keepAlive == .invalid {
            keepAlive = UIApplication.shared.beginBackgroundTask(withName: "p2p") { [weak self] in MainActor.assumeIsolated { self?.endKeepAlive() } }
        } else if !busy { endKeepAlive() }
    }
    private func endKeepAlive() {
        guard keepAlive != .invalid else { return }
        UIApplication.shared.endBackgroundTask(keepAlive); keepAlive = .invalid
    }
    private func foreground() {
        endKeepAlive()
        guard wanted else { return }
        Task {
            // Dá tempo de o sistema avisar que a conexão caiu enquanto estava suspenso.
            try? await Task.sleep(for: .seconds(1))
            if state == .offline { _ = await connectSaved() }
        }
    }
    func refreshPlaces() { client.askPlaces() }

    private func save() {
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            saving = nil
            do { try JSONEncoder().encode(Array(transfers.prefix(300))).write(to: store, options: .atomic) } catch { library.error = error.localizedDescription }
        }
    }
}
