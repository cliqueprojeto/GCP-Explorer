import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Estado do player de vídeo: velocidade, quadros, repetição, legendas e faixas de áudio.
@MainActor
final class VideoDeck: ObservableObject {
    enum Caption: Hashable { case off, embedded(Int), file(URL) }
    struct Track: Identifiable { let id: Int; let name: String; let option: AVMediaSelectionOption }

    let player = AVPlayer()
    @Published private(set) var time = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var playing = false
    @Published private(set) var ready = false
    @Published private(set) var problem: String?
    @Published private(set) var note: String?
    @Published private(set) var converting: Double?
    @Published private(set) var size = CGSize(width: 16, height: 9)
    @Published private(set) var embedded: [Track] = []
    @Published private(set) var audios: [Track] = []
    @Published private(set) var audio = -1
    @Published private(set) var caption = Caption.off
    @Published private(set) var files: [FilmSubtitles.Sidecar] = []
    @Published private(set) var inside: [FilmSubtitles.Sidecar] = []
    @Published private(set) var line = ""
    @Published private(set) var offset = 0.0
    @Published var loop = false { didSet { player.actionAtItemEnd = loop ? .none : .pause } }
    @Published var rate: Float = 1 { didSet { player.defaultRate = rate; if playing { player.rate = rate } } }
    private(set) var source: URL?
    private var cues: [FilmCue] = [], subs: AVMediaSelectionGroup?, sounds: AVMediaSelectionGroup?
    private var frame = 1.0 / 30, folder: URL?, clock: Any?, bag: Set<AnyCancellable> = []
    private var target: Double?, seeking = false

    init() {
        player.allowsExternalPlayback = true
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { guard let self, !self.seeking else { return }; self.tick(t.seconds) }
        }
        player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main).sink { [weak self] s in self?.playing = s != .paused }.store(in: &bag)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: RunLoop.main).sink { [weak self] n in
            guard let self, n.object as? AVPlayerItem === self.player.currentItem, self.loop else { return }
            self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero); self.player.rate = self.rate
        }.store(in: &bag)
    }
    deinit { if let clock { player.removeTimeObserver(clock) } }

    func load(_ item: MediaItem, _ library: MediaLibrary) async {
        guard source == nil else { return }
        let original = library.file(for: item), store = FilmSubtitles.folder(item, library)
        source = original; folder = store
        offset = UserDefaults.standard.double(forKey: "video.offset." + item.id.uuidString)
        guard FileManager.default.fileExists(atPath: original.path) else { problem = L("O arquivo não está mais na biblioteca."); return }
        do {
            if MediaCompat.isMatroska(original) { converting = 0 }
            let url = try await MediaCompat.playableURL(for: original) { p in Task { @MainActor [weak self] in if self?.converting != nil { self?.converting = p } } }
            converting = nil
            note = MediaCompat.note(for: original)
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let (length, tracks) = try await asset.load(.duration, .tracks)
            guard let v = tracks.first(where: { $0.mediaType == .video }) else { throw MediaFailure.noVideo }
            let (natural, transform, fps, open) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .isPlayable)
            guard open else { throw FilmFailure.message(L("O codec deste vídeo não é aceito pelo iPhone e iPad. Converta para H.264 ou HEVC e importe de novo.")) }
            let box = CGRect(origin: .zero, size: natural).applying(transform)
            size = CGSize(width: max(1, abs(box.width)), height: max(1, abs(box.height)))
            duration = length.seconds.isFinite ? length.seconds : 0
            if fps > 1 { frame = 1 / Double(fps) }
            try Task.checkCancellation()
            let playing = AVPlayerItem(asset: asset)
            playing.audioTimePitchAlgorithm = .timeDomain
            player.appliesMediaSelectionCriteriaAutomatically = false
            player.replaceCurrentItem(with: playing)
            subs = try? await asset.loadMediaSelectionGroup(for: .legible)
            sounds = try? await asset.loadMediaSelectionGroup(for: .audible)
            embedded = (subs?.options ?? []).enumerated().filter { !$0.element.hasMediaCharacteristic(.containsOnlyForcedSubtitles) || $0.element.mediaType == .subtitle }.map { i, o in
                Track(id: i, name: Self.name(o) + (o.hasMediaCharacteristic(.containsOnlyForcedSubtitles) ? " · " + L("forçada") : ""), option: o)
            }
            audios = (sounds?.options ?? []).enumerated().map { i, o in Track(id: i, name: Self.name(o) + (o == sounds?.defaultOption ? " · " + L("padrão") : ""), option: o) }
            if let g = sounds, let now = playing.currentMediaSelection.selectedMediaOption(in: g) { audio = g.options.firstIndex(of: now) ?? 0 }
            files = FilmSubtitles.siblings(of: original) + FilmSubtitles.stored(in: store)
            inside = await Task.detached { MediaCompat.subtitles(for: original).map { FilmSubtitles.Sidecar(url: $0.url, name: $0.name, language: $0.language) } }.value
            if let g = subs { playing.select(nil, in: g) }
            ready = true
            // como no computador: uma legenda ao lado do vídeo liga sozinha
            if let best = FilmSubtitles.preferred.lazy.compactMap({ l in self.files.first { $0.language == l } }).first ?? files.first { await choose(.file(best.url)) }
        } catch is CancellationError { source = nil; converting = nil }
        catch { converting = nil; problem = error.localizedDescription }
    }
    private static func name(_ o: AVMediaSelectionOption) -> String {
        if let tag = o.extendedLanguageTag, tag != "und", let n = AppLanguage.locale.localizedString(forIdentifier: tag) { return n.capitalized(with: AppLanguage.locale) }
        return o.displayName.isEmpty ? L("Idioma desconhecido") : o.displayName
    }

    // MARK: Transporte

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        time = t
        let now = cues.isEmpty ? "" : FilmSubtitles.current(cues, at: t - offset)
        if now != line { line = now }
    }
    func toggle() {
        if playing { player.pause(); return }
        NotificationCenter.default.post(name: .gcpPauseMusic, object: nil)
        do { try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); try AVAudioSession.sharedInstance().setActive(true) } catch { note = error.localizedDescription }
        if duration > 0, time >= duration - 0.05 { seek(0) }
        player.defaultRate = rate; player.play()
    }
    func seek(_ t: Double) {
        let t = min(max(0, t), max(0, duration)); target = t
        time = t; let now = FilmSubtitles.current(cues, at: t - offset); if now != line { line = now }
        guard !seeking else { return }
        chase()
    }
    /// Uma busca por vez: ao arrastar, só a posição mais nova importa.
    private func chase() {
        guard let t = target else { return }
        target = nil; seeking = true
        player.seek(to: CMTime(seconds: t, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in guard let self else { return }; self.seeking = false; if self.target != nil { self.chase() } }
        }
    }
    func step(_ n: Int) { player.pause(); seek(((time / frame).rounded() + Double(n)) * frame + frame * 0.02) }
    func stop() { player.pause() }

    // MARK: Legendas e áudio

    func choose(_ c: Caption) async {
        if let g = subs { player.currentItem?.select(nil, in: g) }
        cues = []; line = ""
        switch c {
        case .off: caption = .off
        case .embedded(let i):
            guard let g = subs, g.options.indices.contains(i) else { return }
            player.currentItem?.select(g.options[i], in: g); caption = c
        case .file(let url):
            do {
                let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
                cues = try await Task.detached { try FilmSubtitles.load(url) }.value
                caption = c; tick(time)
            } catch { caption = .off; note = L("Não foi possível abrir a legenda") + ": " + error.localizedDescription }
        }
    }
    func choose(audio i: Int) {
        guard let g = sounds, g.options.indices.contains(i) else { return }
        player.currentItem?.select(g.options[i], in: g); audio = i
        Busy.shared.say(L("Áudio trocado"))
    }
    var hasFileCaption: Bool { if case .file = caption { true } else { false } }
    func shift(_ d: Double, item: MediaItem) {
        offset = ((offset + d) * 10).rounded() / 10
        UserDefaults.standard.set(offset, forKey: "video.offset." + item.id.uuidString)
        tick(time)
        Busy.shared.say(L("Ajuste da legenda: {0} s", String(format: "%+.1f", offset)))
    }
    func add(_ data: Data, name: String) async throws {
        guard let folder else { return }
        let s = try FilmSubtitles.store(data, name: name, in: folder)
        guard (try? FilmSubtitles.load(s.url))?.isEmpty == false else {
            try? FileManager.default.removeItem(at: s.url)
            throw FilmFailure.message(L("Não foi possível abrir a legenda"))
        }
        files.append(s); await choose(.file(s.url))
    }

    /// Quadro atual em resolução total.
    func capture() async throws -> URL {
        guard let asset = player.currentItem?.asset else { throw MediaFailure.noImage }
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true; g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        let cg = try await g.image(at: CMTime(seconds: min(time, max(0, duration - frame)), preferredTimescale: 90000)).image
        return try await Task.detached {
            guard let d = UIImage(cgImage: cg).pngData() else { throw MediaFailure.noImage }
            let u = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            try d.write(to: u); return u
        }.value
    }
}

/// Superfície de vídeo com Picture in Picture.
private struct VideoSurface: UIViewRepresentable {
    let deck: VideoDeck
    let pip: VideoPiP
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var screen: AVPlayerLayer? { layer as? AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Surface {
        let v = Surface(); v.backgroundColor = .black
        if let l = v.screen { l.player = deck.player; l.videoGravity = .resizeAspect; pip.attach(l) }
        return v
    }
    func updateUIView(_ v: Surface, context: Context) {}
}
@MainActor
private final class VideoPiP: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published var active = false
    @Published var possible = false
    private var control: AVPictureInPictureController?, watch: AnyCancellable?
    func attach(_ l: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(), let c = AVPictureInPictureController(playerLayer: l) else { return }
        control = c; c.delegate = self
        watch = c.publisher(for: \.isPictureInPicturePossible).receive(on: RunLoop.main).sink { [weak self] in self?.possible = $0 }
    }
    func toggle() { active ? control?.stopPictureInPicture() : control?.startPictureInPicture() }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { Task { @MainActor in active = true } }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { Task { @MainActor in active = false } }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { Task { @MainActor in active = false; MediaLibrary.shared.error = error.localizedDescription } }
}
private struct VideoAirPlay: UIViewRepresentable {
    let tint: Color
    func makeUIView(context: Context) -> AVRoutePickerView { let v = AVRoutePickerView(); v.prioritizesVideoDevices = true; v.accessibilityLabel = "AirPlay"; return v }
    func updateUIView(_ v: AVRoutePickerView, context: Context) { v.tintColor = UIColor(tint) }
}

struct VideoViewer: View {
    let item: MediaItem
    @ObservedObject var library: MediaLibrary
    var openFilm: () -> Void
    var onCapture: ((MediaItem) -> Void)?
    @StateObject private var deck = VideoDeck()
    @StateObject private var pip = VideoPiP()
    @State private var full = false
    @State private var picking = false
    @State private var searching = false
    @State private var wasPlaying = false
    @Environment(\.palette) private var palette

    init(item: MediaItem, library: MediaLibrary, openFilm: @escaping () -> Void, onCapture: ((MediaItem) -> Void)? = nil) {
        self.item = item; self.library = library; self.openFilm = openFilm; self.onCapture = onCapture
    }
    var body: some View {
        VStack(spacing: 0) {
            screen
            if deck.ready { controls }
        }
        .background(palette.background)
        .task(id: item.id) { await deck.load(item, library) }
        .onDisappear { if !pip.active { deck.stop() } }
        .fullScreenCover(isPresented: $full) { cinema }
        .sheet(isPresented: $searching) { VideoSubtitleSearch(item: item, library: library, deck: deck).themed().busyOverlay() }
        .fileImporter(isPresented: $picking, allowedContentTypes: ["srt", "vtt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) } + [.plainText]) { r in
            switch r {
            case .failure(let e): library.error = e.localizedDescription
            case .success(let u): open(u)
            }
        }
    }
    private func open(_ u: URL) {
        let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
        do { let d = try Data(contentsOf: u); Task { do { try await deck.add(d, name: u.lastPathComponent) } catch { library.error = error.localizedDescription } } } catch { library.error = error.localizedDescription }
    }

    @ViewBuilder private var screen: some View {
        ZStack {
            Color.black
            if let p = deck.problem {
                ContentUnavailableView { Label("Não foi possível abrir este vídeo", systemImage: "film.badge.exclamationmark") } description: { Text(p) }.foregroundStyle(.white)
            } else if let c = deck.converting {
                VStack(spacing: 10) { ProgressView(value: c).frame(maxWidth: 260); Text("Preparando o vídeo para o iPhone e iPad…").font(.footnote) }.foregroundStyle(.white).tint(.white)
            } else if !deck.ready { ProgressView().tint(.white) }
            else if !full {
                VideoSurface(deck: deck, pip: pip).onTapGesture { deck.toggle() }
                VideoCaption(text: deck.line)
            }
        }
        .frame(minHeight: 180)
    }
    private var controls: some View {
        VStack(spacing: 6) {
            if let n = deck.note { Text(n).font(.caption).foregroundStyle(palette.dim) }
            VideoScrub(deck: deck)
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) { transport; Divider().frame(height: 24); extras }.padding(.horizontal, 8) }
            HStack {
                Button("Capturar quadro", systemImage: "camera", action: capture)
                Button("Enviar para o filme", systemImage: "film.stack", action: send)
            }.buttonStyle(.gcp)
        }
        .padding(.vertical, 8).background(palette.panel)
        .background { keys }
    }
    @ViewBuilder private var transport: some View {
        b("Voltar 1 quadro (,)", "backward.frame.fill") { deck.step(-1) }
        b("Voltar 10 s", "gobackward.10") { deck.seek(deck.time - 10) }
        b("Reproduzir / pausar", deck.playing ? "pause.fill" : "play.fill", 24) { deck.toggle() }
        b("Avançar 10 s", "goforward.10") { deck.seek(deck.time + 10) }
        b("Avançar 1 quadro (.)", "forward.frame.fill") { deck.step(1) }
    }
    @ViewBuilder private var extras: some View {
        Menu {
            Picker("Velocidade de reprodução", selection: $deck.rate) { ForEach([Float(0.25), 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3], id: \.self) { Text(String(format: "%g×", $0)).tag($0) } }
        } label: { Text(String(format: "%g×", deck.rate)).font(.subheadline.monospacedDigit()).frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("Velocidade de reprodução")
        b("Repetir", deck.loop ? "repeat.circle.fill" : "repeat") { deck.loop.toggle() }.accessibilityAddTraits(deck.loop ? .isSelected : [])
        captions
        if deck.audios.count > 1 {
            Menu { Picker("Faixa de áudio", selection: Binding(get: { deck.audio }, set: { deck.choose(audio: $0) })) { ForEach(deck.audios) { Text($0.name).tag($0.id) } } } label: { icon("waveform") }.accessibilityLabel("Faixa de áudio")
        }
        if pip.possible { b("Picture in Picture", pip.active ? "pip.exit" : "pip.enter") { pip.toggle() } }
        VideoAirPlay(tint: palette.text).frame(width: 44, height: 44)
        b("Tela cheia", "arrow.up.left.and.arrow.down.right") { full = true }
    }
    private var captions: some View {
        Menu {
            Picker("Legendas", selection: Binding(get: { deck.caption }, set: { c in Task { await deck.choose(c) } })) {
                Text("Sem legenda").tag(VideoDeck.Caption.off)
                ForEach(deck.embedded) { Text($0.name + " · " + L("Embutida no vídeo")).tag(VideoDeck.Caption.embedded($0.id)) }
                ForEach(deck.inside) { Text(($0.language.isEmpty ? $0.name : FilmSubtitles.label($0.language)) + " · " + L("Embutida no vídeo")).tag(VideoDeck.Caption.file($0.url)) }
                ForEach(deck.files) { Text(($0.language.isEmpty ? "" : FilmSubtitles.label($0.language) + " · ") + $0.name).tag(VideoDeck.Caption.file($0.url)) }
            }
            Button("Abrir arquivo de legenda…", systemImage: "folder") { picking = true }
            Button("Buscar legenda na internet…", systemImage: "magnifyingglass") { deck.stop(); searching = true }
            if deck.hasFileCaption {
                Section(L("Ajuste da legenda: {0} s", String(format: "%+.1f", deck.offset))) {
                    Button("Adiantar legenda 0,5 s", systemImage: "backward") { deck.shift(-0.5, item: item) }
                    Button("Atrasar legenda 0,5 s", systemImage: "forward") { deck.shift(0.5, item: item) }
                }
            }
        } label: { icon(deck.caption == .off ? "captions.bubble" : "captions.bubble.fill") }.accessibilityLabel("Legendas")
    }
    private func icon(_ n: String, _ s: CGFloat = 18) -> some View { Image(systemName: n).font(.system(size: s)).frame(width: 44, height: 44).contentShape(Rectangle()) }
    private func b(_ name: String, _ i: String, _ s: CGFloat = 18, _ f: @escaping () -> Void) -> some View { Button(action: f) { icon(i, s) }.foregroundStyle(palette.text).accessibilityLabel(Text(L(name))) }
    private var keys: some View {
        ZStack {
            k(.space) { deck.toggle() }; k(",") { deck.step(-1) }; k(".") { deck.step(1) }
            k(.leftArrow) { deck.seek(deck.time - 5) }; k(.rightArrow) { deck.seek(deck.time + 5) }; k("f") { full.toggle() }
        }.opacity(0).allowsHitTesting(false).accessibilityHidden(true).disabled(searching)
    }
    private func k(_ e: KeyEquivalent, _ f: @escaping () -> Void) -> some View { Button("", action: f).keyboardShortcut(e, modifiers: []) }

    @State private var chrome = true
    private var cinema: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(deck: deck, pip: pip).ignoresSafeArea().onTapGesture { withAnimation { chrome.toggle() } }
            VideoCaption(text: deck.line, large: true)
            if chrome {
                VStack {
                    HStack { Spacer(); Button { full = false } label: { Image(systemName: "xmark.circle.fill").font(.title).frame(width: 48, height: 48) }.accessibilityLabel("Fechar") }
                    Spacer()
                    VStack(spacing: 2) { VideoScrub(deck: deck); HStack(spacing: 4) { transport; captions } }.padding(.vertical, 6).background(palette.panel.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
                }.padding().foregroundStyle(.white)
            }
        }.background { keys }.themed()
    }

    private func capture() {
        let at = deck.time
        Busy.shared.run(L("Capturar quadro")) {
            let u = try await deck.capture(); defer { try? FileManager.default.removeItem(at: u) }
            let stem = (item.originalName as NSString).deletingPathExtension
            let made = try library.addExport(u, name: "\(stem) \(FilmMath.time(at, decimals: 2).replacingOccurrences(of: ":", with: "-")).png", from: item)
            Busy.shared.say(L("Quadro salvo")); onCapture?(made)
        }
    }
    private func send() {
        deck.stop()
        Busy.shared.run(L("Enviar para o filme")) {
            // O filme precisa de uma cópia que continue existindo: arquivos de pasta entram na biblioteca.
            var i = item; if library.entry(item) != nil { i = try library.importFile(library.file(for: item)) }
            try await FilmProject.append(items: [i], library: library); openFilm() }
    }
}

private struct VideoCaption: View {
    let text: String
    var large = false
    var body: some View {
        if !text.isEmpty {
            VStack { Spacer(); Text(text).font(large ? .title2.weight(.semibold) : .callout.weight(.semibold)).multilineTextAlignment(.center).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 4).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 16).padding(.bottom, large ? 110 : 12) }.allowsHitTesting(false)
        }
    }
}
private struct VideoScrub: View {
    @ObservedObject var deck: VideoDeck
    @State private var resume = false
    var body: some View {
        HStack(spacing: 8) {
            Text(FilmMath.time(deck.time)).font(.caption.monospacedDigit()).frame(minWidth: 54, alignment: .leading)
            Slider(value: Binding(get: { min(deck.time, max(0.01, deck.duration)) }, set: { deck.seek($0) }), in: 0...max(0.01, deck.duration)) { on in
                if on { resume = deck.playing; deck.stop() } else if resume { resume = false; deck.toggle() }
            }.accessibilityLabel("Posição").accessibilityValue(Text(FilmMath.time(deck.time)))
            Text(FilmMath.time(deck.duration)).font(.caption.monospacedDigit()).frame(minWidth: 54, alignment: .trailing)
        }.padding(.horizontal, 12)
    }
}

/// Busca de legendas na OpenSubtitles com a chave da própria pessoa.
private struct VideoSubtitleSearch: View {
    let item: MediaItem
    let library: MediaLibrary
    @ObservedObject var deck: VideoDeck
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var title = ""
    @State private var episode = ""
    @State private var languages = Set(FilmSubtitles.preferred)
    @State private var hits: [FilmSubtitleSearch.Hit] = []
    @State private var state = ""
    @State private var working = false
    @State private var hasKey = FilmKeychain.get("opensubtitles") != nil
    @State private var key = ""
    var body: some View {
        NavigationStack {
            List {
                if hasKey { form; results } else { keyForm }
            }
            .scrollContentBackground(.hidden).background(palette.background)
            .navigationTitle("Buscar legendas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }
                if hasKey { ToolbarItem(placement: .primaryAction) { Button("Trocar a chave de API", systemImage: "key") { hasKey = false } } }
            }
        }
        .onAppear {
            guard title.isEmpty else { return }
            let q = FilmSubtitleSearch.parse(name: item.originalName)
            title = q.title; if q.season > 0 || q.episode > 0 { episode = String(format: "S%02dE%02d", q.season, q.episode) }
        }
    }
    private var keyForm: some View {
        Section {
            Text("Para buscar legendas na internet, informe uma chave de API gratuita (uma vez só).")
            HStack { Text("1."); Link(L("Crie uma conta gratuita e um aplicativo em") + " opensubtitles.com", destination: URL(string: "https://www.opensubtitles.com/consumers") ?? URL(fileURLWithPath: "/")) }
            Text("2. " + L("Copie a chave de API (API key) gerada."))
            Text("3. " + L("Cole abaixo. Ela fica guardada só neste aparelho, nas Chaves do sistema."))
            SecureField("Cole aqui a chave de API", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Salvar") {
                do { try FilmKeychain.set(key.trimmingCharacters(in: .whitespacesAndNewlines), for: "opensubtitles"); key = ""; hasKey = true; state = "" } catch { state = error.localizedDescription }
            }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            if !state.isEmpty { Text(state).foregroundStyle(.red) }
        }
    }
    private var form: some View {
        Section {
            TextField("Título", text: $title).submitLabel(.search).onSubmit(search)
            TextField("Temporada/episódio (S01E02)", text: $episode).textInputAutocapitalization(.characters).autocorrectionDisabled()
            DisclosureGroup("Idiomas") {
                ForEach(FilmSubtitles.languages, id: \.0) { l in
                    Button { if languages.contains(l.0) { languages.remove(l.0) } else { languages.insert(l.0) } } label: { HStack { Text(l.1); Spacer(); if languages.contains(l.0) { Image(systemName: "checkmark") } } }.accessibilityAddTraits(languages.contains(l.0) ? .isSelected : [])
                }
            }
            Button("Buscar", systemImage: "magnifyingglass", action: search).disabled(working || languages.isEmpty || title.trimmingCharacters(in: .whitespaces).isEmpty)
            if working { HStack { ProgressView(); Text("Buscando legendas…") } }
            if !state.isEmpty { Text(state).font(.footnote).foregroundStyle(palette.dim) }
        }
    }
    @ViewBuilder private var results: some View {
        if !hits.isEmpty {
            Section {
                ForEach(hits) { h in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(h.name).font(.subheadline).lineLimit(2)
                            Text(([FilmSubtitles.label(h.language), h.title, h.year > 0 ? String(h.year) : "", L("{0} downloads", h.downloads)] + (h.fps > 0 ? [String(format: "%g fps", h.fps)] : [])).filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(palette.dim)
                            HStack {
                                if h.exact { Label("Exata", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                                if h.hearing { Image(systemName: "ear").accessibilityLabel("Para surdos e ensurdecidos (descreve sons)") }
                                if h.machine { Label("Tradução automática", systemImage: "globe") }
                            }.font(.caption2)
                        }
                        Spacer()
                        Button("Usar") { use(h) }.buttonStyle(.gcp).disabled(working)
                    }
                }
            } footer: { Text("Legendas marcadas como exatas foram feitas para este mesmo arquivo de vídeo (sincronia perfeita).") }
        }
    }
    private func search() {
        var q = FilmSubtitleSearch.parse(name: episode + ".x"); q.title = title.trimmingCharacters(in: .whitespaces)
        guard !working, !q.title.isEmpty else { return }
        working = true; state = ""; hits = []
        let langs = languages, file = library.file(for: item)
        Task {
            defer { working = false }
            do { hits = try await FilmSubtitleSearch.search(q, languages: langs, file: file); if hits.isEmpty { state = L("Nenhuma legenda encontrada. Tente outro nome ou idioma.") } } catch { fail(error, "Falha na busca: {0}") }
        }
    }
    private func use(_ h: FilmSubtitleSearch.Hit) {
        working = true
        Task {
            defer { working = false }
            do {
                let d = try await FilmSubtitleSearch.download(h)
                let stem = (item.originalName as NSString).deletingPathExtension
                try await deck.add(d, name: "\(stem).\(h.language).srt")
                Busy.shared.say(L("Legenda salva e ativada")); dismiss()
            } catch { fail(error, "Não foi possível baixar a legenda {0}") }
        }
    }
    private func fail(_ e: Error, _ text: String) {
        switch e as? FilmSubtitleSearch.Failure {
        case .noKey: hasKey = false
        case .badKey: hasKey = false; state = L("A chave de API foi recusada. Confira e salve de novo.")
        case nil: state = L(text, e.localizedDescription)
        }
    }
}
