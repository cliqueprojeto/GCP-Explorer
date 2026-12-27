import AVFoundation
import SwiftUI

struct DownloadJob: Codable, Identifiable, Hashable {
    enum State: String, Codable { case waiting, inspecting, downloading, paused, processing, done, failed, cancelled }
    var id = UUID()
    var title: String
    var uploader = ""
    var thumbnail: URL?
    var page: URL
    var source: NetSource?
    var options: NetOptions
    var subtitles: [NetSubtitle] = []
    var tags = NetTags()
    var duration = 0.0
    var state = State.waiting
    var received: Int64 = 0
    var total: Int64 = 0
    var fraction = 0.0
    var message = ""
    var attempts = 0
    var date = Date()
    var itemID: UUID?
    /// Bytes por segundo; só faz sentido enquanto baixa.
    var speed = 0.0

    var active: Bool { [.inspecting, .downloading, .processing].contains(state) }
    var finished: Bool { [.done, .failed, .cancelled].contains(state) }
    var eta: Double? { state == .downloading && speed > 1000 && total > received ? Double(total - received) / speed : nil }
}

/// Fila de downloads. Arquivos diretos usam URLSession em segundo plano (seguem com o app suspenso);
/// transmissões em trechos continuam de onde pararam quando o app volta.
@MainActor
final class DownloadCenter: ObservableObject {
    static let shared = DownloadCenter(library: .shared)
    nonisolated static let sessionID = "br.com.gestaoculturalpro.explorer.downloads"

    @Published private(set) var jobs: [DownloadJob] = []
    /// Link recebido de fora (compartilhar, abrir URL): a tela de downloads o analisa.
    @Published var incoming: String?
    /// UIApplicationDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)
    var backgroundCompletion: (() -> Void)?

    let library: MediaLibrary
    var limit = 2
    var retryDelay = 2.0
    private let background: Bool
    private let work: URL
    private let store: URL
    private let hook = NetTransferDelegate()
    private var session: URLSession!
    private var pipelines: [UUID: Task<Void, Never>] = [:]
    private var transfers: [UUID: URLSessionDownloadTask] = [:]
    private var meters: [UUID: (at: Date, bytes: Int64)] = [:]
    /// Pausas esperando os dados de retomada do sistema.
    private var pausing: Set<UUID> = []
    private var saving: Task<Void, Never>?
    private var keepAlive = UIBackgroundTaskIdentifier.invalid
    private var eventWaiters: [CheckedContinuation<Void, Never>] = []

    init(library: MediaLibrary, background: Bool = true) {
        self.library = library; self.background = background
        work = library.dataFile("DownloadsWork"); store = library.dataFile("downloads.json")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var folder = work, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        if let d = try? Data(contentsOf: store) {
            if let saved = try? JSONDecoder().decode([DownloadJob].self, from: d) { jobs = saved }
            else { try? d.write(to: store.appendingPathExtension("corrompido")) }
        }
        hook.folder = work
        hook.progress = { [weak self] id, got, total in Task { @MainActor in self?.progressed(id, got, total) } }
        hook.finished = { [weak self] id in Task { @MainActor in self?.transferDone(id) } }
        hook.failed = { [weak self] id, task, error, resume in Task { @MainActor in self?.transferFailed(id, task, error, resume) } }
        hook.drained = { [weak self] in Task { @MainActor in self?.drained() } }
        let c = background ? URLSessionConfiguration.background(withIdentifier: Self.sessionID) : .default
        c.httpAdditionalHeaders = ["User-Agent": NetHTTP.agent]
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        c.timeoutIntervalForRequest = 60
        c.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: c, delegate: hook, delegateQueue: nil)
        reconcile()
        NotificationCenter.default.addObserver(forName: .gcpFlush, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.save() } }
    }

    // MARK: Entrada

    /// Analisa e baixa um link com as preferências atuais. Listas abrem na tela para escolher.
    @discardableResult
    func enqueue(url: URL, options: NetOptions? = nil) -> UUID {
        add(DownloadJob(title: url.lastPathComponent.isEmpty ? url.host ?? url.absoluteString : url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent, page: url, options: options ?? Self.preferences))
    }
    @discardableResult
    func enqueue(_ info: NetLinkInfo, options: NetOptions, subtitles: [NetSubtitle] = []) -> UUID? {
        guard let source = options.pick(info.sources) else { return nil }
        var j = DownloadJob(title: info.title, uploader: info.uploader, thumbnail: info.thumbnail, page: info.url, source: source, options: options, subtitles: subtitles, tags: info.tags, duration: info.duration)
        j.total = source.size
        return add(j)
    }
    @discardableResult
    func enqueue(_ entries: [NetEntry], from info: NetLinkInfo, options: NetOptions) -> Int {
        for e in entries {
            var j = DownloadJob(title: e.title, uploader: info.uploader, thumbnail: e.thumbnail ?? info.thumbnail, page: e.url, source: options.pick(e.sources), options: options, tags: e.tags, duration: e.duration)
            j.total = j.source?.size ?? 0
            add(j)
        }
        return entries.count
    }
    /// Link vindo de "Compartilhar" ou de onOpenURL: mostra as opções na tela de downloads.
    func open(url: URL) { incoming = url.absoluteString }

    static var preferences: NetOptions {
        get { UserDefaults.standard.data(forKey: "net.options").flatMap { try? JSONDecoder().decode(NetOptions.self, from: $0) } ?? NetOptions() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "net.options") }
    }

    @discardableResult
    private func add(_ j: DownloadJob) -> UUID { jobs.insert(j, at: 0); changed(); pump(); return j.id }

    // MARK: Controles

    func pause(_ id: UUID) {
        guard let j = job(id), j.state == .waiting || j.state == .downloading || j.state == .inspecting else { return }
        edit(id) { $0.state = .paused; $0.speed = 0; $0.message = "" }
        pipelines[id]?.cancel(); pipelines[id] = nil
        if let t = transfers.removeValue(forKey: id) {
            let file = resumeFile(id)
            pausing.insert(id)
            t.cancel { data in
                if let data { try? data.write(to: file, options: .atomic) }
                Task { @MainActor [weak self] in self?.pausing.remove(id); self?.pump() }
            }
        }
        pump()
    }
    func resume(_ id: UUID) {
        guard job(id)?.state == .paused else { return }
        edit(id) { $0.state = .waiting; $0.attempts = 0 }
        pump()
    }
    func retry(_ id: UUID) {
        guard let j = job(id), j.state == .failed || j.state == .cancelled else { return }
        // Endereços temporários podem ter vencido: refaz o plano e mantém os trechos já baixados.
        try? FileManager.default.removeItem(at: folder(id).appendingPathComponent("plan.json"))
        edit(id) { $0.state = .waiting; $0.attempts = 0; $0.message = ""; $0.date = Date() }
        pump()
    }
    func cancel(_ id: UUID) {
        guard let j = job(id), !j.finished else { return }
        edit(id) { $0.state = .cancelled; $0.speed = 0; $0.message = "" }
        pipelines[id]?.cancel(); pipelines[id] = nil
        transfers.removeValue(forKey: id)?.cancel()
        cleanup(id)
        pump()
    }
    /// Tira da lista; os arquivos já salvos continuam na biblioteca.
    func remove(_ id: UUID) { cancel(id); cleanup(id); jobs.removeAll { $0.id == id }; changed() }
    @discardableResult
    func clearFinished() -> [DownloadJob] {
        let gone = jobs.filter(\.finished)
        gone.forEach { if $0.state == .done { cleanup($0.id) } }
        jobs.removeAll(where: \.finished); changed()
        return gone
    }
    func restore(_ list: [DownloadJob]) { jobs = (jobs + list).sorted { $0.date > $1.date }; changed() }

    func item(for job: DownloadJob) -> MediaItem? { job.itemID.flatMap { library.item($0) } }

    /// Capa guardada no download, para arquivos que não trazem imagem embutida.
    static func artwork(for item: UUID, in library: MediaLibrary) -> URL? {
        let f = library.dataFile("DownloadThumbs").appendingPathComponent(item.uuidString + ".jpg")
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    // MARK: Execução

    private func job(_ id: UUID) -> DownloadJob? { jobs.first { $0.id == id } }
    private func edit(_ id: UUID, _ change: (inout DownloadJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i]); changed()
    }
    private func folder(_ id: UUID) -> URL { work.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func resumeFile(_ id: UUID) -> URL { work.appendingPathComponent(id.uuidString + ".resume") }
    private func cleanup(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
        try? FileManager.default.removeItem(at: resumeFile(id))
        meters[id] = nil
    }

    private func reconcile() {
        for j in jobs where j.active { edit(j.id) { $0.speed = 0 } }
        session.getAllTasks { [weak self] list in
            let running = list.compactMap { $0 as? URLSessionDownloadTask }
            Task { @MainActor in
                guard let self else { return }
                for t in running {
                    guard let id = t.taskDescription.flatMap(UUID.init(uuidString:)), let j = self.job(id), j.state == .downloading else { t.cancel(); continue }
                    self.transfers[id] = t
                }
                for j in self.jobs where j.active && self.transfers[j.id] == nil && self.pipelines[j.id] == nil {
                    if j.source?.kind == .direct, FileManager.default.fileExists(atPath: self.folder(j.id).appendingPathComponent("download").path) { self.transferDone(j.id) }
                    else { self.edit(j.id) { $0.state = .waiting } }
                }
                let known = Set(self.jobs.map(\.id.uuidString))
                for f in (try? FileManager.default.contentsOfDirectory(at: self.work, includingPropertiesForKeys: nil)) ?? [] where !known.contains(f.deletingPathExtension().lastPathComponent) { try? FileManager.default.removeItem(at: f) }
                self.pump()
            }
        }
    }

    private func pump() {
        let busy = jobs.filter(\.active).count
        for j in jobs.filter({ $0.state == .waiting && !pausing.contains($0.id) }).suffix(max(0, limit - busy)).reversed() { start(j) }
        updateKeepAlive()
    }

    private func start(_ j: DownloadJob) {
        let id = j.id
        guard let source = j.source else {
            edit(id) { $0.state = .inspecting; $0.message = "" }
            run(id) { me in
                let info = try await NetInspector.inspect(j.page)
                if info.isPlaylist {
                    me.incoming = j.page.absoluteString
                    throw NetError.message(L("Este link é uma lista com {0} itens. Abra em Baixar para escolher.", info.entries.count))
                }
                guard let s = j.options.pick(info.sources) else { throw NetError.text(j.options.mode == .video ? "Este link só tem áudio. Escolha Música / Áudio." : "Este arquivo não tem áudio.") }
                me.edit(id) {
                    $0.source = s; $0.title = info.title; $0.uploader = info.uploader; $0.thumbnail = info.thumbnail ?? $0.thumbnail
                    $0.duration = info.duration; $0.total = s.size
                    if $0.tags == NetTags() { $0.tags = info.tags }
                    $0.state = .waiting
                }
            }
            return
        }
        let need = source.size > 0 ? source.size : Int64(Double(source.bitrate) / 8 * j.duration)
        if let free = NetDisk.free(work), Double(need) * 1.15 + 1e8 > Double(free) {
            edit(id) { $0.state = .failed; $0.message = L("Espaço insuficiente: precisa de {0} e há {1} livres.", NetMedia.bytes(need), NetMedia.bytes(free)) }
            pump(); return
        }
        edit(id) { $0.state = .downloading; $0.message = "" }
        meters[id] = (Date(), j.received)
        if source.kind == .direct { startTransfer(id, source.url) } else { startStream(id, source) }
    }
    /// Tarefa assíncrona de um download, com tratamento único de erro.
    private func run(_ id: UUID, _ body: @escaping @MainActor (DownloadCenter) async throws -> Void) {
        pipelines[id] = Task { [weak self] in
            guard let self else { return }
            do {
                try await body(self)
                if !Task.isCancelled { self.pipelines[id] = nil; self.pump() }
            } catch {
                // Pausado ou cancelado: o estado já foi definido por quem pediu.
                if Task.isCancelled || error is CancellationError { return }
                self.pipelines[id] = nil
                self.failed(id, error)
            }
        }
        updateKeepAlive()
    }
    private func failed(_ id: UUID, _ error: Error) {
        guard let j = job(id), !j.finished, j.state != .paused else { return }
        let network = (error as? URLError).map { ![.cancelled, .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection, .fileDoesNotExist].contains($0.code) } ?? false
        if network, j.attempts < 3, j.source != nil {
            let wait = retryDelay * Double(1 << j.attempts)
            edit(id) { $0.attempts += 1; $0.speed = 0; $0.message = L("Conexão interrompida. Tentando de novo…") }
            run(id) { me in try await Task.sleep(for: .seconds(wait)); me.edit(id) { $0.state = .waiting } }
            return
        }
        edit(id) { $0.state = .failed; $0.speed = 0; $0.message = NetError.describe(error) }
        pump()
    }

    // MARK: Arquivo direto

    private func startTransfer(_ id: UUID, _ url: URL) {
        let resume = try? Data(contentsOf: resumeFile(id))
        try? FileManager.default.removeItem(at: resumeFile(id))
        let t = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: NetHTTP.request(url))
        if resume == nil { edit(id) { $0.received = 0; $0.fraction = 0 } }
        t.taskDescription = id.uuidString
        if let size = job(id)?.source?.size, size > 0 { t.countOfBytesClientExpectsToReceive = size }
        transfers[id] = t
        t.resume()
    }
    private func progressed(_ id: UUID, _ got: Int64, _ total: Int64) {
        guard job(id)?.state == .downloading else { return }
        measure(id, got)
        edit(id) { $0.received = got; if total > 0 { $0.total = total }; $0.fraction = $0.total > 0 ? min(1, Double(got) / Double($0.total)) : 0 }
    }
    private func measure(_ id: UUID, _ bytes: Int64) {
        guard let m = meters[id] else { meters[id] = (Date(), bytes); return }
        let dt = Date().timeIntervalSince(m.at)
        guard dt > 0.5 else { return }
        let now = Double(max(0, bytes - m.bytes)) / dt
        edit(id) { $0.speed = $0.speed > 0 ? $0.speed * 0.6 + now * 0.4 : now }
        meters[id] = (Date(), bytes)
    }
    private func transferFailed(_ id: UUID, _ task: Int, _ error: Error, _ resume: Data?) {
        if let current = transfers[id], current.taskIdentifier != task { return }
        transfers[id] = nil
        guard let j = job(id), j.state == .downloading else { return }
        if (error as? URLError)?.code == .cancelled {
            // O sistema encerrou a tarefa (app fechado à força): volta para a fila.
            if let resume { try? resume.write(to: resumeFile(id), options: .atomic) }
            edit(id) { $0.state = .waiting; $0.speed = 0 }
            pump(); return
        }
        if let resume { try? resume.write(to: resumeFile(id), options: .atomic) }
        if (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection, let u = j.source?.url, let safe = NetHTTP.secure(u) {
            edit(id) { $0.source?.url = safe }
            startTransfer(id, safe); return
        }
        failed(id, error)
    }
    private func transferDone(_ id: UUID) {
        transfers[id] = nil
        guard let j = job(id), let source = j.source, j.state == .downloading || j.state == .processing else { return }
        edit(id) { $0.state = .processing; $0.fraction = 1; $0.speed = 0; $0.attempts = 0 }
        run(id) { me in
            let dir = me.folder(id), raw = dir.appendingPathComponent("download")
            let head = (try? FileHandle(forReadingFrom: raw))?.readData(ofLength: 512) ?? Data()
            let text = String(decoding: head, as: UTF8.self).lowercased()
            if text.contains("<html") || text.contains("<!doctype html") {
                me.cleanup(id)
                throw NetError.text("O site entregou uma página em vez do arquivo. O conteúdo pode exigir login.")
            }
            let file = dir.appendingPathComponent("source." + (source.ext.isEmpty ? NetMedia.sniff(head) ?? "bin" : source.ext))
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.linkItem(at: raw, to: file)
            let art = await NetAssemble.artwork(j.thumbnail)
            let embed = NetEmbed(title: j.title, artist: j.tags.artist, album: j.tags.album, year: j.tags.year, artwork: art)
            var result = file
            if j.options.mode == .audio {
                let want = j.options.audioFormat
                if source.hasVideo || !(want == "best" || want == source.ext || want == "mp3") {
                    me.edit(id) { $0.message = L("Extraindo o áudio…") }
                    result = try await NetRemux.extractAudio(file, format: want == "mp3" ? "best" : want, embed: embed, dir: dir, progress: me.reporter(id))
                }
                try await me.finish(id, result, art: art, cues: [], note: "")
                return
            }
            let subs = await me.fetchSubtitles(j, base: nil)
            var note = subs.missing
            if j.options.embedSubtitles, !subs.cues.isEmpty {
                if ["mp4", "m4v", "mov"].contains(source.ext) {
                    me.edit(id) { $0.message = L("Embutindo legendas…") }
                    let out = dir.appendingPathComponent("legendado." + source.ext)
                    do {
                        try await NetRemux.compose(video: [(file, 0)], audio: [], subtitles: try await me.tracks(subs.cues, dir), embed: embed, to: out, progress: me.reporter(id))
                        result = out
                    } catch is CancellationError { throw CancellationError() }
                    catch { note = L("As legendas ficaram em arquivo separado: não foi possível embuti-las.") }
                } else { note = L("As legendas ficaram em arquivo separado: {0} não aceita legendas embutidas aqui.", source.ext.uppercased()) }
            }
            try await me.finish(id, result, art: art, cues: subs.cues, note: note)
        }
    }

    // MARK: Transmissões

    private func startStream(_ id: UUID, _ source: NetSource) {
        run(id) { me in
            guard let j = me.job(id) else { return }
            let dir = me.folder(id), planFile = dir.appendingPathComponent("plan.json"), countFile = dir.appendingPathComponent("plan.count")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plan: NetPlan
            if let d = try? Data(contentsOf: planFile), let p = try? JSONDecoder().decode(NetPlan.self, from: d) { plan = p }
            else {
                plan = try await NetAssemble.plan(source, options: j.options)
                let count = "\(plan.video?.segments.count ?? 0)/\(plan.audio?.segments.count ?? 0)"
                if (try? String(contentsOf: countFile, encoding: .utf8)) != count { for n in ["v", "a"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) } }
                try count.write(to: countFile, atomically: true, encoding: .utf8)
                try JSONEncoder().encode(plan).write(to: planFile, options: .atomic)
            }
            let video = j.options.mode == .video
            let tracks = try await NetAssemble.fetch(plan, wantVideo: video, dir: dir) { [weak me] bytes, fraction in
                Task { @MainActor in
                    guard let me, me.job(id)?.state == .downloading else { return }
                    me.measure(id, bytes)
                    me.edit(id) { $0.received = bytes; $0.fraction = fraction; $0.total = Int64(Double(bytes) / max(0.001, fraction)) }
                }
            }
            me.edit(id) { $0.state = .processing; $0.speed = 0; $0.fraction = 1; $0.message = L("Juntando os trechos…") }
            let art = await NetAssemble.artwork(j.thumbnail)
            let embed = NetEmbed(title: j.title, artist: j.tags.artist, album: j.tags.album, year: j.tags.year, artwork: art)
            if !video {
                guard let raw = (tracks.audio.isEmpty ? tracks.video : tracks.audio).first?.0 else { throw NetError.text("Este arquivo não tem áudio.") }
                var input = raw
                let pieces = tracks.audio.isEmpty ? tracks.video : tracks.audio
                if pieces.count > 1 { input = dir.appendingPathComponent("audio-junto.m4a"); try await NetRemux.compose(video: [], audio: pieces, to: input) }
                let want = j.options.audioFormat
                let keep = input.pathExtension == "mp3" && (want == "best" || want == "mp3")
                let out = keep ? input : try await NetRemux.extractAudio(input, format: want == "mp3" ? "best" : want, embed: embed, dir: dir, progress: me.reporter(id))
                try await me.finish(id, out, art: art, cues: [], note: "")
                return
            }
            let subs = await me.fetchSubtitles(j, base: tracks.base)
            var note = subs.missing
            let out = dir.appendingPathComponent("final.mp4")
            let embedded = j.options.embedSubtitles && !subs.cues.isEmpty ? try await me.tracks(subs.cues, dir) : []
            do { try await NetRemux.compose(video: tracks.video, audio: tracks.audio, subtitles: embedded, embed: embed, to: out, progress: me.reporter(id)) }
            catch is CancellationError { throw CancellationError() }
            catch let first {
                // Áudio que o MP4 do sistema não leva (MP3, AC-3): converte só o som. Se for a legenda, fica à parte.
                var audio = tracks.audio
                if let a = audio.first, ["mp3", "ac3", "eac3"].contains(a.0.pathExtension) {
                    let m4a = try await NetRemux.extractAudio(a.0, format: "m4a", embed: NetEmbed(), dir: dir)
                    audio = [(m4a, a.1)]
                    note = L("O som foi convertido para AAC.")
                } else if embedded.isEmpty { throw first }
                else { note = L("As legendas ficaram em arquivo separado: não foi possível embuti-las.") }
                try await NetRemux.compose(video: tracks.video, audio: audio, embed: embed, to: out, progress: me.reporter(id))
            }
            try await me.finish(id, out, art: art, cues: subs.cues, note: note)
        }
    }

    private func reporter(_ id: UUID) -> @Sendable (Double) -> Void {
        { [weak self] f in Task { @MainActor in if self?.job(id)?.state == .processing { self?.edit(id) { $0.fraction = min(1, max(0, f)) } } } }
    }
    private func fetchSubtitles(_ j: DownloadJob, base: Double?) async -> (cues: [(String, [NetCue])], missing: String) {
        var out: [(String, [NetCue])] = [], lost: [String] = []
        for s in j.subtitles {
            if let c = try? await NetSubs.fetch(s, base: base), !c.isEmpty { out.append((s.language, c)) } else { lost.append(s.label) }
        }
        return (out, lost.isEmpty ? "" : L("Legendas não disponíveis: {0}.", lost.joined(separator: ", ")))
    }
    private func tracks(_ cues: [(String, [NetCue])], _ dir: URL) async throws -> [(url: URL, language: String)] {
        var out: [(url: URL, language: String)] = []
        for (i, c) in cues.enumerated() {
            let u = dir.appendingPathComponent("legenda-\(i).mp4")
            try await NetSubs.track(c.1, to: u)
            out.append((u, c.0))
        }
        return out
    }

    /// Guarda na biblioteca com nome legível, etiquetas, capa e legendas.
    private func finish(_ id: UUID, _ file: URL, art: Data?, cues: [(String, [NetCue])], note: String) async throws {
        try Task.checkCancellation()
        guard let j = job(id) else { return }
        edit(id) { $0.message = L("Guardando na biblioteca…") }
        let stage = folder(id).appendingPathComponent("salvar", isDirectory: true)
        try? FileManager.default.removeItem(at: stage)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let named = stage.appendingPathComponent(NetMedia.cleanName(j.title) + "." + file.pathExtension)
        try FileManager.default.moveItem(at: file, to: named)
        var note = note
        if background {
            let sent = await Self.deliver(named, cues: cues)
            if !sent.note.isEmpty { note = [note, sent.note].filter { !$0.isEmpty }.joined(separator: " ") }
            if sent.done {
                let size = (try? named.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                edit(id) { $0.state = .done; $0.message = note; $0.date = Date(); $0.received = Int64(size ?? Int($0.received)); $0.total = $0.received }
                cleanup(id); Busy.shared.say(sent.note); return
            }
        }
        let r = await library.importFiles([named])
        guard let item = r.items.first else { throw NetError.message(r.failures.first ?? L("Falha no download.")) }
        let duration = j.duration > 0 ? j.duration : (try? await AVURLAsset(url: library.file(for: item)).load(.duration).seconds) ?? 0
        library.editDetails(item) { d in
            if duration > 0, duration.isFinite { d.duration = duration }
            if item.kind == .audio, j.tags != NetTags() {
                d.tags = TrackTags(title: j.title, artist: j.tags.artist, album: j.tags.album, year: j.tags.year, track: j.tags.track)
            }
        }
        if let art {
            let dir = library.dataFile("DownloadThumbs")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? art.write(to: dir.appendingPathComponent(item.id.uuidString + ".jpg"), options: .atomic)
        }
        for (language, c) in cues { try NetSubtitleStore.add(Data(NetSubs.srt(c).utf8), language: language, to: item.id, in: library) }
        edit(id) { $0.state = .done; $0.itemID = item.id; $0.message = note; $0.date = Date(); $0.received = Int64(library.details(for: item).size ?? Int($0.received)); $0.total = $0.received }
        cleanup(id)
        if background { Busy.shared.say(L("Download concluído e adicionado à biblioteca!")) }
    }

    /// Copia para a pasta escolhida (com as legendas ao lado). `done`: não precisa entrar na biblioteca.
    /// Se a pasta falhar, o arquivo fica na biblioteca e o motivo aparece no aviso.
    static func deliver(_ file: URL, cues: [(String, [NetCue])] = []) async -> (done: Bool, note: String) {
        let folders = SaveFolders.shared, kind: SaveFolders.Kind = MediaKind.identify(file) == .audio ? .music : .videos
        guard let name = folders.names[kind] else { return (false, "") }
        let stem = file.deletingPathExtension().lastPathComponent, tmp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            var list = [(url: file, name: file.lastPathComponent)]
            if !cues.isEmpty { try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true) }
            for (lang, c) in cues { let u = tmp.appendingPathComponent("\(stem).\(lang).srt"); try Data(NetSubs.srt(c).utf8).write(to: u); list.append((u, u.lastPathComponent)) }
            guard try await folders.save(list, to: kind) != nil else { return (false, "") }
            return (!folders.keep, L("Salvo na pasta {0}.", name))
        } catch { return (false, error.localizedDescription + " " + L("Ficou na biblioteca do app.")) }
    }

    // MARK: Segundo plano e persistência

    private func updateKeepAlive() {
        guard background else { return }
        let needed = !pipelines.isEmpty
        if needed, keepAlive == .invalid {
            keepAlive = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
                MainActor.assumeIsolated { self?.endKeepAlive() }
            }
        } else if !needed { endKeepAlive() }
    }
    private func endKeepAlive() {
        guard keepAlive != .invalid else { return }
        UIApplication.shared.endBackgroundTask(keepAlive); keepAlive = .invalid
    }
    private func drained() {
        save()
        eventWaiters.forEach { $0.resume() }; eventWaiters = []
        let done = backgroundCompletion
        backgroundCompletion = nil
        Task {
            for t in Array(pipelines.values) { await t.value }
            done?()
        }
    }
    /// Para `.backgroundTask(.urlSession(DownloadCenter.sessionID))` do SwiftUI.
    func backgroundEvents() async {
        await withCheckedContinuation { eventWaiters.append($0) }
        for t in Array(pipelines.values) { await t.value }
    }

    private func changed() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.saving = nil; self?.save()
        }
    }
    func save() {
        let finished = jobs.filter(\.finished)
        if finished.count > 200 { let old = Set(finished.suffix(finished.count - 200).map(\.id)); jobs.removeAll { old.contains($0.id) } }
        do { try JSONEncoder().encode(jobs).write(to: store, options: .atomic) }
        catch { library.error = error.localizedDescription }
    }
}

/// Legendas externas guardadas por item: Subtitles/<id>.<idioma>.srt (ou .ass/.vtt vindas da rede P2P).
@MainActor
enum NetSubtitleStore {
    static func folder(_ library: MediaLibrary) -> URL { library.dataFile("Subtitles") }
    static func add(_ data: Data, language: String, ext: String = "srt", to item: UUID, in library: MediaLibrary) throws {
        try FileManager.default.createDirectory(at: folder(library), withIntermediateDirectories: true)
        let lang = language.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        var name = "\(item.uuidString).\(lang.isEmpty ? "und" : lang)", n = 2
        while FileManager.default.fileExists(atPath: folder(library).appendingPathComponent(name + "." + ext).path) { name = "\(item.uuidString).\(lang.isEmpty ? "und" : lang)-\(n)"; n += 1 }
        try data.write(to: folder(library).appendingPathComponent(name + "." + ext), options: .atomic)
    }
    static func files(for item: UUID, in library: MediaLibrary) -> [(language: String, url: URL)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder(library), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(item.uuidString) }.sorted { $0.path < $1.path }
            .map { ($0.deletingPathExtension().pathExtension, $0) }
    }
}

private final class NetTransferDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var folder = URL.temporaryDirectory
    var progress: (UUID, Int64, Int64) -> Void = { _, _, _ in }
    var finished: (UUID) -> Void = { _ in }
    var failed: (UUID, Int, Error, Data?) -> Void = { _, _, _, _ in }
    var drained: () -> Void = {}
    private let lock = NSLock()
    private var last: [UUID: Date] = [:]

    private func id(_ t: URLSessionTask) -> UUID? { t.taskDescription.flatMap(UUID.init(uuidString:)) }

    func urlSession(_: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten got: Int64, totalBytesExpectedToWrite total: Int64) {
        guard let id = id(t) else { return }
        lock.lock()
        let due = Date().timeIntervalSince(last[id] ?? .distantPast) > 0.3
        if due { last[id] = Date() }
        lock.unlock()
        if due { progress(id, got, total) }
    }
    func urlSession(_: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = id(t) else { return }
        let code = (t.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(code) else { failed(id, t.taskIdentifier, NetError.status(code), nil); return }
        do {
            // O arquivo temporário some quando este método retorna.
            let dir = folder.appendingPathComponent(id.uuidString, isDirectory: true), to = dir.appendingPathComponent("download")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: location, to: to)
            finished(id)
        } catch { failed(id, t.taskIdentifier, error, nil) }
    }
    func urlSession(_: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = id(t), let error else { return }
        failed(id, t.taskIdentifier, error, (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data)
    }
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest r: URLRequest, completionHandler done: @escaping (URLRequest?) -> Void) {
        // Um link público não pode desviar para a rede local.
        done(r.url.flatMap { try? NetHTTP.check($0) } == nil ? nil : r)
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) { drained() }
}
