import AVFoundation
import SwiftUI


enum AudioStudioAudioSession {
    static func playback() throws {
        let s = AVAudioSession.sharedInstance()
        if s.category != .playAndRecord { try s.setCategory(.playback, mode: .default) }
        try s.setActive(true)
        NotificationCenter.default.post(name: .gcpPauseMusic, object: nil)
    }
}

/// Alimenta um AVAudioPlayerNode com blocos renderizados da linha do tempo, com repetição e troca a quente.
final class AudioTimelineFeeder: @unchecked Sendable {
    private let node: AVAudioPlayerNode, format: AVAudioFormat
    private let queue = DispatchQueue(label: "gcp.audio.feeder", qos: .userInitiated)
    private var renderer: AudioEditRenderer?
    private var position = 0, end = 0, loop: Range<Int>?, generation = 0, pending = 0
    private var finished: (@Sendable () -> Void)?

    init(node: AVAudioPlayerNode, format: AVAudioFormat) { self.node = node; self.format = format }

    func start(_ r: AudioEditRenderer, from: Int, to: Int, loop: Range<Int>?, finished: @escaping @Sendable () -> Void) {
        queue.sync {
            generation += 1; renderer = r; position = from; end = to; self.loop = loop; pending = 0; self.finished = finished
            for _ in 0..<4 { feed(generation) }
        }
    }
    func stop() { queue.sync { generation += 1; renderer = nil; finished = nil } }

    private func feed(_ g: Int) {
        guard g == generation, let r = renderer else { return }
        let limit = loop?.upperBound ?? end
        if position >= limit {
            if let loop, !loop.isEmpty { position = loop.lowerBound } else {
                if pending == 0 { let f = finished; finished = nil; f?() }
                return
            }
        }
        let n = min(Int(format.sampleRate * 0.2), limit - position)
        guard let b = AVAudioPCMBuffer.from(r.render(at: position, count: n), format: format) else { return }
        position += n; pending += 1
        node.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async { guard g == self.generation else { return }; self.pending -= 1; self.feed(g) }
        }
    }
}

/// Transporte: tocar, pausar, repetir trecho e arrastar o cursor ouvindo (como fita).
@MainActor
final class AudioStudioPlayer: ObservableObject {
    @Published private(set) var playing = false
    @Published var position = 0
    private var engine: AVAudioEngine?, node: AVAudioPlayerNode?, scrubNode: AVAudioPlayerNode?, feeder: AudioTimelineFeeder?
    private var format: AVAudioFormat?
    private var origin = 0, loop: Range<Int>?, clock: Task<Void, Never>?, limit = 0
    private var observers: [NSObjectProtocol] = []
    private var lastScrub: (pos: Int, time: CFTimeInterval)?

    init() {
        let c = NotificationCenter.default
        observers.append(c.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        })
        observers.append(c.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        })
        observers.append(c.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { guard let self, let e = n.object as? AVAudioEngine, e === self.engine else { return }; self.pause(); self.tearDown() }
        })
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver); engine?.stop() }

    private func prepare(_ rate: Double, _ channels: Int) throws {
        if let format, format.sampleRate == rate, Int(format.channelCount) == channels, let engine {
            if !engine.isRunning { try AudioStudioAudioSession.playback(); try engine.start() }
            return
        }
        tearDown()
        try AudioStudioAudioSession.playback()
        guard let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)) else { throw AudioStudioError.format("\(rate)") }
        let e = AVAudioEngine(), n = AVAudioPlayerNode(), s = AVAudioPlayerNode()
        e.attach(n); e.attach(s)
        e.connect(n, to: e.mainMixerNode, format: f); e.connect(s, to: e.mainMixerNode, format: f)
        try e.start()
        engine = e; node = n; scrubNode = s; format = f; feeder = AudioTimelineFeeder(node: n, format: f)
    }
    func tearDown() {
        clock?.cancel(); feeder?.stop(); node?.stop(); scrubNode?.stop(); engine?.stop()
        engine = nil; node = nil; scrubNode = nil; feeder = nil; format = nil; playing = false
    }

    func play(_ r: AudioEditRenderer, from: Int, to: Int? = nil, loop: Range<Int>? = nil) throws {
        let end = min(r.doc.frames, to ?? r.doc.frames)
        var start = max(0, from)
        if let loop, !loop.contains(start) { start = loop.lowerBound }
        guard end > start else { return }
        try prepare(r.doc.sampleRate, r.doc.channels)
        feeder?.stop(); node?.stop(); scrubNode?.stop()
        origin = start; self.loop = loop; limit = end; position = start
        feeder?.start(r, from: start, to: end, loop: loop) { [weak self] in Task { @MainActor in self?.ended(end) } }
        node?.play()
        playing = true
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }
    private func ended(_ at: Int) {
        guard playing else { return }
        clock?.cancel(); feeder?.stop(); node?.stop(); playing = false; position = at
    }
    private func tick() {
        guard playing, let node, let t = node.lastRenderTime, t.isSampleTimeValid, let p = node.playerTime(forNodeTime: t) else { return }
        var pos = origin + Int(max(0, p.sampleTime))
        if let loop, !loop.isEmpty, pos >= loop.upperBound { pos = loop.lowerBound + (pos - loop.lowerBound) % loop.count }
        position = min(limit, pos)
    }
    func pause() {
        guard playing else { return }
        tick(); clock?.cancel(); feeder?.stop(); node?.stop(); playing = false
    }

    /// Som de fita: toca o pedaço entre o ponto anterior e o novo na velocidade do gesto (até 4×).
    func scrub(_ r: AudioEditRenderer, to pos: Int) {
        pause()
        let now = CACurrentMediaTime()
        defer { position = pos }
        guard let last = lastScrub, now - last.time < 0.4 else { lastScrub = (pos, now); return }
        guard now - last.time > 0.03 else { return }
        lastScrub = (pos, now)
        let out = Int(r.doc.sampleRate * min(0.12, now - last.time)), dist = pos - last.pos
        guard out > 64, dist != 0 else { return }
        do {
            try prepare(r.doc.sampleRate, r.doc.channels)
            guard let format, let scrubNode else { return }
            let speed = max(-4, min(4, Double(dist) / Double(out))), span = Int(abs(speed) * Double(out)) + 2
            let from = max(0, speed > 0 ? pos - span : pos), src = r.render(at: from, count: span)
            var block = src
            for c in src.indices {
                block[c] = (0..<out).map { (i: Int) -> Float in
                    let x: Double = speed > 0 ? Double(i) * speed : Double(span - 2) + Double(i) * speed
                    let k = max(0, min(span - 2, Int(x))), f = Float(x - Double(k))
                    let edge: Float = min(1, Float(min(i, out - 1 - i)) / 64)
                    return (src[c][k] * (1 - f) + src[c][k + 1] * f) * edge
                }
            }
            guard let b = AVAudioPCMBuffer.from(block, format: format) else { return }
            scrubNode.scheduleBuffer(b, at: nil, options: .interrupts)
            scrubNode.play()
        } catch { MediaLibrary.shared.error = error.localizedDescription }
    }
    func endScrub() { lastScrub = nil }
}
