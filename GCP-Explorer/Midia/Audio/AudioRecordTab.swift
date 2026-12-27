import AVFoundation
import SwiftUI

struct AudioRecordTab: View {
    @ObservedObject var r: AudioRecorderEngine
    let edit: (AudioTake) -> Void
    let transcribe: (AudioTake) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.roomy) private var roomy
    @StateObject private var player = AudioStudioPlayer()
    @State private var listening: UUID?
    @State private var deleting: AudioTake?
    @State private var renaming: AudioTake?
    @State private var text = ""
    @State private var share: SharePayload?

    var body: some View {
        ScrollView {
            if roomy {
                HStack(alignment: .top, spacing: 18) { VStack(spacing: 16) { deck; takes }; options.frame(width: 330) }.padding(16)
            } else {
                VStack(spacing: 16) { deck; options; takes }.padding(12)
            }
        }
        .background {
            AudioKeyShortcut(key: "r", modifiers: []) { r.toggle() }; AudioKeyShortcut(key: " ", modifiers: []) { r.toggle() }
            AudioKeyShortcut(key: "p", modifiers: []) { if r.active { r.togglePause() } }; AudioKeyShortcut(key: "s", modifiers: []) { if r.active { r.stop() } }
            AudioKeyShortcut(key: "m", modifiers: []) { r.mark() }
        }
        .onAppear { r.prepareInputs() }
        .onDisappear { player.tearDown() }
        .confirmationDialog("Excluir esta gravação?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { t in
            Button("Excluir", role: .destructive) { if listening == t.id { player.pause() }; r.delete(t) }
        } message: { t in Text(t.saved ? "A cópia salva na biblioteca continua lá." : "Ela ainda não foi salva na biblioteca.") }
        .alert("Renomear", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { t in
            TextField("Nome do áudio", text: $text)
            Button("OK") { r.rename(t, text) }
            Button("Cancelar", role: .cancel) {}
        }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
    }

    private var status: String {
        switch r.phase {
        case .idle: L("Pronto para gravar")
        case .counting(let n): L("Começando em {0}…", n)
        case .recording: L("Gravando")
        case .paused: L("Pausado")
        }
    }
    private var deck: some View {
        VStack(spacing: 14) {
            HStack { if r.phase == .recording { Circle().fill(.red).frame(width: 10, height: 10) }; Text(status).font(.headline) }.accessibilityAddTraits(.updatesFrequently)
            Text(AudioTime.clock(r.seconds)).font(.system(size: 52, weight: .light).monospacedDigit()).minimumScaleFactor(0.5).lineLimit(1)
            Canvas { g, sz in
                let n = Int(sz.width / 3)
                for (i, v) in r.wave.suffix(n).enumerated() {
                    let h = max(2, CGFloat(min(1, v)) * sz.height)
                    g.fill(Path(roundedRect: CGRect(x: CGFloat(i) * 3, y: (sz.height - h) / 2, width: 2, height: h), cornerRadius: 1), with: .color(v >= 0.999 ? .red : palette.accent))
                }
            }.frame(height: 90).background(palette.deep, in: RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
            meter
            HStack(spacing: 18) {
                Button("Marcador", systemImage: "mappin", action: r.mark).labelStyle(.iconOnly).frame(width: 52, height: 52).background(palette.surface, in: Circle()).disabled(r.phase != .recording && r.phase != .paused)
                Button(action: r.toggle) {
                    ZStack {
                        Circle().stroke(palette.text.opacity(0.4), lineWidth: 3).frame(width: 84, height: 84)
                        RoundedRectangle(cornerRadius: r.active ? 8 : 34).fill(.red).frame(width: r.active ? 34 : 68, height: r.active ? 34 : 68)
                    }
                }.buttonStyle(.plain).accessibilityLabel(Text(r.active ? "Parar" : "Gravar"))
                Button(r.phase == .paused ? "Continuar" : "Pausar", systemImage: r.phase == .paused ? "play.fill" : "pause.fill", action: r.togglePause).labelStyle(.iconOnly).frame(width: 52, height: 52).background(palette.surface, in: Circle()).disabled(r.phase != .recording && r.phase != .paused)
            }
            if !r.markers.isEmpty { Text(r.markers.map { AudioTime.clock($0) }.joined(separator: " · ")).font(.caption.monospacedDigit()).foregroundStyle(palette.dim) }
            Text("R ou Espaço grava/para · P pausa · M marcador").font(.caption).foregroundStyle(palette.dim)
        }.frame(maxWidth: .infinity).padding(16).background(palette.panel, in: RoundedRectangle(cornerRadius: 14))
    }
    private var meter: some View {
        let db: (Float) -> Double = { max(0, 1 + audioDb(Double($0)) / 60) }
        return VStack(spacing: 4) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.deep)
                    LinearGradient(stops: [.init(color: .green, location: 0), .init(color: .yellow, location: 0.8), .init(color: .red, location: 1)], startPoint: .leading, endPoint: .trailing)
                        .mask(alignment: .leading) { ZStack(alignment: .leading) { Capsule().frame(width: g.size.width * db(r.peak)).opacity(0.45); Capsule().frame(width: g.size.width * db(r.rms)) } }
                    Rectangle().fill(palette.text).frame(width: 2).offset(x: g.size.width * db(r.hold))
                }
            }.frame(height: 14)
            HStack {
                Text("\(L("pico")) \(r.hold > 0 ? String(format: "%.1f dB", audioDb(Double(r.hold))) : "−∞") · RMS \(r.rms > 0 ? String(format: "%.1f dB", audioDb(Double(r.rms))) : "−∞")").font(.caption.monospacedDigit()).foregroundStyle(palette.dim)
                Spacer()
                if r.clipped { Button("Saturou (toque para zerar)", action: r.resetClip).font(.caption.bold()).foregroundStyle(.red).frame(minHeight: 32) }
            }
        }.accessibilityElement(children: .combine)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelSection("Entrada") {
                HStack {
                    Menu {
                        Button("Entrada padrão do sistema") { r.settings.input = nil }
                        ForEach(r.inputs, id: \.uid) { p in Button { r.settings.input = p.uid } label: { if r.settings.input == p.uid { Label(p.portName, systemImage: "checkmark") } else { Text(p.portName) } } }
                    } label: { Label(r.inputName.isEmpty ? L("Entrada padrão do sistema") : r.inputName, systemImage: "mic").lineLimit(1).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading) }
                    Button("Atualizar", systemImage: "arrow.clockwise") { r.prepareInputs(); r.refreshRoute() }.labelStyle(.iconOnly).frame(width: 40, height: 40)
                }
                Text("Modo").font(.caption).foregroundStyle(palette.dim)
                ChoiceChips(options: [(true, "Voz (limpeza automática)"), (false, "Estúdio (sinal puro)")], selection: $r.settings.voice)
                Text(r.settings.voice ? "Ideal para notas de voz com o microfone do computador ou do celular." : "Para placas de som e interfaces de áudio: sem cancelamento de eco, sem supressão de ruído e sem controle automático de ganho.").font(.caption).foregroundStyle(palette.dim)
                Text("Canais").font(.caption).foregroundStyle(palette.dim)
                ChoiceChips(options: [(1, "Mono"), (2, "Estéreo")], selection: $r.settings.channels)
                Text("Taxa de amostragem").font(.caption).foregroundStyle(palette.dim)
                ChoiceChips(options: [(44100, "44,1 kHz"), (48000, "48 kHz"), (96000, "96 kHz"), (16000, "16 kHz (voz)")], selection: $r.settings.sampleRate)
            }.disabled(r.active)
            AdjustSlider("Ganho de entrada", value: $r.settings.gain, range: -12...24, step: 0.5, format: { String(format: "%+.1f dB", $0) })
            Toggle("Ouvir a entrada (use fones)", isOn: $r.settings.monitor)
            if r.settings.monitor, !r.headphones { Text("Conecte fones para ouvir a entrada sem microfonia.").font(.caption).foregroundStyle(.orange) }
            PanelSection("Gravação") {
                TextField("Nome do áudio", text: $r.name).padding(.horizontal, 10).frame(minHeight: 40).background(palette.surface, in: RoundedRectangle(cornerRadius: 8)).disabled(r.active)
                Text("Contagem antes de gravar").font(.caption).foregroundStyle(palette.dim)
                ChoiceChips(options: [(0, "Sem contagem"), (3, "3 s"), (5, "5 s"), (10, "10 s")], selection: $r.settings.countdown)
                Text("Formato").font(.caption).foregroundStyle(palette.dim)
                AudioFormatPicker(format: $r.settings.format, quality: $r.settings.quality)
                Toggle("Salvar cada gravação na biblioteca", isOn: $r.settings.autosave)
            }
        }
    }

    private var takes: some View {
        PanelSection("Gravações") {
            if r.takes.isEmpty { Text("As gravações aparecem aqui, mesmo se o app for fechado no meio.").font(.footnote).foregroundStyle(palette.dim) }
            ForEach(r.takes) { t in
                HStack(spacing: 4) {
                    AudioTakePlay(player: player, on: listening == t.id) { play(t) }.disabled(r.active)
                    VStack(alignment: .leading) {
                        Text(t.name).lineLimit(1)
                        Text("\(AudioTime.clock(t.duration, cents: false)) · \(t.saved ? L("salvo") : L("não salvo"))").font(.caption.monospacedDigit()).foregroundStyle(t.saved ? palette.dim : .orange)
                    }
                    Spacer(minLength: 0)
                    Button("Editar", systemImage: "waveform.path") { player.pause(); edit(t) }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                    Menu {
                        Button("Transcrever", systemImage: "text.quote") { player.pause(); transcribe(t) }
                        Button("Salvar na biblioteca", systemImage: "square.and.arrow.down") { r.save(t) }
                        Button("Compartilhar", systemImage: "square.and.arrow.up") { Busy.shared.run("Processando o áudio…") { share = SharePayload(urls: [try await r.exported(t)]) } }
                        Button("Renomear", systemImage: "pencil") { text = t.name; renaming = t }
                        Button("Excluir", systemImage: "trash", role: .destructive) { deleting = t }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }.accessibilityLabel(Text("Mais opções"))
                }.disabled(r.active)
            }
        }
    }
    private func play(_ t: AudioTake) {
        if player.playing, listening == t.id { player.pause(); return }
        do {
            let f = try AudioRawFile(t.raw), same = listening == t.id && player.position < f.frames - 100
            let d = AudioEditDoc(sampleRate: f.sampleRate, channels: f.channelCount, clips: [AudioClipItem(source: "t", frames: f.frames)])
            try player.play(AudioEditRenderer(doc: d, sources: ["t": f]), from: same ? player.position : 0)
            listening = t.id
        } catch { MediaLibrary.shared.error = error.localizedDescription }
    }
}
private struct AudioTakePlay: View {
    @ObservedObject var player: AudioStudioPlayer
    let on: Bool, action: () -> Void
    var body: some View { Button(on && player.playing ? "Pausar" : "Tocar", systemImage: on && player.playing ? "pause.circle.fill" : "play.circle.fill", action: action).labelStyle(.iconOnly).font(.title2).frame(width: 44, height: 44) }
}
