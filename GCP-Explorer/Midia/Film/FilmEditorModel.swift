import AVFoundation
import Combine
import SwiftUI

/// Tempo do player separado do projeto, para a agulha andar sem redesenhar os painéis.
@MainActor
final class FilmClock: ObservableObject {
    @Published var time = 0.0
    @Published var playing = false
}

struct FilmSummary: Identifiable, Equatable {
    let id: UUID
    var name: String
    var modified: Date
    var clips: Int
    var seconds: Double
    var cover: UUID?
}

@MainActor
final class FilmEditor: ObservableObject {
    enum Tool { case select, frame, draw }
    let library: MediaLibrary
    let clock = FilmClock()
    let player = AVPlayer()
    @Published private(set) var project: FilmProject
    /// Clipes, áudios e elementos selecionados (ids únicos entre si).
    @Published var selection: Set<UUID> = []
    @Published var multiple = false
    @Published var tool = Tool.select { didSet { if tool == .draw { pause() } } }
    /// Mover ou redimensionar na prévia cria quadro-chave sozinho (ligado por padrão, como no computador).
    @Published var autoKey = UserDefaults.standard.object(forKey: "film.autoKey") as? Bool ?? true { didSet { UserDefaults.standard.set(autoKey, forKey: "film.autoKey") } }
    /// Um campo de texto está com o teclado: atalhos de uma tecla ficam desligados.
    @Published var typing = false
    @Published var brush = (color: "#ff3b30", width: 0.012, marker: false)
    @Published private(set) var building = false
    @Published private(set) var missing: [String] = []
    @Published private(set) var problem: String?
    @Published private(set) var projects: [FilmSummary] = []
    @Published private(set) var recording = false
    @Published private(set) var recordLevel = 0.0

    private var undoStack: [FilmProject] = [], redoStack: [FilmProject] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var before: FilmProject?
    private var film: BuiltFilm?
    private var builtStructure = ""
    private var buildTask: Task<Void, Never>?, mixTask: Task<Void, Never>?, saveTask: Task<Void, Never>?, refreshTask: Task<Void, Never>?
    private var observer: Any?, watchers: Set<AnyCancellable> = []
    private var seekTarget: Double?, seeking = false, lastSaved: FilmProject?
    private var recorder: AVAudioRecorder?, recordStart = 0.0
    private var folder: URL { library.dataFile("Films") }

    init(library: MediaLibrary) {
        self.library = library
        project = library.film
        project.normalize { library.item($0) }
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main).sink { [weak self] s in
            guard let self else { return }
            let on = s != .paused
            if clock.playing != on { clock.playing = on }
            UIApplication.shared.isIdleTimerDisabled = on
        }.store(in: &watchers)
        library.$film.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in guard let self else { return }; external(self.library.film) }.store(in: &watchers)
        NotificationCenter.default.publisher(for: .gcpFlush).sink { [weak self] _ in self?.saveNow() }.store(in: &watchers)
        refreshProjects()
    }
    deinit { if let observer { player.removeTimeObserver(observer) } }

    // MARK: Edição

    var total: Double { project.total }
    var slots: [FilmProject.Slot] { project.layout() }
    var selectedClips: [FilmClip] { project.clips.filter { selection.contains($0.id) } }
    var clip: FilmClip? { let c = selectedClips; return c.count == 1 && selection.count == 1 ? c[0] : nil }
    var audio: FilmAudio? { selection.count == 1 ? project.audio.first { selection.contains($0.id) } : nil }
    var overlay: FilmOverlay? { selection.count == 1 ? project.overlays.first { selection.contains($0.id) } : nil }

    /// Trilha apagada no editor não pode voltar pelo campo antigo `soundtrack`.
    private func tidy(_ p: inout FilmProject, since old: FilmProject) {
        if let id = p.soundtrack, id == old.soundtrack, old.audio.contains(where: { $0.mediaID == id }), !p.audio.contains(where: { $0.mediaID == id }) { p.soundtrack = nil }
        p.normalize { library.item($0) }
    }
    /// Alteração com Desfazer.
    func commit(_ change: (inout FilmProject) -> Void) {
        var p = project
        change(&p)
        tidy(&p, since: project)
        guard p != project else { return }
        endLive()
        push(project)
        set(p)
    }
    /// Alteração contínua (arrastar, deslizante): um só Desfazer; a linha do tempo é remontada no fim.
    func live(_ change: (inout FilmProject) -> Void) {
        if before == nil { before = project }
        var p = project
        change(&p)
        guard p != project else { return }
        project = p
        updateScene()
    }
    func endLive() {
        guard let old = before else { return }
        before = nil
        var p = project
        tidy(&p, since: old)
        guard p != old else { return }
        push(old)
        set(p)
    }
    /// Volta ao estado anterior ao gesto (arrasto cancelado).
    func cancelLive() { if let b = before { before = nil; project = b; updateScene() } }
    private func push(_ p: FilmProject) {
        undoStack.append(p); if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
        canUndo = true; canRedo = false
    }
    private func set(_ p: FilmProject) {
        project = p
        let ids = Set(p.clips.map(\.id)).union(p.audio.map(\.id)).union(p.overlays.map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        changed()
    }
    func undo() { endLive(); guard let p = undoStack.popLast() else { return }; redoStack.append(project); set(p); canUndo = !undoStack.isEmpty; canRedo = true }
    func redo() { endLive(); guard let p = redoStack.popLast() else { return }; undoStack.append(project); set(p); canRedo = !redoStack.isEmpty; canUndo = true }

    private func changed() {
        project.modified = Date()
        scheduleSave()
        if FilmEngine.structure(project) != builtStructure || film == nil { rebuild() } else { updateScene(); remix() }
        if clock.time > total { seek(total) }
    }
    private func updateScene() {
        guard let film, FilmEngine.structure(project) == builtStructure else { return }
        var s = FilmEngine.scene(project, library: library, transforms: film.box.scene.transforms)
        s.accent = film.box.scene.accent; s.photoSide = film.box.scene.photoSide
        film.box.scene = s
        guard !clock.playing, refreshTask == nil else { return }
        // parado: pede ao player para repintar o quadro atual
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard let self else { return }
            refreshTask = nil
            if let item = player.currentItem, let f = self.film { item.videoComposition = f.video.copy() as? AVVideoComposition }
        }
    }
    private func remix() {
        mixTask?.cancel()
        mixTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, let f = film else { return }
            do {
                let item = player.currentItem
                item?.audioMix = try await FilmEngine.remix(f, project: project, wait: false)
                // com a análise da fala pronta, refina a redução da música
                let fine = try await FilmEngine.remix(f, project: project, wait: true)
                if !Task.isCancelled, item === player.currentItem { item?.audioMix = fine }
            } catch {}
        }
    }

    private var previewSize: CGSize { project.format.output(UIDevice.current.userInterfaceIdiom == .pad ? 720 : 540) }
    func rebuild() {
        buildTask?.cancel()
        guard !project.clips.isEmpty else {
            film = nil; builtStructure = ""; missing = []; problem = nil; building = false
            player.pause(); player.replaceCurrentItem(with: nil); clock.time = 0
            return
        }
        building = true
        buildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            let wanted = project, was = clock.playing, structure = FilmEngine.structure(wanted)
            do {
                let f = try await FilmEngine.make(wanted, library: library, size: previewSize)
                try Task.checkCancellation()
                f.box.scene.photoSide = 1440
                let item = AVPlayerItem(asset: f.timeline)
                item.videoComposition = f.video; item.audioMix = f.audio; item.audioTimePitchAlgorithm = .spectral
                film = f; builtStructure = structure; missing = f.missing; problem = nil
                player.replaceCurrentItem(with: item)
                seeking = false; seekTarget = nil
                let at = min(clock.time, f.box.scene.total)
                await item.seek(to: FilmEngine.time(at), toleranceBefore: .zero, toleranceAfter: .zero)
                if !Task.isCancelled {
                    building = false
                    if was { player.play() }
                    updateScene(); remix()
                }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { problem = error.localizedDescription; building = false }
            }
        }
    }

    /// Cor de destaque do tema do app nos textos dos clipes.
    func setAccent(_ css: String) { film?.box.scene.accent = css }

    // MARK: Transporte

    private func tick(_ t: Double) {
        guard t.isFinite, clock.playing, !seeking else { return }
        clock.time = min(t, total)
    }
    func toggle() { clock.playing ? pause() : play() }
    func play() {
        guard player.currentItem != nil else { return }
        NotificationCenter.default.post(name: .gcpPauseMusic, object: nil)
        do { try AVAudioSession.sharedInstance().setCategory(recording ? .playAndRecord : .playback, mode: .moviePlayback); try AVAudioSession.sharedInstance().setActive(true) } catch { library.error = error.localizedDescription }
        if clock.time >= total - 0.05 { seek(0) }
        player.play()
    }
    func pause() { player.pause() }
    func seek(_ t: Double) {
        let v = min(max(0, t), max(0, total))
        clock.time = v
        seekTarget = v
        chase()
    }
    private func chase() {
        guard !seeking, let t = seekTarget, let item = player.currentItem else { return }
        seekTarget = nil; seeking = true
        // no fim exato não há quadro: mostra o último
        let at = min(t, max(0, total - 1.0 / 30))
        item.seek(to: FilmEngine.time(at), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in guard let self else { return }; self.seeking = false; self.chase() }
        }
    }
    func step(_ frames: Double) { pause(); seek(((clock.time * 30).rounded() + frames) / 30) }
    func jump(_ direction: Int) {
        let edges = [0] + slots.map(\.visibleStart) + [total], t = clock.time
        if direction > 0 { seek(edges.filter { $0 > t + 0.02 }.min() ?? total) } else { seek(edges.filter { $0 < t - 0.02 }.max() ?? 0) }
    }

    // MARK: Operações

    func select(_ id: UUID, add: Bool? = nil) {
        if add ?? multiple { if selection.contains(id) { selection.remove(id) } else { selection.insert(id) } } else { selection = [id] }
    }
    func selectAll() { selection = Set(project.clips.map(\.id)).union(project.audio.map(\.id)).union(project.overlays.map(\.id)) }

    func split() {
        let t = clock.time
        // um áudio selecionado sob a agulha é cortado; senão, o clipe
        if let a = audio {
            guard t > a.start + 0.1, t < a.end - 0.1 else { Busy.shared.say(L("Coloque a agulha no meio de um clipe para dividir.")); return }
            commit { p in
                guard let i = p.audio.firstIndex(where: { $0.id == a.id }) else { return }
                var b = a
                b.id = UUID(); b.start = t; b.offset = a.offset + t - a.start; b.length = a.end - t; b.fadeIn = 0
                p.audio[i].length = t - a.start; p.audio[i].fadeOut = 0
                p.audio.insert(b, at: i + 1)
            }
            return
        }
        var made: UUID?
        commit { p in if let i = p.split(at: t) { made = p.clips[i].id } }
        if let made { selection = [made] } else { Busy.shared.say(L("Coloque a agulha no meio de um clipe para dividir.")) }
    }
    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let ids = selection
        commit { p in
            p.clips.removeAll { ids.contains($0.id) }; p.audio.removeAll { ids.contains($0.id) }; p.overlays.removeAll { ids.contains($0.id) }
        }
        selection = []
    }
    func duplicateSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        var new: Set<UUID> = []
        commit { p in
            var clips: [FilmClip] = []
            let last = p.clips.lastIndex { ids.contains($0.id) }
            for var c in p.clips where ids.contains(c.id) { c.id = UUID(); new.insert(c.id); clips.append(c) }
            if let last { p.clips.insert(contentsOf: clips, at: last + 1) }
            for var a in p.audio where ids.contains(a.id) { a.id = UUID(); a.start = a.end; new.insert(a.id); p.audio.append(a) }
            for var o in p.overlays where ids.contains(o.id) { o.id = UUID(); if o.kind != .frame, o.kind != .progress { o.x += 0.04; o.y += 0.04; for i in o.kf.indices { o.kf[i].x += 0.04; o.kf[i].y += 0.04 } }; new.insert(o.id); p.overlays.append(o) }
        }
        selection = new
    }
    func moveClip(_ id: UUID, by d: Int) {
        commit { p in
            guard let i = p.clips.firstIndex(where: { $0.id == id }), p.clips.indices.contains(i + d) else { return }
            p.clips.swapAt(i, i + d)
        }
    }
    func edit(clip id: UUID, live isLive: Bool = false, _ f: (inout FilmClip) -> Void) {
        let change: (inout FilmProject) -> Void = { p in if let i = p.clips.firstIndex(where: { $0.id == id }) { f(&p.clips[i]) } }
        isLive ? live(change) : commit(change)
    }
    func edit(audio id: UUID, live isLive: Bool = false, _ f: (inout FilmAudio) -> Void) {
        let change: (inout FilmProject) -> Void = { p in if let i = p.audio.firstIndex(where: { $0.id == id }) { f(&p.audio[i]) } }
        isLive ? live(change) : commit(change)
    }
    func edit(overlay id: UUID, live isLive: Bool = false, _ f: (inout FilmOverlay) -> Void) {
        let change: (inout FilmProject) -> Void = { p in if let i = p.overlays.firstIndex(where: { $0.id == id }) { f(&p.overlays[i]) } }
        isLive ? live(change) : commit(change)
    }

    func add(items: [MediaItem], atPlayhead: Bool = false) {
        Busy.shared.run(L("Adicionando ao filme…")) { [self] in
            let p = try await FilmProject.pieces(items: items, library: library)
            let t = clock.time
            commit { f in
                if atPlayhead, !p.clips.isEmpty, let i = FilmProject.clipIndex(at: t, f.layout()) {
                    let s = f.layout()[i], after = t - s.start > s.length / 2
                    f.clips.insert(contentsOf: p.clips, at: after ? i + 1 : i); f.append([], p.audio)
                } else { f.append(p.clips, p.audio) }
            }
            if let c = p.clips.first { selection = [c.id] } else if let a = project.audio.last, !p.audio.isEmpty { selection = [a.id] }
            if !p.failures.isEmpty { library.error = p.failures.joined(separator: "\n") }
            else { Busy.shared.say(L("{0} adicionado(s) ao filme", p.clips.count + p.audio.count)) }
        }
    }
    func add(_ o: FilmOverlay) {
        var o = o
        o.start = min(clock.time, max(0, total - 0.5))
        if total > 0, !o.whole { o.len = max(0.5, min(o.len, max(1, total - o.start))) }
        commit { $0.overlays.append(o) }
        selection = [o.id]
        // já aparece inteiro na prévia parada
        if !clock.playing, o.inDur > 0, !o.whole { seek(min(o.start + min(o.inDur, o.len / 2) + 0.05, total)) }
    }
    func addTitle(_ c: FilmClip) {
        commit { p in
            var c = c
            c.transition = FilmTransition(type: "none", dur: FilmTheme.named(p.theme).dur)
            if let i = FilmProject.clipIndex(at: clock.time, p.layout()), c.text?.style != "credits" {
                let s = p.layout()[i]
                p.clips.insert(c, at: clock.time - s.start > s.length / 2 ? i + 1 : i)
            } else { p.clips.append(c) }
        }
        selection = [c.id]
        if let s = slots.first(where: { $0.clip.id == c.id }) { seek(s.start + min(1.8, s.length / 2)) }
    }
    func addSound(_ id: String, name: String, music: Bool) {
        Busy.shared.run(L("Criando o som…")) { [self] in
            let full = music ? "\(id):\(Int(min(600, max(10, (total + 2).rounded(.up)))))" : id
            _ = try await FilmSoundBank.url(for: full)
            var a = FilmAudio(kind: music ? .music : .sfx, sound: full, name: L(name), duration: FilmSoundBank.duration(full), start: music ? 0 : clock.time)
            commit { p in if music { p.fit(&a) }; p.audio.append(a) }
            selection = [a.id]
            Busy.shared.say(L("\"{0}\" adicionado", L(name)))
        }
    }
    func addClickSounds(_ o: FilmOverlay) {
        Busy.shared.run(L("Criando o som…")) { [self] in
            _ = try await FilmSoundBank.url(for: "sfx:click")
            let at = o.clicks.flatMap { o.click == "double" ? [$0, $0 + 0.22] : [$0] }
            commit { p in for c in at { p.audio.append(FilmAudio(kind: .sfx, sound: "sfx:click", name: L("Clique"), duration: FilmSoundBank.duration("sfx:click"), start: o.start + c)) } }
            Busy.shared.say(L("Som de clique adicionado em {0} ponto(s)", at.count))
        }
    }
    func addMarker() {
        let t = clock.time
        guard total > 0, !project.markers.contains(where: { abs($0.t - t) < 0.05 }) else { return }
        commit { p in
            let n = p.markers.filter { $0.name != "♪" }.count
            p.markers.append(FilmMarker(t: t, name: L("Marcador {0}", n + 1), color: FilmMarker.colors[n % FilmMarker.colors.count])); p.markers.sort { $0.t < $1.t }
        }
        Busy.shared.say(L("Marcador em {0}", FilmMath.time(t)))
    }
    /// Automação demorada sobre uma cópia do projeto; entra como um só Desfazer.
    func automate(_ title: String, _ work: @escaping @MainActor (inout FilmProject) async throws -> String?) {
        pause()
        Busy.shared.run(title) { [self] in
            var p = project
            let start = project, message = try await work(&p)
            guard project == start else { throw FilmFailure.message(L("O filme mudou durante a análise. Tente de novo.")) }
            commit { $0 = p }
            if let message { Busy.shared.say(message) }
        }
    }
    func snapshot() {
        Busy.shared.run(L("Salvar quadro como foto")) { [self] in
            let f = try await FilmEngine.make(project, library: library, size: project.format.output(1080)), img = try await FilmEngine.snapshot(f, at: clock.time)
            let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: url) }
            guard let d = UIImage(cgImage: img).pngData() else { throw MediaFailure.noImage }
            try d.write(to: url)
            _ = try library.addExport(url, name: "\(displayName) \(FilmMath.time(clock.time).replacingOccurrences(of: ":", with: "."))" + ".png")
            Busy.shared.say(L("Quadro salvo"))
        }
    }

    // MARK: Narração

    func startNarration() {
        guard !recording, !project.clips.isEmpty else { return }
        pause()
        Task {
            guard await AVAudioApplication.requestRecordPermission() else { library.error = L("Permita o uso do microfone em Ajustes para gravar a narração."); return }
            do {
                let s = AVAudioSession.sharedInstance()
                NotificationCenter.default.post(name: .gcpPauseMusic, object: nil)
                try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth]); try s.setActive(true)
                let url = URL.temporaryDirectory.appendingPathComponent("narracao-\(UUID().uuidString).m4a")
                let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000])
                r.isMeteringEnabled = true
                guard r.record() else { throw FilmFailure.message(L("Não foi possível iniciar a gravação.")) }
                recorder = r; recordStart = clock.time; recording = true
                // prévia muda, para o som do filme não vazar no microfone
                player.isMuted = true
                if clock.time < total - 0.1 { player.play() }
                while recording {
                    try? await Task.sleep(for: .milliseconds(60))
                    r.updateMeters()
                    recordLevel = pow(10, Double(r.averagePower(forChannel: 0)) / 30)
                    if clock.time >= total - 0.04 { stopNarration() }
                }
            } catch { player.isMuted = false; recording = false; library.error = error.localizedDescription }
        }
    }
    func stopNarration() {
        guard recording, let r = recorder else { return }
        recording = false; recorder = nil
        let seconds = r.currentTime
        r.stop(); pause(); player.isMuted = false; recordLevel = 0
        defer { try? FileManager.default.removeItem(at: r.url) }
        guard seconds > 0.3 else { return }
        do {
            let item = try library.addExport(r.url, name: L("Narração") + " " + Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: ".") + ".m4a")
            let a = FilmAudio(kind: .voice, mediaID: item.id, name: L("Narração"), duration: seconds, start: recordStart)
            commit { $0.audio.append(a) }
            selection = [a.id]
            Busy.shared.say(L("Narração adicionada na posição da agulha"))
        } catch { library.error = error.localizedDescription }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    // MARK: Projetos

    var displayName: String { project.name.isEmpty ? L("Meu filme") : project.name }
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in try? await Task.sleep(for: .milliseconds(600)); if !Task.isCancelled { self?.saveNow() } }
    }
    func saveNow() {
        saveTask?.cancel()
        guard library.film != project else { return }
        lastSaved = project
        library.save(project)
        writeFile(project)
    }
    private func writeFile(_ p: FilmProject) {
        guard !p.clips.isEmpty || !p.audio.isEmpty || !p.overlays.isEmpty || !p.name.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(p).write(to: folder.appendingPathComponent(p.id.uuidString + ".json"), options: .atomic)
            index(p)
        } catch { library.error = error.localizedDescription }
    }
    private func index(_ p: FilmProject) {
        projects.removeAll { $0.id == p.id }
        projects.append(Self.brief(p)); projects.sort { $0.modified > $1.modified }
    }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }
    private func read(_ id: UUID) throws -> FilmProject { try JSONDecoder().decode(FilmProject.self, from: Data(contentsOf: file(id))) }
    func refreshProjects() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        Task {
            let list = await Task.detached { files.filter { $0.pathExtension == "json" }.compactMap { u in (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(FilmProject.self, from: $0) }.map { FilmEditor.brief($0) } } }.value
            projects = list.sorted { $0.modified > $1.modified }
        }
    }
    nonisolated private static func brief(_ p: FilmProject) -> FilmSummary {
        FilmSummary(id: p.id, name: p.name, modified: p.modified, clips: p.clips.count, seconds: p.total, cover: p.clips.first { $0.kind != .title }?.mediaID)
    }
    private func switchTo(_ p: FilmProject) {
        pause(); endLive()
        undoStack = []; redoStack = []; canUndo = false; canRedo = false
        selection = []; clock.time = 0; film = nil; builtStructure = ""
        project = p
        project.normalize { library.item($0) }
        lastSaved = project; library.save(project)
        rebuild()
    }
    func open(_ id: UUID) {
        guard id != project.id else { return }
        saveNow()
        do { switchTo(try read(id)) } catch { library.error = error.localizedDescription }
    }
    func newProject() {
        saveNow()
        var p = FilmProject()
        p.modified = Date(); p.format = project.format
        switchTo(p)
    }
    /// Abre um filme criado agora (Filme mágico) sem perder o atual, que continua na lista.
    func adopt(_ p: FilmProject) { saveNow(); switchTo(p); writeFile(p) }
    func rename(_ id: UUID, to name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if id == project.id { commit { $0.name = name }; saveNow(); return }
        do { var p = try read(id); p.name = name; writeFile(p) } catch { library.error = error.localizedDescription }
    }
    func duplicate(_ id: UUID) {
        if id == project.id { saveNow() }
        do {
            var p = id == project.id ? project : try read(id)
            p.id = UUID(); p.modified = Date(); p.name = L("{0} (cópia)", p.name.isEmpty ? L("Meu filme") : p.name)
            writeFile(p)
        } catch { library.error = error.localizedDescription }
    }
    func delete(_ id: UUID) {
        do { if FileManager.default.fileExists(atPath: file(id).path) { try FileManager.default.removeItem(at: file(id)) } } catch { library.error = error.localizedDescription; return }
        projects.removeAll { $0.id == id }
        guard id == project.id else { return }
        saveTask?.cancel()
        if let next = projects.first, let p = try? read(next.id) { switchTo(p) } else { switchTo(FilmProject()) }
    }
    /// Outra tela mudou o filme (ex.: Adicionar ao projeto). O aviso chega depois, por isso vale o filme atual da biblioteca, não o valor avisado.
    private func external(_ f: FilmProject) {
        guard f != lastSaved, f != project else { return }
        var p = f
        p.normalize { library.item($0) }
        guard p != project else { return }
        if p.id == project.id { push(project); set(p) } else { if !project.clips.isEmpty { writeFile(project) }; switchTo(p) }
    }
}
