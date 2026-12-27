import AVFoundation
import SwiftUI

/// Editor de filmes: prévia, linha do tempo magnética e painéis.
struct FilmView: View {
    @ObservedObject var library: MediaLibrary
    let importMedia: () -> Void
    @StateObject private var editor: FilmEditor
    @State private var tab = FilmTab.media
    @State private var zoom: CGFloat = 60
    @State private var sheet: Sheet?
    @State private var showPanel = true
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var width

    private enum Sheet: String, Identifiable { case projects, magic, export; var id: Self { self } }

    init(library: MediaLibrary, importMedia: @escaping () -> Void) {
        self.library = library; self.importMedia = importMedia
        _editor = StateObject(wrappedValue: FilmEditor(library: library))
    }

    var body: some View {
        GeometryReader { geo in
            let side = width == .regular && geo.size.width >= Roomy.width
            Group {
                if side {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            stage
                            if showPanel { Divider(); panel.frame(width: min(420, geo.size.width * 0.38)) }
                        }
                        Divider()
                        timeline.frame(height: min(300, geo.size.height * 0.36))
                    }
                } else {
                    VStack(spacing: 0) {
                        stage.frame(height: geo.size.height * (showPanel ? 0.36 : 0.52))
                        timeline.frame(height: showPanel ? max(150, geo.size.height * 0.24) : nil)
                        if showPanel { panel }
                    }
                }
            }
        }
        .background(palette.background)
        .background { shortcuts }
        .navigationTitle(editor.displayName).navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(palette.background, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Meus filmes", systemImage: "folder") { editor.pause(); editor.saveNow(); sheet = .projects } }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Desfazer", systemImage: "arrow.uturn.backward", action: editor.undo).disabled(!editor.canUndo)
                Button("Refazer", systemImage: "arrow.uturn.forward", action: editor.redo).disabled(!editor.canRedo)
                Menu("Mais", systemImage: "ellipsis.circle") {
                    Button("Filme mágico", systemImage: "sparkles") { editor.pause(); sheet = .magic }
                    Button("Novo filme", systemImage: "plus") { editor.newProject() }
                    Button("Salvar quadro como foto", systemImage: "camera", action: editor.snapshot).disabled(editor.project.clips.isEmpty)
                    Toggle(isOn: $showPanel.animation()) { Label("Mostrar ajustes", systemImage: "sidebar.right") }
                }
                Button("Exportar", systemImage: "square.and.arrow.up") { editor.pause(); editor.endLive(); sheet = .export }.disabled(editor.project.clips.isEmpty)
            }
        }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .projects: FilmProjects(editor: editor, library: library)
                case .magic: FilmMagicSheet(editor: editor, library: library)
                case .export: FilmExportView(editor: editor, library: library)
                }
            }.themed()
        }
        .onAppear { editor.setAccent(palette.accent.css); if editor.player.currentItem == nil { editor.rebuild() } }
        .onDisappear { if editor.recording { editor.stopNarration() }; editor.pause(); editor.endLive(); editor.saveNow() }
        .onChange(of: editor.selection) { _, s in if s.count == 1, ![.titles, .transitions, .looks].contains(tab) { tab = .adjust } }
        .onChange(of: library.items.count) { _, _ in if !editor.missing.isEmpty { editor.rebuild() } }
    }

    // MARK: Prévia

    private var stage: some View {
        VStack(spacing: 0) {
            ZStack {
                palette.deep
                if editor.project.clips.isEmpty {
                    empty
                } else {
                    FilmStage(editor: editor, accent: palette.accent) { tab = .adjust; showPanel = true }
                        .aspectRatio(editor.project.format.ratio, contentMode: .fit).padding(6)
                    if editor.building { ProgressView().padding(10).background(.ultraThinMaterial, in: Circle()) }
                }
                VStack(spacing: 4) {
                    if let p = editor.problem { notice(p) }
                    if !editor.missing.isEmpty { notice(L("Mídias ausentes: {0}", editor.missing.joined(separator: ", "))) }
                    Spacer()
                    if editor.tool != .select {
                        HStack {
                            Text(L(editor.tool == .draw ? "Desenhe na prévia com o dedo ou o Apple Pencil." : "Arraste para enquadrar o clipe; use dois dedos para o zoom.")).font(.footnote)
                            Button("Concluir") { editor.tool = .select }.font(.footnote.bold())
                        }.padding(8).background(.regularMaterial, in: Capsule()).padding(8)
                    }
                }
            }
            FilmTransport(editor: editor, clock: editor.clock)
        }
    }
    private func notice(_ s: String) -> some View { Text(s).font(.footnote).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(8) }
    private var empty: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "film.stack").font(.system(size: 34)).foregroundStyle(palette.accent)
                Text("Seu filme começa aqui").font(.headline)
                Text("Adicione fotos e vídeos em Mídia ou deixe o Filme mágico montar tudo com títulos, transições e música.").font(.footnote).foregroundStyle(palette.dim).multilineTextAlignment(.center)
                HStack {
                    Button("Mídia", systemImage: "photo.on.rectangle") { tab = .media; showPanel = true }.buttonStyle(.gcp)
                    Button("Filme mágico", systemImage: "sparkles") { sheet = .magic }.buttonStyle(.gcpPrimary)
                }
            }.padding().frame(maxWidth: 420).frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
    }

    // MARK: Linha do tempo

    private var timeline: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    tool("Dividir", "scissors", action: editor.split).disabled(editor.project.clips.isEmpty)
                    tool("Apagar", "trash", action: editor.deleteSelection).disabled(editor.selection.isEmpty)
                    tool("Duplicar", "plus.square.on.square", action: editor.duplicateSelection).disabled(editor.selection.isEmpty)
                    tool("Selecionar vários", editor.multiple ? "checkmark.circle.fill" : "checkmark.circle") { editor.multiple.toggle() }
                    tool("Marcador", "mappin.and.ellipse", action: editor.addMarker).disabled(editor.project.clips.isEmpty)
                    tool("Texto", "textformat") { editor.add(FilmCatalog.text("title")) }.disabled(editor.project.clips.isEmpty)
                    tool(editor.recording ? "Parar narração" : "Gravar narração", editor.recording ? "stop.circle.fill" : "mic") { editor.recording ? editor.stopNarration() : editor.startNarration() }.disabled(editor.project.clips.isEmpty)
                    if let o = editor.overlay, o.kind != .frame, o.kind != .progress {
                        Divider().frame(height: 22)
                        FilmKeyButtons(editor: editor, clock: editor.clock, overlay: o)
                    }
                    Divider().frame(height: 22)
                    tool("Afastar", "minus.magnifyingglass") { zoom = max(2, zoom / 1.5) }
                    tool("Aproximar", "plus.magnifyingglass") { zoom = min(500, zoom * 1.5) }
                    tool("Mostrar o filme inteiro", "arrow.left.and.right") { zoom = zoom == 0 ? -1 : 0 }
                }.padding(.horizontal, 6)
            }.background(palette.panel)
            FilmTimeline(editor: editor, palette: palette, zoom: $zoom, openTransition: { tab = .transitions; showPanel = true }, openInspector: { tab = .adjust; showPanel = true })
        }
    }
    private func tool(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 17)).frame(width: 42, height: 40).contentShape(Rectangle()) }
            .foregroundStyle(palette.text).accessibilityLabel(Text(L(name))).help(L(name))
    }

    private var panel: some View {
        VStack(spacing: 0) {
            FilmTabBar(tab: $tab, tabs: FilmTab.allCases)
            FilmPanel(tab: tab, editor: editor, library: library, importMedia: importMedia, magic: { sheet = .magic }).id(tab)
        }.background(palette.background)
    }

    // MARK: Atalhos

    private var shortcuts: some View {
        ZStack {
            key("Reproduzir / pausar", .space) { editor.toggle() }
            key("Dividir", "s") { editor.split() }
            key("Apagar", .delete) { editor.deleteSelection() }
            key("Apagar", .deleteForward) { editor.deleteSelection() }
            key("Duplicar", "d", .command) { editor.duplicateSelection() }
            key("Desfazer", "z", .command) { editor.undo() }
            key("Refazer", "z", [.command, .shift]) { editor.redo() }
            key("Selecionar tudo", "a", .command) { editor.selectAll() }
            key("Marcador", "m") { editor.addMarker() }
            key("Quadro anterior", .leftArrow) { editor.step(-1) }
            key("Próximo quadro", .rightArrow) { editor.step(1) }
        }
        .overlay {
            ZStack {
                key("Voltar 1 s", .leftArrow, .shift) { editor.step(-30) }
                key("Avançar 1 s", .rightArrow, .shift) { editor.step(30) }
                key("Clipe anterior", .upArrow) { editor.jump(-1) }
                key("Próximo clipe", .downArrow) { editor.jump(1) }
                key("Ir ao início", .home) { editor.seek(0) }
                key("Ir ao fim", .end) { editor.seek(editor.total) }
                key("Tirar seleção", .escape) { editor.selection = []; editor.tool = .select; editor.multiple = false }
            }
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        .disabled(editor.typing || sheet != nil)
    }
    private func key(_ name: String, _ k: KeyEquivalent, _ m: EventModifiers = [], _ f: @escaping () -> Void) -> some View { Button(L(name), action: f).keyboardShortcut(k, modifiers: m) }
}

private struct FilmTransport: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var clock: FilmClock
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 0) {
            Text(FilmMath.timecode(clock.time)).font(.caption.monospacedDigit()).foregroundStyle(palette.text).accessibilityLabel(Text("Tempo atual"))
            Spacer(minLength: 2)
            b("Clipe anterior", "backward.end.fill") { editor.jump(-1) }
            b("Voltar 1 quadro", "backward.frame.fill") { editor.step(-1) }
            b("Reproduzir / pausar", clock.playing ? "pause.fill" : "play.fill", size: 24) { editor.toggle() }
            b("Avançar 1 quadro", "forward.frame.fill") { editor.step(1) }
            b("Próximo clipe", "forward.end.fill") { editor.jump(1) }
            Spacer(minLength: 2)
            Text(FilmMath.timecode(editor.total)).font(.caption.monospacedDigit()).foregroundStyle(palette.dim).accessibilityLabel(Text("Duração"))
        }
        .padding(.horizontal, 10).frame(height: 46).background(palette.panel).disabled(editor.project.clips.isEmpty)
    }
    private func b(_ name: String, _ icon: String, size: CGFloat = 16, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: icon).font(.system(size: size)).frame(width: 42, height: 44).contentShape(Rectangle()) }.foregroundStyle(palette.text).accessibilityLabel(Text(L(name)))
    }
}

// MARK: Projetos

private struct FilmProjects: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var renaming: FilmSummary?
    @State private var name = ""
    @State private var deleting: FilmSummary?
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(editor.projects) { p in
                        Button { editor.open(p.id); dismiss() } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                FilmMediaThumb(item: p.cover.flatMap { library.item($0) }, library: library)
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.id == editor.project.id ? palette.accent : .clear, lineWidth: 3))
                                Text(p.name.isEmpty ? L("Meu filme") : p.name).font(.subheadline.bold()).lineLimit(1)
                                Text(L("{0} clipes", p.clips) + " · " + FilmMath.time(p.seconds, decimals: 0)).font(.caption).foregroundStyle(palette.dim)
                                Text(p.modified.formatted(.relative(presentation: .named).locale(AppLanguage.locale))).font(.caption2).foregroundStyle(palette.dim)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .topTrailing) {
                            Menu {
                                Button("Renomear", systemImage: "pencil") { name = p.name; renaming = p }
                                Button("Duplicar", systemImage: "plus.square.on.square") { editor.duplicate(p.id) }
                                Button("Apagar", systemImage: "trash", role: .destructive) { deleting = p }
                            } label: { Image(systemName: "ellipsis.circle.fill").font(.title3).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5)).frame(width: 44, height: 44) }
                            .accessibilityLabel(Text(L("Opções de {0}", p.name.isEmpty ? L("Meu filme") : p.name)))
                        }
                    }
                }.padding()
                if editor.projects.isEmpty { FilmHint("Os filmes que você criar ficam guardados aqui automaticamente.").padding() }
            }
            .background(palette.background)
            .navigationTitle("Meus filmes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Novo filme", systemImage: "plus") { editor.newProject(); dismiss() } }
            }
            .alert("Renomear", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { p in
                TextField("Título do filme", text: $name)
                Button("Salvar") { editor.rename(p.id, to: name) }
                Button("Cancelar", role: .cancel) {}
            }
            .confirmationDialog("Apagar este filme? As fotos e os vídeos continuam na biblioteca.", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { p in
                Button("Apagar", role: .destructive) { editor.delete(p.id) }
            }
        }
    }
}

// MARK: Filme mágico

private struct FilmMagicSheet: View {
    @ObservedObject var editor: FilmEditor
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var o = FilmMagicOptions()
    @State private var fromTimeline = false
    @State private var chosen: Set<UUID> = []
    @State private var titles = true
    @State private var ready = false

    private var source: [FilmClip] { editor.project.clips.filter { $0.kind != .title } }
    private var count: Int { fromTimeline ? source.count : chosen.count }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !source.isEmpty { ChoiceChips(options: [(true, L("Linha do tempo ({0})", source.count)), (false, "Escolher da biblioteca")], selection: $fromTimeline) }
                    if !fromTimeline { picker }
                    Toggle("Abertura e encerramento", isOn: $titles)
                    if titles {
                        FilmTextField("Título do filme", text: $o.title, editor: editor)
                        FilmTextField("Subtítulo (data, lugar…)", text: $o.subtitle, editor: editor)
                        FilmTextField("Encerramento", text: $o.ending, editor: editor)
                    }
                    PanelSection("Tema") { LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) { ForEach(FilmTheme.all) { t in FilmThemeCard(theme: t, on: o.theme == t.id) { o.theme = t.id } } } }
                    Text("Duração do filme").font(.subheadline)
                    ChoiceChips(options: [(0, "Auto"), (30, "30 s"), (60, "1 min"), (180, "3 min"), (300, "5 min"), (600, "10 min")], selection: $o.length)
                    Text("Ritmo").font(.subheadline)
                    ChoiceChips(options: [(FilmMagicOptions.Pace.fast, "Rápido"), (.medium, "Médio"), (.slow, "Calmo")], selection: $o.pace)
                    Text("Formato").font(.subheadline)
                    ChoiceChips(options: FrameFormat.allCases.map { ($0, $0.rawValue) }, selection: $o.format)
                    Picker("Música", selection: $o.music) {
                        Text("Automática (trilha do tema)").tag(FilmMagicOptions.Music.auto)
                        Text("Sem música").tag(FilmMagicOptions.Music.none)
                        ForEach(library.items.filter { $0.kind == .audio }) { Text($0.originalName).tag(FilmMagicOptions.Music.item($0.id)) }
                    }
                    option("Melhores momentos dos vídeos", "Escolhe os trechos com mais ação, nitidez, luz e som.", $o.best)
                    option("Cortes no ritmo", "As trocas de cena caem nas batidas da música.", $o.beat)
                    option("Remover silêncios (cortes automáticos)", "Tira as pausas sem som (ótimo para falas e vlogs).", $o.silence)
                    option("Reenquadrar seguindo o assunto", "Se o formato for diferente dos vídeos (ex.: paisagem para retrato), acompanha o assunto.", $o.follow)
                }.padding()
            }
            .background(palette.background)
            .navigationTitle("Filme mágico").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button(action: go) { Label(L("Criar meu filme") + " · " + L("{0} fotos e vídeos", count), systemImage: "sparkles").frame(maxWidth: .infinity) }
                    .buttonStyle(.gcpPrimary).disabled(count == 0).padding().background(.bar)
            }
        }
        .onAppear {
            guard !ready else { return }
            ready = true
            fromTimeline = !source.isEmpty
            o.title = editor.displayName; o.ending = L("Fim"); o.format = editor.project.format; o.theme = editor.project.theme == "simple" ? "cinema" : editor.project.theme
        }
    }
    private var picker: some View {
        let list = library.items.filter { $0.kind != .audio }
        return VStack(alignment: .leading) {
            HStack { FilmHint("Escolha as fotos e os vídeos do filme."); Button(chosen.count == list.count ? "Tirar seleção" : "Selecionar tudo") { chosen = chosen.count == list.count ? [] : Set(list.map(\.id)) }.buttonStyle(.gcp).disabled(list.isEmpty) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6)], spacing: 6) {
                    ForEach(list) { i in
                        let on = chosen.contains(i.id)
                        Button { if on { chosen.remove(i.id) } else { chosen.insert(i.id) } } label: {
                            FilmMediaThumb(item: i, library: library).overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? palette.accent : .clear, lineWidth: 3))
                                .overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, palette.accent).padding(4) } }
                        }.buttonStyle(.plain).accessibilityLabel(Text(i.originalName)).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }.frame(maxHeight: 240)
        }
    }
    private func option(_ t: String, _ h: String, _ v: Binding<Bool>) -> some View { VStack(alignment: .leading, spacing: 2) { Toggle(L(t), isOn: v); FilmHint(h) } }
    private func go() {
        var o = o
        let name = o.title
        if !titles { o.title = ""; o.ending = "" }
        let timeline = fromTimeline, ids = chosen, current = editor.project
        dismiss()
        Busy.shared.run(L("Montando seu filme…")) {
            var clips = current.clips
            if !timeline { clips = try await FilmProject.pieces(items: library.items.filter { ids.contains($0.id) }, library: library).clips }
            var p = try await FilmProject.magic(clips: clips, options: o, library: library, keepOrder: timeline) { Busy.shared.progress = $0 }
            p.name = name
            if timeline {
                p.audio += current.audio.filter { $0.kind != .music }; p.overlays = current.overlays; p.markers = current.markers
                p.id = editor.project.id
                editor.commit { $0 = p }
            } else { editor.adopt(p) }
            editor.seek(0)
            Busy.shared.say(L("Filme pronto: {0} clipes, {1}.", p.clips.count, FilmMath.time(p.total)))
        }
    }
}

/// Animação do elemento selecionado: liga o modo automático, percorre e cria ou apaga o quadro-chave da agulha.
private struct FilmKeyButtons: View {
    @Environment(\.palette) private var palette
    @ObservedObject var editor: FilmEditor
    @ObservedObject var clock: FilmClock
    let overlay: FilmOverlay
    var body: some View {
        let local = clock.time - overlay.start, here = overlay.keyframe(near: local)
        HStack(spacing: 2) {
            button("Animar ao mover (quadro-chave automático)", editor.autoKey ? "wand.and.stars" : "wand.and.stars.inverse", on: editor.autoKey) {
                editor.autoKey.toggle()
                Busy.shared.say(L(editor.autoKey ? "Animação automática ligada" : "Animação automática desligada"))
            }.accessibilityAddTraits(editor.autoKey ? .isSelected : [])
            if !overlay.kf.isEmpty {
                button("Quadro-chave anterior", "chevron.left") { if let k = overlay.kf.last(where: { $0.t < local - 0.02 }) { editor.seek(overlay.start + k.t) } }
            }
            button(here == nil ? "Quadro-chave aqui" : "Apagar quadro-chave", here == nil ? "diamond" : "diamond.fill", on: here != nil) {
                editor.edit(overlay: overlay.id) { if let here { $0.removeKeyframe(here) } else { $0.setKeyframe(local) { _ in } } }
            }.disabled(local < 0 || local > overlay.len)
            if !overlay.kf.isEmpty {
                button("Próximo quadro-chave", "chevron.right") { if let k = overlay.kf.first(where: { $0.t > local + 0.02 }) { editor.seek(overlay.start + k.t) } }
            }
        }
    }
    private func button(_ name: String, _ icon: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 42, height: 36)
                .background(on ? palette.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        }.foregroundStyle(on ? palette.accent : palette.text).accessibilityLabel(Text(L(name))).help(L(name))
    }
}
