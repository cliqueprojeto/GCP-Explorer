import AVFoundation
import SwiftUI

/// Toca um item da biblioteca em qualquer formato aceito (Opus/Ogg incluídos).
@MainActor
final class AudioItemPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var current: UUID?
    @Published private(set) var playing = false
    @Published private(set) var loading: UUID?
    @Published var rate: Float = 1 { didSet { player?.rate = rate } }
    private var player: AVAudioPlayer?, task: Task<Void, Never>?
    func toggle(_ item: MediaItem, _ url: URL) {
        if current == item.id, let player {
            if playing { player.pause(); playing = false } else { activate(); playing = player.play() }
            return
        }
        stop(); loading = item.id
        task = Task {
            defer { if loading == item.id { loading = nil } }
            do {
                let file = try await AudioDecode.pcmFile(for: url)
                try Task.checkCancellation()
                let p = try AVAudioPlayer(contentsOf: file)
                p.enableRate = true; p.delegate = self; activate()
                playing = p.play(); p.rate = rate; player = p; current = item.id
            } catch is CancellationError {} catch { MediaLibrary.shared.error = error.localizedDescription }
        }
    }
    private func activate() { do { try AudioStudioAudioSession.playback() } catch { MediaLibrary.shared.error = error.localizedDescription } }
    func stop() { task?.cancel(); player?.stop(); player = nil; current = nil; playing = false; loading = nil }
    nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) { Task { @MainActor in self.playing = false; self.current = nil; self.player = nil } }
}

/// Escolhe áudios (e vídeos, se pedido) da biblioteca.
struct AudioLibraryPicker: View {
    @ObservedObject var library: MediaLibrary
    var kinds: Set<MediaKind> = [.audio]
    var multiple = true
    let done: ([MediaItem]) -> Void
    @State private var query = ""
    @State private var picked: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    var body: some View {
        let list = library.items.filter { kinds.contains($0.kind) && (query.isEmpty || $0.originalName.localizedStandardContains(query)) }
        NavigationStack {
            List(list) { i in
                Button {
                    if !multiple { dismiss(); done([i]) } else if !picked.insert(i.id).inserted { picked.remove(i.id) }
                } label: {
                    HStack { Image(systemName: i.kind.icon).foregroundStyle(palette.accent); Text(i.originalName).lineLimit(1); Spacer(); if picked.contains(i.id) { Image(systemName: "checkmark").foregroundStyle(palette.accent) } }.frame(minHeight: 40).contentShape(Rectangle())
                }.buttonStyle(.plain).listRowBackground(palette.panel).accessibilityAddTraits(picked.contains(i.id) ? .isSelected : [])
            }
            .scrollContentBackground(.hidden).background(palette.background)
            .overlay { if list.isEmpty { ContentUnavailableView("Nenhuma mídia encontrada", systemImage: "magnifyingglass") } }
            .searchable(text: $query)
            .navigationTitle("Biblioteca").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                if multiple { ToolbarItem(placement: .confirmationAction) { Button("Adicionar") { let l = list.filter { picked.contains($0.id) } + library.items.filter { p in picked.contains(p.id) && !list.contains(p) }; dismiss(); done(l) }.disabled(picked.isEmpty) } }
            }
        }
    }
}

struct AudioWhatsAppTab: View {
    @ObservedObject var library: MediaLibrary
    let importFiles: () -> Void
    let edit: (MediaItem) -> Void
    let transcribe: (MediaItem) -> Void
    let convert: ([MediaItem]) -> Void
    @StateObject private var player = AudioItemPlayer()
    @State private var query = ""
    @Environment(\.palette) private var palette

    static func matches(_ i: MediaItem) -> Bool {
        guard i.kind == .audio else { return false }
        if ["opus", "ogg", "oga", "amr"].contains(i.ext) { return true }
        let n = i.originalName.lowercased()
        return ["ptt", "aud-", "whatsapp"].contains { n.hasPrefix($0) } || (i.ext == "m4a" && n.hasPrefix("audio"))
    }
    var body: some View {
        let list = library.items.filter { Self.matches($0) && (query.isEmpty || $0.originalName.localizedStandardContains(query)) }.sorted { date($0) > date($1) }
        VStack(spacing: 8) {
            HStack {
                TextField("Buscar", text: $query).padding(.horizontal, 10).frame(minHeight: 40).background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
                Menu { ForEach([1, 1.5, 2], id: \.self) { (v: Float) in Button("\(v.formatted())×") { player.rate = v } } } label: { Text("\(player.rate.formatted())×").frame(width: 48, height: 40) }.accessibilityLabel(Text("Velocidade"))
                Button("Importar", systemImage: "plus", action: importFiles).buttonStyle(.gcp)
            }
            if list.isEmpty {
                ContentUnavailableView { Label("Nenhum áudio do WhatsApp", systemImage: "message.badge.waveform") } description: { Text("No WhatsApp, toque e segure o áudio, escolha Encaminhar › Compartilhar e salve no app Arquivos ou abra no GCP Fluid. Aceita .opus, .ogg e .m4a.") } actions: { Button("Importar", action: importFiles).buttonStyle(.gcpPrimary) }
            } else {
                HStack { Text("\(list.count) áudios").font(.caption).foregroundStyle(palette.dim); Spacer(); Button("Converter tudo") { convert(list) }.buttonStyle(.gcp) }
                List(list) { i in
                    HStack(spacing: 4) {
                        Button { player.toggle(i, library.file(for: i)) } label: {
                            if player.loading == i.id { ProgressView() } else { Image(systemName: player.current == i.id && player.playing ? "pause.circle.fill" : "play.circle.fill").font(.title2) }
                        }.buttonStyle(.plain).foregroundStyle(palette.accent).frame(width: 44, height: 44).accessibilityLabel(Text(player.current == i.id && player.playing ? "Pausar" : "Tocar"))
                        VStack(alignment: .leading) {
                            Text(i.originalName).lineLimit(1)
                            Text([library.details(for: i).duration.map { AudioTime.clock($0, cents: false) }, date(i).formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(palette.dim)
                        }
                        Spacer(minLength: 0)
                        Button("Transcrever", systemImage: "text.quote") { player.stop(); transcribe(i) }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                        Menu {
                            Button("Editar", systemImage: "waveform.path") { player.stop(); edit(i) }
                            Button("WhatsApp → MP3", systemImage: "arrow.triangle.2.circlepath") { convert([i]) }
                            ShareLink(item: library.file(for: i)) { Label("Compartilhar", systemImage: "square.and.arrow.up") }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }.accessibilityLabel(Text("Mais opções"))
                    }.buttonStyle(.borderless).listRowBackground(palette.panel)
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.padding(12).onDisappear { player.stop() }
    }
    private func date(_ i: MediaItem) -> Date { let d = library.details(for: i); return d.recordedAt ?? d.importedAt ?? .distantPast }
}

// MARK: Transcrever

struct AudioTranscribeTab: View {
    @Binding var source: AudioTranscriptSource?
    @ObservedObject var library: MediaLibrary
    let pick: () -> Void
    @AppStorage("audio.tr.lang") private var lang = ""
    @AppStorage("audio.tr.times") private var times = false
    @AppStorage("audio.tr.cloud") private var useCloud = false
    @State private var segments: [TranscriptSegment] = []
    @State private var text = ""
    @State private var generated = ""
    @State private var editing: UUID?
    @State private var summary = ""
    @State private var progress: Double?
    @State private var job: Task<Void, Never>?
    @State private var share: SharePayload?
    @StateObject private var store = JSONStore<[String: [TranscriptSegment]]>("audio-transcripts.json", default: [:])
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading) { Text(source?.name ?? L("Abra ou grave um áudio para transcrever.")).font(.headline).lineLimit(2) }
                    Spacer()
                    Button("Escolher", systemImage: "square.grid.2x2", action: pick).buttonStyle(.gcp).disabled(progress != nil)
                }
                Text("Idioma").font(.caption).foregroundStyle(palette.dim)
                ChoiceChips(options: [("", "Detectar automaticamente")] + AudioTranscriber.languages.map { ($0.locale, $0.name) }, selection: $lang)
                if AudioTranscriber.cloud != nil { Toggle("Usar o serviço de IA configurado (envia o áudio pela internet)", isOn: $useCloud) }
                if let p = progress {
                    HStack { ProgressView(value: p); Button("Cancelar") { job?.cancel() }.buttonStyle(.gcp) }
                    Text("Transcrevendo o áudio…").font(.footnote).foregroundStyle(palette.dim)
                } else {
                    Button { run() } label: { Label("Transcrever", systemImage: "text.quote").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary).disabled(source == nil)
                }
                Toggle("Marcar o tempo de cada trecho", isOn: $times).onChange(of: times) { _, _ in rebuild() }
                TextEditor(text: $text).frame(minHeight: 220).scrollContentBackground(.hidden).padding(8).background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topLeading) { if text.isEmpty { Text("A transcrição aparece aqui e pode ser editada.").foregroundStyle(palette.dim).padding(16).allowsHitTesting(false) } }
                    .accessibilityLabel(Text("Transcrição"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = text; Busy.shared.say(L("Copiado")) }
                        Button("Salvar texto", systemImage: "doc.text") { file("txt", text) }
                        Button("Legenda (.srt)", systemImage: "captions.bubble") { file("srt", AudioTranscriber.srt(segments)) }.disabled(segments.isEmpty)
                        if AudioTranscriber.canSummarize { Button("Resumo e tarefas", systemImage: "list.bullet.clipboard", action: summarize) }
                    }.buttonStyle(.gcp).disabled(text.isEmpty)
                }
                if !summary.isEmpty { PanelSection("Resumo e tarefas") { Text(summary).textSelection(.enabled); Button("Copiar") { UIPasteboard.general.string = summary }.buttonStyle(.gcp) } }
                if !segments.isEmpty {
                    PanelSection("Trechos") {
                        Text("O que for corrigido aqui vai para a legenda (.srt).").font(.caption).foregroundStyle(palette.dim)
                        LazyVStack(spacing: 6) {
                            ForEach($segments) { $x in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(AudioTime.clock(x.start, cents: false)).font(.caption.monospacedDigit()).foregroundStyle(palette.dim).frame(width: 56, alignment: .leading)
                                    TextField("", text: $x.text, axis: .vertical).accessibilityLabel(Text("Texto do trecho"))
                                }.padding(8).background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.onChange(of: segments) { _, _ in if text == generated { rebuild() }; if let k = source?.key { store.value[k] = segments } }
                }
            }.padding(14)
        }
        .onChange(of: source, initial: true) { _, s in
            job?.cancel(); summary = ""
            segments = s?.key.flatMap { store.value[$0] } ?? []; rebuild()
        }
        .onDisappear { job?.cancel() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
    }
    private func rebuild() { generated = AudioTranscriber.text(segments, times: times); text = generated }
    private func run() {
        guard let source else { return }
        progress = 0
        let locale = lang.isEmpty ? nil : Locale(identifier: lang), cloud = useCloud ? AudioTranscriber.cloud : nil, code = lang.isEmpty ? nil : String(lang.prefix(2))
        job = Task {
            defer { progress = nil }
            do {
                let report: AudioTranscriber.Progress = { v in Task { @MainActor in if progress != nil { progress = v } } }
                let r: [TranscriptSegment]
                if let cloud { r = try await cloud(source.url, code, report) } else { r = try await AudioTranscriber.transcribe(url: source.url, locale: locale, progress: report) }
                try Task.checkCancellation()
                segments = r; rebuild()
                Busy.shared.say(r.isEmpty ? L("Nenhuma fala encontrada.") : L("Transcrição pronta ({0} trechos)", r.count))
            } catch { if !(error is CancellationError), !Task.isCancelled { library.error = error.localizedDescription } }
        }
    }
    private func file(_ ext: String, _ content: String) {
        do {
            let u = try AudioPaths.temp(AudioPaths.safe(source?.name ?? L("Transcrição")) + "." + ext)
            try content.write(to: u, atomically: true, encoding: .utf8)
            share = SharePayload(urls: [u])
        } catch { library.error = error.localizedDescription }
    }
    private func summarize() { let t = text; Busy.shared.run("Resumindo…") { summary = try await AudioTranscriber.summarize(t) } }
}
struct AudioTranscriptSource: Equatable { var url: URL; var name: String; var key: String? }

// MARK: Converter

struct AudioConvertTab: View {
    @ObservedObject var library: MediaLibrary
    @Binding var list: [MediaItem]
    let add: () -> Void
    static let rates: [(Double, String)] = [(0, "Manter a original"), (44100, "44,1 kHz"), (48000, "48 kHz"), (96000, "96 kHz"), (16000, "16 kHz (voz)")]
    @State private var format = AudioFileFormat.mp3
    @State private var quality = 192
    @State private var o = AudioEncodeOptions()
    @State private var rate = 0.0
    @StateObject private var batch = MediaConvertBatch()
    @Environment(\.palette) private var palette
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack { Button("Adicionar áudios", systemImage: "plus", action: add).buttonStyle(.gcp); if !list.isEmpty { Button("Limpar lista") { list = []; batch.reset() }.buttonStyle(.gcp) } }.disabled(batch.running)
                PanelSection("Predefinições") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            Button("WhatsApp → MP3") { preset(.mp3, 192, clean: false) }
                            Button("Voz limpa (MP3)") { preset(.mp3, 128, clean: true) }
                            Button("Arquivo sem perdas (FLAC)") { preset(.flac, 24, clean: false, normalize: false) }
                            Button("Enviar pelo WhatsApp (leve)") { preset(.opus, 48, clean: true) }
                        }.buttonStyle(.gcp)
                    }
                }
                PanelSection("Formato") { AudioFormatPicker(format: $format, quality: $quality); ChoiceChips(options: Self.rates, selection: $rate) }
                PanelSection("Opções") {
                    Toggle("Normalizar volume", isOn: $o.normalize); Toggle("Remover ruído", isOn: $o.denoise); Toggle("Cortar graves (vento, ronco)", isOn: $o.highpass)
                    Toggle("Mono", isOn: $o.mono); Toggle("Manter tags e capa", isOn: $o.keepTags)
                }
                if list.isEmpty { Text("Adicione áudios (inclusive do WhatsApp) para converter em lote.").foregroundStyle(palette.dim) } else {
                    MediaConvertList(batch: batch, items: list, library: library, output: { _ in format.ext }, remove: { i in list.removeAll { $0.id == i.id } })
                    if batch.running { Button("Cancelar") { batch.cancel() }.buttonStyle(.gcp) } else {
                        Button { run() } label: { Label("Converter tudo", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
                    }
                }
            }.padding(14)
        }.onDisappear { batch.cancel() }
    }
    private func preset(_ f: AudioFileFormat, _ q: Int, clean: Bool, normalize: Bool = true) {
        format = f; quality = q; rate = 0
        o.normalize = normalize; o.denoise = clean; o.highpass = clean; o.mono = clean
    }
    private func run() {
        var opt = AudioEncodeOptions(quality: quality, for: format)
        opt.normalize = o.normalize; opt.denoise = o.denoise; opt.highpass = o.highpass; opt.mono = o.mono; opt.keepTags = o.keepTags
        if rate > 0 { opt.sampleRate = rate }
        let f = format
        batch.run(list, library: library, suffix: false) { item, url, progress in
            let u = try AudioPaths.temp(AudioPaths.stem(item.originalName) + "." + f.ext), final = opt
            try await audioDetached { try await AudioEncode.convert(url, to: u, format: f, options: final, progress: progress) }
            return u
        }
    }
}
