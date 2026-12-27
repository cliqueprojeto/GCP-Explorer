import SwiftUI

/// Ajustes do que está selecionado (clipe, áudio, elemento, vários) ou do filme.
struct FilmInspector: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    @Environment(\.palette) private var palette
    private let seconds: (Double) -> String = { String(format: "%.1f s", $0) }
    private let percent: (Double) -> String = { "\(Int($0.rounded()))%" }

    var body: some View {
        if editor.selection.count > 1 { several }
        else if let c = editor.clip { clip(c).id(c.id) }
        else if let a = editor.audio { audio(a).id(a.id) }
        else if let o = editor.overlay { FilmOverlayInspector(editor: editor, clock: editor.clock, o: o).id(o.id) }
        else { film }
    }

    private var several: some View {
        let n = editor.selection.count, clips = editor.selectedClips
        return Group {
            Text(L("{0} itens selecionados", n)).font(.headline)
            HStack {
                Button("Duplicar", systemImage: "plus.square.on.square", action: editor.duplicateSelection).buttonStyle(.gcp)
                Button(role: .destructive, action: editor.deleteSelection) { Label(L("Apagar {0} itens", n), systemImage: "trash") }.buttonStyle(.gcp)
            }
            if !clips.isEmpty {
                AdjustSlider("Volume", value: Binding(get: { clips[0].volume }, set: { v in each { $0.volume = v } }), range: 0...200, neutral: 100, format: percent, onEditing: editor.ended)
                AdjustSlider("Velocidade", value: Binding(get: { clips[0].speed }, set: { v in each { if $0.kind == .video { $0.speed = v } } }), range: 0.25...4, step: 0.05, neutral: 1, format: { String(format: "%.2f×", $0) }, onEditing: editor.ended)
                if clips.contains(where: { $0.kind == .photo }) {
                    AdjustSlider("Duração", value: Binding(get: { clips.first { $0.kind == .photo }?.length ?? 3 }, set: { v in each { if $0.kind == .photo { $0.start = 0; $0.end = v; $0.duration = v } } }), range: 0.5...20, step: 0.1, neutral: 3.5, format: seconds, onEditing: editor.ended)
                }
                Button(clips.allSatisfy(\.muted) ? "Ativar som" : "Sem som", systemImage: "speaker.slash") { let on = !clips.allSatisfy(\.muted); editor.commit { p in for i in p.clips.indices where editor.selection.contains(p.clips[i].id) { p.clips[i].muted = on } } }.buttonStyle(.gcp)
            }
        }
    }
    private func each(_ f: @escaping (inout FilmClip) -> Void) { let s = editor.selection; editor.live { p in for i in p.clips.indices where s.contains(p.clips[i].id) { f(&p.clips[i]) } } }

    // MARK: Clipe

    @ViewBuilder private func clip(_ c: FilmClip) -> some View {
        HStack {
            Image(systemName: c.kind == .title ? "textformat" : c.kind == .photo ? "photo" : "film").foregroundStyle(palette.accent)
            Text(c.kind == .title ? L("Título") : c.name).font(.headline).lineLimit(1)
            Spacer()
            Text(FilmMath.time(c.length)).font(.subheadline.monospacedDigit()).foregroundStyle(palette.dim)
        }
        HStack {
            Button("Mover para a esquerda", systemImage: "arrow.left") { editor.moveClip(c.id, by: -1) }.disabled(editor.project.clips.first?.id == c.id)
            Button("Mover para a direita", systemImage: "arrow.right") { editor.moveClip(c.id, by: 1) }.disabled(editor.project.clips.last?.id == c.id)
        }.labelStyle(.iconOnly).buttonStyle(.gcp)
        if c.kind == .video {
            PanelSection("Trecho") {
                AdjustSlider("Começa em", value: Binding(get: { editor.clip?.start ?? c.start }, set: { v in editor.edit(clip: c.id, live: true) { $0.start = min(v, $0.end - 0.1 * $0.speed) } }), range: 0...max(0.1, c.duration), step: 0.05, format: { FilmMath.time($0, decimals: 2) }, onEditing: editor.ended)
                AdjustSlider("Termina em", value: Binding(get: { editor.clip?.end ?? c.end }, set: { v in editor.edit(clip: c.id, live: true) { $0.end = max(v, $0.start + 0.1 * $0.speed) } }), range: 0...max(0.1, c.duration), step: 0.05, neutral: c.duration, format: { FilmMath.time($0, decimals: 2) }, onEditing: editor.ended)
                AdjustSlider("Velocidade", value: editor.bind(c, \.speed), range: 0.25...4, step: 0.05, neutral: 1, format: { String(format: "%.2f×", $0) }, onEditing: editor.ended)
                ChoiceChips(options: [(0.25, "0,25×"), (0.5, "0,5×"), (1, "1×"), (1.5, "1,5×"), (2, "2×"), (4, "4×")], selection: editor.bind(c, \.speed, commit: true))
            }
            PanelSection("Som") {
                Toggle("Sem som", isOn: editor.bind(c, \.muted, commit: true))
                if !c.muted {
                    AdjustSlider("Volume", value: editor.bind(c, \.volume), range: 0...200, neutral: 100, format: percent, onEditing: editor.ended)
                    Toggle("Silenciar ruído nas pausas", isOn: editor.bind(c, \.gate, commit: true))
                    FilmHint("Quando ninguém fala, o som do fundo some suavemente.")
                }
                Button("Remover silêncios (cortes automáticos)", systemImage: "waveform.badge.minus") {
                    editor.automate(L("Analisando o som…")) { p in
                        let (n, cut) = try await p.removeSilences(c.id, library: library)
                        return n == 0 ? L("Nenhuma pausa longa encontrada neste clipe.") : L("Pausas removidas: {0} trechos, {1} a menos.", n, FilmMath.time(cut))
                    }
                }.buttonStyle(.gcp)
                Button("Separar o som do vídeo", systemImage: "rectangle.split.1x2") { var id: UUID?; editor.commit { id = $0.detachAudio(c.id) }; if let id { editor.selection = [id] } }.buttonStyle(.gcp).disabled(c.muted)
            }
        } else {
            AdjustSlider("Duração", value: Binding(get: { editor.clip?.length ?? c.length }, set: { v in editor.edit(clip: c.id, live: true) { $0.start = 0; $0.end = v; $0.duration = v } }), range: 0.5...30, step: 0.1, neutral: 3.5, format: seconds, onEditing: editor.ended)
        }
        if c.kind == .photo { Toggle("Movimento de câmera (Ken Burns)", isOn: editor.bind(c, \.kenBurns, commit: true)) }
        PanelSection(c.kind == .title ? "Texto" : "Texto sobre o clipe") {
            FilmTextField(c.kind == .title ? "Título" : "Escreva para mostrar na tela", text: text(c, \.text), editor: editor)
            FilmTextField("Texto menor", text: text(c, \.sub), editor: editor, multiline: true)
            Text("Estilo do texto").font(.subheadline)
            ChoiceChips(options: FilmNames.titleStyles, selection: text(c, \.style, now: true))
            if !["lower", "minimal", "credits"].contains(c.text?.style ?? "clean") {
                Text("Posição").font(.subheadline)
                ChoiceChips(options: [("top", "Em cima"), ("center", "Centro"), ("bottom", "Embaixo")], selection: text(c, \.pos, now: true))
            }
        }
        if c.kind == .title {
            PanelSection("Fundo") { FilmGrid(items: FilmChoice.list(FilmNames.backgrounds), least: 76, sample: { .background($0.id) }, name: { $0.name }, on: { c.background == $0.id }) { b in editor.edit(clip: c.id) { $0.background = b.id } } }
        } else {
            PanelSection("Enquadramento") {
                ChoiceChips(options: [("auto", "Automático"), ("cover", "Preencher"), ("contain", "Inteiro + fundo")], selection: editor.bind(c, \.fit, commit: true))
                HStack {
                    Button("Girar 90°", systemImage: "rotate.right") { editor.edit(clip: c.id) { $0.rotation = ($0.rotation + 90) % 360 } }
                    Button("Espelhar", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { editor.edit(clip: c.id) { $0.flipH.toggle() } }
                    Button("Inverter", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") { editor.edit(clip: c.id) { $0.flipV.toggle() } }
                }.labelStyle(.iconOnly).buttonStyle(.gcp)
                AdjustSlider("Zoom", value: editor.bind(c, \.zoom), range: 0.2...4, step: 0.01, neutral: 1, format: { String(format: "%.2f×", $0) }, onEditing: editor.ended)
                AdjustSlider("Deslocar ↔", value: editor.bind(c, \.panX), range: -1...1, step: 0.01, onEditing: editor.ended)
                AdjustSlider("Deslocar ↕", value: editor.bind(c, \.panY), range: -1...1, step: 0.01, onEditing: editor.ended)
                Button("Mover / enquadrar na prévia", systemImage: "hand.draw") { editor.tool = editor.tool == .frame ? .select : .frame }.buttonStyle(GCPButtonStyle(primary: editor.tool == .frame))
                if c.follow { Button("Desligar acompanhamento do assunto", systemImage: "xmark") { editor.edit(clip: c.id) { $0.follow = false } }.buttonStyle(.gcp) }
                Button("Reenquadrar seguindo o assunto", systemImage: "person.crop.rectangle") {
                    editor.automate(L("Reenquadrando seguindo o assunto…")) { p in
                        try await p.reframe(only: c.id, library: library) { Busy.shared.progress = $0 }
                        return L("{0} clipe(s) reenquadrado(s) para {1}, seguindo o assunto.", 1, p.format.rawValue)
                    }
                }.buttonStyle(.gcp)
            }
            PanelSection("Cor") {
                AdjustSlider("Brilho", value: editor.bind(c, \.brightness), onEditing: editor.ended)
                AdjustSlider("Contraste", value: editor.bind(c, \.contrast), onEditing: editor.ended)
                AdjustSlider("Saturação", value: editor.bind(c, \.saturation), onEditing: editor.ended)
                Text("Visual").font(.subheadline)
                ChoiceChips(options: [("", "Igual ao filme")] + FilmNames.looks, selection: editor.bind(c, \.look, commit: true))
            }
        }
        PanelSection("Entrada e saída") {
            AdjustSlider("Entrada suave", value: editor.bind(c, \.fadeIn), range: 0...min(5, c.length), step: 0.1, format: seconds, onEditing: editor.ended)
            AdjustSlider("Saída suave", value: editor.bind(c, \.fadeOut), range: 0...min(5, c.length), step: 0.1, format: seconds, onEditing: editor.ended)
            Text("Transição de entrada").font(.subheadline)
            ChoiceChips(options: FilmNames.clipEffects, selection: editor.bind(c, \.entry, commit: true))
            Text("Transição de saída").font(.subheadline)
            ChoiceChips(options: FilmNames.clipEffects, selection: editor.bind(c, \.exit, commit: true))
        }
    }
    private func text(_ c: FilmClip, _ k: WritableKeyPath<FilmText, String>, now: Bool = false) -> Binding<String> {
        Binding(get: { (editor.project.clips.first { $0.id == c.id }?.text ?? FilmText())[keyPath: k] }, set: { v in
            editor.edit(clip: c.id, live: !now) { x in var t = x.text ?? FilmText(text: "", sub: "", style: "clean", pos: "bottom"); t[keyPath: k] = v; x.text = t }
        })
    }

    // MARK: Áudio

    @ViewBuilder private func audio(_ a: FilmAudio) -> some View {
        HStack {
            Image(systemName: a.kind == .voice ? "mic" : a.kind == .sfx ? "speaker.wave.2" : "music.note").foregroundStyle(palette.accent)
            Text(a.name).font(.headline).lineLimit(1)
        }
        ChoiceChips(options: [(FilmAudioKind.music, "Música"), (.voice, "Narração"), (.sfx, "Efeito sonoro")], selection: editor.bind(a, \.kind, commit: true))
        AdjustSlider("Volume", value: editor.bind(a, \.volume), range: 0...150, neutral: a.kind == .music ? 80 : 100, format: percent, onEditing: editor.ended)
        AdjustSlider("Entrada suave", value: editor.bind(a, \.fadeIn), range: 0...min(15, a.length), step: 0.1, format: seconds, onEditing: editor.ended)
        AdjustSlider("Saída suave", value: editor.bind(a, \.fadeOut), range: 0...min(15, a.length), step: 0.1, format: seconds, onEditing: editor.ended)
        PanelSection("Posição na linha do tempo") {
            AdjustSlider("Começa no filme em", value: editor.bind(a, \.start), range: 0...max(1, editor.total), step: 0.05, format: { FilmMath.time($0, decimals: 2) }, onEditing: editor.ended)
            if a.duration > 0.5 {
                AdjustSlider("Tocar a partir de", value: Binding(get: { editor.audio?.offset ?? a.offset }, set: { v in editor.edit(audio: a.id, live: true) { $0.offset = min(v, $0.duration - 0.2); $0.length = min($0.length, $0.duration - $0.offset) } }), range: 0...a.duration, step: 0.05, format: { FilmMath.time($0, decimals: 2) }, onEditing: editor.ended)
            }
            HStack {
                Button("Começar na agulha", systemImage: "arrow.down.to.line") { let t = editor.clock.time; editor.edit(audio: a.id) { $0.start = t } }
                Button("Ajustar ao filme", systemImage: "arrow.left.and.right") { editor.commit { p in guard let i = p.audio.firstIndex(where: { $0.id == a.id }) else { return }; var x = p.audio[i]; p.fit(&x); p.audio[i] = x } }
            }.buttonStyle(.gcp)
        }
        PanelSection("Som inteligente") {
            Toggle("Silenciar ruído nas pausas", isOn: editor.bind(a, \.gate, commit: true))
            if a.kind == .music { FilmBeatButtons(editor: editor, audio: a) }
            Button("Sincronizar com o vídeo", systemImage: "arrow.triangle.2.circlepath") {
                editor.automate(L("Analisando o som…")) { p in
                    let (lag, clip) = try await p.sync(a.id, library: library)
                    // o áudio gravado à parte substitui o som da câmera
                    if a.kind != .music, let i = p.clips.firstIndex(where: { $0.id == clip }) { p.clips[i].muted = true }
                    return L("Áudio sincronizado com o vídeo ({0}).", String(format: "%+.2f s", lag))
                }
            }.buttonStyle(.gcp)
            FilmHint("Sincronizar encaixa um áudio gravado à parte (microfone, gravador, celular) no som do vídeo automaticamente.")
        }
        if a.kind == .music { FilmMixControls(editor: editor) }
    }

    // MARK: Filme

    @State private var askReframe = false
    private var film: some View {
        let p = editor.project
        return Group {
            Text(editor.displayName).font(.headline)
            Text(L("{0} vídeos · {1} fotos · {2} títulos", p.clips.filter { $0.kind == .video }.count, p.clips.filter { $0.kind == .photo }.count, p.clips.filter { $0.kind == .title }.count) + " · " + FilmMath.time(p.total)).font(.footnote).foregroundStyle(palette.dim)
            PanelSection("Formato") {
                ChoiceChips(options: FrameFormat.allCases.map { ($0, $0.rawValue) }, selection: Binding(get: { p.format }, set: { f in guard f != p.format else { return }; editor.commit { $0.format = f }; askReframe = p.clips.contains { $0.kind != .title } }))
                FilmHint(p.format.label)
                Button("Reenquadrar seguindo o assunto", systemImage: "person.crop.rectangle", action: reframe).buttonStyle(.gcp).disabled(!p.clips.contains { $0.kind != .title })
                if p.clips.contains(where: \.follow) { Button("Desligar acompanhamento do assunto", systemImage: "xmark") { editor.commit { q in for i in q.clips.indices { q.clips[i].follow = false } } }.buttonStyle(.gcp) }
            }
            .confirmationDialog("Formato alterado. Reenquadrar os clipes seguindo o assunto?", isPresented: $askReframe, titleVisibility: .visible) { Button("Reenquadrar", action: reframe) }
            PanelSection("Fonte dos títulos") { ChoiceChips(options: FilmNames.fonts, selection: editor.toggle(\.font)) }
            FilmFinish(editor: editor)
            PanelSection("Som") { FilmMixControls(editor: editor) }
            PanelSection("Marcadores") { FilmMarkers(editor: editor) }
        }
    }
    private func reframe() {
        editor.automate(L("Reenquadrando seguindo o assunto…")) { p in
            try await p.reframe(library: library) { Busy.shared.progress = $0 }
            return L("{0} clipe(s) reenquadrado(s) para {1}, seguindo o assunto.", p.clips.filter(\.follow).count, p.format.rawValue)
        }
    }
}

struct FilmMarkers: View {
    @ObservedObject var editor: FilmEditor
    @Environment(\.palette) private var palette
    var body: some View {
        let list = editor.project.markers
        HStack {
            Button("Marcador", systemImage: "mappin.and.ellipse", action: editor.addMarker).buttonStyle(.gcp)
            if !list.isEmpty { Button("Remover todos os marcadores", systemImage: "trash") { editor.commit { $0.markers = [] } }.labelStyle(.iconOnly).buttonStyle(.gcp) }
        }
        ForEach(list.filter { $0.name != "♪" }) { m in
            HStack(spacing: 6) {
                Menu { ForEach(FilmMarker.colors, id: \.self) { c in Button { set(m) { $0.color = c } } label: { Label(c, systemImage: c == m.color ? "checkmark.circle.fill" : "circle.fill") }.tint(Color(css: c)) } } label: { Circle().fill(Color(css: m.color)).frame(width: 18, height: 18).frame(width: 40, height: 40) }.accessibilityLabel("Cor")
                FilmTextField("Renomear marcador", text: Binding(get: { editor.project.markers.first { $0.id == m.id }?.name ?? "" }, set: { v in editor.live { p in if let i = p.markers.firstIndex(where: { $0.id == m.id }) { p.markers[i].name = v } } }), editor: editor)
                Button(FilmMath.time(m.t)) { editor.seek(m.t) }.font(.caption.monospacedDigit()).buttonStyle(.gcp)
                Button("Apagar", systemImage: "xmark") { editor.commit { $0.markers.removeAll { $0.id == m.id } } }.labelStyle(.iconOnly).buttonStyle(.gcp)
            }
        }
        if list.contains(where: { $0.name == "♪" }) { FilmHint(L("{0} batidas marcadas", list.filter { $0.name == "♪" }.count)) }
    }
    private func set(_ m: FilmMarker, _ f: @escaping (inout FilmMarker) -> Void) { editor.commit { p in if let i = p.markers.firstIndex(where: { $0.id == m.id }) { f(&p.markers[i]) } } }
}

private struct FilmOverlayInspector: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var clock: FilmClock
    let o: FilmOverlay
    @Environment(\.palette) private var palette
    private let percent: (Double) -> String = { String(format: "%.1f%%", $0 * 100) }
    private let seconds: (Double) -> String = { String(format: "%.1f s", $0) }
    private var local: Double { min(o.len, max(0, clock.time - o.start)) }

    var body: some View {
        HStack {
            Text(FilmLabels.name(o)).font(.headline).lineLimit(1)
            Spacer()
            Button("Trazer para frente", systemImage: "square.3.layers.3d.top.filled") { order(true) }
            Button("Enviar para trás", systemImage: "square.3.layers.3d.bottom.filled") { order(false) }
        }.labelStyle(.iconOnly).buttonStyle(.gcp)
        content
        if o.kind != .progress {
            PanelSection("Animação") {
                pick("Entrada", \.animIn, FilmNames.animsIn)
                if o.animIn != "none" { AdjustSlider("Duração", value: editor.bind(o, \.inDur), range: 0.1...3, step: 0.05, neutral: 0.45, format: { String(format: "%.2f s", $0) }, onEditing: editor.ended) }
                pick("Saída", \.animOut, FilmNames.animsOut)
                if o.kind != .frame { pick("Repetição", \.loop, FilmNames.animsLoop) }
            }
        }
        PanelSection("Tempo") {
            AdjustSlider("Começa no filme em", value: editor.bind(o, \.start), range: 0...max(1, editor.total), step: 0.05, format: { FilmMath.time($0, decimals: 2) }, onEditing: editor.ended)
            AdjustSlider("Duração", value: editor.bind(o, \.len), range: 0.3...max(1, max(o.len, editor.total)), step: 0.1, neutral: 4, format: seconds, onEditing: editor.ended)
            HStack {
                Button("Começar na agulha", systemImage: "arrow.down.to.line") { let t = clock.time; editor.edit(overlay: o.id) { $0.start = t; $0.whole = false } }
                Button("Até o fim", systemImage: "arrow.right.to.line") { let end = editor.total; editor.edit(overlay: o.id) { $0.len = max(0.3, end - $0.start) } }
            }.buttonStyle(.gcp)
        }
        if o.kind != .frame, o.kind != .progress { transform }
    }

    private var transform: some View {
        PanelSection("Posição e movimento") {
            Toggle("Animar ao mover (quadro-chave automático)", isOn: $editor.autoKey)
            FilmHint("Mova a agulha e arraste o elemento na prévia: o caminho vira animação.")
            HStack {
                Button("Quadro-chave anterior", systemImage: "chevron.left") { if let k = o.kf.last(where: { $0.t < local - 0.02 }) { editor.seek(o.start + k.t) } }.disabled(o.kf.isEmpty)
                Button("Quadro-chave aqui", systemImage: "diamond") { let t = local; editor.edit(overlay: o.id) { $0.setKeyframe(t) { _ in } } }
                Button("Próximo quadro-chave", systemImage: "chevron.right") { if let k = o.kf.first(where: { $0.t > local + 0.02 }) { editor.seek(o.start + k.t) } }.disabled(o.kf.isEmpty)
                Button("Remover animação", systemImage: "trash") { let v = o.values(at: local); editor.edit(overlay: o.id) { $0.kf = []; $0.x = v.x; $0.y = v.y; $0.scale = v.scale; $0.rot = v.rot; $0.opacity = v.opacity } }.disabled(o.kf.isEmpty)
            }.labelStyle(.iconOnly).buttonStyle(.gcp)
            if !o.kf.isEmpty { FilmHint(L("{0} quadro(s)-chave", o.kf.count)) }
            key("Deslocar ↔", \.x, 0...1, 0.5, percent)
            key("Deslocar ↕", \.y, 0...1, 0.5, percent)
            key("Escala", \.scale, 0.1...5, 1) { String(format: "%.2f×", $0) }
            if !(o.kind == .shape && ["blur", "pixelate", "spotlight"].contains(o.shape)) { key("Rotação", \.rot, -180...180, 0) { "\(Int($0))°" } }
            key("Opacidade", \.opacity, 0...1, 1, percent)
        }
    }
    private func key(_ name: String, _ k: WritableKeyPath<FilmKeyframe, Double>, _ r: ClosedRange<Double>, _ neutral: Double, _ f: @escaping (Double) -> String) -> some View {
        AdjustSlider(name, value: Binding(get: { (editor.overlay ?? o).values(at: local)[keyPath: k] }, set: { v in
            let t = local, auto = editor.autoKey
            editor.edit(overlay: o.id, live: true) { x in
                x.transform(at: t, auto: auto) { $0[keyPath: k] = v }
            }
        }), range: r, step: k == \.rot ? 1 : 0.01, neutral: neutral, format: f, onEditing: editor.ended)
    }
    private func order(_ front: Bool) { editor.commit { p in guard let i = p.overlays.firstIndex(where: { $0.id == o.id }) else { return }; let x = p.overlays.remove(at: i); p.overlays.insert(x, at: front ? p.overlays.count : 0) } }
    @ViewBuilder private func pick(_ name: String, _ k: WritableKeyPath<FilmOverlay, String>, _ t: FilmNames.Table) -> some View {
        Text(L(name)).font(.subheadline)
        ChoiceChips(options: t, selection: editor.bind(o, k, commit: true))
    }
    private func color(_ name: String, _ k: WritableKeyPath<FilmOverlay, String>, alpha: Bool = false) -> some View {
        ColorPicker(L(name), selection: Binding(get: { let c = (editor.overlay ?? o)[keyPath: k]; return c.isEmpty ? .clear : Color(css: c) }, set: { v in editor.edit(overlay: o.id, live: true) { $0[keyPath: k] = v.css } }), supportsOpacity: alpha)
            .onDisappear { editor.endLive() }
    }
    private func field(_ name: String, _ k: WritableKeyPath<FilmOverlay, String>, lines: Bool = false) -> some View { FilmTextField(name, text: editor.bind(o, k), editor: editor, multiline: lines) }
    private func slide(_ name: String, _ k: WritableKeyPath<FilmOverlay, Double>, _ r: ClosedRange<Double>, _ step: Double = 0.005, neutral: Double = 0, format: ((Double) -> String)? = nil) -> some View {
        AdjustSlider(name, value: editor.bind(o, k), range: r, step: step, neutral: neutral, format: format ?? percent, onEditing: editor.ended)
    }

    @ViewBuilder private var content: some View {
        switch o.kind {
        case .text:
            PanelSection("Texto") {
                if o.style != "counter", o.style != "timer" { field("Texto", \.text, lines: true) }
                if ["lower", "quote", "chapter", "price"].contains(o.style) { field("Texto menor", \.sub) }
                if o.style == "breaking" { field("Etiqueta", \.tag) }
                if o.style == "step" { field("Número", \.num) }
                if o.style == "score" { field("Time visitante", \.text2); HStack { field("Placar da casa", \.s1); field("Placar visitante", \.s2) } }
                if o.style == "counter" || o.style == "timer" {
                    HStack { field("Antes", \.prefix); field("Depois", \.suffix) }
                    slide("Contar a partir de", \.from, 0...1000, 1, format: { "\(Int($0))" })
                    if o.style == "counter" { slide("Contar até", \.to, 0...10000, 1, neutral: 100, format: { "\(Int($0))" }) }
                }
                Menu { ForEach(FilmChoice.list(FilmCatalog.textPresets)) { p in Button(L(p.name)) { editor.edit(overlay: o.id) { x in let keep = (x.text, x.x, x.y, x.id); FilmCatalog.applyPreset(p.id, to: &x); if !keep.0.isEmpty { x.text = keep.0 }; x.x = keep.1; x.y = keep.2 } } } } label: { Label("Estilo do texto", systemImage: "textformat.alt").frame(minHeight: 40) }
                ChoiceChips(options: FilmNames.fonts, selection: editor.bind(o, \.font, commit: true))
                slide("Tamanho", \.size, 0.02...0.4, neutral: 0.08)
                slide("Espessura", \.weight, 100...900, 100, neutral: 700, format: { "\(Int($0))" })
                color("Cor", \.color)
                if !o.accent.isEmpty { color("Cor de destaque", \.accent) }
                Toggle("Fundo", isOn: Binding(get: { !o.box.isEmpty }, set: { v in editor.edit(overlay: o.id) { $0.box = v ? "rgba(0,0,0,.65)" : "" } }))
                if !o.box.isEmpty { color("Fundo", \.box, alpha: true) }
                Toggle("Sombra", isOn: editor.bind(o, \.shadow, commit: true))
            }
        case .emoji: PanelSection("Emoji") { field("Emoji", \.emoji); slide("Tamanho", \.size, 0.04...0.8, neutral: 0.18) }
        case .icon: PanelSection("Ícone") {
            color("Cor", \.color)
            Toggle("Fundo", isOn: Binding(get: { !o.bg.isEmpty && o.bg != "none" }, set: { v in editor.edit(overlay: o.id) { $0.bg = v ? "#ff3b30" : "none" } }))
            if !o.bg.isEmpty, o.bg != "none" { color("Fundo", \.bg) }
            slide("Tamanho", \.size, 0.04...0.8, neutral: 0.14)
        }
        case .social: PanelSection("Botão de rede social") {
            field("Texto", \.text); slide("Tamanho", \.size, 0.03...0.3, neutral: 0.07)
            Toggle("Cor original", isOn: Binding(get: { o.bg.isEmpty }, set: { v in editor.edit(overlay: o.id) { $0.bg = v ? "" : "#ff0033" } }))
            if !o.bg.isEmpty { color("Cor", \.bg) }
        }
        case .keys: PanelSection("Teclas") { field("Teclas", \.keys); slide("Tamanho", \.size, 0.03...0.3, neutral: 0.06) }
        case .shape: PanelSection("Forma") {
            pick("Forma", \.shape, FilmNames.shapes)
            slide("Largura", \.w, 0.02...1.2, neutral: 0.28); slide("Altura", \.h, 0.02...1.2, neutral: 0.22)
            switch o.shape {
            case "blur", "pixelate": slide("Intensidade", \.amount, 0.2...4, 0.1, neutral: 1, format: { String(format: "%.1f", $0) }); Toggle("Área redonda", isOn: editor.bind(o, \.round, commit: true))
            case "spotlight": slide("Escurecer em volta", \.dim, 0.1...1.5, 0.05, neutral: 1)
            case "check", "cross": EmptyView()
            default:
                color("Cor", \.color)
                if ["rect", "roundrect", "ellipse", "star"].contains(o.shape) { Toggle("Preenchido", isOn: editor.bind(o, \.fill, commit: true)) }
                if !o.fill, o.shape != "highlight" { slide("Grossura da borda", \.stroke, 0.002...0.06, 0.001, neutral: 0.012) }
            }
        }
        case .draw: PanelSection("Desenho") { color("Cor", \.color); slide("Grossura", \.width, 0.002...0.06, 0.001, neutral: 0.012); Toggle("Estilo marca-texto", isOn: editor.bind(o, \.marker, commit: true)) }
        case .frame: PanelSection("Moldura") {
            pick("Moldura", \.frame, FilmNames.frames)
            if FilmCatalog.framesWithText.contains(o.frame) { field("Texto", \.text) }
            if o.frame == "breaking" { field("Manchete", \.text2); field("Texto correndo", \.text3) }
            if ["viewfinder", "border", "live", "breaking", "neonframe"].contains(o.frame) { color("Cor", \.color) }
        }
        case .progress: PanelSection("Barra de progresso") {
            Toggle("Acompanhar o filme inteiro", isOn: editor.bind(o, \.whole, commit: true))
            color("Cor", \.color); color("Fundo", \.bg, alpha: true)
            slide("Grossura", \.h, 0.004...0.15, 0.001, neutral: 0.015); slide("Largura", \.w, 0.1...1, 0.01, neutral: 1)
            ChoiceChips(options: [(0.015, "Topo"), (0.5, "Centro"), (0.985, "Base")], selection: editor.bind(o, \.y, commit: true))
            Toggle("Pontas arredondadas", isOn: editor.bind(o, \.round, commit: true)); Toggle("Mostrar porcentagem", isOn: editor.bind(o, \.label, commit: true))
        }
        case .cursor: PanelSection("Cursor") {
            pick("Cursor", \.cursor, FilmNames.cursors); slide("Tamanho", \.size, 0.02...0.3, neutral: 0.06)
            pick("Efeito do clique", \.click, FilmNames.clicks)
            color("Cor do clique / destaque", \.accent); Toggle("Destaque", isOn: editor.bind(o, \.halo, commit: true))
            HStack {
                Button("Clicar aqui", systemImage: "cursorarrow.click") { let t = (local * 100).rounded() / 100; editor.edit(overlay: o.id) { $0.clicks.append(t); $0.clicks.sort(); if $0.click == "none" { $0.click = "ripple" } } }
                Button("Som de clique", systemImage: "speaker.wave.2") { editor.addClickSounds(o) }.disabled(o.clicks.isEmpty)
                Button("Remover cliques", systemImage: "trash") { editor.edit(overlay: o.id) { $0.clicks = [] } }.labelStyle(.iconOnly).disabled(o.clicks.isEmpty)
            }.buttonStyle(.gcp)
            if !o.clicks.isEmpty { FilmHint(L("Cliques em (segundos do elemento)") + ": " + o.clicks.map { String(format: "%.2f", $0) }.joined(separator: " · ")) }
        }
        }
    }
}
