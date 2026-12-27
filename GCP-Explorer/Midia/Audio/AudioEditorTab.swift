import SwiftUI

struct AudioEditorTab: View {
    @ObservedObject var s: AudioStudioSession
    let openFile: () -> Void
    let openLibrary: () -> Void
    let transcribe: (URL) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.roomy) private var roomy
    @State private var fx: AudioFXDef?
    @State private var exporting = false
    @State private var naming: Naming?
    @State private var text = ""
    enum Naming: Identifiable {
        case project, marker, region, clip(Int), markerEdit(UUID), regionEdit(UUID)
        var id: String { "\(self)" }
        var title: String {
            switch self {
            case .project: L("Nome do áudio")
            case .marker, .markerEdit: L("Nome do marcador")
            case .region, .regionEdit: L("Nome da região")
            case .clip: L("Renomear")
            }
        }
    }

    var body: some View {
        Group {
            if !s.isOpen { empty } else if roomy {
                HStack(spacing: 0) {
                    VStack(spacing: 10) { header; AudioWaveView(s: s, player: s.player); AudioTransportBar(s: s, player: s.player); tools }.padding(12)
                    Divider()
                    ScrollView { panel.padding(12) }.frame(width: 330).background(palette.panel)
                }
            } else {
                VStack(spacing: 8) {
                    header
                    AudioWaveView(s: s, player: s.player).frame(maxHeight: 260)
                    AudioTransportBar(s: s, player: s.player)
                    tools
                    ScrollView { panel.padding(.horizontal, 2) }
                }.padding(.horizontal, 10).padding(.top, 6)
            }
        }
        .sheet(item: $fx) { d in AudioFXSheet(s: s, def: d).themed().busyOverlay().presentationDetents([.medium, .large]) }
        .sheet(isPresented: $exporting) { AudioExportSheet(s: s, transcribe: transcribe).themed().busyOverlay() }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { n in
            TextField(n.title, text: $text)
            Button("OK") { finish(n) }
            Button("Cancelar", role: .cancel) {}
        }
        .background { shortcuts }
        .onAppear { if !s.isOpen { s.refreshRecents() } }
    }
    private func ask(_ n: Naming, _ value: String = "") { text = value; naming = n }
    private func finish(_ n: Naming) {
        let v = text.trimmingCharacters(in: .whitespaces), name = v.isEmpty ? nil : v
        switch n {
        case .project: s.rename(v)
        case .marker: s.addMarker(name)
        case .region: s.addRegion(name)
        case .clip(let i): s.commit { if $0.clips.indices.contains(i) { $0.clips[i].name = v } }
        case .markerEdit(let id): if let name { s.commit { d in if let i = d.markers.firstIndex(where: { $0.id == id }) { d.markers[i].name = name } } }
        case .regionEdit(let id): if let name { s.commit { d in if let i = d.regions.firstIndex(where: { $0.id == id }) { d.regions[i].name = name } } }
        }
    }

    // MARK: Sem áudio aberto

    private var empty: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(palette.accent)
                Text("Nenhum áudio aberto").font(.title3.bold())
                Text("Abra um arquivo, um áudio do WhatsApp ou grave uma nova nota de voz.").foregroundStyle(palette.dim).multilineTextAlignment(.center)
                HStack { Button("Biblioteca", systemImage: "square.grid.2x2", action: openLibrary).buttonStyle(.gcpPrimary); Button("Abrir áudio", systemImage: "folder", action: openFile).buttonStyle(.gcp) }
                if !s.recents.isEmpty {
                    PanelSection("Edições recentes") {
                        ForEach(s.recents) { p in
                            HStack {
                                Button { s.resume(p) } label: {
                                    VStack(alignment: .leading) {
                                        Text(p.name).lineLimit(1)
                                        Text("\(AudioTime.clock(Double(p.doc.frames) / p.doc.sampleRate, cents: false)) · \(p.updated.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(palette.dim)
                                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button("Excluir edição", systemImage: "trash", role: .destructive) { s.deleteProject(p) }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                            }
                        }
                    }.frame(maxWidth: 520)
                }
            }.padding(24).frame(maxWidth: .infinity)
        }
    }

    // MARK: Cabeçalho e ferramentas

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { ask(.project, s.name) } label: { Text(s.name).font(.headline).lineLimit(1); Image(systemName: "pencil").font(.caption) }.buttonStyle(.plain).frame(minHeight: 40)
                Spacer(minLength: 0)
                icon("Desfazer", "arrow.uturn.backward", s.canUndo, s.undo)
                icon("Refazer", "arrow.uturn.forward", s.canRedo, s.redo)
                Menu {
                    Button("Biblioteca", systemImage: "square.grid.2x2", action: openLibrary)
                    Button("Abrir áudio", systemImage: "folder", action: openFile)
                    Button("Recomeçar do original", systemImage: "arrow.counterclockwise") { s.restart() }
                    Button("Fechar", systemImage: "xmark") { s.close() }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 40) }.accessibilityLabel(Text("Mais opções"))
                Button("Exportar", systemImage: "square.and.arrow.up") { s.player.pause(); exporting = true }.buttonStyle(.gcpPrimary)
            }
            if s.resumed {
                HStack {
                    Text("Edição anterior retomada.").font(.subheadline)
                    Spacer()
                    Button("Recomeçar do original") { s.restart() }.font(.subheadline.bold())
                    Button("Dispensar", systemImage: "xmark") { s.dismissResumed() }.labelStyle(.iconOnly).frame(width: 40, height: 36)
                }.padding(.horizontal, 10).background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
    private func icon(_ t: LocalizedStringKey, _ i: String, _ on: Bool = true, _ a: @escaping () -> Void) -> some View {
        Button(t, systemImage: i, action: a).labelStyle(.iconOnly).frame(width: 40, height: 40).contentShape(Rectangle()).disabled(!on)
    }
    private var tools: some View {
        let has = s.selection != nil
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button("Dividir", systemImage: "scissors", action: s.split)
                Button("Excluir", systemImage: "trash") { s.delete() }.disabled(!has)
                Button("Excluir deixando espaço", systemImage: "rectangle.dashed") { s.delete(gap: true) }.disabled(!has)
                Button("Recortar", systemImage: "scissors.badge.ellipsis", action: s.cut).disabled(!has)
                Button("Copiar", systemImage: "doc.on.doc", action: s.copy).disabled(!has)
                Button("Colar", systemImage: "doc.on.clipboard", action: s.paste).disabled(s.clipboardFrames == 0)
                Button("Manter só a seleção", systemImage: "crop", action: s.crop).disabled(!has)
                Button("Marcador", systemImage: "mappin") { s.addMarker() }
                Button("Nomear trecho", systemImage: "tag") { ask(.region) }.disabled(!has)
                Button("Inserir 1 s de silêncio", systemImage: "plus.rectangle", action: s.insertSilence)
                Button("Juntar trechos", systemImage: "arrow.right.and.line.vertical.and.arrow.left", action: s.joinAll).disabled(s.doc.clips.count < 2)
            }.buttonStyle(.gcp)
        }
    }

    // MARK: Painel

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = s.selection {
                PanelSection("Seleção") {
                    HStack {
                        AudioTimeField(title: "Início", frames: r.lowerBound, rate: s.rate) { v in if v < r.upperBound { s.selection = v..<r.upperBound } }
                        AudioTimeField(title: "Fim", frames: r.upperBound, rate: s.rate) { v in if v > r.lowerBound { s.selection = r.lowerBound..<min(v, s.doc.frames) } }
                        AudioTimeField(title: "Duração", frames: r.count, rate: s.rate) { v in if v > 0 { s.selection = r.lowerBound..<min(r.lowerBound + v, s.doc.frames) } }
                    }
                    HStack { Button("Ver seleção", action: s.showSelection); Button("Limpar seleção") { s.selection = nil } }.buttonStyle(.gcp)
                }
            }
            if let i = clipIndex { clipPanel(i) }
            PanelSection("Efeitos") {
                Text(s.selection == nil ? "Sem seleção: será aplicado no áudio inteiro." : "Será aplicado na seleção.").font(.caption).foregroundStyle(palette.dim)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 8)], spacing: 8) {
                    ForEach(AudioFX.all) { d in
                        Button { if d.params.isEmpty { s.applyFX(d.id, [:]) } else { s.player.pause(); fx = d } } label: {
                            Label(L(d.label), systemImage: d.icon).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.gcp)
                    }
                }
            }
            if !s.doc.markers.isEmpty || !s.doc.regions.isEmpty { marks }
            PanelSection("Opções") {
                Toggle("Ímã", isOn: $s.magnet)
                Toggle("Corte limpo", isOn: $s.snapZero)
                Toggle("Repetir a seleção", isOn: $s.loop)
            }
        }
    }
    private var clipIndex: Int? {
        if let r = s.selection { return s.doc.clips.indices.first { s.doc.range($0) == r } }
        return nil
    }
    private func clipPanel(_ i: Int) -> some View {
        let c = s.doc.clips[i], sec = Double(c.frames) / s.rate
        func bind(_ get: @escaping (AudioClipItem) -> Double, _ set: @escaping (inout AudioClipItem, Double) -> Void) -> Binding<Double> {
            Binding { s.doc.clips.indices.contains(i) ? get(s.doc.clips[i]) : 0 } set: { v in s.adjustClip(i) { set(&$0, v) } }
        }
        let time: (Double) -> String = { String(format: "%.2f s", $0) }
        return PanelSection("Trecho") {
            AdjustSlider("Volume", value: bind({ $0.gain }) { $0.gain = $1 }, range: -40...20, step: 0.5, format: { String(format: "%+.1f dB", $0) }, onEditing: s.editing)
            AdjustSlider("Fade-in", value: bind({ Double($0.fadeIn) / s.rate }) { $0.fadeIn = min($0.frames, Int($1 * s.rate)) }, range: 0...max(0.1, min(20, sec)), step: 0.01, format: time, onEditing: s.editing)
            AdjustSlider("Fade-out", value: bind({ Double($0.fadeOut) / s.rate }) { $0.fadeOut = min($0.frames, Int($1 * s.rate)) }, range: 0...max(0.1, min(20, sec)), step: 0.01, format: time, onEditing: s.editing)
            HStack {
                Button("Renomear", systemImage: "pencil") { ask(.clip(i), c.name) }
                Button("Mover para trás", systemImage: "arrow.left") { s.moveClip(i, to: i - 1) }.labelStyle(.iconOnly).disabled(i == 0)
                Button("Mover para a frente", systemImage: "arrow.right") { s.moveClip(i, to: i + 1) }.labelStyle(.iconOnly).disabled(i == s.doc.clips.count - 1)
            }.buttonStyle(.gcp)
        }
    }
    private var marks: some View {
        PanelSection("Marcadores e regiões") {
            ForEach(s.doc.markers) { m in
                row(m.name, AudioTime.precise(m.at, s.rate), .orange, "mappin", { s.selection = nil; s.seek(m.at) }, { ask(.markerEdit(m.id), m.name) }) { s.commit { $0.markers.removeAll { $0.id == m.id } } }
            }
            ForEach(s.doc.regions) { r in
                row(r.name, "\(AudioTime.precise(r.start, s.rate)) → \(AudioTime.precise(r.end, s.rate))", Color(audioHex: r.color), "tag.fill", { s.selection = r.start..<r.end; s.seek(r.start) }, { ask(.regionEdit(r.id), r.name) }) { s.commit { $0.regions.removeAll { $0.id == r.id } } }
            }
            Button("Limpar marcadores") { s.commit { $0.markers = []; $0.regions = [] } }.buttonStyle(.gcp)
        }
    }
    private func row(_ n: String, _ t: String, _ c: Color, _ i: String, _ go: @escaping () -> Void, _ edit: @escaping () -> Void, _ remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Button(action: go) {
                HStack { Image(systemName: i).foregroundStyle(c); VStack(alignment: .leading) { Text(n).lineLimit(1); Text(t).font(.caption.monospacedDigit()).foregroundStyle(palette.dim) }; Spacer(minLength: 0) }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            icon("Renomear", "pencil", true, edit)
            icon("Excluir", "trash", true, remove)
        }
    }

    private var shortcuts: some View {
        Group {
            if s.isOpen {
                key(" ", []) { s.toggle() }; key("s", []) { s.split() }; key("b", .command) { s.split() }
                key("z", .command) { s.undo() }; key("z", [.command, .shift]) { s.redo() }
                key("x", .command) { s.cut() }; key("c", .command) { s.copy() }; key("v", .command) { s.paste() }; key("a", .command) { s.selectAll() }
                key("s", .command) { s.player.pause(); exporting = true }
                key(.delete, []) { s.delete() }; key(.delete, .shift) { s.delete(gap: true) }
                key("m", []) { s.addMarker() }; key("r", []) { if s.selection != nil { ask(.region) } }; key("l", []) { s.loop.toggle() }
                key("+", []) { s.zoom(1.6) }; key("=", []) { s.zoom(1.6) }; key("-", []) { s.zoom(0.625) }; key("0", []) { s.fit() }
                key(.home, []) { s.seek(0) }; key(.end, []) { s.seek(s.doc.frames) }
                key(.leftArrow, []) { s.jump(-1) }; key(.rightArrow, []) { s.jump(1) }; key(.leftArrow, .shift) { s.jump(-5) }; key(.rightArrow, .shift) { s.jump(5) }
                key(.escape, []) { s.selection = nil }
            }
        }.disabled(naming != nil || fx != nil || exporting)
    }
    private func key(_ k: KeyEquivalent, _ m: EventModifiers, _ a: @escaping () -> Void) -> some View { AudioKeyShortcut(key: k, modifiers: m, action: a) }
}

/// Botão invisível que só existe para o atalho de teclado.
struct AudioKeyShortcut: View {
    let key: KeyEquivalent, modifiers: EventModifiers, action: () -> Void
    var body: some View { Button("", action: action).keyboardShortcut(key, modifiers: modifiers).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true) }
}

struct AudioTransportBar: View {
    @ObservedObject var s: AudioStudioSession
    @ObservedObject var player: AudioStudioPlayer
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                Text(AudioTime.precise(player.position, s.rate)).font(.title3.monospacedDigit().bold())
                Text("/ \(AudioTime.precise(s.doc.frames, s.rate))").font(.caption.monospacedDigit()).foregroundStyle(palette.dim)
                Spacer(minLength: 4)
                b("Menos zoom", "minus.magnifyingglass") { s.zoom(0.625) }
                b("Ver tudo", "arrow.left.and.right.square", s.fit)
                b("Mais zoom", "plus.magnifyingglass") { s.zoom(1.6) }
            }
            HStack(spacing: 6) {
                b("Ir para o início", "backward.end.fill") { s.seek(0) }
                b("Voltar 5 s", "gobackward.5") { s.jump(-5) }
                Button(action: s.toggle) { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title2).frame(width: 64, height: 44) }
                    .buttonStyle(.plain).foregroundStyle(palette.background).background(palette.accent, in: Capsule()).accessibilityLabel(Text(player.playing ? "Pausar" : "Tocar"))
                b("Avançar 5 s", "goforward.5") { s.jump(5) }
                b("Ir para o fim", "forward.end.fill") { s.seek(s.doc.frames) }
                Button("Repetir a seleção", systemImage: "repeat") { s.loop.toggle() }.labelStyle(.iconOnly).frame(width: 44, height: 44).foregroundStyle(s.loop ? palette.accent : palette.dim).accessibilityAddTraits(s.loop ? .isSelected : [])
            }
        }
    }
    private func b(_ t: LocalizedStringKey, _ i: String, _ a: @escaping () -> Void) -> some View {
        Button(t, systemImage: i, action: a).labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

/// Campo de tempo exato (1:02.350).
private struct AudioTimeField: View {
    let title: LocalizedStringKey, frames: Int, rate: Double, set: (Int) -> Void
    @State private var text = ""
    @FocusState private var focus: Bool
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(palette.dim)
            TextField("", text: $text).font(.subheadline.monospacedDigit()).keyboardType(.numbersAndPunctuation).focused($focus)
                .padding(.horizontal, 8).frame(minHeight: 40).background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(Text(title))
                .onSubmit(done).onChange(of: focus) { _, on in if !on { done() } }
        }
        .onAppear { text = AudioTime.precise(frames, rate) }
        .onChange(of: frames) { _, v in if !focus { text = AudioTime.precise(v, rate) } }
    }
    private func done() {
        if text != AudioTime.precise(frames, rate), let v = AudioTime.parse(text, rate) { set(v) }
        text = AudioTime.precise(frames, rate)
    }
}

private struct AudioFXSheet: View {
    @ObservedObject var s: AudioStudioSession
    let def: AudioFXDef
    @State private var values: [String: Double] = [:]
    @State private var live = false
    @State private var working = false
    @State private var task: Task<Void, Never>?
    @StateObject private var store = JSONStore<[String: [String: Double]]>("audio-fx.json", default: [:])
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Text(def.whole ? "Aplica no áudio todo" : s.selection == nil ? "Sem seleção: será aplicado no áudio inteiro." : "Será aplicado na seleção.").font(.footnote).foregroundStyle(palette.dim)
                    ForEach(def.params) { p in
                        AdjustSlider(p.label, value: Binding { values[p.key] ?? p.value } set: { values[p.key] = $0 }, range: p.min...p.max, step: p.step, neutral: p.value, format: p.show) { on in if !on, live { preview() } }
                    }
                    if !def.reshapes || def.id == "speed" { Toggle("Prévia ao vivo", isOn: $live).onChange(of: live) { _, on in on ? preview() : stop() } }
                    HStack {
                        Button("Padrão") { values = AudioFX.values(def.id); if live { preview() } }.buttonStyle(.gcp)
                        AudioPreviewButton(player: s.player, working: working, play: preview, stop: stop)
                        Button("Aplicar") {
                            stop(); store.value[def.id] = values
                            let v = values; dismiss(); s.applyFX(def.id, v)
                        }.buttonStyle(.gcpPrimary)
                    }
                }.padding()
            }
            .navigationTitle(L(def.label)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
        .onAppear { values = AudioFX.values(def.id, store.value[def.id] ?? [:]) }
        .onDisappear { stop() }
    }
    private func preview() {
        task?.cancel(); working = true
        let v = values
        task = Task {
            do { try await s.previewFX(def.id, v, loop: live) } catch is CancellationError {} catch { MediaLibrary.shared.error = error.localizedDescription }
            if !Task.isCancelled { working = false }
        }
    }
    private func stop() { task?.cancel(); working = false; s.stopPreview() }
}
private struct AudioPreviewButton: View {
    @ObservedObject var player: AudioStudioPlayer
    let working: Bool, play: () -> Void, stop: () -> Void
    var body: some View {
        Button { player.playing ? stop() : play() } label: {
            if working { ProgressView() } else { Label(player.playing ? "Parar" : "Ouvir prévia", systemImage: player.playing ? "stop.fill" : "play.fill") }
        }.buttonStyle(.gcp)
    }
}

/// Escolha de formato e qualidade, usada na exportação, no gravador e no conversor.
struct AudioFormatPicker: View {
    @Binding var format: AudioFileFormat
    @Binding var quality: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChoiceChips(options: AudioFileFormat.allCases.map { ($0, $0.label) }, selection: Binding { format } set: { f in
                format = f
                if !f.qualities.contains(where: { $0.value == quality }) { quality = f.qualities.first { $0.value == (f.lossless ? 24 : 192) }?.value ?? f.qualities.last?.value ?? 0 }
            })
            if format.qualities.count > 1 { ChoiceChips(options: format.qualities.map { ($0.value, $0.label) }, selection: $quality) }
        }
    }
}

struct AudioExportSettings: Codable, Equatable { var format = AudioFileFormat.m4a; var quality = 192; var normalize = false; var mono = false; var rate = 0.0; var tags = true
    var options: AudioEncodeOptions {
        var o = AudioEncodeOptions(quality: quality, for: format)
        o.normalize = normalize; o.mono = mono; o.keepTags = tags; if rate > 0 { o.sampleRate = rate }
        return o
    }
}

private struct AudioExportSheet: View {
    @ObservedObject var s: AudioStudioSession
    let transcribe: (URL) -> Void
    @StateObject private var store = JSONStore<AudioExportSettings>("audio-export.json", default: .init())
    @State private var onlySelection = false
    @State private var share: SharePayload?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    var body: some View {
        let e = store.value, range = onlySelection ? s.selection : nil
        let bytes = e.format.estimatedBytes(seconds: Double(range?.count ?? s.doc.frames) / s.rate, rate: e.rate > 0 ? e.rate : s.rate, channels: e.mono ? 1 : s.doc.channels, quality: e.quality)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AudioFormatPicker(format: $store.value.format, quality: $store.value.quality)
                    PanelSection("Opções") {
                        if s.selection != nil { Toggle("Só a seleção", isOn: $onlySelection) }
                        Toggle("Normalizar volume", isOn: $store.value.normalize)
                        Toggle("Mono", isOn: $store.value.mono)
                        Toggle("Manter tags e capa", isOn: $store.value.tags)
                        ChoiceChips(options: AudioConvertTab.rates, selection: $store.value.rate)
                    }
                    Text("Tamanho estimado: \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))").font(.footnote).foregroundStyle(palette.dim)
                    Button { s.save(format: e.format, options: e.options, selectionOnly: onlySelection); dismiss() } label: { Label(MediaLibrary.shared.saveTitle(s.item), systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
                    HStack {
                        Button("Compartilhar", systemImage: "square.and.arrow.up") { make(range, e) { share = SharePayload(urls: [$0]) } }
                        Button("Transcrever", systemImage: "text.quote") { make(range, e) { dismiss(); transcribe($0) } }
                    }.buttonStyle(.gcp)
                    Button("Salvar trechos separados", systemImage: "square.split.2x1") { s.saveParts(format: e.format, options: e.options); dismiss() }.buttonStyle(.gcp).disabled(s.doc.clips.count < 2 && s.doc.markers.isEmpty)
                }.padding()
            }
            .navigationTitle("Exportar").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
    }
    private func make(_ r: Range<Int>?, _ e: AudioExportSettings, _ then: @escaping (URL) -> Void) {
        Busy.shared.run("Processando o áudio…") { then(try await s.export(r, format: e.format, options: e.options, name: s.name)) }
    }
}
