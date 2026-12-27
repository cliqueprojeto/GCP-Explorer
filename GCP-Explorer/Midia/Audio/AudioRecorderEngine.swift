import AVFoundation
import SwiftUI

/// Gravação guardada em AudioStudio/Recordings: áudio bruto + ficha .json. Sobrevive a falhas do app.
struct AudioTake: Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var date = Date()
    var markers: [Double] = []
    var finished = false
    var saved = false
    var duration = 0.0
    static var root: URL { AudioPaths.studio.appendingPathComponent("Recordings", isDirectory: true) }
    var raw: URL { Self.root.appendingPathComponent(id.uuidString + ".gcpraw") }
    var card: URL { Self.root.appendingPathComponent(id.uuidString + ".json") }
    func store() throws { try JSONEncoder().encode(self).write(to: card, options: .atomic) }
    func delete() { for u in [raw, card] { try? FileManager.default.removeItem(at: u) } }
    static func all() -> [AudioTake] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(Self.self, from: Data(contentsOf: $0)) }.sorted { $0.date > $1.date }
    }
}

struct AudioRecordSettings: Codable, Equatable {
    var voice = true
    var sampleRate = 48000.0
    var channels = 1
    var gain = 0.0
    var countdown = 0
    var monitor = false
    var autosave = true
    var format = AudioFileFormat.m4a
    var quality = 192
    var input: String?
}

/// Caminho de áudio em tempo real: converte, aplica ganho, mede e grava. Usado só na fila do tap.
final class AudioRecordSink: @unchecked Sendable {
    private let lock = NSLock()
    private let writer: AudioRawWriter, target: AVAudioFormat
    private var converter: AVAudioConverter?
    private var _gain: Float = 1, _peak: Float = 0, _sum = 0.0, _count = 0, _clip = false, _frames = 0, _wave: [Float] = [], _error: Error?
    init(_ w: AudioRawWriter, _ f: AVAudioFormat) { writer = w; target = f }

    var gain: Float { get { lock.withLock { _gain } } set { lock.withLock { _gain = newValue } } }
    var frames: Int { lock.withLock { _frames } }
    func resetClip() { lock.withLock { _clip = false } }
    /// Lê e zera os medidores.
    func meters() -> (peak: Float, rms: Float, clip: Bool, wave: [Float], error: Error?) {
        lock.withLock {
            let r = _count > 0 ? Float((_sum / Double(_count)).squareRoot()) : 0
            defer { _peak = 0; _sum = 0; _count = 0; _wave = [] }
            return (_peak, r, _clip, _wave, _error)
        }
    }
    func take(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard _error == nil else { return }
        do {
            var block = AudioMixReader.mix(buffer.blocks, to: Int(target.channelCount))
            if buffer.format.sampleRate != target.sampleRate {
                guard let mid = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: target.channelCount), let input = AVAudioPCMBuffer.from(block, format: mid) else { return }
                if converter?.inputFormat != mid { converter = AVAudioConverter(from: mid, to: target); converter?.sampleRateConverterQuality = AVAudioQuality.max.rawValue }
                let room = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / mid.sampleRate) + 64
                guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room), let converter else { return }
                var given = false, failure: NSError?
                converter.convert(to: out, error: &failure) { _, status in
                    if given { status.pointee = .noDataNow; return nil }
                    given = true; status.pointee = .haveData; return input
                }
                if let failure { throw failure }
                block = out.blocks
            }
            var top: Float = 0
            for c in block.indices { for i in block[c].indices {
                let v = block[c][i] * _gain
                top = max(top, abs(v)); _sum += Double(v * v)
                block[c][i] = max(-1, min(1, v))
            } }
            _count += block.count * (block.first?.count ?? 0)
            _peak = max(_peak, top); _wave.append(top)
            if top >= 0.999 { _clip = true }
            try writer.write(block)
            _frames += block.first?.count ?? 0
        } catch { _error = error }
    }
    func close() throws { try lock.withLock { try writer.close(); if let _error { throw _error } } }
}

@MainActor
final class AudioRecorderEngine: ObservableObject {
    enum Phase: Equatable { case idle, counting(Int), recording, paused }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var seconds = 0.0
    @Published private(set) var peak: Float = 0
    @Published private(set) var rms: Float = 0
    @Published private(set) var hold: Float = 0
    @Published private(set) var clipped = false
    @Published private(set) var wave: [Float] = []
    @Published private(set) var markers: [Double] = []
    @Published private(set) var takes: [AudioTake] = []
    @Published private(set) var inputs: [AVAudioSessionPortDescription] = []
    @Published private(set) var inputName = ""
    @Published private(set) var headphones = false
    @Published var name = ""
    @Published var settings: AudioRecordSettings { didSet { settingsStore.value = settings; settingChanged(oldValue) } }
    private let settingsStore = JSONStore<AudioRecordSettings>("audio-recorder.json", default: .init())
    private var engine: AVAudioEngine?, monitor: AVAudioMixerNode?, sink: AudioRecordSink?, current: AudioTake?
    private var clock: Task<Void, Never>?, counter: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = [], resumeAfter = false
    let library: MediaLibrary
    var onFinish: ((AudioTake) -> Void)?

    init(library: MediaLibrary) {
        self.library = library
        settings = settingsStore.value
        let c = NotificationCenter.default
        observers.append(c.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, opt = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated { self?.interrupted(type == AVAudioSession.InterruptionType.began.rawValue, AVAudioSession.InterruptionOptions(rawValue: opt).contains(.shouldResume)) }
        })
        observers.append(c.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshRoute() } })
        observers.append(c.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { guard let self, let e = n.object as? AVAudioEngine, e === self.engine, self.phase == .recording else { return }; self.restart() }
        })
        observers.append(c.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } })
        recover()
        refreshRoute()
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver); engine?.stop() }

    var active: Bool { phase != .idle }

    // MARK: Gravações guardadas

    /// Gravações interrompidas (app encerrado, bateria) voltam à lista prontas para uso.
    private func recover() {
        Task {
            let found = await Task.detached { () -> [AudioTake] in
                AudioTake.all().compactMap { t in
                    guard let f = try? AudioRawFile(t.raw), f.frames > 0 else { t.delete(); return nil }
                    guard !t.finished else { return t }
                    var t = t; t.finished = true; t.duration = Double(f.frames) / f.sampleRate; t.name += " (\(L("recuperada")))"
                    try? t.store(); return t
                }
            }.value
            takes = found + takes.filter { t in !found.contains { $0.id == t.id } }
        }
    }
    func delete(_ t: AudioTake) { t.delete(); takes.removeAll { $0.id == t.id } }
    func rename(_ t: AudioTake, _ n: String) {
        guard let i = takes.firstIndex(where: { $0.id == t.id }), !n.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        takes[i].name = n; try? takes[i].store()
    }
    func save(_ t: AudioTake) {
        Busy.shared.run("Processando o áudio…") { [self] in try await store(t) }
    }
    func exported(_ t: AudioTake) async throws -> URL {
        let s = settings, out = try AudioPaths.temp(AudioPaths.safe(t.name) + "." + s.format.ext)
        try await audioDetached {
            try await AudioEncode.write(try AudioRawFile(t.raw).reader(), to: out, format: s.format, options: AudioEncodeOptions(quality: s.quality, for: s.format), tags: AudioTags(title: t.name)) { v in Task { @MainActor in Busy.shared.progress = v } }
        }
        return out
    }
    private func store(_ t: AudioTake) async throws {
        let u = try await exported(t)
        defer { AudioPaths.discard(u) }
        let item = try library.addExport(u, name: u.lastPathComponent)
        library.editDetails(item) { $0.recordedAt = t.date }
        if let i = takes.firstIndex(where: { $0.id == t.id }) { takes[i].saved = true; try? takes[i].store() }
        Busy.shared.say(L("Salvo: {0}", item.originalName))
    }

    // MARK: Entrada

    func refreshRoute() {
        let s = AVAudioSession.sharedInstance()
        inputs = s.availableInputs ?? []
        inputName = s.currentRoute.inputs.first?.portName ?? inputs.first?.portName ?? ""
        let speaker: Set<AVAudioSession.Port> = [.builtInSpeaker, .builtInReceiver]
        headphones = !s.currentRoute.outputs.isEmpty && !s.currentRoute.outputs.contains { speaker.contains($0.portType) }
        monitor?.outputVolume = settings.monitor && headphones ? 1 : 0
    }
    /// Prepara a sessão para listar as entradas sem gravar.
    func prepareInputs() {
        guard !active, AVAudioApplication.shared.recordPermission == .granted else { return }
        do { try configure(); refreshRoute() } catch { library.error = error.localizedDescription }
    }
    private func configure() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: settings.voice ? .default : .measurement, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        try s.setPreferredSampleRate(settings.sampleRate)
        try s.setActive(true)
        let port = settings.input.flatMap { id in s.availableInputs?.first { $0.uid == id } }
        try s.setPreferredInput(port)
        // Estéreo do próprio aparelho quando o microfone oferece o padrão polar estéreo.
        if settings.channels == 2, let mic = port ?? s.currentRoute.inputs.first, mic.portType == .builtInMic,
           let source = mic.dataSources?.first(where: { $0.supportedPolarPatterns?.contains(.stereo) == true }) {
            try? source.setPreferredPolarPattern(.stereo); try? mic.setPreferredDataSource(source); try? s.setPreferredInputOrientation(.landscapeRight)
        }
        if s.maximumInputNumberOfChannels > 0 { try? s.setPreferredInputNumberOfChannels(min(settings.channels, s.maximumInputNumberOfChannels)) }
    }
    private func settingChanged(_ old: AudioRecordSettings) {
        sink?.gain = Float(audioGain(settings.gain))
        monitor?.outputVolume = settings.monitor && headphones ? 1 : 0
        if !active, old.input != settings.input || old.voice != settings.voice || old.channels != settings.channels { prepareInputs() }
    }

    // MARK: Gravar

    func toggle() { active ? stop() : record() }
    func record() {
        guard phase == .idle else { return }
        Task {
            guard await AVAudioApplication.requestRecordPermission() else { library.error = AudioStudioError.denied(L("Sem acesso ao microfone. Libere o acesso nas configurações do sistema.")).localizedDescription; return }
            guard phase == .idle else { return }
            if settings.countdown > 0 {
                counter = Task {
                    for n in stride(from: settings.countdown, to: 0, by: -1) {
                        phase = .counting(n)
                        UIAccessibility.post(notification: .announcement, argument: "\(n)")
                        try? await Task.sleep(for: .seconds(1))
                        if Task.isCancelled { phase = .idle; return }
                    }
                    begin()
                }
            } else { begin() }
        }
    }
    private func begin() {
        do {
            NotificationCenter.default.post(name: .gcpPauseMusic, object: nil)
            try configure()
            try FileManager.default.createDirectory(at: AudioTake.root, withIntermediateDirectories: true)
            let stamp = Date().formatted(.dateTime.day().month(.twoDigits).year().hour().minute().second())
            let typed = name.trimmingCharacters(in: .whitespaces)
            let take = AudioTake(name: typed.isEmpty ? AudioPaths.safe("\(L("Gravação")) \(stamp)") : typed)
            guard let f = AVAudioFormat(standardFormatWithSampleRate: settings.sampleRate, channels: AVAudioChannelCount(settings.channels)) else { throw AudioStudioError.format("\(settings.sampleRate)") }
            let s = AudioRecordSink(try AudioRawWriter(take.raw, sampleRate: settings.sampleRate, channels: settings.channels), f)
            s.gain = Float(audioGain(settings.gain))
            try take.store()
            sink = s; current = take
            do { try startEngine() } catch { try? s.close(); take.delete(); sink = nil; current = nil; throw error }
            markers = []; wave = []; seconds = 0; hold = 0; clipped = false
            phase = .recording
            UIApplication.shared.isIdleTimerDisabled = true
            startClock()
        } catch { phase = .idle; library.error = error.localizedDescription }
    }
    private func startEngine() throws {
        engine?.stop()
        let e = AVAudioEngine(), input = e.inputNode
        if settings.voice { try? input.setVoiceProcessingEnabled(true) }
        let f = input.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0, let sink else { throw AudioStudioError.message(L("Nenhuma entrada de áudio disponível.")) }
        // O monitor também mantém o grafo ativo; fica mudo sem fones para não dar microfonia.
        let m = AVAudioMixerNode()
        e.attach(m)
        e.connect(input, to: m, format: f); e.connect(m, to: e.mainMixerNode, format: nil)
        m.outputVolume = settings.monitor && headphones ? 1 : 0
        input.installTap(onBus: 0, bufferSize: 2048, format: f) { b, _ in sink.take(b) }
        e.prepare()
        try e.start()
        engine = e; monitor = m; refreshRoute()
    }
    /// A entrada mudou (fone conectado…): religa o motor e continua no mesmo arquivo.
    private func restart() {
        engine?.inputNode.removeTap(onBus: 0)
        do { try startEngine() } catch { pause(); library.error = error.localizedDescription }
    }
    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                self?.meter()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    private func meter() {
        guard let sink else { return }
        let m = sink.meters()
        if let e = m.error { library.error = e.localizedDescription; stop(); return }
        peak = max(m.peak, peak * 0.8); rms = max(m.rms, rms * 0.8); hold = max(m.peak, hold * 0.985); clipped = m.clip
        wave += m.wave; if wave.count > 400 { wave.removeFirst(wave.count - 400) }
        seconds = Double(sink.frames) / settings.sampleRate
    }
    func resetClip() { sink?.resetClip(); clipped = false }
    func pause() {
        guard phase == .recording else { return }
        engine?.pause(); clock?.cancel(); meter(); peak = 0; rms = 0; phase = .paused
    }
    func resume() {
        guard phase == .paused else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if let engine, engine.outputConnectionPoints(for: engine.inputNode, outputBus: 0).isEmpty == false { do { try engine.start() } catch { try startEngine() } } else { try startEngine() }
            phase = .recording; startClock()
        } catch { library.error = error.localizedDescription }
    }
    func togglePause() { phase == .paused ? resume() : pause() }
    func mark() {
        guard phase == .recording || phase == .paused, var t = current else { return }
        markers.append(seconds); t.markers = markers; current = t; try? t.store()
        Busy.shared.say(L("Marcador em {0}", AudioTime.clock(seconds)))
    }
    private func interrupted(_ began: Bool, _ canResume: Bool) {
        if began {
            if case .counting = phase { stop() }
            if phase == .recording { pause(); resumeAfter = true }
        } else if resumeAfter { resumeAfter = false; if canResume { resume() } }
    }
    func stop() {
        if case .counting = phase { counter?.cancel(); phase = .idle; return }
        guard active, let sink, var t = current else { return }
        clock?.cancel()
        engine?.inputNode.removeTap(onBus: 0); engine?.stop()
        engine = nil; monitor = nil; self.sink = nil; current = nil
        phase = .idle; peak = 0; rms = 0; resumeAfter = false
        UIApplication.shared.isIdleTimerDisabled = false
        do { try sink.close() } catch { library.error = error.localizedDescription }
        seconds = Double(sink.frames) / settings.sampleRate
        guard sink.frames > 0 else { t.delete(); return }
        t.finished = true; t.duration = seconds; t.markers = markers
        do { try t.store() } catch { library.error = error.localizedDescription }
        takes.insert(t, at: 0); name = ""
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        onFinish?(t)
        if settings.autosave { save(t) }
    }
}
