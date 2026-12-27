import SwiftUI
import UniformTypeIdentifiers

struct ChordPane: View {
    let track: MusicTrack
    @ObservedObject var music: MusicQueue
    @ObservedObject private var chords = MusicStore.shared.chords
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL
    @State private var sheet: Sheet?
    @State private var importing = false
    @State private var scrolling = false
    @State private var options = false
    private enum Sheet: Identifiable { case search, edit(String?), print, chord(String), share(URL)
        var id: String { switch self { case .search: "s"; case .edit: "e"; case .print: "p"; case .chord(let c): "c" + c; case .share: "u" } }
    }
    private var doc: ChordDoc { chords.value[track.id] ?? ChordDoc() }
    private func edit(_ f: (inout ChordDoc) -> Void) { var d = doc; f(&d); chords.value[track.id] = d }
    private func bind<T>(_ k: WritableKeyPath<ChordDoc, T>) -> Binding<T> { Binding(get: { doc[keyPath: k] }, set: { v in edit { $0[keyPath: k] = v } }) }

    /// Texto mostrado: tom escolhido menos a casa do capotraste.
    private func shown(_ d: ChordDoc) -> String {
        let t = ChordTheory.transposeSheet(d.text, d.shift - d.capo)
        guard d.simplified else { return t }
        return ChordTheory.lines(t).map { l in
            guard ChordTheory.isChordLine(l) else { return l }
            var out = l
            for c in ChordTheory.chords(in: l).reversed() {
                let s = ChordTheory.simplify(c.name)
                // Mesma largura: os acordes seguintes não saem do lugar.
                if let r = Range(NSRange(c.range, in: l), in: out) { out.replaceSubrange(r, with: s.padding(toLength: max(s.count, c.name.count), withPad: " ", startingAt: 0)) }
            }
            return out
        }.joined(separator: "\n")
    }
    private func shape(_ name: String, _ d: ChordDoc) -> [Int]? {
        let i = ChordInstrument(rawValue: d.instrument) ?? .guitar
        return d.shapes[d.instrument + "|" + name] ?? ChordTheory.voicings(name, strings: i.strings).first
    }

    var body: some View {
        let d = doc, text = shown(d), key = ChordTheory.key(of: d.text)
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("Pesquisar cifra na internet", systemImage: "magnifyingglass") { sheet = .search }
                    if !d.text.isEmpty {
                        HStack(spacing: 0) {
                            MusicIconButton("Descer meio tom", "minus") { edit { $0.shift = $0.shift <= -11 ? 0 : $0.shift - 1 } }
                            Text((key.isEmpty ? L("Tom") : ChordTheory.transpose(key, d.shift)) + (d.shift == 0 ? "" : String(format: " %+d", d.shift))).font(.subheadline.bold()).frame(minWidth: 48).onTapGesture(count: 2) { edit { $0.shift = 0 } }
                            MusicIconButton("Subir meio tom", "plus") { edit { $0.shift = $0.shift >= 11 ? 0 : $0.shift + 1 } }
                        }.background(p.surface, in: RoundedRectangle(cornerRadius: 9))
                        Button("Rolar automático", systemImage: scrolling ? "pause.circle" : "arrow.down.circle") { scrolling.toggle() }
                        Button("Ajustes", systemImage: "slider.horizontal.3") { options.toggle() }
                    }
                    Button("Detectar acordes do áudio", systemImage: "waveform.badge.magnifyingglass", action: detect)
                    Menu {
                        Button(d.text.isEmpty ? "Colar / Editar cifra" : "Editar cifra", systemImage: "pencil") { sheet = .edit(nil) }
                        Button("Importar cifra", systemImage: "square.and.arrow.down") { importing = true }
                        if !d.text.isEmpty {
                            Button("Imprimir / PDF", systemImage: "printer") { sheet = .print }
                            Button("Exportar cifra (.txt)", systemImage: "square.and.arrow.up") { do { sheet = .share(try MusicActions.shareText(text, name: track.title + ".txt")) } catch { MediaLibrary.shared.error = error.localizedDescription } }
                            Button("Apagar cifra", systemImage: "trash", role: .destructive) { chords.value[track.id] = nil }
                        }
                    } label: { Label("Mais", systemImage: "ellipsis.circle").labelStyle(.iconOnly).frame(width: 40, height: 40) }
                }.buttonStyle(.gcp).padding(.horizontal)
            }.padding(.vertical, 6)
            if options, !d.text.isEmpty { settings(d) }
            if d.text.isEmpty {
                VStack(spacing: 12) {
                    Spacer(); Image(systemName: "guitars").font(.largeTitle).foregroundStyle(p.dim)
                    Text("Pesquise cifras na internet, importe um arquivo ou cole a cifra/tablatura da música.").multilineTextAlignment(.center).foregroundStyle(p.dim); Spacer()
                }.padding()
            } else {
                let ins = ChordInstrument(rawValue: d.instrument) ?? .guitar
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if d.capo > 0 { Text(L("Capotraste na {0}ª casa", d.capo)).font(.caption.bold()).foregroundStyle(p.accent).padding(.bottom, 4) }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(ChordTheory.used(text), id: \.self) { c in
                                    Button { sheet = .chord(c) } label: { ChordDiagramView(name: c, frets: shape(c, d), lefty: d.lefty, instrument: ins).frame(width: 88) }.buttonStyle(.plain).accessibilityHint(Text("Clique para ver as variações"))
                                }
                            }
                        }.padding(.bottom, 12)
                        ChordSheetText(text: text, font: d.font, columns: d.columns ? 2 : 1)
                    }.padding().background { ScrollDriver(running: scrolling, speed: d.speed, follow: d.follow, music: music) { scrolling = false } }
                }
                .environment(\.openURL, OpenURLAction { u in
                    if u.scheme == "chord", let c = u.absoluteString.dropFirst(6).removingPercentEncoding { sheet = .chord(c) }
                    return .handled
                })
            }
        }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .search: ChordSearchView(track: track) { t in save(t) }
                case .edit(let t): ChordEditor(track: track, initial: t ?? doc.text) { save($0) }
                case .print: ChordPrintView(song: .init(title: track.title, artist: track.artist, key: key.isEmpty ? "" : ChordTheory.transpose(key, d.shift), text: text, chords: ChordTheory.used(text).map { ($0, shape($0, d)) }, lefty: d.lefty, instrument: ChordInstrument(rawValue: d.instrument) ?? .guitar))
                case .chord(let c): ChordVariationsView(name: c, doc: d) { f in edit { $0.shapes[d.instrument + "|" + c] = f }; Busy.shared.say(L("Posição de {0} salva nesta cifra", c)) }
                case .share(let u): ShareSheet(items: [u])
                }
            }.themed().busyOverlay()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text] + ["txt", "pro", "cho", "chordpro", "crd"].compactMap { UTType(filenameExtension: $0) }) { r in
            guard case .success(let u) = r else { return }
            do { save(ChordTheory.importText(try MusicActions.readText(u))); Busy.shared.say(L("Cifra importada")) } catch { MediaLibrary.shared.error = error.localizedDescription }
        }
    }
    private func save(_ t: String) {
        let clean = ChordTheory.tidy(t)
        if clean.isEmpty { chords.value[track.id] = nil } else { edit { if $0.text != clean { $0.text = clean; $0.shift = 0 } } }
    }
    private func settings(_ d: ChordDoc) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Instrumento").font(.subheadline)
                ChoiceChips(options: ChordInstrument.allCases.map { ($0.rawValue, $0.name) }, selection: bind(\.instrument))
                Stepper(L("Capotraste") + ": \(d.capo)", value: bind(\.capo), in: 0...11)
                AdjustSlider("Tamanho da letra", value: bind(\.font), range: 10...32, neutral: 15)
                AdjustSlider("Velocidade da rolagem", value: bind(\.speed), range: 5...120, neutral: 30)
                Toggle("Rolagem pela música", isOn: bind(\.follow))
                Toggle("Duas colunas", isOn: bind(\.columns))
                Toggle("Acordes simplificados", isOn: bind(\.simplified))
                Toggle("Canhoto", isOn: bind(\.lefty))
            }.padding()
        }.frame(maxHeight: 280).background(p.panel)
    }
    private func detect() {
        let url = MediaLibrary.shared.file(for: track.item), title = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " - ")
        let l = MusicStore.shared.lyrics.value[track.id] ?? LyricsDoc(), dur = track.duration
        var lines = l.lines.map { LyricLine(time: max(0, $0.time - l.offset), text: $0.text) }, approx = false
        if lines.isEmpty, !l.plain.isEmpty, dur > 20 {
            // Sem tempos: distribui os versos pela música.
            let v = l.plainLines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, a = dur * 0.08, step = (dur * 0.94 - a) / Double(max(1, v.count))
            lines = v.enumerated().map { LyricLine(time: a + Double($0.offset) * step, text: $0.element) }; approx = true
        }
        Busy.shared.run("Ouvindo os acordes e o tom") {
            let ls = lines
            let job = Task.detached(priority: .userInitiated) { () throws -> String in
                let show: @Sendable (Double) -> Void = { v in Task { @MainActor in Busy.shared.progress = v } }
                let pcm = try MusicDecoder.mono(url, rate: 16000) { show($0 * 0.5) }
                let r = try ChordDetector.detect(pcm, rate: 16000) { show(0.5 + $0 * 0.5) }
                return r.chords.isEmpty ? "" : ChordDetector.sheet(r.chords, lines: ls, title: title, key: r.key)
            }
            let out = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            if out.isEmpty { Busy.shared.say(L("Não foi possível identificar acordes nesta faixa")); return }
            sheet = .edit(out)
            Busy.shared.say(L("Revise a cifra detectada") + (approx ? " " + L("(posições aproximadas: a letra desta faixa não tem tempos)") : ""))
        }
    }
}

/// A cifra, com cada acorde tocável.
struct ChordSheetText: View {
    let text: String, font: Double, columns: Int
    @Environment(\.palette) private var p
    var body: some View {
        let l = ChordTheory.lines(text)
        if columns == 2, l.count > 8 {
            // Corta numa linha em branco perto do meio.
            let mid = l.count / 2, cut = (0..<l.count / 4).flatMap { [mid + $0, mid - $0] }.first { l.indices.contains($0) && l[$0].trimmingCharacters(in: .whitespaces).isEmpty } ?? mid
            HStack(alignment: .top, spacing: 24) { column(Array(l[..<cut])); column(Array(l[cut...])) }
        } else { column(l) }
    }
    private func column(_ l: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(l.enumerated()), id: \.offset) { _, s in
                    Text(styled(s)).font(.system(size: font, design: .monospaced)).fixedSize()
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func styled(_ s: String) -> AttributedString {
        guard ChordTheory.isChordLine(s) else { var a = AttributedString(s.isEmpty ? " " : s); if s.hasPrefix("[") { a.foregroundColor = p.dim }; return a }
        var out = AttributedString(), last = s.startIndex
        for c in ChordTheory.chords(in: s) {
            out += AttributedString(String(s[last..<c.range.lowerBound]))
            var a = AttributedString(c.name)
            a.font = .system(size: font, weight: .bold, design: .monospaced); a.foregroundColor = p.accent
            a.link = URL(string: "chord:" + (c.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
            out += a; last = c.range.upperBound
        }
        out += AttributedString(String(s[last...]))
        return out
    }
}

/// Move o UIScrollView que o contém: velocidade fixa ou no andamento da faixa.
private struct ScrollDriver: UIViewRepresentable {
    let running: Bool, speed: Double, follow: Bool, music: MusicQueue, finished: () -> Void
    func makeUIView(context: Context) -> Driver { Driver() }
    func updateUIView(_ v: Driver, context: Context) { v.speed = speed; v.follow = follow; v.music = music; v.finished = finished; v.set(running) }
    static func dismantleUIView(_ v: Driver, coordinator: ()) { v.set(false) }
    final class Driver: UIView {
        var speed = 30.0
        var follow = false
        weak var music: MusicQueue?
        var finished: () -> Void = {}
        private var link: CADisplayLink?
        private var y = 0.0
        func set(_ on: Bool) {
            isUserInteractionEnabled = false
            if on, link == nil { let l = CADisplayLink(target: self, selector: #selector(step(_:))); l.add(to: .main, forMode: .common); link = l; y = Double(scroll?.contentOffset.y ?? 0); UIApplication.shared.isIdleTimerDisabled = true }
            else if !on, link != nil { link?.invalidate(); link = nil; UIApplication.shared.isIdleTimerDisabled = false }
        }
        private var scroll: UIScrollView? { var v = superview; while let x = v { if let s = x as? UIScrollView { return s }; v = x.superview }; return nil }
        @objc private func step(_ l: CADisplayLink) {
            guard let s = scroll else { return }
            if s.isTracking || s.isDecelerating { y = Double(s.contentOffset.y); return }
            let end = Double(max(0, s.contentSize.height - s.bounds.height))
            if follow, let m = music, m.duration > 0 { let goal = end * min(1, m.position / m.duration); y += (goal - y) * 0.05 }
            else { y = min(end, y + speed * (l.targetTimestamp - l.timestamp)); if y >= end { finished() } }
            s.contentOffset.y = CGFloat(y)
        }
    }
}

struct ChordVariationsView: View {
    let name: String, doc: ChordDoc, use: ([Int]) -> Void
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let ins = ChordInstrument(rawValue: doc.instrument) ?? .guitar, list = ChordTheory.voicings(name, strings: ins.strings), mine = doc.shapes[doc.instrument + "|" + name] ?? list.first
        NavigationStack {
            ScrollView {
                if ins == .keys { ChordDiagramView(name: name, frets: nil, lefty: false, instrument: .keys).frame(maxWidth: 260).padding() }
                else if list.isEmpty { Text(L("Diagrama personalizado para {0} não cadastrado ainda.", name)).foregroundStyle(p.dim).padding() }
                else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 16) {
                        ForEach(Array(list.enumerated()), id: \.offset) { i, f in
                            Button { use(f); dismiss() } label: {
                                VStack { ChordDiagramView(name: name, frets: f, lefty: doc.lefty, instrument: ins); Text(L("Variação") + " \(i + 1)").font(.caption).foregroundStyle(p.dim) }
                                    .padding(10).background(f == mine ? p.selection : p.surface, in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain).accessibilityHint(Text("Usar nesta cifra")).accessibilityAddTraits(f == mine ? .isSelected : [])
                        }
                    }.padding()
                }
            }.background(p.background).navigationTitle(name).navigationBarTitleDisplayMode(.inline).toolbar { MusicCloseButton() }
        }
    }
}

struct ChordEditor: View {
    let track: MusicTrack, initial: String, save: (String) -> Void
    @State private var text = ""
    @State private var loaded = false
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Descer meio tom") { text = ChordTheory.transposeSheet(text, -1) }
                    Button("Subir meio tom") { text = ChordTheory.transposeSheet(text, 1) }
                    Button("Arrumar espaços") { text = ChordTheory.tidy(text) }
                }.buttonStyle(.gcp)
                TextEditor(text: $text).font(.system(.body, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never).scrollContentBackground(.hidden).padding(8).background(p.surface, in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel(Text("Editar cifra"))
                Text(ChordTheory.used(text).isEmpty ? L("Os acordes são detectados automaticamente e mostram o diagrama no braço do violão ao clicar.") : ChordTheory.used(text).joined(separator: "  ")).font(.caption).foregroundStyle(p.dim).lineLimit(2)
            }.padding().background(p.background)
            .navigationTitle("Editar cifra").navigationBarTitleDisplayMode(.inline)
            .toolbar { MusicCloseButton(); ToolbarItem(placement: .confirmationAction) { Button("Salvar") { save(ChordTheory.importText(text)); Busy.shared.say(L("Cifra salva na música")); dismiss() } } }
        }.interactiveDismissDisabled()
        .onAppear { if !loaded { loaded = true; text = initial } }
    }
}

struct ChordSearchView: View {
    let track: MusicTrack, save: (String) -> Void
    @State private var query = ""
    @State private var hits: [MusicNet.ChordHit] = []
    @State private var busy = false
    @State private var note: String?
    @State private var open: MusicNet.ChordHit?
    @State private var preview: String?
    @State private var problem: String?
    @State private var task: Task<Void, Never>?
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField("Artista e título", text: $query).textFieldStyle(.roundedBorder).onSubmit(search).submitLabel(.search)
                    Button("Buscar", action: search).buttonStyle(.gcpPrimary).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                }.listRowBackground(Color.clear)
                if busy { ProgressView("Pesquisando na internet…").listRowBackground(Color.clear) }
                if let note { Text(note).foregroundStyle(p.dim).listRowBackground(Color.clear) }
                ForEach(hits) { h in
                    Button { read(h) } label: { VStack(alignment: .leading) { Text(h.title).lineLimit(2); Text(h.site).font(.caption).foregroundStyle(p.dim) }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).listRowBackground(p.surface.opacity(0.5))
                }
                if !hits.isEmpty { Text("Escolha um resultado para ver a cifra antes de importar.").font(.caption).foregroundStyle(p.dim).listRowBackground(Color.clear) }
            }.scrollContentBackground(.hidden).background(p.background)
            .navigationTitle("Pesquisar cifra na internet").navigationBarTitleDisplayMode(.inline).toolbar { MusicCloseButton() }
            .navigationDestination(item: $open) { h in page(h) }
        }
        .onAppear { if query.isEmpty { query = [track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " ") } }
        .onDisappear { task?.cancel() }
    }
    private func page(_ h: MusicNet.ChordHit) -> some View {
        VStack(spacing: 12) {
            if let preview {
                ScrollView { ChordSheetText(text: preview, font: 14, columns: 1).padding() }
                Button("Importar") { save(preview); Busy.shared.say(L("Cifra importada")); dismiss() }.buttonStyle(.gcpPrimary).padding()
            } else if let problem {
                Spacer()
                Text(problem).multilineTextAlignment(.center)
                Text("Abra a página no navegador, copie a cifra e volte para colar aqui.").font(.caption).foregroundStyle(p.dim).multilineTextAlignment(.center)
                Link(destination: h.url) { Label("Abrir no navegador", systemImage: "safari") }.buttonStyle(.gcpPrimary)
                PasteButton(payloadType: String.self) { s in if let t = s.first { Task { @MainActor in preview = ChordTheory.tidy(ChordTheory.importText(t)) } } }
                Spacer()
            } else { Spacer(); ProgressView("Lendo a cifra da página…"); Spacer() }
        }.padding().frame(maxWidth: .infinity).background(p.background).navigationTitle(h.site)
    }
    private func search() {
        task?.cancel(); busy = true; note = nil; hits = []
        task = Task {
            do { let r = try await MusicNet.chords(query); hits = r; if r.isEmpty { note = L("Nenhum resultado encontrado. Tente ajustar o termo de busca.") } }
            catch is CancellationError { return } catch { note = error.localizedDescription }
            busy = false
        }
    }
    private func read(_ h: MusicNet.ChordHit) {
        preview = nil; problem = nil; open = h; task?.cancel()
        task = Task {
            do { let t = try await MusicNet.chordPage(h.url); if open == h { preview = t } }
            catch is CancellationError {} catch { if open == h { problem = error.localizedDescription } }
        }
    }
}
