import AVFoundation
import SwiftUI

/// Um player por canal, sincronizados, com volume independente ao vivo.
@MainActor
final class StemMixer: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var position = 0.0
    private(set) var duration = 0.0
    private let engine = AVAudioEngine()
    private var tracks: [(id: String, node: AVAudioPlayerNode, file: AVAudioFile)] = []
    private var base = 0.0
    private var timer: Timer?
    private var token = 0

    func open(_ list: [(id: String, url: URL)]) throws {
        stop()
        for t in tracks { engine.detach(t.node) }
        tracks = []
        for c in list {
            let f = try AVAudioFile(forReading: c.url), n = AVAudioPlayerNode()
            engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: f.processingFormat)
            tracks.append((c.id, n, f))
        }
        duration = tracks.first.map { Double($0.file.length) / $0.file.processingFormat.sampleRate } ?? 0; position = 0; base = 0
    }
    func volumes(_ v: [String: Double]) { for t in tracks { t.node.volume = Float(v[t.id] ?? 1) } }
    func play() throws {
        guard let fa = tracks.first?.file else { return }
        MusicQueue.shared.pause()
        let s = AVAudioSession.sharedInstance(); try s.setCategory(.playback); try s.setActive(true)
        if position >= duration - 0.05 { position = 0 }
        tracks.forEach { $0.node.stop() }; token += 1
        let mine = token, rate = fa.processingFormat.sampleRate, from = AVAudioFramePosition(position * rate), n = AVAudioFrameCount(max(0, fa.length - from))
        guard n > 0 else { return }
        for (i, t) in tracks.enumerated() {
            if i == 0 {
                t.node.scheduleSegment(t.file, startingFrame: from, frameCount: n, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in Task { @MainActor in guard let self, self.token == mine else { return }; self.stop(); self.position = 0 } }
            } else { t.node.scheduleSegment(t.file, startingFrame: from, frameCount: n, at: nil) }
        }
        if !engine.isRunning { engine.prepare(); try engine.start() }
        tracks.forEach { $0.node.prepare(withFrameCount: 8192) }
        // O mesmo instante para todos: ficam alinhados na amostra.
        let t = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.08))
        tracks.forEach { $0.node.play(at: t) }
        base = position; playing = true
        timer?.invalidate()
        let k = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(k, forMode: .common); timer = k
    }
    private func tick() {
        guard playing, let a = tracks.first?.node, let r = a.lastRenderTime, let t = a.playerTime(forNodeTime: r) else { return }
        position = min(duration, base + max(0, Double(t.sampleTime) / t.sampleRate))
    }
    func pause() { tick(); halt() }
    func stop() { halt(); engine.stop() }
    private func halt() { token += 1; timer?.invalidate(); timer = nil; tracks.forEach { $0.node.stop() }; playing = false }
    func seek(_ t: Double) throws { let was = playing; halt(); position = max(0, min(duration, t)); if was { try play() } }
}

/// Separação de voz e instrumental com mesa ao vivo e exportação para a biblioteca.
struct VocalSeparationView: View {
    @State private var item: MediaItem?
    @ObservedObject var library: MediaLibrary
    @StateObject private var mixer = StemMixer()
    @ObservedObject private var store = MusicStore.shared
    @Environment(\.palette) private var p
    @State private var stems: VocalStems?
    /// Volume (0…100) de cada canal; começa como karaokê.
    @State private var gains: [String: Double] = ["voz": 0]
    @AppStorage("stems.four") private var four = true
    @AppStorage("stems.neural") private var neural = true
    @State private var params = KaraokeParams(on: true, strength: 1)
    @State private var drag: Double?

    init(item: MediaItem?, library: MediaLibrary) { _item = State(initialValue: item); self.library = library }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let item {
                    HStack { let t = store.track(for: item); MusicCover(key: t.cover, size: 60); VStack(alignment: .leading) { Text(t.title).font(.headline); Text(t.artistName).foregroundStyle(p.dim) }; Spacer(); if self.item != nil, stems == nil { picker } }
                    PanelSection("Método") {
                        Text("Canais").font(.subheadline)
                        ChoiceChips(options: [(true, "4 stems: voz, bateria, baixo e outros"), (false, "Voz e instrumental")], selection: $four)
                        if NeuralSeparator.available {
                            Text("Qualidade").font(.subheadline)
                            ChoiceChips(options: [(true, "Alta: rede neural no aparelho"), (false, "Rápida: por frequências")], selection: $neural)
                        }
                        if !smart {
                        ChoiceChips(options: [(KaraokeMode.smart, "Inteligente"), (.max, "Máxima")], selection: $params.mode)
                        AdjustSlider("Intensidade da remoção vocal", value: Binding(get: { Double(params.strength) * 100 }, set: { params.strength = Float($0 / 100) }), range: 0...100, neutral: 100) { "\(Int($0))%" }
                        if params.mode == .smart { AdjustSlider("Preservar instrumentos", value: Binding(get: { Double(params.preserve) * 100 }, set: { params.preserve = Float($0 / 100) }), range: 0...100, neutral: 50) { "\(Int($0))%" } }
                        }
                        Button(stems == nil ? "Separar agora" : "Reprocessar", systemImage: "waveform.path.badge.minus") { separate(item) }.buttonStyle(.gcpPrimary)
                        Text(smart ? "O modelo já vem no app: não precisa de internet, chave nem ativar IA. Demora mais que o modo rápido; deixe o app aberto até terminar." : "Roda no próprio aparelho, sem internet. Fica melhor em gravações estéreo com a voz no centro; em gravações mono e em mixagens cheias, sobra um pouco de um canal no outro.").font(.caption).foregroundStyle(p.dim)
                    }
                    if let stems { mix(item, stems) }
                    PanelSection("Salvar em") { SaveFoldersPanel(kinds: [.stems]) }
                } else {
                    ContentUnavailableView { Label("Escolha uma música", systemImage: "music.note") } actions: { picker }
                }
            }.padding().frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(p.background).navigationTitle("Separar voz e instrumental").navigationBarTitleDisplayMode(.inline)
        .task(id: item?.id) { stems = item.flatMap { StemCache.find($0.id) }; load() }
        .onChange(of: gains) { apply() }
        .onDisappear { mixer.stop() }
    }
    private var smart: Bool { neural && NeuralSeparator.available }
    private var picker: some View {
        Menu("Escolher música") { ForEach(store.tracks.prefix(300)) { t in Button(t.title + (t.artist.isEmpty ? "" : " · " + t.artist)) { mixer.stop(); item = t.item } } }.buttonStyle(.gcp)
    }
    /// Canais na tela: 4 stems ou voz e instrumental.
    private func channels(_ s: VocalStems) -> [(id: String, title: String, url: URL)] {
        if s.four { return StemPart.allCases.compactMap { p in s.all[p].map { (p.rawValue, p.title, $0) } } }
        return [("instrumental", "Instrumental", s.instrumental), (StemPart.vocals.rawValue, "Voz", s.vocals)]
    }
    private func gain(_ id: String) -> Double { gains[id] ?? 100 }
    private func apply() { guard let stems else { return }; mixer.volumes(Dictionary(uniqueKeysWithValues: channels(stems).map { ($0.id, gain($0.id) / 100) })) }

    private func mix(_ item: MediaItem, _ s: VocalStems) -> some View {
        let list = channels(s), ids = list.map(\.id)
        return PanelSection("Mixagem ao vivo") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    preset("Karaokê", ids, ["voz": 0]); preset("Acapella", ids, Dictionary(uniqueKeysWithValues: ids.map { ($0, $0 == "voz" ? 100 : 0) }))
                    if s.four { preset("Sem bateria", ids, ["bateria": 0]); preset("Sem baixo", ids, ["baixo": 0]) }
                    preset("Destacar voz", ids, Dictionary(uniqueKeysWithValues: ids.map { ($0, $0 == "voz" ? 100 : 45) })); preset("Original", ids, [:])
                }
            }
            HStack {
                MusicIconButton(mixer.playing ? "Pausar" : "Tocar", mixer.playing ? "pause.circle.fill" : "play.circle.fill", size: 36) { attempt { if mixer.playing { mixer.pause() } else { apply(); try mixer.play() } } }
                Slider(value: Binding(get: { drag ?? mixer.position }, set: { drag = $0 }), in: 0...max(0.1, mixer.duration)) { on in if !on, let d = drag { attempt { try mixer.seek(d) }; drag = nil } }.accessibilityLabel(Text("Posição"))
                Text(MusicText.time(drag ?? mixer.position)).font(.caption.monospacedDigit())
            }
            ForEach(list, id: \.id) { c in
                AdjustSlider(c.title, value: Binding(get: { gain(c.id) }, set: { gains[c.id] = $0 }), range: 0...100, neutral: 100) { "\(Int($0))%" }
            }
            Text("Salvar").font(.subheadline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    saver("Salvar todos os canais", item) { f in list.map { ($0.id, [($0.url, Float(1))], f) } }
                    saver("Salvar esta mixagem", item) { f in [("mix", list.map { ($0.url, Float(gain($0.id) / 100)) }, f)] }
                    saver("Salvar instrumental", item) { f in [("instrumental", [(s.instrumental, Float(1))], f)] }
                    ForEach(list.filter { $0.id != "instrumental" }, id: \.id) { c in saver(c.title, item) { f in [(c.id, [(c.url, Float(1))], f)] } }
                }
            }
            Button("Apagar a separação guardada", systemImage: "trash") { mixer.stop(); StemCache.remove(item.id); stems = nil; MusicQueue.shared.stemsChanged(item.id) }.buttonStyle(.gcp)
        }
    }
    private func preset(_ n: String, _ ids: [String], _ v: [String: Double]) -> some View {
        let on = ids.allSatisfy { gain($0) == v[$0] ?? 100 }
        return Button { gains = v } label: { Text(LocalizedStringKey(n)) }.buttonStyle(GCPButtonStyle(primary: on)).accessibilityAddTraits(on ? .isSelected : [])
    }
    private typealias Output = (tag: String, mix: [(url: URL, gain: Float)], format: MusicFileWriter.Format)
    private func saver(_ title: String, _ item: MediaItem, _ make: @escaping (MusicFileWriter.Format) -> [Output]) -> some View {
        Menu {
            Button("WAV 24 bits") { export(item, make(.wav24)) }; Button("WAV 16 bits") { export(item, make(.wav16)) }; Button("M4A (AAC 256 kbps)") { export(item, make(.m4a)) }
        } label: { Label(LocalizedStringKey(title), systemImage: "square.and.arrow.down") }.buttonStyle(.gcp)
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { library.error = error.localizedDescription } }
    private func load() { guard let stems else { return }; attempt { try mixer.open(channels(stems).map { ($0.id, $0.url) }); apply() } }
    private func separate(_ item: MediaItem) {
        mixer.stop()
        let url = library.file(for: item), q = params, four = four, neural = smart
        Busy.shared.run("Separando a voz com alta precisão…") {
            UIApplication.shared.isIdleTimerDisabled = true; defer { UIApplication.shared.isIdleTimerDisabled = false }
            let s = try await StemCache.make(item.id, from: url, params: q, four: four, neural: neural) { v in Task { @MainActor in Busy.shared.progress = v } }
            stems = s; load(); MusicQueue.shared.stemsChanged(item.id)
            if let why = s.problem { library.error = L("Os canais foram separados no modo rápido.") + " " + why } else { Busy.shared.say(L("Canais separados e prontos.")) }
        }
    }
    private func export(_ item: MediaItem, _ outputs: [Output]) {
        guard let s = stems, !outputs.isEmpty else { return }
        let t = store.track(for: item), folders = SaveFolders.shared
        Busy.shared.run("Exportando…") {
            let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            var files: [(url: URL, name: String, title: String)] = []
            for (n, o) in outputs.enumerated() {
                let title = t.title + " (" + L(o.tag) + ")", out = dir.appendingPathComponent("\(n)").appendingPathExtension(o.format.ext), count = Double(outputs.count)
                let job = Task.detached(priority: .userInitiated) { try VocalSeparator.mix(o.mix, rate: s.sampleRate, length: s.length, to: out, format: o.format) { x in Task { @MainActor in Busy.shared.progress = (Double(n) + x) / count } } }
                try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                files.append((out, title + "." + o.format.ext, title))
            }
            var sent = false, problem: Error?
            do { sent = try await folders.save(files.map { ($0.url, $0.name) }, to: .stems, subfolder: t.title) != nil } catch { problem = error }
            if !sent || folders.keep {
                for f in files {
                    let new = try library.addExport(f.url, name: f.name, from: item)
                    library.editDetails(new) { $0.tags = TrackTags(title: f.title, artist: t.artist, album: t.album) }
                }
            }
            if let problem { library.error = problem.localizedDescription + " " + L("Ficou na biblioteca do app.") }
            else { Busy.shared.say(sent ? L("Salvo na pasta {0}.", folders.names[.stems] ?? "") : L("Salvo na biblioteca")) }
        }
    }
}
