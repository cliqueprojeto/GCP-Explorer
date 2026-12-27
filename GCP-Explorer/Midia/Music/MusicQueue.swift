import AVFoundation
import Combine
import MediaPlayer
import SwiftUI

/// Posição da faixa, separada para que só o relógio redesenhe a cada décimo de segundo.
@MainActor
final class MusicClock: ObservableObject { @Published fileprivate(set) var position = 0.0 }

/// Fila de reprodução do app. Uma só instância toca: `MusicQueue.shared`.
@MainActor
final class MusicQueue: ObservableObject {
    static let shared = MusicQueue()

    struct Entry: Identifiable, Equatable {
        let item: MediaItem
        let url: URL
        /// Posição na fila: a mesma faixa pode aparecer mais de uma vez.
        var key = UUID()
        init(item: MediaItem, url: URL) { self.item = item; self.url = url }
        var id: UUID { item.id }
        static func == (a: Self, b: Self) -> Bool { a.item.id == b.item.id && a.url == b.url }
    }

    @Published private(set) var queue: [Entry] = []
    @Published private(set) var index = 0
    @Published private(set) var current: Entry?
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var duration = 0.0
    @Published private(set) var title = ""
    @Published private(set) var artist: String?
    @Published private(set) var loopA: Double?
    @Published private(set) var loopB: Double?
    /// Faixa atual tocando o instrumental separado em alta precisão.
    @Published private(set) var stemsActive = false
    @Published private(set) var nextReady = false
    /// Taxas do caminho do sinal (arquivo, motor, aparelho).
    @Published private(set) var rates = (file: 0.0, engine: 0.0, hardware: 0.0)
    let clock = MusicClock()
    var position: Double { clock.position }
    var track: MusicTrack? { current.map { store.track(for: $0.item) } }

    private let store = MusicStore.shared
    private var original: [UUID] = []
    private var graph: MusicGraph?
    private var requests: [UUID: UUID] = [:]
    private var activeRequest: UUID?
    private var timer: Timer?
    private var loadTask: Task<Void, Never>?, nextTask: Task<Void, Never>?, pauseTask: Task<Void, Never>?
    private var loaded = false, interrupted = false, wired = false
    private var heard = 0.0, counted = false, failures = 0, lastTick = Date(), sinceSave = 0
    private var bag: Set<AnyCancellable> = []

    init() {
        store.prefs.$value.removeDuplicates().sink { [weak self] p in self?.apply(p) }.store(in: &bag)
        store.$tracks.sink { [weak self] _ in Task { @MainActor in self?.refreshTitle() } }.store(in: &bag)
        NotificationCenter.default.publisher(for: .gcpPauseMusic).sink { [weak self] _ in self?.pause() }.store(in: &bag)
        NotificationCenter.default.publisher(for: .gcpFlush).sink { [weak self] _ in self?.save() }.store(in: &bag)
        restore()
    }

    // MARK: Fila

    func entry(_ item: MediaItem) -> Entry { Entry(item: item, url: store.library.file(for: item)) }

    func start(_ entries: [Entry], from entry: Entry) throws {
        guard !entries.isEmpty else { return }
        var list = entries, seen = Set<UUID>()
        for i in list.indices where !seen.insert(list[i].key).inserted { list[i].key = UUID() }
        let at = list.firstIndex { $0.key == entry.key } ?? list.firstIndex(of: entry) ?? 0
        guard FileManager.default.fileExists(atPath: list[at].url.path) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: list[at].item.originalName]) }
        original = list.map(\.key)
        if prefs.shuffle { let first = list.remove(at: at); list.shuffle(); queue = [first] + list; index = 0 } else { queue = list; index = at }
        failures = 0
        play(at: index)
    }
    func start(_ tracks: [MusicTrack], from t: MusicTrack? = nil, shuffled: Bool = false) {
        let list = tracks.map { entry($0.item) }
        if shuffled { prefs.shuffle = true }
        let first = t.flatMap { t in list.first { $0.id == t.id } } ?? (shuffled ? list.randomElement() : list.first)
        guard let first else { return }
        do { try start(list, from: first) } catch { store.library.error = error.localizedDescription }
    }
    func append(_ entry: Entry) { enqueue([entry.item]) }
    func enqueue(_ items: [MediaItem]) { insert(items, at: queue.count); Busy.shared.say(L("{0} faixa(s) adicionada(s) à fila", items.count)) }
    func playNext(_ items: [MediaItem]) { insert(items, at: current == nil ? 0 : index + 1); Busy.shared.say(L("Vai tocar em seguida")) }
    private func insert(_ items: [MediaItem], at i: Int) {
        guard !items.isEmpty else { return }
        let new = items.map(entry), empty = queue.isEmpty
        queue.insert(contentsOf: new, at: min(i, queue.count))
        original += new.map(\.key)
        if empty { index = 0; load(at: 0, seconds: 0, play: false) } else { scheduleNext() }
        save()
    }
    func remove(_ e: Entry) {
        guard let i = queue.firstIndex(where: { $0.key == e.key }) else { return }
        queue.remove(at: i); original.removeAll { $0 == e.key }
        if queue.isEmpty { stop(); return }
        if i < index { index -= 1 }
        else if i == index { index = min(index, queue.count - 1); load(at: index, seconds: 0, play: playing); return }
        scheduleNext(); save()
    }
    func move(from: IndexSet, to: Int) {
        let key = current?.key
        queue.move(fromOffsets: from, toOffset: to)
        if !prefs.shuffle { original = queue.map(\.key) }
        index = queue.firstIndex { $0.key == key } ?? 0
        scheduleNext(); save()
    }
    /// Mantém só a faixa atual.
    func clear() {
        guard let current else { queue = []; save(); return }
        queue = [current]; index = 0; original = [current.key]
        scheduleNext(); save()
    }
    func jump(to e: Entry) { if let i = queue.firstIndex(where: { $0.key == e.key }) { failures = 0; play(at: i) } }

    private var prefs: MusicPrefs { get { store.prefs.value } set { store.prefs.value = newValue } }
    var shuffle: Bool { prefs.shuffle }
    var repeats: MusicPrefs.Repeat { prefs.repeats }
    func toggleShuffle() {
        prefs.shuffle.toggle()
        guard let current else { return }
        if prefs.shuffle {
            var rest = queue; rest.remove(at: index); rest.shuffle()
            queue = [current] + rest; index = 0
        } else {
            let order = Dictionary(original.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            queue.sort { (order[$0.key] ?? .max) < (order[$1.key] ?? .max) }
            index = queue.firstIndex { $0.key == current.key } ?? 0
        }
        scheduleNext(); save()
    }
    func cycleRepeat() {
        prefs.repeats = prefs.repeats == .off ? .all : prefs.repeats == .all ? .one : .off
        scheduleNext()
    }

    // MARK: Transporte

    func toggle() throws { if playing { pause() } else { try resume() } }
    func resume() throws {
        guard current != nil else { return }
        if !loaded { load(at: index, seconds: position, play: true); return }
        pauseTask?.cancel(); pauseTask = nil
        if ended { seek(to: 0) }
        do { try activate(); try graph?.start() }
        catch { store.library.error = L("Não foi possível tocar esta faixa") + "\n" + error.localizedDescription; throw error }
        playing = true; startTimer(); updateNowPlaying()
    }
    func pause() {
        guard playing || loading else { return }
        if loading { loadTask?.cancel() } // resume() carrega de novo
        playing = false; loading = false
        timer?.invalidate(); timer = nil
        let g = graph
        pauseTask?.cancel()
        pauseTask = Task { await g?.pause() }
        updateNowPlaying(); save()
    }
    func stop() {
        loadTask?.cancel(); nextTask?.cancel(); pauseTask?.cancel()
        timer?.invalidate(); timer = nil
        graph?.close(); graph = nil
        playing = false; loading = false; loaded = false; stemsActive = false
        current = nil; queue = []; original = []; index = 0; duration = 0; clock.position = 0; title = ""; artist = nil; loopA = nil; loopB = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        save()
    }
    private var ended: Bool { graph?.core.stream.state().ended ?? false }

    private func following(manual: Bool) -> Int? {
        if prefs.repeats == .one, !manual { return index }
        if index + 1 < queue.count { return index + 1 }
        return prefs.repeats != .off && !queue.isEmpty ? 0 : nil
    }
    func next() {
        failures = 0
        guard let i = following(manual: true) else { return }
        load(at: i, seconds: 0, play: playing || loading)
    }
    func previous() {
        failures = 0
        if position > 4 || (index == 0 && prefs.repeats == .off) { seek(to: 0); return }
        load(at: index > 0 ? index - 1 : queue.count - 1, seconds: 0, play: playing || loading)
    }
    func seek(to seconds: Double) {
        let t = max(0, min(max(0, duration - 0.05), seconds))
        clock.position = t
        if loaded { graph?.core.stream.seek(to: t) }
        if let b = loopB, t >= b { loopB = nil; loopA = nil }
        updateNowPlaying()
    }
    func skip(_ d: Double) { seek(to: position + d) }

    func markA() { loopA = position; if let b = loopB, b <= position { loopB = nil } }
    func markB() { if let a = loopA, position > a + 0.3 { loopB = position } }
    func clearLoop() { loopA = nil; loopB = nil }

    // MARK: Carga

    private func play(at i: Int) { load(at: i, seconds: 0, play: true) }

    /// Com os canais separados em cache, o karaokê usa o instrumental em vez do processamento ao vivo.
    private func opener(_ e: Entry) -> (stems: Bool, open: () throws -> MusicPCMSource) {
        let p = prefs, url = e.url
        if p.karaoke.on, !p.hifi, let s = StemCache.find(e.item.id) { let g = p.karaoke.guide; return (true, { try StemMixSource(s, instrumental: 1, vocals: g) }) }
        return (false, { try MusicDecoder.open(url) })
    }
    private func request(_ e: Entry, _ info: TrackInfo) -> MusicTrackRequest {
        let p = prefs, g: Float = p.hifi || p.gain == .off ? 1 : info.rg.factor(album: p.gain == .album)
        let r = MusicTrackRequest(key: UUID(), open: opener(e).open, gain: g)
        if requests.count > 40 { requests = requests.filter { $0.key == activeRequest } }
        requests[r.key] = e.key
        return r
    }

    private func load(at i: Int, seconds: Double, play: Bool) {
        guard queue.indices.contains(i) else { return }
        let e = queue[i], changed = current?.key != e.key
        index = i; current = e; loaded = false; loading = play
        if changed { heard = 0; counted = false; loopA = nil; loopB = nil }
        duration = store.track(for: e.item).duration
        clock.position = seconds
        refreshTitle()
        loadTask?.cancel(); nextTask?.cancel(); pauseTask?.cancel()
        wire()
        loadTask = Task {
            do {
                let info = await store.ensure(e.item)
                guard !Task.isCancelled else { return }
                try activate()
                let fileRate = info.tech.sampleRate > 0 ? info.tech.sampleRate : 44100
                let g = try prepareGraph(fileRate: fileRate)
                let r = request(e, info)
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    g.core.stream.load(r, at: seconds) { if let x = $0 { c.resume(throwing: x) } else { c.resume() } }
                }
                guard !Task.isCancelled else { return }
                activeRequest = r.key; loaded = true; failures = 0
                stemsActive = opener(e).stems
                apply(prefs)
                if play { try g.start(); playing = true; startTimer() } else { playing = false }
                loading = false
                tick(); scheduleNext(); updateNowPlaying(); save()
                if changed { LyricsService.shared.autoFetch(e.item) }
            } catch {
                guard !Task.isCancelled else { return }
                loading = false; failures += 1
                store.library.error = L("Não foi possível tocar esta faixa") + ": \(e.item.originalName)\n" + error.localizedDescription
                // Pula para a próxima, sem girar em falso quando nada toca.
                if play, failures < min(5, queue.count), let n = following(manual: true), n != i { load(at: n, seconds: 0, play: true) }
                else { playing = false; timer?.invalidate(); timer = nil; await graph?.pause(); updateNowPlaying() }
            }
        }
    }

    private func activate() throws {
        let s = AVAudioSession.sharedInstance()
        if s.category != .playback { try s.setCategory(.playback, mode: .default, policy: .longFormAudio) }
        try s.setActive(true)
    }
    private func prepareGraph(fileRate: Double) throws -> MusicGraph {
        let s = AVAudioSession.sharedInstance(), hifi = prefs.hifi
        if hifi, abs(s.sampleRate - fileRate) > 1 { try? s.setPreferredSampleRate(fileRate) }
        let rate = hifi ? fileRate : (s.sampleRate > 0 ? s.sampleRate : 48000)
        rates = (fileRate, rate, s.sampleRate)
        if let g = graph, g.hifi == hifi, g.core.rate == rate { return g }
        graph?.close()
        let g = try MusicGraph(rate: rate, hifi: hifi)
        g.set(tempo: prefs.tempo, semitones: prefs.semitones)
        graph = g
        return g
    }
    /// Refaz o grafo e continua de onde estava (troca de saída, Hi-Fi, reinício do serviço de áudio).
    private func reload(fresh: Bool) {
        guard current != nil else { return }
        if fresh { graph?.close(); graph = nil }
        load(at: index, seconds: position, play: playing || loading)
    }

    private func scheduleNext() {
        nextTask?.cancel()
        guard loaded, let g = graph else { return }
        guard prefs.gapless || prefs.crossfade > 0, let n = following(manual: false), queue.indices.contains(n), loopB == nil else { g.core.stream.setNext(nil); return }
        let e = queue[n]
        nextTask = Task {
            let info = await store.ensure(e.item)
            guard !Task.isCancelled else { return }
            // No Hi-Fi cada taxa tem o seu grafo: a troca acontece no fim da faixa.
            if g.hifi, info.tech.sampleRate != g.core.rate { g.core.stream.setNext(nil); return }
            g.core.stream.setNext(request(e, info))
        }
    }

    private var applied: MusicPrefs?
    private func apply(_ p: MusicPrefs) {
        let old = applied ?? p
        applied = p
        guard let g = graph else { return }
        var d = p.dsp
        if stemsActive { d.karaoke.on = false }
        g.core.apply(d)
        g.core.stream.gapless = p.gapless; g.core.stream.crossfade = p.hifi ? 0 : p.crossfade
        g.set(tempo: p.tempo, semitones: p.semitones)
        guard loaded, let e = current else { return }
        let stems = StemCache.find(e.item.id) != nil
        // O valor publicado chega antes de gravado: recarrega no próximo ciclo.
        if p.hifi != old.hifi || p.gain != old.gain || (stems && (p.karaoke.on != old.karaoke.on || p.karaoke.guide != old.karaoke.guide)) {
            Task { @MainActor in self.reload(fresh: false) }
        } else if p.gapless != old.gapless || p.crossfade != old.crossfade { Task { @MainActor in self.scheduleNext() } }
        if p.tempo != old.tempo { Task { @MainActor in self.updateNowPlaying() } }
    }
    /// Chamado quando a separação de alta precisão termina ou é apagada.
    func stemsChanged(_ id: UUID) { if current?.id == id, prefs.karaoke.on { reload(fresh: false) } }

    // MARK: Relógio

    private func startTimer() {
        timer?.invalidate(); lastTick = Date()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func tick() {
        guard loaded, let g = graph else { return }
        let s = g.core.stream.state(), now = Date()
        if let k = s.key, k != activeRequest, let entryKey = requests[k], let i = queue.firstIndex(where: { $0.key == entryKey }) {
            // O fluxo já emendou a próxima.
            let same = queue[i].key == current?.key
            activeRequest = k; index = i; current = queue[i]
            heard = 0; counted = false; loopA = nil; loopB = nil
            let stems = opener(queue[i]).stems
            if stems != stemsActive { stemsActive = stems; apply(prefs) }
            refreshTitle(); scheduleNext(); save()
            if !same { LyricsService.shared.autoFetch(queue[i].item) }
            duration = s.duration; clock.position = s.position; updateNowPlaying()
        }
        if s.duration > 0, abs(s.duration - duration) > 0.01 { duration = s.duration; updateNowPlaying() }
        if s.sourceRate > 0, rates.file != s.sourceRate { rates.file = s.sourceRate }
        if nextReady != s.nextReady { nextReady = s.nextReady }
        // O que se ouve está atrasado pelo karaokê e pela saída (Bluetooth).
        let late = playing ? g.core.latency + AVAudioSession.sharedInstance().outputLatency : 0
        let p = max(0, s.position - late)
        if abs(p - clock.position) > 0.001 { clock.position = p }
        if playing { heard += min(1, now.timeIntervalSince(lastTick)) }
        lastTick = now
        if !counted, let c = current, heard >= 30 || (duration > 0 && heard >= duration / 2) { counted = true; store.played(c.id) }
        if let a = loopA, let b = loopB, s.position >= b { g.core.stream.seek(to: a) }
        sinceSave += 1
        if sinceSave >= 100 { sinceSave = 0; save() }
        if let e = s.error, s.ended { store.library.error = L("Não foi possível tocar esta faixa") + "\n" + e }
        if s.ended, playing {
            if let n = following(manual: false) { load(at: n, seconds: 0, play: true) }
            else { pause(); load(at: 0, seconds: 0, play: false) }
        }
    }
    func spectrum(_ bars: Int) -> [Float] { playing ? (graph?.core.spectrum(bars: bars) ?? []) : [] }

    // MARK: Estado guardado

    private func save() {
        guard self === MusicQueue.shared else { return }
        let order = original.compactMap { k in queue.first { $0.key == k }?.item.id }
        store.queueState.value = MusicQueueState(items: queue.map(\.item.id), original: order, index: index, position: position)
    }
    private func restore() {
        let s = store.queueState.value
        var kept: [Entry] = [], at = 0
        for (i, id) in s.items.enumerated() { if let item = store.library.item(id) { if i <= s.index { at = kept.count }; kept.append(entry(item)) } }
        guard !kept.isEmpty else { return }
        queue = kept; index = min(at, kept.count - 1)
        var pool = kept
        original = s.original.compactMap { id in pool.firstIndex { $0.item.id == id }.map { pool.remove(at: $0).key } } + pool.map(\.key)
        current = queue[index]
        duration = store.track(for: queue[index].item).duration
        clock.position = s.position
        refreshTitle()
    }

    // MARK: Sistema

    private func refreshTitle() {
        guard let c = current else { return }
        let t = store.track(for: c.item), a: String? = t.artist.isEmpty ? nil : t.artist
        if t.title != title || a != artist { title = t.title; artist = a; updateNowPlaying() }
    }

    private func wire() {
        guard !wired else { return }
        wired = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ f: @escaping @MainActor () -> Void) { cmd.addTarget { _ in Task { @MainActor in f() }; return .success } }
        on(c.playCommand) { [weak self] in try? self?.resume() }
        on(c.pauseCommand) { [weak self] in self?.pause() }
        on(c.togglePlayPauseCommand) { [weak self] in try? self?.toggle() }
        on(c.nextTrackCommand) { [weak self] in self?.next() }
        on(c.previousTrackCommand) { [weak self] in self?.previous() }
        on(c.stopCommand) { [weak self] in self?.pause() }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: t) }
            return .success
        }
        let nc = NotificationCenter.default
        nc.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] n in
            guard let self, let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began { if self.playing { self.interrupted = true; self.pause() } }
            else if self.interrupted {
                self.interrupted = false
                let opt = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if opt.contains(.shouldResume) { try? self.resume() }
            }
        }.store(in: &bag)
        nc.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] n in
            guard let self, let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return }
            // Fone retirado: pausa em vez de sair pelo alto-falante.
            if AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { self.pause() }
        }.store(in: &bag)
        nc.publisher(for: AVAudioSession.mediaServicesWereResetNotification).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reload(fresh: true) }.store(in: &bag)
        nc.publisher(for: .AVAudioEngineConfigurationChange).receive(on: DispatchQueue.main).sink { [weak self] n in
            guard let self, let g = self.graph, n.object as? AVAudioEngine === g.engine, self.loaded else { return }
            self.reload(fresh: AVAudioSession.sharedInstance().sampleRate != self.rates.hardware || !g.engine.isRunning)
        }.store(in: &bag)
    }

    private var artwork: (key: String, art: MPMediaItemArtwork)?
    private func updateNowPlaying() {
        guard wired, let c = current else { return }
        let t = store.track(for: c.item)
        var i: [String: Any] = [MPMediaItemPropertyTitle: t.title, MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
                                MPNowPlayingInfoPropertyPlaybackRate: playing ? prefs.tempo : 0, MPNowPlayingInfoPropertyDefaultPlaybackRate: 1,
                                MPNowPlayingInfoPropertyPlaybackQueueIndex: index, MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count,
                                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue]
        if !t.artist.isEmpty { i[MPMediaItemPropertyArtist] = t.artist }
        if !t.album.isEmpty { i[MPMediaItemPropertyAlbumTitle] = t.album }
        if let k = t.cover {
            if artwork?.key == k { i[MPMediaItemPropertyArtwork] = artwork?.art }
            else {
                Task {
                    guard let img = await store.cover(k, small: false), self.track?.cover == k else { return }
                    self.artwork = (k, MPMediaItemArtwork(boundsSize: img.size) { _ in img })
                    self.updateNowPlaying()
                }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = i
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
    }
}

/// Canais separados, guardados em Caches (o sistema pode limpar).
enum StemCache {
    static var root: URL { URL.cachesDirectory.appendingPathComponent("MusicStems", isDirectory: true) }
    static func dir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private struct Meta: Codable { let rate: Double, length: Int64; var parts: [StemPart]?; var neural: Bool? }
    static func find(_ id: UUID) -> VocalStems? {
        let d = dir(id)
        guard let data = try? Data(contentsOf: d.appendingPathComponent("ok.json")), let m = try? JSONDecoder().decode(Meta.self, from: data) else { return nil }
        var s = VocalStems(instrumental: d.appendingPathComponent("instrumental.caf"), vocals: d.appendingPathComponent("voz.caf"), sampleRate: m.rate, length: m.length, neural: m.neural ?? false)
        for p in m.parts ?? [] { let u = d.appendingPathComponent(p.rawValue + ".caf"); if FileManager.default.fileExists(atPath: u.path) { s.parts[p] = u } }
        return FileManager.default.fileExists(atPath: s.instrumental.path) && FileManager.default.fileExists(atPath: s.vocals.path) ? s : nil
    }
    static func remove(_ id: UUID) { try? FileManager.default.removeItem(at: dir(id)) }
    /// Separa (ou refaz) e guarda. Fica com no máximo 6 faixas em cache.
    static func make(_ id: UUID, from url: URL, params: KaraokeParams, four: Bool = false, neural: Bool = false, progress: @escaping @Sendable (Double) -> Void) async throws -> VocalStems {
        let job = Task.detached(priority: .userInitiated) { () throws -> VocalStems in
            // Trabalha ao lado: refazer não atrapalha quem está tocando os canais atuais.
            let tmp = root.appendingPathComponent(UUID().uuidString), d = dir(id)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let s = try VocalSeparator.separate(url, into: tmp, params: params, four: four, neural: neural, progress: progress)
            try JSONEncoder().encode(Meta(rate: s.sampleRate, length: s.length, parts: Array(s.parts.keys), neural: s.neural)).write(to: tmp.appendingPathComponent("ok.json"))
            try? FileManager.default.removeItem(at: d)
            try FileManager.default.moveItem(at: tmp, to: d)
            let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            for old in all.sorted(by: { date($0) > date($1) }).dropFirst(6) { try? FileManager.default.removeItem(at: old) }
            guard var r = find(id) else { throw MusicFormatError.empty }
            r.problem = s.problem
            return r
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }
}
/// Instrumental + voz guia como uma faixa só.
final class StemMixSource: MusicPCMSource {
    private let i: AudioFileSource, v: AudioFileSource, gi: Float, gv: Float
    private let a = MusicFloats(8192), b = MusicFloats(8192)
    let sampleRate: Double, length: Int64, channels = 2
    init(_ s: VocalStems, instrumental: Float, vocals: Float) throws {
        i = try AudioFileSource(url: s.instrumental); v = try AudioFileSource(url: s.vocals)
        gi = instrumental; gv = vocals; sampleRate = i.sampleRate; length = i.length
    }
    func seek(to f: Int64) throws { try i.seek(to: f); try v.seek(to: f) }
    func read(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int) throws -> Int {
        let n = try i.read(l, r, count: min(count, 8192))
        guard n > 0, gv > 0 else { return n }
        // Os dois arquivos têm o mesmo tamanho, mas a leitura pode vir em pedaços.
        var got = 0
        while got < n { let k = try v.read(a.p + got, b.p + got, count: n - got); if k == 0 { break }; got += k }
        for k in 0..<got { l[k] = l[k] * gi + a.p[k] * gv; r[k] = r[k] * gi + b.p[k] * gv }
        return n
    }
}
