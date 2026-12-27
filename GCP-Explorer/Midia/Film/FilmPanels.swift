import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum FilmTab: String, CaseIterable, Identifiable {
    case media, titles, transitions, elements, audio, looks, themes, templates, adjust
    var id: Self { self }
    var name: String {
        switch self {
        case .media: "Mídia"
        case .titles: "Títulos"
        case .transitions: "Transições"
        case .elements: "Elementos"
        case .audio: "Áudio"
        case .looks: "Visual"
        case .themes: "Temas"
        case .templates: "Modelos"
        case .adjust: "Ajustes"
        }
    }
    var icon: String {
        switch self {
        case .media: "photo.on.rectangle"
        case .titles: "textformat"
        case .transitions: "rectangle.on.rectangle"
        case .elements: "star.square.on.square"
        case .audio: "music.note"
        case .looks: "camera.filters"
        case .themes: "paintpalette"
        case .templates: "square.grid.2x2"
        case .adjust: "slider.horizontal.3"
        }
    }
}

struct FilmTabBar: View {
    @Binding var tab: FilmTab
    let tabs: [FilmTab]
    @Environment(\.palette) private var palette
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(tabs) { t in
                        Button { tab = t } label: {
                            VStack(spacing: 2) {
                                Image(systemName: t.icon).font(.system(size: 17)).frame(height: 22)
                                Text(L(t.name)).font(.caption2).lineLimit(1)
                            }
                            .padding(.horizontal, 8).frame(minWidth: 58, minHeight: 46)
                            .foregroundStyle(tab == t ? palette.accent : palette.dim)
                            .background(tab == t ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(t)
                        .accessibilityAddTraits(tab == t ? .isSelected : [])
                    }
                }.padding(.horizontal, 6)
            }
            .onChange(of: tab) { _, t in withAnimation { scroll.scrollTo(t, anchor: .center) } }
            .modifier(FilmNoEdgeEffect())
        }
        .background(palette.panel)
    }
}

/// No iOS 26 a barra de navegação desfoca a rolagem encostada nela e cobriria as abas.
struct FilmNoEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, macCatalyst 26, *) { content.scrollEdgeEffectHidden(true, for: .all) } else { content }
    }
}

/// Grade de amostras tocáveis.
struct FilmGrid<Item: Identifiable>: View {
    let items: [Item]
    var least: CGFloat = 96
    let sample: (Item) -> FilmPreviews.Sample
    let name: (Item) -> String
    var on: (Item) -> Bool = { _ in false }
    let tap: (Item) -> Void
    @Environment(\.palette) private var palette
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: least), spacing: 8)], spacing: 10) {
            ForEach(items) { i in
                Button { tap(i) } label: {
                    VStack(spacing: 3) {
                        FilmSample(sample: sample(i)).overlay(RoundedRectangle(cornerRadius: 8).stroke(on(i) ? palette.accent : .clear, lineWidth: 2.5))
                        Text(L(name(i))).font(.caption).lineLimit(1).foregroundStyle(on(i) ? palette.accent : palette.text)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L(name(i)))).accessibilityAddTraits(on(i) ? .isSelected : [])
            }
        }
    }
}
struct FilmChoice: Identifiable, Hashable {
    let id, name: String
    static func list(_ t: FilmNames.Table) -> [FilmChoice] { t.map { FilmChoice(id: $0.0, name: $0.1) } }
    static func list(_ t: [(id: String, name: String)]) -> [FilmChoice] { t.map { FilmChoice(id: $0.id, name: $0.name) } }
}
struct FilmHint: View {
    let text: String
    @Environment(\.palette) private var palette
    init(_ t: String) { text = t }
    var body: some View { Text(L(text)).font(.footnote).foregroundStyle(palette.dim).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
}

struct FilmPanel: View {
    let tab: FilmTab
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    let importMedia: () -> Void
    let magic: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch tab {
                case .media: FilmMediaPanel(editor: editor, library: library, importMedia: importMedia, magic: magic)
                case .titles: titles
                case .transitions: transitions
                case .elements: FilmElementsPanel(editor: editor)
                case .audio: FilmAudioPanel(editor: editor, library: library)
                case .looks: looks
                case .themes: themes
                case .templates: templates
                case .adjust: FilmInspector(editor: editor, library: library)
                }
            }
            .padding(12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var titles: some View {
        Group {
            FilmHint("Toque num estilo para criar uma cartela de título. Com um clipe selecionado, o texto vai por cima dele.")
            FilmGrid(items: FilmChoice.list(FilmNames.titleStyles), sample: { .title($0.id) }, name: { $0.name }, on: { editor.clip?.text?.style == $0.id && editor.clip?.text?.text.isEmpty == false }) { s in
                if let c = editor.clip {
                    editor.edit(clip: c.id) { x in
                        var t = x.text ?? FilmText()
                        if t.text.isEmpty { t.text = L("Seu título aqui"); t.pos = "bottom" }
                        t.style = s.id; x.text = t
                    }
                } else if s.id == "credits" { editor.addTitle(.title(L("Fim"), sub: editor.displayName, style: "credits", background: theme.background, seconds: 5)) }
                else { editor.addTitle(.title(L("Seu título aqui"), style: s.id, background: theme.background)) }
            }
            PanelSection("Textos animados") {
                FilmHint("Textos sobre o vídeo para notícias, aulas, redes sociais, esportes e mais.")
                FilmGrid(items: FilmChoice.list(FilmCatalog.textPresets), sample: { .text($0.id) }, name: { $0.name }) { editor.add(FilmCatalog.text($0.id)) }
            }
        }
    }
    private var theme: FilmTheme { FilmTheme.named(editor.project.theme) }

    private var transitions: some View {
        let sel = editor.selectedClips.map(\.id), now = editor.clip?.transition
        return Group {
            FilmHint(sel.isEmpty ? "Toque numa transição para aplicar entre todos os clipes, ou selecione um clipe para mudar só a saída dele." : "Transição da saída do clipe selecionado para o próximo.")
            HStack {
                Button("Variar transições", systemImage: "shuffle") {
                    let all = FilmNames.transitions.map(\.0).filter { $0 != "none" }
                    editor.commit { p in for i in p.clips.indices.dropLast() where sel.isEmpty || sel.contains(p.clips[i].id) { p.clips[i].transition.type = all.randomElement() ?? "cross" } }
                }.buttonStyle(.gcp)
                if let now { Button("Usar em todos os clipes", systemImage: "square.stack.3d.down.right") {
                    editor.commit { p in for i in p.clips.indices.dropLast() { p.clips[i].transition = now } }
                    Busy.shared.say(L("Transição aplicada em todo o filme"))
                }.buttonStyle(.gcp) }
            }
            if let c = editor.clip, c.transition.type != "none" {
                AdjustSlider("Duração", value: editor.bind(c, \.transition.dur), range: 0.1...3, step: 0.1, neutral: 0.8, format: { String(format: "%.1f s", $0) }, onEditing: editor.ended)
            }
            ForEach(FilmNames.transitionGroups, id: \.name) { g in
                PanelSection(g.name) {
                    FilmGrid(items: FilmChoice.list(g.items), sample: { .transition($0.id) }, name: { $0.name }, on: { now?.type == $0.id }) { t in
                        editor.commit { p in for i in p.clips.indices where sel.isEmpty ? i < p.clips.count - 1 : sel.contains(p.clips[i].id) { p.clips[i].transition.type = t.id } }
                        if let id = sel.first, let s = editor.slots.first(where: { $0.clip.id == id }) { editor.seek(max(0, s.end - s.transOut - 0.2)) }
                    }
                }
            }
        }
    }

    private var looks: some View {
        let clips = editor.selectedClips
        return Group {
            FilmHint(clips.isEmpty ? "Visual de todo o filme. Selecione um clipe para mudar só ele." : "Visual do clipe selecionado.")
            if let c = clips.first { Button("Igual ao filme", systemImage: "film") { editor.commit { p in for i in p.clips.indices where editor.selection.contains(p.clips[i].id) { p.clips[i].look = "" } } }.buttonStyle(.gcp).disabled(c.look.isEmpty) }
            FilmGrid(items: FilmChoice.list(FilmNames.looks), sample: { .look($0.id) }, name: { $0.name }, on: { l in clips.isEmpty ? editor.project.look == l.id : clips.allSatisfy { $0.look == l.id } }) { l in
                editor.commit { p in
                    if clips.isEmpty { p.look = l.id } else { for i in p.clips.indices where editor.selection.contains(p.clips[i].id) { p.clips[i].look = l.id } }
                }
            }
            FilmFinish(editor: editor)
        }
    }
    private var themes: some View {
        Group {
            FilmHint("Um tema muda visual, transições, títulos e acabamento de uma vez.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                ForEach(FilmTheme.all) { t in FilmThemeCard(theme: t, on: editor.project.theme == t.id) { editor.commit { $0.apply(theme: t.id) }; Busy.shared.say(L("Tema {0} aplicado", L(t.name))) } }
            }
        }
    }
    @State private var askTemplate: FilmChoice?
    private var templates: some View {
        Group {
            FilmHint("Modelos prontos com textos, elementos animados e aparência. Toque para aplicar no tempo atual; tudo fica editável e com Desfazer.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                ForEach(FilmChoice.list(FilmCatalog.templates)) { t in
                    Button { askTemplate = t } label: { Text(L(t.name)).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 52) }.buttonStyle(.gcp)
                }
            }
        }
        .confirmationDialog(L(askTemplate?.name ?? "Modelos"), isPresented: Binding(get: { askTemplate != nil }, set: { if !$0 { askTemplate = nil } }), titleVisibility: .visible, presenting: askTemplate) { t in
            Button("Aplicar no tempo atual") { apply(t, replace: false, sound: false) }
            Button("Aplicar com trilha sonora") { apply(t, replace: false, sound: true) }
            if !editor.project.overlays.isEmpty { Button("Trocar todos os elementos", role: .destructive) { apply(t, replace: true, sound: false) } }
        }
    }
    private func apply(_ t: FilmChoice, replace: Bool, sound: Bool) {
        editor.commit { $0.apply(template: t.id, title: $0.name, at: editor.clock.time, replace: replace) }
        Busy.shared.say(L("Modelo \"{0}\" aplicado", L(t.name)))
        if sound { let s = FilmCatalog.template(t.id).sound; editor.addSound("bed:" + s, name: FilmNames.beds.first { $0.0 == s }?.1 ?? s, music: true) }
    }
}

struct FilmThemeCard: View {
    let theme: FilmTheme
    let on: Bool
    let tap: () -> Void
    @Environment(\.palette) private var palette
    var body: some View {
        let cols = (FilmOverlayDraw.backgrounds[theme.background] ?? ["#0f1029", "#7597de"]).map { Color(css: $0) }
        Button(action: tap) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L(theme.name)).font(.subheadline.bold())
                Text(L(theme.detail)).font(.caption2).opacity(0.85).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .foregroundStyle(theme.background == "white" ? .black : .white).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: cols, startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? palette.accent : .clear, lineWidth: 3))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Faixas, vinheta e grão do filme.
struct FilmFinish: View {
    @ObservedObject var editor: FilmEditor
    var body: some View {
        PanelSection("Acabamento") {
            Toggle("Faixas de cinema", isOn: editor.toggle(\.letterbox))
            AdjustSlider("Vinheta", value: editor.bind(\.vignette), range: 0...1, step: 0.05, onEditing: editor.ended)
            AdjustSlider("Granulação", value: editor.bind(\.grain), range: 0...1, step: 0.05, onEditing: editor.ended)
        }
    }
}

private struct FilmMediaPanel: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    let importMedia: () -> Void
    let magic: () -> Void
    @State private var search = ""
    @State private var kind = "all"
    @State private var chosen: Set<UUID> = []
    @State private var picker = false
    @Environment(\.palette) private var palette

    private var items: [MediaItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return library.items.filter { i in
            (kind == "all" ? i.kind != .audio : kind == "photo" ? i.kind == .photo : i.kind == .video) && (q.isEmpty || i.originalName.localizedCaseInsensitiveContains(q))
        }
    }
    var body: some View {
        let list = items
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Adicionar arquivos", systemImage: "folder.badge.plus") { picker = true }.buttonStyle(.gcpPrimary)
                Button("Filme mágico", systemImage: "sparkles", action: magic).buttonStyle(.gcp)
            }
            FilmTextField("Buscar vídeos e fotos…", text: $search, editor: editor)
            ChoiceChips(options: [("all", "Tudo"), ("video", "Vídeos"), ("photo", "Fotos")], selection: $kind)
            if !chosen.isEmpty {
                HStack {
                    Button { add(Array(chosen), false) } label: { Label("Adicionar no fim", systemImage: "text.append") }.buttonStyle(.gcpPrimary)
                    Button { add(Array(chosen), true) } label: { Label("Adicionar na agulha", systemImage: "arrow.down.to.line") }.buttonStyle(.gcp)
                    Button("Tirar seleção", systemImage: "xmark") { chosen = [] }.labelStyle(.iconOnly).buttonStyle(.gcp)
                }
            }
            if list.isEmpty {
                VStack(spacing: 8) {
                    FilmHint(library.items.isEmpty ? "Sua biblioteca está vazia. Importe fotos e vídeos para começar." : "Nenhuma mídia encontrada.")
                    Button("Abrir a biblioteca", systemImage: "square.grid.2x2", action: importMedia).buttonStyle(.gcp)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(list) { i in
                    let on = chosen.contains(i.id)
                    Button { if on { chosen.remove(i.id) } else { chosen.insert(i.id) } } label: {
                        VStack(spacing: 2) {
                            FilmMediaThumb(item: i, library: library)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? palette.accent : .clear, lineWidth: 3))
                                .overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, palette.accent).padding(4) } }
                                .overlay(alignment: .bottomLeading) { Image(systemName: i.kind.icon).font(.caption2).foregroundStyle(.white).shadow(radius: 2).padding(4) }
                            Text(i.originalName).font(.caption2).lineLimit(1).foregroundStyle(palette.dim)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(i.originalName)).accessibilityAddTraits(on ? .isSelected : [])
                    .contextMenu {
                        Button("Adicionar no fim", systemImage: "text.append") { add([i.id], false) }
                        Button("Adicionar na agulha", systemImage: "arrow.down.to.line") { add([i.id], true) }
                    }
                }
            }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.image, .movie, .audio, UTType(filenameExtension: "mkv") ?? .movie, UTType(filenameExtension: "webm") ?? .movie], allowsMultipleSelection: true) { r in
            switch r {
            case .failure(let e): library.error = e.localizedDescription
            case .success(let urls):
                Task {
                    let made = await library.importFiles(urls)
                    if !made.failures.isEmpty { library.error = made.failures.joined(separator: "\n") }
                    if !made.items.isEmpty { editor.add(items: made.items) }
                }
            }
        }
    }
    private func add(_ ids: [UUID], _ here: Bool) {
        // na ordem em que aparecem na grade
        editor.add(items: library.items.filter { ids.contains($0.id) }, atPlayhead: here)
        chosen = []
    }
}

private struct FilmElementsPanel: View {
    @ObservedObject var editor: FilmEditor
    @State private var custom = ""
    @State private var brush = Color.red
    @Environment(\.palette) private var palette
    var body: some View {
        FilmHint("Toque para colocar no tempo atual. Arraste na prévia para posicionar; use dois dedos para mudar o tamanho e girar.")
        PanelSection("Desenhar na tela") {
            HStack {
                Button(editor.tool == .draw ? "Concluir desenho" : "Desenhar", systemImage: "pencil.tip") { editor.tool = editor.tool == .draw ? .select : .draw }.buttonStyle(GCPButtonStyle(primary: editor.tool == .draw))
                ColorPicker("Cor", selection: Binding(get: { Color(css: editor.brush.color) }, set: { editor.brush.color = $0.css }), supportsOpacity: false).fixedSize()
            }
            AdjustSlider("Grossura", value: Binding(get: { editor.brush.width }, set: { editor.brush.width = $0 }), range: 0.003...0.05, step: 0.001, neutral: 0.012, format: { String(format: "%.1f%%", $0 * 100) })
            Toggle("Estilo marca-texto", isOn: Binding(get: { editor.brush.marker }, set: { editor.brush.marker = $0 }))
        }
        PanelSection("Emojis") {
            HStack {
                FilmTextField("Outro emoji", text: $custom, editor: editor)
                Button("Adicionar") { let e = String(custom.prefix(4)); custom = ""; if !e.isEmpty { editor.add(FilmCatalog.make(.emoji) { $0.emoji = e }) } }.buttonStyle(.gcp).disabled(custom.isEmpty)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                ForEach(FilmIcons.emojis, id: \.self) { e in Button { editor.add(FilmCatalog.make(.emoji) { $0.emoji = e }) } label: { Text(e).font(.system(size: 28)).frame(width: 44, height: 44) }.buttonStyle(.plain) }
            }
        }
        PanelSection("Botões de redes sociais", open: false) { FilmGrid(items: FilmCatalog.social.map { FilmChoice(id: $0.id, name: $0.name) }, sample: { .social($0.id) }, name: { $0.name }) { c in editor.add(FilmCatalog.make(.social) { $0.social = c.id }) } }
        PanelSection("Formas, destaques e censura") { FilmGrid(items: FilmChoice.list(FilmNames.shapes), sample: { .shape($0.id) }, name: { $0.name }) { editor.add(FilmCatalog.shape($0.id)) } }
        PanelSection("Molduras") { FilmGrid(items: FilmChoice.list(FilmNames.frames), sample: { .frame($0.id) }, name: { $0.name }) { editor.add(FilmCatalog.frame($0.id)) } }
        PanelSection("Mouse e cliques", open: false) { FilmGrid(items: FilmChoice.list(FilmCatalog.cursorPresets), sample: { .cursor($0.id) }, name: { $0.name }) { editor.add(FilmCatalog.cursor($0.id)) } }
        PanelSection("Ícones e figurinhas", open: false) {
            FilmGrid(items: FilmCatalog.iconNames.map { FilmChoice(id: $0, name: $0) }, least: 72, sample: { .icon($0.id) }, name: { _ in " " }) { c in editor.add(FilmCatalog.make(.icon) { $0.icon = c.id }) }
        }
        PanelSection("Teclas de atalho", open: false) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                ForEach(FilmCatalog.keyCombos, id: \.self) { k in Button { editor.add(FilmCatalog.make(.keys) { $0.keys = k }) } label: { Text(k).font(.subheadline.monospaced()).frame(maxWidth: .infinity) }.buttonStyle(.gcp) }
            }
        }
        PanelSection("Barra de progresso", open: false) {
            FilmHint("Começa em 0% no início e chega a 100% no fim do filme, ajustando sozinha se o filme mudar")
            Button("Acompanhar o filme inteiro", systemImage: "timer") { editor.add(FilmCatalog.make(.progress)) }.buttonStyle(.gcp)
        }
    }
}

private struct FilmAudioPanel: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    @StateObject private var ear = FilmEar()
    @State private var search = ""
    @Environment(\.palette) private var palette
    var body: some View {
        Button { editor.recording ? editor.stopNarration() : editor.startNarration() } label: {
            Label(editor.recording ? "Parar narração" : "Gravar narração", systemImage: editor.recording ? "stop.circle.fill" : "mic.circle.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(GCPButtonStyle(primary: true)).disabled(editor.project.clips.isEmpty)
        if editor.recording { ProgressView(value: min(1, editor.recordLevel)).tint(.red).accessibilityLabel("Nível do microfone") }
        PanelSection("Trilhas prontas") {
            FilmHint("Criadas no próprio aparelho, livres de direitos, no tamanho do seu filme.")
            sounds(FilmNames.beds, "bed:", true)
        }
        PanelSection("Efeito sonoro") { sounds(FilmNames.sfx, "sfx:", false) }
        PanelSection("Suas músicas") {
            FilmHint("As músicas da sua biblioteca aparecem aqui. Toque para colocar no filme.")
            FilmTextField("Buscar", text: $search, editor: editor)
            let list = library.items.filter { $0.kind == .audio && (search.isEmpty || $0.originalName.localizedCaseInsensitiveContains(search)) }
            LazyVStack(spacing: 4) {
                ForEach(list) { i in
                    row(L(i.originalName), playing: ear.current == i.id.uuidString, listen: { ear.toggle(i.id.uuidString) { library.file(for: i) } }) { editor.add(items: [i]) }
                }
            }
        }
        .onDisappear { ear.stop() }
        if let a = editor.project.audio.first(where: { $0.kind == .music }) {
            PanelSection("Som inteligente") { FilmBeatButtons(editor: editor, audio: a) }
        }
        PanelSection("Volume geral") { FilmMixControls(editor: editor) }
    }
    private func sounds(_ t: FilmNames.Table, _ prefix: String, _ music: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 6)], spacing: 6) {
            ForEach(FilmChoice.list(t)) { s in
                row(L(s.name), playing: ear.current == prefix + s.id, listen: { ear.toggle(prefix + s.id) { try await FilmSoundBank.url(for: prefix + s.id + (music ? ":10" : "")) } }) {
                    ear.stop(); editor.addSound(prefix + s.id, name: s.name, music: music)
                }
            }
        }
    }
    private func row(_ name: String, playing: Bool, listen: @escaping () -> Void, add: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Button(action: listen) { Image(systemName: playing ? "stop.fill" : "play.fill").frame(width: 40, height: 40).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(Text(L("Ouvir prévia") + ": " + name))
            Button(action: add) { HStack { Text(name).font(.subheadline).lineLimit(1); Spacer(minLength: 0); Image(systemName: "plus.circle.fill").foregroundStyle(palette.accent) }.frame(minHeight: 40).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHint(Text("Adicionar na agulha"))
        }
        .padding(.trailing, 8).background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct FilmMixControls: View {
    @ObservedObject var editor: FilmEditor
    var body: some View {
        AdjustSlider("Volume geral", value: editor.bind(\.master), range: 0...150, neutral: 100, format: { "\(Int($0))%" }, onEditing: editor.ended)
        Toggle("Abaixar a música quando houver fala", isOn: editor.toggle(\.duck))
        FilmHint("A trilha abaixa sozinha só enquanto alguém fala (nos vídeos ou na narração) e volta nas pausas")
        if editor.project.duck { AdjustSlider("Quanto abaixar", value: Binding(get: { 100 - editor.project.duckLevel * 100 }, set: { v in editor.live { $0.duckLevel = 1 - v / 100 } }), range: 10...95, neutral: 75, format: { "\(Int($0))%" }, onEditing: editor.ended) }
    }
}
struct FilmBeatButtons: View {
    @ObservedObject var editor: FilmEditor
    let audio: FilmAudio
    var body: some View {
        HStack {
            Button("Cortes no ritmo", systemImage: "metronome") {
                editor.automate(L("Analisando o som…")) { p in let n = try await p.cutToBeat(audio.id, library: editor.library); return L("Cortes no ritmo da música ({0} BPM).", n) }
            }.buttonStyle(.gcp)
            Button("Marcar batidas", systemImage: "mappin") {
                editor.automate(L("Analisando o som…")) { p in let n = try await p.markBeats(audio.id, library: editor.library); return "\(n) BPM" }
            }.buttonStyle(.gcp)
        }
    }
}

/// Prévia de sons na lista.
@MainActor
final class FilmEar: ObservableObject {
    @Published private(set) var current: String?
    private var player: AVPlayer?, task: Task<Void, Never>?, end: Any?
    func toggle(_ id: String, _ url: @escaping () async throws -> URL) {
        if current == id { stop(); return }
        stop(); current = id
        task = Task {
            do {
                let u = try await url()
                guard !Task.isCancelled else { return }
                NotificationCenter.default.post(name: .gcpPauseMusic, object: nil)
                try AVAudioSession.sharedInstance().setCategory(.playback); try AVAudioSession.sharedInstance().setActive(true)
                let p = AVPlayer(url: u)
                end = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: p.currentItem, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
                player = p; p.play()
            } catch { if !Task.isCancelled { current = nil; MediaLibrary.shared.error = error.localizedDescription } }
        }
    }
    func stop() { task?.cancel(); player?.pause(); player = nil; current = nil; if let end { NotificationCenter.default.removeObserver(end) }; end = nil }
}

struct FilmTextField: View {
    let title: String
    @Binding var text: String
    @ObservedObject var editor: FilmEditor
    var multiline = false
    @FocusState private var focused: Bool
    @Environment(\.palette) private var palette
    init(_ title: String, text: Binding<String>, editor: FilmEditor, multiline: Bool = false) { self.title = title; _text = text; self.editor = editor; self.multiline = multiline }
    var body: some View {
        TextField("", text: $text, prompt: Text(L(title)).foregroundStyle(palette.dim), axis: multiline ? .vertical : .horizontal)
            .lineLimit(multiline ? 1...6 : 1...1)
            .focused($focused).padding(.horizontal, 10).frame(minHeight: 40)
            .background(palette.deep, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(Text(L(title)))
            .onChange(of: focused) { _, f in editor.typing = f; if !f { editor.endLive() } }
            .onDisappear { if focused { editor.typing = false; editor.endLive() } }
    }
}

extension FilmEditor {
    /// Fim de um arrasto de deslizante.
    var ended: (Bool) -> Void { { [weak self] on in if !on { self?.endLive() } } }
    func bind<V>(_ k: WritableKeyPath<FilmProject, V>) -> Binding<V> { Binding(get: { self.project[keyPath: k] }, set: { v in self.live { $0[keyPath: k] = v } }) }
    func toggle<V>(_ k: WritableKeyPath<FilmProject, V>) -> Binding<V> { Binding(get: { self.project[keyPath: k] }, set: { v in self.commit { $0[keyPath: k] = v } }) }
    func bind<V>(_ c: FilmClip, _ k: WritableKeyPath<FilmClip, V>, commit now: Bool = false) -> Binding<V> {
        Binding(get: { (self.project.clips.first { $0.id == c.id } ?? c)[keyPath: k] }, set: { v in self.edit(clip: c.id, live: !now) { $0[keyPath: k] = v } })
    }
    func bind<V>(_ a: FilmAudio, _ k: WritableKeyPath<FilmAudio, V>, commit now: Bool = false) -> Binding<V> {
        Binding(get: { (self.project.audio.first { $0.id == a.id } ?? a)[keyPath: k] }, set: { v in self.edit(audio: a.id, live: !now) { $0[keyPath: k] = v } })
    }
    func bind<V>(_ o: FilmOverlay, _ k: WritableKeyPath<FilmOverlay, V>, commit now: Bool = false) -> Binding<V> {
        Binding(get: { (self.project.overlays.first { $0.id == o.id } ?? o)[keyPath: k] }, set: { v in self.edit(overlay: o.id, live: !now) { $0[keyPath: k] = v } })
    }
}
