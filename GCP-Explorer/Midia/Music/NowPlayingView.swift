import AVFoundation
import SwiftUI

struct NowPlayingView: View {
    enum Pane: String, CaseIterable { case cover, lyrics, chords, queue, audio, practice, info
        var name: String { switch self { case .cover: "Capa"; case .lyrics: "Letra & Karaokê"; case .chords: "Cifra & Acordes"; case .queue: "Fila"; case .audio: "Áudio"; case .practice: "Ensaio"; case .info: "Detalhes" } }
        static let side: [Pane] = [.lyrics, .chords, .queue, .audio, .practice, .info]
    }
    @ObservedObject var music: MusicQueue
    @ObservedObject var library: MediaLibrary
    @ObservedObject private var store = MusicStore.shared
    @Environment(\.palette) private var p
    @Environment(\.roomy) private var roomy
    @Environment(\.dismiss) private var dismiss
    @AppStorage("music.pane") private var pane = Pane.lyrics
    @State private var sheet: MusicSheet?
    @State private var naming: [UUID]?
    @State private var name = ""
    @State private var wide = false

    init(music: MusicQueue, library: MediaLibrary) { self.music = music; self.library = library }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let t = music.track {
                if roomy {
                    HStack(spacing: 0) {
                        if !wide {
                            ScrollView { VStack(spacing: 16) { MusicCover(key: t.cover).frame(maxWidth: 400); titles(t); MusicSpectrum(music: music).frame(height: 44); controls(t) }.padding(20) }
                                .frame(width: 380).background(p.panel)
                        }
                        VStack(spacing: 0) {
                            HStack {
                                MusicIconButton(wide ? "Mostrar controles" : "Ampliar painel", wide ? "sidebar.left" : "arrow.left.and.right") { wide.toggle() }
                                ChoiceChips(options: Pane.side.map { ($0, $0.name) }, selection: $pane)
                            }.padding(8)
                            content(t)
                            if wide { VStack(spacing: 0) { MusicScrubber(music: music, clock: music.clock); transport }.padding(.horizontal).background(p.panel) }
                        }
                    }
                } else {
                    ChoiceChips(options: Pane.allCases.map { ($0, $0.name) }, selection: $pane).padding(.horizontal).padding(.bottom, 8)
                    if pane == .cover {
                        ScrollView { VStack(spacing: 16) { MusicCover(key: t.cover).frame(maxWidth: 340); titles(t); MusicSpectrum(music: music).frame(height: 40) }.padding() }
                    } else { content(t) }
                    VStack(spacing: 2) {
                        if pane != .cover { Text(t.title + (t.artist.isEmpty ? "" : " · " + t.artist)).font(.caption).foregroundStyle(p.dim).lineLimit(1) }
                        controls(t)
                    }.padding(.horizontal).padding(.vertical, 6).background(p.panel)
                }
            } else {
                ContentUnavailableView("A fila está vazia.", systemImage: "music.note").frame(maxHeight: .infinity)
            }
        }
        .background(p.background.ignoresSafeArea())
        .sheet(item: $sheet) { $0.view.themed().busyOverlay() }
        .alert("Nova playlist", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Nome da playlist", text: $name)
            Button("Salvar") { store.addPlaylist(name, naming ?? []); naming = nil }
            Button("Cancelar", role: .cancel) { naming = nil }
        }
        .background { keys }
        .onAppear { if roomy, pane == .cover { pane = .lyrics } }
        .alert("GCP", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) { Button("OK", role: .cancel) { library.error = nil } } message: { Text(library.error ?? "") }
    }
    private var keys: some View {
        Group {
            Button("") { try? music.toggle() }.keyboardShortcut("p", modifiers: .command)
            Button("") { music.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
            Button("") { music.previous() }.keyboardShortcut(.leftArrow, modifiers: .command)
            Button("") { music.skip(5) }.keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
            Button("") { music.skip(-5) }.keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
        }.opacity(0).accessibilityHidden(true)
    }
    private var header: some View {
        HStack {
            MusicIconButton("Recolher o player", "chevron.down") { dismiss() }
            Spacer()
            if store.prefs.value.hifi { Text("Hi-Fi").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3).background(p.accent, in: Capsule()).foregroundStyle(p.background) }
            RoutePickerButton().frame(width: 44, height: 44)
            if let t = music.track {
                MusicIconButton(t.favorite ? "Remover das favoritas" : "Favorita", t.favorite ? "heart.fill" : "heart", on: t.favorite) { store.toggleFavorite([t.id]) }
                Menu { MusicTrackActions(tracks: [t], music: music, sheet: $sheet, newPlaylist: { name = ""; naming = $0 }) } label: { Image(systemName: "ellipsis.circle").font(.system(size: 18)).frame(width: 44, height: 44) }.accessibilityLabel(Text("Ações"))
            }
        }.padding(.horizontal, 8)
    }
    private func titles(_ t: MusicTrack) -> some View {
        VStack(spacing: 4) {
            Text(t.title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3)
            Text(t.artistName).foregroundStyle(p.dim).lineLimit(2)
            if !t.album.isEmpty { Text(t.album + (t.year > 0 ? " · \(String(t.year))" : "")).font(.caption).foregroundStyle(p.dim).lineLimit(2) }
            MusicStars(value: t.stars) { store.rate([t.id], $0) }
        }
    }
    private func controls(_ t: MusicTrack) -> some View { VStack(spacing: 4) { MusicScrubber(music: music, clock: music.clock); transport } }
    private var transport: some View {
        HStack(spacing: 0) {
            MusicIconButton("Aleatório", "shuffle", on: music.shuffle) { music.toggleShuffle() }
            Spacer()
            MusicIconButton("Anterior", "backward.fill", size: 22) { music.previous() }
            Button { try? music.toggle() } label: {
                ZStack { Circle().fill(p.accent); if music.loading { ProgressView().tint(p.background) } else { Image(systemName: music.playing ? "pause.fill" : "play.fill").font(.system(size: 24)).foregroundStyle(p.background) } }.frame(width: 60, height: 60)
            }.buttonStyle(.plain).padding(.horizontal, 12).accessibilityLabel(Text(music.playing ? "Pausar" : "Tocar"))
            MusicIconButton("Próxima", "forward.fill", size: 22) { music.next() }
            Spacer()
            let r = music.repeats
            MusicIconButton("Repetir", r == .one ? "repeat.1" : "repeat", on: r != .off) { music.cycleRepeat() }
                .accessibilityValue(Text(r == .off ? "desligado" : r == .all ? "repetir tudo" : "repetir esta faixa"))
        }
    }
    @ViewBuilder private func content(_ t: MusicTrack) -> some View {
        switch pane {
        case .cover, .lyrics: LyricsPane(track: t, music: music).id(t.id)
        case .chords: ChordPane(track: t, music: music).id(t.id)
        case .queue: MusicQueuePane(music: music, newPlaylist: { name = ""; naming = $0 })
        case .audio: MusicAudioPane(music: music)
        case .practice: PracticePane(track: t, music: music, clock: music.clock)
        case .info: MusicInfoPane(track: t, music: music, sheet: $sheet)
        }
    }
}

struct MusicScrubber: View {
    @ObservedObject var music: MusicQueue
    @ObservedObject var clock: MusicClock
    @Environment(\.palette) private var p
    @State private var drag: Double?
    var body: some View {
        let d = max(music.duration, 0.1), at = drag ?? min(clock.position, d)
        VStack(spacing: 0) {
            ZStack {
                if let a = music.loopA {
                    GeometryReader { g in
                        let b = music.loopB ?? d
                        Rectangle().fill(p.accent.opacity(0.3)).frame(width: max(2, g.size.width * CGFloat((b - a) / d)), height: 10).offset(x: g.size.width * CGFloat(a / d), y: g.size.height / 2 - 5)
                    }
                }
                Slider(value: Binding(get: { at }, set: { drag = $0 }), in: 0...d) { on in if !on, let v = drag { music.seek(to: v); drag = nil } }
                    .accessibilityLabel(Text("Posição")).accessibilityValue(Text(MusicText.time(at)))
            }.frame(height: 34)
            HStack { Text(MusicText.time(at)); Spacer(); Text("-" + MusicText.time(max(0, music.duration - at))) }.font(.caption.monospacedDigit()).foregroundStyle(p.dim)
        }
    }
}

struct MusicQueuePane: View {
    @ObservedObject var music: MusicQueue
    let newPlaylist: ([UUID]) -> Void
    @ObservedObject private var store = MusicStore.shared
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("{0} faixa(s)", music.queue.count) + " · " + MusicText.longTime(music.queue.reduce(0) { $0 + store.track(for: $1.item).duration })).font(.caption).foregroundStyle(p.dim)
                Spacer()
                Button("Salvar fila como playlist") { newPlaylist(music.queue.map(\.id)) }.buttonStyle(.gcp)
                Button("Limpar fila") { music.clear() }.buttonStyle(.gcp).disabled(music.queue.count < 2)
            }.padding(.horizontal)
            List {
                ForEach(music.queue, id: \.key) { e in
                    let now = e.key == music.current?.key
                    Button { if now { try? music.toggle() } else { music.jump(to: e) } } label: { MusicTrackRow(track: store.track(for: e.item), current: now, playing: music.playing) }
                        .buttonStyle(.plain).listRowBackground(now ? p.selection : Color.clear)
                        .contextMenu { Button("Remover da fila", systemImage: "minus.circle") { music.remove(e) } }
                }
                .onMove { music.move(from: $0, to: $1) }
                .onDelete { at in at.map { music.queue[$0] }.forEach(music.remove) }
            }.listStyle(.plain).scrollContentBackground(.hidden).environment(\.editMode, .constant(.active))
            if music.nextReady { Label("Próxima faixa pronta para emendar sem intervalo", systemImage: "link").font(.caption).foregroundStyle(p.dim).padding(6) }
        }
    }
}

/// Karaokê ao vivo: usado no painel de letra e no de ensaio.
struct KaraokeControls: View {
    let track: MusicTrack
    @ObservedObject var music: MusicQueue
    @ObservedObject private var prefs = MusicStore.shared.prefs
    @Environment(\.palette) private var p
    @State private var stems = false
    var body: some View {
        let k = prefs.value.karaoke
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Modo Karaokê (Remoção Vocal)", isOn: .store(prefs, \.karaoke.on)).disabled(prefs.value.hifi)
            if prefs.value.hifi { Text("Desligado no modo audiófilo").font(.caption).foregroundStyle(p.dim) }
            else if k.on {
                if music.stemsActive { Label("Instrumental pré-processado ativo e sincronizado no tempo exato.", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(p.accent) }
                else {
                    AdjustSlider("Intensidade da remoção vocal", value: percent(\.strength), range: 0...100, neutral: 95) { "\(Int($0))%" }
                    ChoiceChips(options: [(KaraokeMode.smart, "Inteligente"), (.max, "Máxima")], selection: .store(prefs, \.karaoke.mode))
                    Text(k.mode == .smart ? "Remove a voz do centro e protege bateria e instrumentos abertos no estéreo." : "Remove tudo o que estiver no centro (acima dos graves). Mais forte; pode afetar a bateria.").font(.caption).foregroundStyle(p.dim)
                    if k.mode == .smart { AdjustSlider("Preservar instrumentos", value: percent(\.preserve), range: 0...100, neutral: 50) { "\(Int($0))%" } }
                }
                AdjustSlider("Voz guia", value: percent(\.guide), range: 0...100) { "\(Int($0))%" }
            }
            Button("Karaokê de alta precisão", systemImage: "waveform.path.badge.minus") { stems = true }.buttonStyle(.gcp)
        }
        .sheet(isPresented: $stems) { NavigationStack { VocalSeparationView(item: track.item, library: .shared).toolbar { MusicCloseButton() } }.themed().busyOverlay() }
    }
    private func percent(_ k: WritableKeyPath<KaraokeParams, Float>) -> Binding<Double> {
        Binding(get: { Double(prefs.value.karaoke[keyPath: k]) * 100 }, set: { prefs.value.karaoke[keyPath: k] = Float($0 / 100) })
    }
}

struct PracticePane: View {
    let track: MusicTrack
    @ObservedObject var music: MusicQueue
    @ObservedObject var clock: MusicClock
    @ObservedObject private var prefs = MusicStore.shared.prefs
    @Environment(\.palette) private var p
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PanelSection("Ensaio") {
                    AdjustSlider("Andamento", value: Binding(get: { prefs.value.tempo * 100 }, set: { prefs.value.tempo = $0 / 100 }), range: 50...150, step: 5, neutral: 100) { "\(Int($0))%" }.disabled(prefs.value.hifi)
                    AdjustSlider("Tom", value: .store(prefs, \.semitones), range: -6...6, step: 1).disabled(prefs.value.hifi)
                    if prefs.value.hifi { Text("Desligado no modo audiófilo").font(.caption).foregroundStyle(p.dim) }
                }
                PanelSection("Repetir trecho A–B") {
                    HStack {
                        Button("Marcar A") { music.markA() }.buttonStyle(.gcp)
                        Button("Marcar B") { music.markB() }.buttonStyle(.gcp).disabled(music.loopA == nil)
                        Button("Limpar A–B") { music.clearLoop() }.buttonStyle(.gcp).disabled(music.loopA == nil)
                    }
                    if let a = music.loopA { Text("A \(MusicText.time(a))" + (music.loopB.map { "  –  B \(MusicText.time($0))" } ?? "")).font(.subheadline.monospacedDigit()) }
                }
                PanelSection("Karaokê") { KaraokeControls(track: track, music: music) }
            }.padding()
        }
    }
}

struct MusicAudioPane: View {
    @ObservedObject var music: MusicQueue
    @ObservedObject private var prefs = MusicStore.shared.prefs
    @Environment(\.palette) private var p
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PanelSection("Equalizador (10 bandas)") {
                    Toggle("Ativar", isOn: .store(prefs, \.eqOn)).disabled(prefs.value.hifi)
                    if prefs.value.hifi { Text("Desligado no modo audiófilo").font(.caption).foregroundStyle(p.dim) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(MusicEQ.presets, id: \.id) { x in
                                let on = prefs.value.eq == x.gains
                                Button { prefs.value.eq = x.gains; prefs.value.eqOn = true } label: {
                                    Text(LocalizedStringKey(x.name)).font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36).foregroundStyle(on ? p.background : p.text).background(on ? p.accent : p.surface, in: Capsule())
                                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                            }
                            if !MusicEQ.presets.contains(where: { $0.gains == prefs.value.eq }) { Text("Personalizado").font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36).foregroundStyle(p.background).background(p.accent, in: Capsule()) }
                        }
                    }
                    HStack(spacing: 2) { ForEach(0..<10, id: \.self) { i in EQFader(label: MusicEQ.bands[i] >= 1000 ? "\(Int(MusicEQ.bands[i] / 1000))k" : "\(Int(MusicEQ.bands[i]))", value: band(i)) } }.frame(height: 200).disabled(prefs.value.hifi).opacity(prefs.value.eqOn && !prefs.value.hifi ? 1 : 0.5)
                    MusicSpectrum(music: music, bars: 48).frame(height: 50)
                }
                PanelSection("Reprodução") {
                    AdjustSlider("Volume", value: Binding(get: { prefs.value.volume * 100 }, set: { prefs.value.volume = $0 / 100 }), range: 0...100, neutral: 90) { "\(Int($0))%" }.disabled(prefs.value.hifi)
                    Toggle("Modo audiófilo (Hi-Fi)", isOn: .store(prefs, \.hifi))
                    Text("Caminho de áudio transparente: taxa de amostragem do arquivo, sem equalizador, sem processamento e volume digital em 100%. Ajuste o volume no amplificador ou no sistema.").font(.caption).foregroundStyle(p.dim)
                    Toggle("Reprodução contínua (sem intervalos)", isOn: .store(prefs, \.gapless))
                    AdjustSlider("Transição suave (crossfade)", value: .store(prefs, \.crossfade), range: 0...12, step: 1) { "\(Int($0)) s" }.disabled(prefs.value.hifi)
                    Text("Normalização (ReplayGain)").font(.subheadline)
                    ChoiceChips(options: [(MusicPrefs.Gain.off, "Desligada"), (.track, "Por faixa"), (.album, "Por álbum")], selection: .store(prefs, \.gain)).disabled(prefs.value.hifi)
                    Toggle("Buscar letras automaticamente", isOn: .store(prefs, \.autoLyrics))
                    HStack { Text("Saída de áudio"); Spacer(); RoutePickerButton().frame(width: 44, height: 44) }
                }
                PanelSection("Caminho do sinal") {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, s in HStack { Text(L(s.0)).foregroundStyle(p.dim); Spacer(); Text(s.1).multilineTextAlignment(.trailing) }.font(.subheadline) }
                    Label(clean ? "Transparente" : "Processado", systemImage: clean ? "checkmark.seal.fill" : "slider.horizontal.3").font(.subheadline.weight(.semibold)).foregroundStyle(clean ? p.accent : p.dim)
                }
            }.padding()
        }
    }
    private func band(_ i: Int) -> Binding<Double> { Binding(get: { prefs.value.eq.indices.contains(i) ? prefs.value.eq[i] : 0 }, set: { if prefs.value.eq.indices.contains(i) { prefs.value.eq[i] = $0; prefs.value.eqOn = true } }) }
    private var resampled: Bool { music.rates.file > 0 && music.rates.hardware > 0 && abs(music.rates.file - music.rates.hardware) > 1 }
    private var clean: Bool { !resampled && steps.count <= 3 }
    private var steps: [(String, String)] {
        let v = prefs.value
        var s: [(String, String)] = []
        if let t = music.track { s.append(("Arquivo", t.quality)) }
        if !v.hifi {
            if let g = music.track?.rg.factor(album: v.gain == .album), v.gain != .off, g != 1 { s.append(("Normalização", String(format: "%+.1f dB", 20 * log10(Double(g))))) }
            if v.karaoke.on { s.append(("Karaokê", music.stemsActive ? L("Karaokê de alta precisão") : "\(Int(v.karaoke.strength * 100))%")) }
            if v.semitones != 0 { s.append(("Tom", String(format: "%+.0f", v.semitones))) }
            if v.tempo != 1 { s.append(("Andamento", "\(Int(v.tempo * 100))%")) }
            if v.eqOn, v.eq.contains(where: { $0 != 0 }) { s.append(("Equalizador", MusicEQ.presets.first { $0.gains == v.eq }.map { L($0.name) } ?? L("Personalizado"))) }
            if v.volume != 1 { s.append(("Volume digital", "\(Int(v.volume * 100))%")) }
        }
        if music.rates.hardware > 0 {
            let r = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? L("Padrão do sistema")
            s.append(("Saída", r + " · " + (resampled ? L("Reamostrado para {0}", MusicTrack.khz(music.rates.hardware) + " kHz") : MusicTrack.khz(music.rates.hardware) + " kHz")))
        }
        return s
    }
}
private struct EQFader: View {
    let label: String
    @Binding var value: Double
    @Environment(\.palette) private var p
    @State private var start: Double?
    var body: some View {
        VStack(spacing: 4) {
            Text(value == 0 ? "0" : String(format: "%+.0f", value)).font(.system(size: 10).monospacedDigit()).foregroundStyle(p.dim)
            GeometryReader { g in
                let h = g.size.height - 20, y = CGFloat((12 - value) / 24) * h
                ZStack(alignment: .top) {
                    Capsule().fill(p.text.opacity(0.15)).frame(width: 4).padding(.vertical, 10)
                    Capsule().fill(p.accent).frame(width: 4, height: abs(y - h / 2)).offset(y: min(y, h / 2) + 10)
                    Circle().fill(.white).overlay(Circle().stroke(p.accent, lineWidth: 2)).frame(width: 20, height: 20).offset(y: y)
                }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
                .onTapGesture(count: 2) { value = 0 }
                .gesture(DragGesture(minimumDistance: 4).onChanged { d in
                    if start == nil { start = value }
                    value = max(-12, min(12, ((start ?? 0) - Double(d.translation.height / h) * 24).rounded()))
                }.onEnded { _ in start = nil })
            }
            Text(label).font(.system(size: 10)).foregroundStyle(p.dim)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(Text(label + " Hz")).accessibilityValue(Text(String(format: "%+.0f dB", value)))
        .accessibilityAdjustableAction { value = max(-12, min(12, value + ($0 == .increment ? 1 : -1))) }
    }
}

struct MusicInfoPane: View {
    let track: MusicTrack
    let music: MusicQueue
    @Binding var sheet: MusicSheet?
    @Environment(\.palette) private var p
    var body: some View {
        let t = track, d = MediaLibrary.shared.details(for: t.item)
        let rows: [(String, String)] = [("Título", t.title), ("Artista", t.artist), ("Álbum", t.album), ("Artista do álbum", t.albumArtist), ("Ano", t.year > 0 ? String(t.year) : ""), ("Gênero", t.genre),
            ("Faixa nº", t.track > 0 ? "\(t.track)" + (t.trackTotal > 0 ? "/\(t.trackTotal)" : "") : ""), ("Disco", t.disc > 0 ? "\(t.disc)" : ""), ("Compositor", t.composer), ("Comentário", t.comment)]
        let tech: [(String, String)] = [("Arquivo", t.item.originalName), ("Pasta", t.folder), ("Formato", t.quality), ("Taxa de amostragem", t.tech.sampleRate > 0 ? MusicTrack.khz(t.tech.sampleRate) + " kHz" : ""),
            ("Taxa de bits", t.tech.bitrate > 0 ? "\(t.tech.bitrate) kbps" : ""), ("Canais", t.tech.channels > 0 ? "\(t.tech.channels)" : ""), ("Duração", MusicText.time(t.duration)), ("Tamanho", d.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""),
            ("ReplayGain", t.rg.track.map { String(format: "%+.2f dB", $0) } ?? ""), ("Reproduções", "\(t.plays)"), ("Última reprodução", t.last?.formatted(date: .abbreviated, time: .shortened) ?? "")]
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) { HStack {
                    Button("Editar metadados", systemImage: "tag") { sheet = .tags([t]) }.buttonStyle(.gcp)
                    Button("Buscar online", systemImage: "globe") { sheet = .search([t]) }.buttonStyle(.gcp)
                    Button("Copiar artista e título", systemImage: "doc.on.doc") { UIPasteboard.general.string = [t.artist, t.title].filter { !$0.isEmpty }.joined(separator: " - "); Busy.shared.say(L("Copiado")) }.buttonStyle(.gcp)
                } }
                list("Metadados", rows)
                list("Informações técnicas", tech)
                HStack { if t.hires { badge("Alta resolução") }; if t.tech.codec != "" { badge(t.tech.lossless ? "Sem perdas" : "Com perdas") } }
            }.padding()
        }
    }
    private func badge(_ s: String) -> some View { Text(LocalizedStringKey(s)).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 5).background(p.surface, in: Capsule()) }
    private func list(_ title: String, _ rows: [(String, String)]) -> some View {
        PanelSection(title) { ForEach(rows.filter { !$0.1.isEmpty }, id: \.0) { r in HStack(alignment: .top) { Text(LocalizedStringKey(r.0)).foregroundStyle(p.dim); Spacer(); Text(r.1).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(.subheadline) } }
    }
}
