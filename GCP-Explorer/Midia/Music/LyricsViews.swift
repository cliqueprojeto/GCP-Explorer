import SwiftUI
import UniformTypeIdentifiers

struct LyricsPane: View {
    let track: MusicTrack
    @ObservedObject var music: MusicQueue
    @ObservedObject private var lyrics = MusicStore.shared.lyrics
    @ObservedObject private var prefs = MusicStore.shared.prefs
    @ObservedObject private var service = LyricsService.shared
    @Environment(\.palette) private var p
    @AppStorage("music.translation") private var showTranslation = false
    @State private var sheet: Sheet?
    @State private var full = false
    @State private var importing = false
    @State private var karaoke = false
    @State private var translating: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var note: String?
    private enum Sheet: String, Identifiable { case search, edit, sync, share; var id: Self { self } }
    @State private var shareURL: URL?
    static let languages: [(String, String)] = [("pt", "Português"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("it", "Italiano"), ("de", "Deutsch"), ("ja", "日本語"), ("ko", "한국어")]

    private var doc: LyricsDoc { lyrics.value[track.id] ?? LyricsDoc() }
    var body: some View {
        let d = doc
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("Pesquisar letra", systemImage: "magnifyingglass") { sheet = .search }
                    Button("Karaokê", systemImage: "music.mic") { karaoke.toggle() }
                    if !d.isEmpty {
                        Button(showTranslation && d.translations[prefs.value.translateTo] != nil ? "Ocultar tradução" : "Traduzir letra", systemImage: "character.bubble") { toggleTranslation() }.disabled(translating != nil)
                        Picker("Idioma", selection: .store(prefs, \.translateTo)) { ForEach(Self.languages, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.menu)
                        Button("Tela inteira", systemImage: "arrow.up.left.and.arrow.down.right") { full = true }
                    }
                    Menu {
                        Button("Editar letra", systemImage: "pencil") { sheet = .edit }
                        if !d.isEmpty { Button("Sincronizar com a música", systemImage: "timer") { sheet = .sync } }
                        Button("Importar arquivo .lrc", systemImage: "square.and.arrow.down") { importing = true }
                        if !d.isEmpty {
                            Button("Exportar letra", systemImage: "square.and.arrow.up") { export() }
                            Button("Apagar letra", systemImage: "trash", role: .destructive) { lyrics.value[track.id] = nil }
                        }
                    } label: { Label("Mais", systemImage: "ellipsis.circle").labelStyle(.iconOnly).frame(width: 40, height: 40) }
                }.buttonStyle(.gcp).padding(.horizontal)
            }.padding(.vertical, 6)
            if karaoke { ScrollView { KaraokeControls(track: track, music: music).padding() }.frame(maxHeight: 300).background(p.panel) }
            if translating != nil { ProgressView(value: progress) { Text("Traduzindo letra…").font(.caption) }.padding(.horizontal) }
            if let note { Text(note).font(.caption).foregroundStyle(p.dim).padding(.horizontal) }
            if d.isEmpty {
                VStack(spacing: 14) {
                    Spacer()
                    if service.fetching == track.id { ProgressView("Pesquisando na internet…") }
                    else {
                        Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(p.dim)
                        Text("Clique em “Pesquisar letra” para localizar e importar a letra sincronizada.").multilineTextAlignment(.center).foregroundStyle(p.dim)
                    }
                    Spacer()
                }.padding().frame(maxWidth: .infinity)
            } else {
                LyricsScroll(doc: d, translation: translation(d), music: music, clock: music.clock, scale: 1)
                if !d.synced.isEmpty {
                    HStack {
                        Text("Ajuste de tempo").font(.caption).foregroundStyle(p.dim)
                        MusicIconButton("Atrasar a letra", "minus.circle") { lyrics.value[track.id]?.offset -= 0.1 }
                        Text(String(format: "%+.1f s", d.offset)).font(.caption.monospacedDigit())
                        MusicIconButton("Adiantar a letra", "plus.circle") { lyrics.value[track.id]?.offset += 0.1 }
                    }
                }
            }
        }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .search: LyricsSearchView(track: track)
                case .edit: LyricsEditor(track: track)
                case .sync: LyricsSyncView(track: track, music: music, clock: music.clock)
                case .share: if let shareURL { ShareSheet(items: [shareURL]) }
                }
            }.themed().busyOverlay()
        }
        .fullScreenCover(isPresented: $full) { LyricsFullScreen(track: track, music: music).themed() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text] + ["lrc", "txt"].compactMap { UTType(filenameExtension: $0) }) { r in
            guard case .success(let u) = r else { return }
            do { LyricsEditor.store(try MusicActions.readText(u), track.id); Busy.shared.say(L("Letra importada")) } catch { MediaLibrary.shared.error = error.localizedDescription }
        }
        .onChange(of: prefs.value.translateTo) { if showTranslation { showTranslation = false; toggleTranslation() } }
        .onDisappear { translating?.cancel() }
    }
    private func translation(_ d: LyricsDoc) -> [String]? { showTranslation ? d.translations[prefs.value.translateTo] : nil }
    private func export() {
        let d = doc
        let text = d.synced.isEmpty ? d.plain : LyricText.lrc(d.lines, title: track.title, artist: track.artist, shift: -d.offset)
        do { shareURL = try MusicActions.shareText(text, name: track.title + (d.synced.isEmpty ? ".txt" : ".lrc")); sheet = .share } catch { MediaLibrary.shared.error = error.localizedDescription }
    }
    private func toggleTranslation() {
        let d = doc, lang = prefs.value.translateTo, id = track.id
        if showTranslation { showTranslation = false; if d.translations[lang] != nil { return } }
        if d.translations[lang] != nil { showTranslation = true; return }
        note = nil; progress = 0
        let lines = d.synced.isEmpty ? d.plainLines : d.lines.map(\.text)
        translating = Task {
            defer { translating = nil }
            do {
                let out = try await MusicNet.translate(lines, to: lang) { v in Task { @MainActor in progress = v } }
                guard doc.synced == d.synced, doc.plain == d.plain else { return }
                lyrics.value[id]?.translations[lang] = out
                showTranslation = true
                Busy.shared.say(L("Tradução sincronizada pronta"))
            } catch is CancellationError {} catch { note = error.localizedDescription }
        }
    }
}

/// Letra que acompanha a música; tocar num verso salta para ele.
struct LyricsScroll: View {
    let doc: LyricsDoc, translation: [String]?
    let music: MusicQueue
    @ObservedObject var clock: MusicClock
    let scale: CGFloat
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var touched = Date.distantPast
    @State private var lines: [LyricLine] = []
    var body: some View {
        let now = LyricText.index(lines, at: clock.position + doc.offset)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16 * scale) {
                    if lines.isEmpty {
                        ForEach(Array(doc.plainLines.enumerated()), id: \.offset) { i, l in verse(l, i, on: false, past: false) }
                    } else {
                        ForEach(lines) { l in
                            Button { music.seek(to: l.time - doc.offset); touched = .distantPast } label: { verse(l.text, l.id, on: l.id == now, past: l.id < now) }
                                .buttonStyle(.plain).id(l.id).accessibilityAddTraits(l.id == now ? .isSelected : [])
                        }
                    }
                }.padding(.horizontal, 20).padding(.vertical, 120 * scale)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in touched = Date() })
            .onChange(of: now) { _, n in
                // Quem rolou à mão fica 4 s sem ser puxado de volta.
                guard n >= 0, Date().timeIntervalSince(touched) > 4 else { return }
                withAnimation(still ? nil : .easeInOut(duration: 0.35)) { proxy.scrollTo(n, anchor: .center) }
            }
            .task(id: doc.synced) { lines = doc.lines; let n = LyricText.index(lines, at: clock.position + doc.offset); if n >= 0 { try? await Task.sleep(for: .milliseconds(60)); proxy.scrollTo(n, anchor: .center) } }
        }
    }
    private func verse(_ text: String, _ i: Int, on: Bool, past: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(text.isEmpty ? " " : text).font(.system(size: (on ? 25 : 21) * scale, weight: on ? .bold : .semibold))
                .foregroundStyle(on ? p.accent : lines.isEmpty ? p.text : p.text.opacity(past ? 0.4 : 0.65))
            if let translation, translation.indices.contains(i), translation[i] != text { Text(translation[i]).font(.system(size: 16 * scale)).foregroundStyle(on ? p.text : p.dim) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).animation(still ? nil : .easeOut(duration: 0.2), value: on)
    }
}

struct LyricsFullScreen: View {
    let track: MusicTrack
    @ObservedObject var music: MusicQueue
    @ObservedObject private var store = MusicStore.shared
    @AppStorage("music.translation") private var showTranslation = false
    @AppStorage("music.lyrics.scale") private var scale = 1.5
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let t = music.track ?? track, d = store.lyrics.value[t.id] ?? LyricsDoc()
        VStack(spacing: 0) {
            HStack {
                MusicIconButton("Fechar", "xmark") { dismiss() }
                VStack(alignment: .leading) { Text(t.title).font(.headline).lineLimit(1); Text(t.artistName).font(.caption).foregroundStyle(p.dim).lineLimit(1) }
                Spacer()
                MusicIconButton("Diminuir a letra", "textformat.size.smaller") { scale = max(0.8, scale - 0.2) }
                MusicIconButton("Aumentar a letra", "textformat.size.larger") { scale = min(3.4, scale + 0.2) }
                MusicIconButton("Tradução", "character.bubble", on: showTranslation) { showTranslation.toggle() }.disabled(d.translations[store.prefs.value.translateTo] == nil)
            }.padding(8)
            if d.isEmpty { Spacer(); Text("Letra não encontrada para esta busca.").foregroundStyle(p.dim); Spacer() }
            else { LyricsScroll(doc: d, translation: showTranslation ? d.translations[store.prefs.value.translateTo] : nil, music: music, clock: music.clock, scale: scale) }
            HStack { MusicIconButton("Anterior", "backward.fill") { music.previous() }; MusicIconButton(music.playing ? "Pausar" : "Tocar", music.playing ? "pause.fill" : "play.fill", size: 26) { try? music.toggle() }; MusicIconButton("Próxima", "forward.fill") { music.next() }; MusicScrubber(music: music, clock: music.clock) }.padding(.horizontal)
        }
        .background(p.deep.ignoresSafeArea())
        // Lendo a letra ninguém toca na tela: não deixa apagar.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }.onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

struct LyricsSearchView: View {
    let track: MusicTrack
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [MusicNet.LyricHit] = []
    @State private var state: String?
    @State private var searching = false
    @State private var task: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField("Artista e título", text: $query).textFieldStyle(.roundedBorder).onSubmit(search).submitLabel(.search)
                    Button("Buscar", action: search).buttonStyle(.gcpPrimary).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                }.listRowBackground(Color.clear)
                if searching { ProgressView("Pesquisando na internet…").listRowBackground(Color.clear) }
                if let state { Text(state).foregroundStyle(p.dim).listRowBackground(Color.clear) }
                ForEach(hits) { h in
                    Button { use(h) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack { Text(h.title).font(.headline); if !h.synced.isEmpty { Label("Sincronizada", systemImage: "timer").font(.caption2).foregroundStyle(p.accent) } }
                            Text([h.artist, h.album, h.duration > 0 ? MusicText.time(h.duration) : ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(p.dim)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowBackground(p.surface.opacity(0.5))
                }
            }.scrollContentBackground(.hidden).background(p.background)
            .navigationTitle("Pesquisar letra").navigationBarTitleDisplayMode(.inline).toolbar { MusicCloseButton() }
        }
        .onAppear { if query.isEmpty { query = [track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " "); if track.named { search() } } }
        .onDisappear { task?.cancel() }
    }
    private func search() {
        task?.cancel(); state = nil; searching = true; hits = []
        task = Task {
            do {
                let r = try await MusicNet.lyrics(query, song: track.song)
                guard !Task.isCancelled else { return }
                hits = r; if r.isEmpty { state = L("Letra não encontrada para esta busca.") }
            } catch is CancellationError { return } catch { state = error.localizedDescription }
            searching = false
        }
    }
    private func use(_ h: MusicNet.LyricHit) {
        MusicStore.shared.lyrics.value[track.id] = LyricsDoc(synced: h.synced, plain: h.plain)
        Busy.shared.say(L("Letra importada")); dismiss()
    }
}

struct LyricsEditor: View {
    let track: MusicTrack
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    /// Linhas com tempo viram letra sincronizada; as traduções antigas deixam de valer.
    @MainActor static func store(_ text: String, _ id: UUID) {
        let old = MusicStore.shared.lyrics.value[id] ?? LyricsDoc(), t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { MusicStore.shared.lyrics.value[id] = nil; return }
        var d = LyricText.isSynced(t) ? LyricsDoc(synced: t) : LyricsDoc(plain: t)
        d.offset = old.offset
        MusicStore.shared.lyrics.value[id] = d
    }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                Text("Cole a letra. Linhas com tempo [mm:ss.xx] viram letra sincronizada.").font(.caption).foregroundStyle(p.dim)
                TextEditor(text: $text).font(.body.monospaced()).scrollContentBackground(.hidden).padding(8).background(p.surface, in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel(Text("Editar letra"))
            }.padding().background(p.background)
            .navigationTitle("Editar letra").navigationBarTitleDisplayMode(.inline)
            .toolbar { MusicCloseButton(); ToolbarItem(placement: .confirmationAction) { Button("Salvar") { Self.store(text, track.id); dismiss() } } }
        }
        .onAppear { if !loaded { loaded = true; let d = MusicStore.shared.lyrics.value[track.id] ?? LyricsDoc(); text = d.synced.isEmpty ? d.plain : d.synced } }
        .interactiveDismissDisabled()
    }
}

/// Marca o tempo de cada verso tocando no botão enquanto a música corre.
struct LyricsSyncView: View {
    let track: MusicTrack
    @ObservedObject var music: MusicQueue
    @ObservedObject var clock: MusicClock
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [String] = []
    @State private var times: [Double?] = []
    @State private var at = 0
    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Text("Toque em “Marcar verso” no instante em que cada linha começa a ser cantada.").font(.caption).foregroundStyle(p.dim).padding(.horizontal)
                ScrollViewReader { proxy in
                    List {
                        ForEach(lines.indices, id: \.self) { i in
                            Button { at = i } label: {
                                HStack { Text(times[i].map { String(LyricText.tag($0).dropFirst().dropLast()) } ?? "--:--.--").font(.caption.monospacedDigit()).foregroundStyle(p.dim); Text(lines[i]).fontWeight(i == at ? .bold : .regular).foregroundStyle(i == at ? p.accent : p.text); Spacer() }.frame(minHeight: 40).contentShape(Rectangle())
                            }.buttonStyle(.plain).id(i).listRowBackground(i == at ? p.selection : Color.clear)
                            .swipeActions { if let t = times[i] { Button("Ouvir", systemImage: "play") { music.seek(to: max(0, t - 1)); try? music.resume() }.tint(p.accent) } }
                        }
                    }.listStyle(.plain).scrollContentBackground(.hidden)
                    .onChange(of: at) { _, n in withAnimation { proxy.scrollTo(n, anchor: .center) } }
                }
                MusicScrubber(music: music, clock: clock).padding(.horizontal)
                HStack {
                    MusicIconButton(music.playing ? "Pausar" : "Tocar", music.playing ? "pause.fill" : "play.fill", size: 22) { try? music.toggle() }
                    MusicIconButton("Voltar 3 segundos", "gobackward") { music.skip(-3) }
                    Button("Desfazer") { if at > 0 { at -= 1; times[at] = nil } }.buttonStyle(.gcp).disabled(at == 0)
                    Button { if times.indices.contains(at) { times[at] = clock.position; at += 1 } } label: { Text("Marcar verso").frame(maxWidth: .infinity) }
                        .buttonStyle(.gcpPrimary).disabled(at >= lines.count).keyboardShortcut(.space, modifiers: [])
                }.padding(.horizontal).padding(.bottom)
            }.background(p.background)
            .navigationTitle("Sincronizar letra").navigationBarTitleDisplayMode(.inline)
            .toolbar { MusicCloseButton(); ToolbarItem(placement: .confirmationAction) { Button("Salvar", action: save).disabled(!times.contains { $0 != nil }) } }
        }
        .interactiveDismissDisabled()
        .onAppear {
            guard lines.isEmpty else { return }
            let d = MusicStore.shared.lyrics.value[track.id] ?? LyricsDoc(), l = d.lines
            if l.isEmpty { lines = d.plainLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }; times = Array(repeating: nil, count: lines.count) }
            else { lines = l.map(\.text); times = l.map { $0.time } }
        }
    }
    /// Versos sem marca ficam entre os vizinhos marcados.
    private func save() {
        var t = times
        for i in t.indices where t[i] == nil {
            let a = t[..<i].last.flatMap { $0 } ?? 0
            guard let j = t[i...].firstIndex(where: { $0 != nil }), let b = t[j] else { t[i] = a + 3; continue }
            t[i] = a + (b - a) / Double(j - i + 1)
        }
        let l = zip(t, lines).map { LyricLine(time: $0 ?? 0, text: $1) }.sorted { $0.time < $1.time }
        var d = MusicStore.shared.lyrics.value[track.id] ?? LyricsDoc()
        let same = d.lines.map(\.text) == l.map(\.text)
        d.synced = LyricText.lrc(l); d.offset = 0; if !same { d.translations = [:] }
        MusicStore.shared.lyrics.value[track.id] = d
        dismiss()
    }
}
