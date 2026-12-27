import AVFoundation
import SwiftUI

/// Microfone → detecção de altura, e sons de referência. Um só motor de áudio.
@MainActor
final class TunerEngine: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var freq = 0.0
    @Published private(set) var level: Float = 0
    @Published var problem: String?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayer?
    private let ring = SampleRing(8192)
    private var timer: Timer?
    private var recent: [Double] = []
    private var silent = 0
    private var rate = 48000.0
    private var measuring = false

    /// Últimas amostras do microfone, escritas pela thread de áudio.
    private final class SampleRing: @unchecked Sendable {
        private let lock = NSLock()
        private var data: [Float]
        private var at = 0
        init(_ n: Int) { data = [Float](repeating: 0, count: n) }
        func write(_ p: UnsafePointer<Float>, _ n: Int) { lock.lock(); for i in 0..<n { data[at] = p[i]; at = (at + 1) % data.count }; lock.unlock() }
        func snapshot() -> [Float] { lock.lock(); defer { lock.unlock() }; return Array(data[at...] + data[..<at]) }
        func clear() { lock.lock(); for i in data.indices { data[i] = 0 }; lock.unlock() }
    }

    func start() async {
        problem = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = L("Não foi possível usar o microfone. Verifique a permissão de áudio do aparelho."); return
        }
        MusicQueue.shared.pause(); stopTone()
        do {
            let s = AVAudioSession.sharedInstance()
            // Sem cancelamento de eco nem ganho automático, que distorcem a altura.
            try s.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try s.setActive(true)
            let e = AVAudioEngine(), input = e.inputNode, f = input.outputFormat(forBus: 0)
            guard f.sampleRate > 0, f.channelCount > 0 else { throw MusicFormatError.empty }
            rate = f.sampleRate; ring.clear()
            let ring = ring
            input.installTap(onBus: 0, bufferSize: 1024, format: f) { b, _ in if let d = b.floatChannelData { ring.write(d[0], Int(b.frameLength)) } }
            e.prepare(); try e.start()
            engine = e; listening = true
            let t = Timer(timeInterval: 0.07, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.measure() } }
            RunLoop.main.add(t, forMode: .common); timer = t
        } catch {
            stop()
            problem = L("Não foi possível usar o microfone. Verifique a permissão de áudio do aparelho.") + "\n" + error.localizedDescription
        }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil
        listening = false; freq = 0; level = 0; recent = []
        if player?.isPlaying != true { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    private func measure() {
        guard listening, !measuring, player?.isPlaying != true else { return }
        measuring = true
        let x = ring.snapshot(), sr = rate
        Task.detached(priority: .userInitiated) {
            // Janela curta para o ponteiro reagir; a longa, só para os graves.
            var r = TunerDSP.detect(Array(x.suffix(4096)), rate: sr)
            if r.freq == 0 || r.freq < 70 { r = TunerDSP.detect(x, rate: sr) }
            let out = r
            await MainActor.run { self.got(out) }
        }
    }
    private func got(_ r: (freq: Double, clarity: Float, rms: Float)) {
        measuring = false
        guard listening else { return }
        level = r.rms
        guard r.freq > 0, r.clarity > 0.85 else { silent += 1; if silent > 12 { freq = 0; recent = [] }; return }
        silent = 0
        if let l = recent.last, abs(TunerDSP.cents(r.freq, l)) > 80 { recent = [] }
        recent.append(r.freq); if recent.count > 5 { recent.removeFirst() }
        freq = recent.sorted()[recent.count / 2]
    }

    func tone(_ kind: TunerDSP.Tone, _ f: Double) {
        MusicQueue.shared.pause()
        do {
            if !listening { let s = AVAudioSession.sharedInstance(); try s.setCategory(.playback); try s.setActive(true) }
            let y = TunerDSP.tone(kind, f, rate: 44100)
            player = try AVAudioPlayer(data: Self.wav(y, 44100)); player?.play()
        } catch { problem = error.localizedDescription }
    }
    func stopTone() { player?.stop(); player = nil }
    static func wav(_ x: [Float], _ rate: Int) -> Data {
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let pcm = x.reduce(into: Data(capacity: x.count * 2)) { $0 += le(Int16(max(-1, min(1, $1)) * 32767)) }
        let byteRate = UInt32(rate * 2)
        var d = Data("RIFF".utf8)
        d.append(le(UInt32(36 + pcm.count)))
        d.append(Data("WAVEfmt ".utf8))
        for x in [le(UInt32(16)), le(UInt16(1)), le(UInt16(1)), le(UInt32(rate)), le(byteRate), le(UInt16(2)), le(UInt16(16))] as [Data] { d.append(x) }
        d.append(Data("data".utf8))
        d.append(le(UInt32(pcm.count)))
        d.append(pcm)
        return d
    }
}

struct TunerView: View {
    @StateObject private var engine = TunerEngine()
    @ObservedObject private var prefs = MusicStore.shared.prefs
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var target = 0
    @State private var inTuneSince: Date?
    @State private var done: Set<Int> = []

    private var instrument: TunerDSP.Instrument { TunerDSP.instruments.first { $0.id == prefs.value.tuner.instrument } ?? TunerDSP.instruments[0] }
    private var tuning: TunerDSP.Tuning { instrument.tunings.first { $0.id == prefs.value.tuner.tuning } ?? instrument.tunings[0] }
    private var a4: Double { prefs.value.tuner.a4 }
    private func pitch(_ s: String) -> Double { TunerDSP.frequency(TunerDSP.midi(s), a4: a4) }

    /// Nota mostrada, desvio em cents e a corda reconhecida.
    private var reading: (note: String, cents: Double, string: Int?)? {
        guard engine.freq > 0 else { return nil }
        let l = tuning.strings
        let i = prefs.value.tuner.auto ? (l.indices.min { abs(TunerDSP.cents(engine.freq, pitch(l[$0]))) < abs(TunerDSP.cents(engine.freq, pitch(l[$1]))) } ?? 0) : min(target, l.count - 1)
        let c = TunerDSP.cents(engine.freq, pitch(l[i]))
        if abs(c) <= 150 || !prefs.value.tuner.auto { return (String(l[i].dropLast()), c, i) }
        // Longe de qualquer corda: mostra a nota cromática mais próxima.
        let m = Int((69 + 12 * log2(engine.freq / a4)).rounded())
        return (TunerDSP.noteName(m), TunerDSP.cents(engine.freq, TunerDSP.frequency(m, a4: a4)), nil)
    }

    var body: some View {
        let r = reading, ok = r.map { abs($0.cents) <= 5 } ?? false
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text(r?.note ?? "–").font(.system(size: 84, weight: .bold, design: .rounded)).foregroundStyle(ok ? .green : p.text)
                    Text(engine.freq > 0 ? String(format: "%.1f Hz", engine.freq) : " ").font(.subheadline.monospacedDigit()).foregroundStyle(p.dim)
                    TunerNeedle(cents: r?.cents, ok: ok).frame(height: 120).frame(maxWidth: 460)
                    Text(status(r, ok)).font(.headline).foregroundStyle(ok ? .green : p.text)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 8) {
                    ForEach(Array(tuning.strings.enumerated()), id: \.offset) { i, s in
                        let on = r?.string == i || (!prefs.value.tuner.auto && target == i)
                        Button { target = i; engine.tone(prefs.value.tuner.tone, pitch(s)) } label: {
                            VStack(spacing: 2) { Text(String(s.dropLast())).font(.title3.bold()); Text(done.contains(i) ? "✓" : "\(tuning.strings.count - i)ª").font(.caption2) }
                                .frame(maxWidth: 70, minHeight: 56).foregroundStyle(on ? p.background : p.text).background(on ? p.accent : done.contains(i) ? Color.green.opacity(0.35) : p.surface, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).accessibilityLabel(Text(L("{0}ª corda", tuning.strings.count - i) + ", " + s)).accessibilityHint(Text("clique para ouvir"))
                    }
                }
                Button(engine.listening ? "Parar microfone" : "Ligar microfone", systemImage: engine.listening ? "mic.slash.fill" : "mic.fill") { if engine.listening { engine.stop() } else { Task { await engine.start() } } }.buttonStyle(.gcpPrimary)
                if let e = engine.problem {
                    Text(e).font(.subheadline).multilineTextAlignment(.center)
                    if AVAudioApplication.shared.recordPermission == .denied, let u = URL(string: UIApplication.openSettingsURLString) { Button("Abrir Ajustes") { openURL(u) }.buttonStyle(.gcp) }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Automático", isOn: .store(prefs, \.tuner.auto))
                    Text("Instrumento").font(.subheadline)
                    ChoiceChips(options: TunerDSP.instruments.map { ($0.id, $0.name) }, selection: .store(prefs, \.tuner.instrument))
                    Text("Afinação").font(.subheadline)
                    ChoiceChips(options: instrument.tunings.map { ($0.id, $0.name) }, selection: Binding(get: { tuning.id }, set: { prefs.value.tuner.tuning = $0 }))
                    Text("Som de referência").font(.subheadline)
                    ChoiceChips(options: TunerDSP.Tone.allCases.map { ($0, $0.name) }, selection: .store(prefs, \.tuner.tone))
                    AdjustSlider("Lá de referência (Hz)", value: .store(prefs, \.tuner.a4), range: 415...466, neutral: 440)
                    Button("Tocar o Lá de referência", systemImage: "tuningfork") { engine.tone(.fork, a4) }.buttonStyle(.gcp)
                    Text("Toque uma corda solta perto do microfone. No modo automático o afinador reconhece a corda; toque numa corda acima para ouvir o som de referência (e, no modo manual, fixá-la como alvo). Pause a música enquanto afina.").font(.caption).foregroundStyle(p.dim)
                }.frame(maxWidth: 560)
            }.padding().frame(maxWidth: .infinity)
        }
        .background(p.background).navigationTitle("Afinador").navigationBarTitleDisplayMode(.inline)
        .onChange(of: engine.freq) { hold(reading) }
        .onChange(of: prefs.value.tuner.instrument) { done = []; target = 0 }
        .onChange(of: prefs.value.tuner.tuning) { done = []; target = 0 }
        .onDisappear { engine.stop(); engine.stopTone() }
    }
    private func status(_ r: (note: String, cents: Double, string: Int?)?, _ ok: Bool) -> String {
        guard let r else { return engine.listening ? L("Toque uma corda…") : " " }
        let n = Int(abs(r.cents).rounded())
        return ok ? L("Afinada ✓") : r.cents < 0 ? L("Apertar ↑ ({0} cents abaixo)", n) : L("Afrouxar ↓ ({0} cents acima)", n)
    }
    /// Marca a corda depois de 0,7 s afinada.
    private func hold(_ r: (note: String, cents: Double, string: Int?)?) {
        guard let r, let i = r.string, abs(r.cents) <= 5 else { inTuneSince = nil; return }
        if let t = inTuneSince { if Date().timeIntervalSince(t) > 0.7, done.insert(i).inserted { UINotificationFeedbackGenerator().notificationOccurred(.success) } } else { inTuneSince = Date() }
    }
}
private struct TunerNeedle: View {
    let cents: Double?, ok: Bool
    @Environment(\.palette) private var p
    var body: some View {
        let v = max(-50, min(50, cents ?? 0))
        GeometryReader { g in
            let c = CGPoint(x: g.size.width / 2, y: g.size.height), r = min(g.size.width / 2, g.size.height) - 4
            Canvas { x, _ in
                for i in stride(from: -50, through: 50, by: 10) {
                    let a = Double(i) / 50 * 65 * .pi / 180, d = CGPoint(x: sin(a), y: -cos(a)), len: CGFloat = i == 0 ? 20 : 11
                    var path = Path(); path.move(to: CGPoint(x: c.x + d.x * r, y: c.y + d.y * r)); path.addLine(to: CGPoint(x: c.x + d.x * (r - len), y: c.y + d.y * (r - len)))
                    x.stroke(path, with: .color(i == 0 ? .green : p.dim), lineWidth: i == 0 ? 3 : 1.5)
                }
            }
            Capsule().fill(ok ? Color.green : p.accent).frame(width: 4, height: r - 16).offset(y: -(r - 16) / 2).rotationEffect(.degrees(v / 50 * 65)).position(c).opacity(cents == nil ? 0.25 : 1).animation(.easeOut(duration: 0.12), value: v)
            Circle().fill(p.text).frame(width: 12, height: 12).position(c)
        }.accessibilityHidden(true)
    }
}
