import SwiftUI
import UniformTypeIdentifiers

/// Fila de conversão: um arquivo por vez, com progresso, erro e cancelamento por item.
@MainActor
final class MediaConvertBatch: ObservableObject {
    enum State: Equatable { case waiting, running(Double), done(before: Int, after: Int), failed(String), cancelled }
    @Published private(set) var states: [UUID: State] = [:]
    @Published private(set) var running = false
    @Published private(set) var results: [MediaItem] = []
    private var queue: Task<Void, Never>?, current: Task<URL, Error>?, currentID: UUID?
    typealias Work = @Sendable (MediaItem, URL, @escaping MediaConverter.Progress) async throws -> URL

    func reset() { guard !running else { return }; states = [:]; results = [] }
    func cancel() { queue?.cancel(); current?.cancel() }
    func cancel(_ id: UUID) {
        if id == currentID { current?.cancel() } else if states[id] == .waiting { states[id] = .cancelled }
    }
    /// `folder` nil guarda na biblioteca; senão grava na pasta escolhida.
    func run(_ items: [MediaItem], library: MediaLibrary, suffix: Bool, folder: URL? = nil, rename: ((Int, MediaItem) -> String)? = nil, _ work: @escaping Work) {
        guard !running, !items.isEmpty else { return }
        running = true; results = []; states = Dictionary(items.map { ($0.id, .waiting) }, uniquingKeysWith: { a, _ in a })
        UIApplication.shared.isIdleTimerDisabled = true
        queue = Task {
            let scoped = folder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { folder?.stopAccessingSecurityScopedResource() }; running = false; currentID = nil; UIApplication.shared.isIdleTimerDisabled = false }
            var ok = 0, bad = 0
            for (n, i) in items.enumerated() {
                if Task.isCancelled { states[i.id] = .cancelled; continue }
                if states[i.id] == .cancelled { continue }
                let url = library.file(for: i), id = i.id
                currentID = id; states[id] = .running(0)
                let job = Task.detached(priority: .userInitiated) { try await work(i, url) { v in Task { @MainActor in if case .running = self.states[id] { self.states[id] = .running(v) } } } }
                current = job
                do {
                    let out = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                    defer { AudioPaths.discard(out) }
                    let ext = out.pathExtension, base = rename?(n, i) ?? AudioPaths.stem(i.originalName) + (suffix ? "-conv" : ""), name = AudioPaths.safe(base) + "." + ext
                    let before = Self.bytes(url), after = Self.bytes(out)
                    if let folder {
                        try await audioDetached { try FileManager.default.copyItem(at: out, to: Self.free(folder.appendingPathComponent(name))) }
                    } else { results.append(try library.addExport(out, name: name, from: i)) }
                    states[id] = .done(before: before, after: after); ok += 1
                } catch {
                    if error is CancellationError || job.isCancelled { states[id] = .cancelled } else { states[id] = .failed(error.localizedDescription); bad += 1 }
                }
            }
            if ok > 0 { Busy.shared.say(L("{0} arquivo(s) convertido(s) com sucesso (originais preservados)", ok) + (bad > 0 ? " · " + L("{0} falharam", bad) : "")) }
        }
    }
    nonisolated static func bytes(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
    nonisolated static func free(_ u: URL) -> URL {
        var n = 2, out = u
        while FileManager.default.fileExists(atPath: out.path) { out = u.deletingLastPathComponent().appendingPathComponent("\(AudioPaths.stem(u.lastPathComponent)) (\(n)).\(u.pathExtension)"); n += 1 }
        return out
    }
}

struct MediaConvertList: View {
    @ObservedObject var batch: MediaConvertBatch
    let items: [MediaItem]
    @ObservedObject var library: MediaLibrary
    let output: (MediaItem) -> String
    var estimate: (MediaItem) -> Int = { _ in 0 }
    let remove: (MediaItem) -> Void
    @Environment(\.palette) private var palette
    private func size(_ b: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file) }
    var body: some View {
        LazyVStack(spacing: 6) {
            ForEach(items) { i in
                let state = batch.states[i.id]
                HStack {
                    Image(systemName: i.kind.icon).foregroundStyle(palette.accent).frame(width: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(i.originalName).lineLimit(1)
                        switch state {
                        case .running(let v): ProgressView(value: min(1, max(0, v)))
                        case .waiting: note(L("Na fila"), palette.dim)
                        case .cancelled: note(L("Cancelado"), .orange)
                        case .failed(let m): note(m, .red)
                        case .done(let a, let b): note(b < a && a > 0 ? L("{0} → {1} ({2}% menor)", size(a), size(b), Int(100 - Double(b) / Double(a) * 100)) : L("{0} → {1}", size(a), size(b)), .green)
                        case nil:
                            let e = estimate(i)
                            note("\(i.ext.uppercased()) → \(output(i).uppercased())" + (e > 0 ? " · ≈ \(size(e))" : ""), palette.dim)
                        }
                    }
                    Spacer(minLength: 0)
                    if state == .waiting || { if case .running = state { true } else { false } }() {
                        Button("Cancelar", systemImage: "xmark.circle") { batch.cancel(i.id) }.labelStyle(.iconOnly).frame(width: 40, height: 40)
                    } else if !batch.running { Button("Remover da lista", systemImage: "minus.circle") { remove(i) }.labelStyle(.iconOnly).frame(width: 40, height: 40) }
                }.padding(8).background(palette.surface, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }
    private func note(_ t: String, _ c: Color) -> some View { Text(t).font(.caption).foregroundStyle(c).lineLimit(3) }
}

/// Predefinições e recomendação do conversor inteligente.
enum MediaConvertAdvisor {
    static let web: MediaConvertFormat = MediaConvertFormat.webp.available ? .webp : .jpg
    static func video(_ p: String) -> (MediaConvertFormat, MediaConvertOptions) {
        var o = MediaConvertOptions(), f = MediaConvertFormat.mp4
        switch p {
        case "whatsapp": o.quality = .small; o.height = 720; o.fps = 30; o.audioKbps = 96; o.maxKbps = 1600
        case "social": o.quality = .high; o.height = 1920; o.fps = 30; o.audioKbps = 192
        case "youtube": o.quality = .high; o.audioKbps = 256
        case "web": o.height = 1080
        case "tv": o.height = 1080; o.audioKbps = 192
        case "email": o.quality = .small; o.height = 480; o.fps = 30; o.audioKbps = 96
        case "archive": f = .hevc
        case "edit": f = MediaConvertFormat.prores.available ? .prores : .mov; o.quality = .high
        default: break
        }
        return (f, o)
    }
    static func audio(_ p: String) -> (MediaConvertFormat, AudioEncodeOptions) {
        switch p {
        case "apple": (.m4a, .init(kbps: 256))
        case "lossless": (.flac, .init(bits: 24))
        case "applelossless": (.alac, .init(bits: 24))
        case "voice": (.opus, .init(kbps: 24, mono: true))
        case "edit": (.wav, .init(bits: 24))
        case "web": (.opus, .init(kbps: 128))
        default: (.mp3, .init(kbps: 320))
        }
    }
    static func image(_ p: String) -> (MediaConvertFormat, Int, Int) {
        switch p { case "web": (web, 82, 1920); case "print": (.tiff, 100, 0); case "lossless": (.png, 100, 0); default: (.jpg, 88, 2048) }
    }
    static func recommend(_ kind: MediaKind, _ items: [MediaItem], _ info: [UUID: MediaConvertInfo]) -> (preset: String, format: MediaConvertFormat?, why: String) {
        let ext = items.map(\.ext), infos = items.compactMap { info[$0.id] }
        switch kind {
        case .video:
            if !infos.isEmpty, infos.count == items.count, ext.allSatisfy({ ["mov", "m4v"].contains($0) }), infos.allSatisfy({ $0.codec == "avc1" }) { return ("custom", .remux, "Vídeo já está em H.264: dá para trocar para MP4 em segundos, sem perder nada de qualidade.") }
            if infos.contains(where: { !$0.codec.isEmpty && $0.codec != "avc1" }) || ext.contains(where: { ["avi", "3gp", "mts", "m2ts", "ts", "mpg", "mpeg"].contains($0) }) { return ("universal", nil, "Formato pouco compatível detectado. MP4 (H.264) abre em qualquer celular, TV, computador e rede social.") }
            if infos.contains(where: { $0.bytes > 700_000_000 || $0.bitrate > 15_000_000 }) { return ("archive", nil, "Arquivos grandes: H.265 mantém a qualidade com cerca de metade do tamanho.") }
            if infos.contains(where: { $0.height > $0.width && $0.width > 0 }) { return ("social", nil, "Vídeo vertical: pronto para Reels, TikTok e Shorts.") }
            return ("whatsapp", nil, "Já é compatível. Sugestão: versão leve para enviar por mensagem.")
        case .audio:
            if ext.allSatisfy({ ["wav", "aiff", "aif"].contains($0) }) { return ("lossless", nil, "WAV/AIFF ocupam muito espaço: FLAC mantém exatamente o mesmo som com cerca de metade do tamanho.") }
            if ext.allSatisfy({ ["flac", "wav", "aiff", "aif", "alac"].contains($0) }) { return ("compat", nil, "Áudio sem perda: MP3 320 kbps para tocar em qualquer lugar (o original continua guardado).") }
            if items.contains(where: AudioWhatsAppTab.matches) { return ("compat", nil, "Áudio de voz/mensagem: MP3 abre em qualquer aparelho e programa.") }
            return ("compat", nil, "MP3 é o formato mais compatível. Converter para formatos sem perda não melhora a qualidade.")
        case .photo:
            if items.contains(where: { $0.isRaw || ["heic", "heif", "tif", "tiff", "bmp"].contains($0.ext) }) || web == .jpg { return ("share", nil, "Formato pesado ou pouco compatível: JPEG abre em qualquer lugar.") }
            return ("web", nil, ext.allSatisfy { $0 == "png" } ? "PNG pesado: WebP mantém transparência e fica bem menor." : "WebP deixa as imagens bem mais leves para web e envio.")
        }
    }
}

struct ConverterView: View {
    enum Target: String, CaseIterable { case video, audio, gif, frame }
    @ObservedObject private var library: MediaLibrary
    @State private var list: [MediaItem]
    @StateObject private var batch = MediaConvertBatch()
    @State private var info: [UUID: MediaConvertInfo] = [:]
    @State private var target = Target.video
    @State private var vPreset = "auto"
    @State private var vFormat = MediaConvertFormat.mp4
    @State private var v = MediaConvertOptions()
    @State private var extract = MediaConvertFormat.mp3
    @State private var extractQuality = 320
    @State private var anim = MediaConvertFormat.gif
    @State private var still = MediaConvertFormat.jpg
    @State private var animHeight = 480
    @State private var animFPS = 12.0
    @State private var animStart = 0.0
    @State private var animLength = 15.0
    @State private var aPreset = "auto"
    @State private var aFormat = AudioFileFormat.mp3
    @State private var aQuality = 320
    @State private var a = AudioEncodeOptions()
    @State private var aRate = 0.0
    @State private var iPreset = "auto"
    @State private var iFormat = MediaConvertFormat.jpg
    @State private var iQuality = 88.0
    @State private var iSide = 2048
    @State private var metadata = true
    @State private var naming = 0
    @State private var newName = ""
    @State private var folder: URL?
    @State private var picking = false
    @State private var choosingFolder = false
    @State private var organizing = false
    @State private var share: SharePayload?
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.roomy) private var roomy

    init(items: [MediaItem] = [], library: MediaLibrary) { _library = ObservedObject(wrappedValue: library); _list = State(initialValue: items) }
    init(item: MediaItem?, library: MediaLibrary) { self.init(items: item.map { [$0] } ?? [], library: library) }

    private func group(_ k: MediaKind) -> [MediaItem] { list.filter { $0.kind == k } }

    var body: some View {
        ScrollView {
            if roomy, !list.isEmpty {
                HStack(alignment: .top, spacing: 18) { files; settings.frame(width: 400) }.padding(16)
            } else { VStack(spacing: 16) { files; if !list.isEmpty { settings } }.padding(12) }
        }
        .background(palette.background)
        .navigationTitle("Conversor de mídia").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if !list.isEmpty { footer } }
        .sheet(isPresented: $picking) { AudioLibraryPicker(library: library, kinds: Set(MediaKind.allCases)) { l in list += l.filter { i in !list.contains { $0.id == i.id } }; batch.reset() }.themed() }
        .sheet(isPresented: $organizing) { NavigationStack { OrganizerView(library: library, items: list) }.themed().busyOverlay() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { r in do { folder = try r.get() } catch { library.error = error.localizedDescription } }
        .task(id: list.map(\.id)) {
            preset(.video, vPreset); preset(.audio, aPreset); preset(.photo, iPreset)
            for i in list where i.kind != .photo && info[i.id] == nil {
                let url = library.file(for: i)
                info[i.id] = await Task.detached { await MediaConvertInfo.probe(url) }.value
                if Task.isCancelled { return }
            }
            if vPreset == "auto" { preset(.video, "auto") }
        }
        .onDisappear { batch.cancel() }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Escolher arquivos…", systemImage: "plus") { picking = true }
                Button("Organizar pastas", systemImage: "folder.badge.gearshape") { organizing = true }
                if !list.isEmpty { Button("Limpar lista") { list = []; batch.reset() } }
            }.buttonStyle(.gcp).disabled(batch.running)
            if list.isEmpty {
                ContentUnavailableView("Escolha arquivos de imagem, música ou vídeo para converter.", systemImage: "arrow.triangle.2.circlepath").padding(.top, 40)
            } else { MediaConvertList(batch: batch, items: list, library: library, output: { format($0).ext }, estimate: estimate) { i in list.removeAll { $0.id == i.id } } }
        }
    }
    private var footer: some View {
        HStack {
            if batch.running { ProgressView(); Text("Convertendo arquivos…"); Spacer(); Button("Cancelar") { batch.cancel() }.buttonStyle(.gcp) } else {
                if !batch.results.isEmpty { Button("Compartilhar", systemImage: "square.and.arrow.up") { share = SharePayload(urls: batch.results.map { library.file(for: $0) }) }.buttonStyle(.gcp) }
                Button { run() } label: { Text(L("Converter {0} arquivo(s)", list.count)).frame(maxWidth: .infinity) }.buttonStyle(.gcpPrimary)
            }
        }.padding(12).background(.bar)
    }

    // MARK: Ajustes

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !group(.video).isEmpty { videoCard.disabled(batch.running) }
            if !group(.audio).isEmpty { audioCard.disabled(batch.running) }
            if !group(.photo).isEmpty { imageCard.disabled(batch.running) }
            PanelSection("Saída") {
                caption("Nome dos arquivos")
                ChoiceChips(options: [(0, "Manter o nome"), (1, "Acrescentar -conv"), (2, "Nome novo + número")], selection: $naming)
                if naming == 2 { TextField("Nome novo", text: $newName).padding(.horizontal, 10).frame(minHeight: 40).background(palette.surface, in: RoundedRectangle(cornerRadius: 8)) }
                caption("Destino")
                HStack {
                    Button { folder = nil } label: { Label("Biblioteca", systemImage: folder == nil ? "checkmark" : "square.grid.2x2") }
                    Button { choosingFolder = true } label: { Label(folder?.lastPathComponent ?? L("Escolher pasta de destino"), systemImage: folder == nil ? "folder" : "checkmark") }
                }.buttonStyle(.gcp)
                Text("Os originais nunca são alterados.").font(.caption).foregroundStyle(palette.dim)
            }.disabled(batch.running)
        }
    }
    private func caption(_ t: LocalizedStringKey) -> some View { Text(t).font(.caption).foregroundStyle(palette.dim) }
    private func why(_ k: MediaKind) -> some View {
        Label(L(MediaConvertAdvisor.recommend(k, group(k), info).why), systemImage: "sparkles").font(.footnote).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(palette.surface, in: RoundedRectangle(cornerRadius: 9))
    }
    private func chips(_ k: MediaKind, _ now: String, _ o: [(String, String)]) -> some View {
        Group { caption("Para onde vai?"); ChoiceChips(options: o, selection: Binding { now } set: { preset(k, $0) }) }
    }
    private func custom<T>(_ b: Binding<T>, _ p: Binding<String>) -> Binding<T> { Binding { b.wrappedValue } set: { b.wrappedValue = $0; p.wrappedValue = "custom" } }

    private var videoCard: some View {
        PanelSection("\(L("Vídeo")) (\(group(.video).count))") {
            caption("Converter para")
            ChoiceChips(options: [(Target.video, "Vídeo"), (.audio, "Só áudio"), (.gif, "GIF / animação"), (.frame, "Quadro (imagem)")], selection: $target)
            switch target {
            case .video:
                why(.video)
                chips(.video, vPreset, [("auto", "Inteligente"), ("universal", "Universal"), ("whatsapp", "WhatsApp"), ("social", "Reels / TikTok / Shorts"), ("youtube", "YouTube / Vimeo"), ("web", "Site / web"), ("tv", "TV / pendrive"), ("email", "E-mail (bem leve)"), ("archive", "Arquivar (menor)"), ("edit", "Edição profissional")])
                caption("Formato"); ChoiceChips(options: MediaConvertFormat.videos.map { ($0, $0.label) }, selection: custom($vFormat, $vPreset))
                if vFormat != .remux {
                    if vFormat != .prores { caption("Qualidade"); ChoiceChips(options: [(MediaConvertOptions.Quality.high, "Alta (arquivo maior)"), (.balanced, "Equilibrada"), (.small, "Compacta (arquivo menor)")], selection: custom($v.quality, $vPreset)) }
                    caption("Resolução"); ChoiceChips(options: [(0, "Original"), (2160, "4K (2160p)"), (1920, "1080 × 1920 (vertical)"), (1080, "1080p"), (720, "720p"), (480, "480p"), (360, "360p")], selection: custom($v.height, $vPreset))
                    caption("Quadros por segundo"); ChoiceChips(options: [(0.0, "Original"), (24, "24"), (25, "25"), (30, "30"), (50, "50"), (60, "60")], selection: custom($v.fps, $vPreset))
                    caption("Velocidade"); ChoiceChips(options: [(0.5, "0,5×"), (1, "1×"), (1.5, "1,5×"), (2, "2×"), (4, "4×")], selection: $v.speed)
                    Toggle("Equalizar volume", isOn: $v.audio.normalize)
                }
                Toggle("Sem som", isOn: $v.mute)
            case .audio:
                caption("Extrai a trilha de áudio do vídeo no formato escolhido.")
                AudioFormatPicker(format: Binding { extract.audio ?? .mp3 } set: { extract = MediaConvertFormat(rawValue: $0.rawValue) ?? .mp3 }, quality: $extractQuality)
                Toggle("Equalizar volume", isOn: $v.audio.normalize)
            case .gif:
                caption("Cria uma animação leve (até 15 s) com cores otimizadas.")
                ChoiceChips(options: MediaConvertFormat.animations.map { ($0, $0.label) }, selection: $anim)
                caption("Resolução"); ChoiceChips(options: [(320, "320p"), (480, "480p"), (720, "720p")], selection: $animHeight)
                caption("Quadros por segundo"); ChoiceChips(options: [(10.0, "10"), (12, "12"), (15, "15"), (24, "24")], selection: $animFPS)
                AdjustSlider("Início", value: $animStart, range: 0...max(1, longest), step: 0.5, format: { AudioTime.clock($0) })
                AdjustSlider("Duração", value: $animLength, range: 1...15, step: 0.5, neutral: 15, format: { String(format: "%.1f s", $0) })
            case .frame:
                caption("Salva um quadro do vídeo como imagem (capa/miniatura).")
                ChoiceChips(options: MediaConvertFormat.images.filter { ![.gif, .ico, .bmp].contains($0) }.map { ($0, $0.label) }, selection: $still)
                Toggle("Escolher o instante", isOn: Binding { v.frameAt != nil } set: { v.frameAt = $0 ? longest * 0.1 : nil })
                if v.frameAt != nil { AdjustSlider("Instante", value: Binding { v.frameAt ?? 0 } set: { v.frameAt = $0 }, range: 0...max(1, longest), step: 0.1, format: { AudioTime.clock($0) }) }
            }
        }
    }
    private var longest: Double { group(.video).compactMap { info[$0.id]?.duration }.max() ?? 1 }
    private var audioCard: some View {
        PanelSection("\(L("Áudio")) (\(group(.audio).count))") {
            why(.audio)
            chips(.audio, aPreset, [("auto", "Inteligente"), ("compat", "Qualquer aparelho"), ("apple", "Apple / iPhone"), ("lossless", "Sem perda"), ("applelossless", "Apple Lossless"), ("voice", "Voz / mensagem"), ("web", "Site / web"), ("edit", "Edição profissional")])
            AudioFormatPicker(format: custom($aFormat, $aPreset), quality: custom($aQuality, $aPreset))
            if aFormat.lossless, group(.audio).contains(where: { !["flac", "wav", "aiff", "aif", "alac", "caf"].contains($0.ext) }) {
                Label("Atenção: o original já tem compressão; o arquivo ficará maior, mas sem ganho de qualidade.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            caption("Taxa de amostragem"); ChoiceChips(options: AudioConvertTab.rates, selection: $aRate)
            Toggle("Equalizar volume", isOn: $a.normalize); Toggle("Mono", isOn: $a.mono); Toggle("Manter tags e capa", isOn: $a.keepTags)
        }
    }
    private var imageCard: some View {
        PanelSection("\(L("Foto")) (\(group(.photo).count))") {
            why(.photo)
            chips(.photo, iPreset, [("auto", "Inteligente"), ("share", "Compartilhar"), ("web", "Site / web"), ("print", "Impressão"), ("lossless", "Sem perda")])
            caption("Formato"); ChoiceChips(options: MediaConvertFormat.images.map { ($0, $0.label) }, selection: custom($iFormat, $iPreset))
            if [.jpg, .heic, .webp, .avif].contains(iFormat) { AdjustSlider("Qualidade", value: custom($iQuality, $iPreset), range: 10...100, step: 1, neutral: 88) }
            caption("Tamanho máximo"); ChoiceChips(options: [(0, "Original"), (4096, "4096 px"), (2048, "2048 px"), (1920, "1920 px"), (1280, "1280 px"), (800, "800 px"), (256, "256 px")], selection: custom($iSide, $iPreset))
            Toggle("Manter data, câmera e local", isOn: $metadata)
        }
    }
    private func preset(_ k: MediaKind, _ p: String) {
        let r = p == "auto" ? MediaConvertAdvisor.recommend(k, group(k), info) : (p, nil, ""), id = r.0
        switch k {
        case .video:
            vPreset = p
            guard p != "custom" else { return }
            var (f, o) = MediaConvertAdvisor.video(id)
            o.speed = v.speed; o.mute = v.mute; o.audio.normalize = v.audio.normalize; o.frameAt = v.frameAt
            f = r.1 ?? f; vFormat = f; v = o
        case .audio:
            aPreset = p
            guard p != "custom", let f = MediaConvertAdvisor.audio(id).0.audio else { return }
            let o = MediaConvertAdvisor.audio(id).1
            aFormat = f; aQuality = o.kbps ?? o.bits ?? 192; a.mono = o.mono
        case .photo:
            iPreset = p
            guard p != "custom" else { return }
            let x = MediaConvertAdvisor.image(id); iFormat = x.0; iQuality = Double(x.1); iSide = x.2
        }
    }

    // MARK: Execução

    private func format(_ i: MediaItem) -> MediaConvertFormat {
        switch i.kind {
        case .photo: iFormat
        case .audio: MediaConvertFormat(rawValue: aFormat.rawValue) ?? .mp3
        case .video: switch target { case .video: vFormat; case .audio: extract; case .gif: anim; case .frame: still }
        }
    }
    private func options(_ i: MediaItem) -> MediaConvertOptions {
        var o = i.kind == .video ? v : MediaConvertOptions()
        switch i.kind {
        case .photo: o.imageQuality = Int(iQuality); o.maxSide = iSide; o.metadata = metadata
        case .audio:
            o.audio = AudioEncodeOptions(quality: aQuality, for: aFormat)
            o.audio.normalize = a.normalize; o.audio.mono = a.mono; o.audio.keepTags = a.keepTags; if aRate > 0 { o.audio.sampleRate = aRate }
        case .video:
            if target == .audio, let f = extract.audio { let n = o.audio.normalize; o.audio = AudioEncodeOptions(quality: extractQuality, for: f); o.audio.normalize = n }
            if target == .gif { o.height = animHeight; o.fps = animFPS; o.start = animStart; o.length = animLength; o.speed = 1 }
            if target == .frame { o.imageQuality = 92 }
        }
        return o
    }
    private func estimate(_ i: MediaItem) -> Int { info[i.id].map { MediaConverter.estimatedBytes($0, format(i), options(i)) } ?? 0 }
    private func run() {
        let plan = Dictionary(list.map { ($0.id, (format($0), options($0))) }, uniquingKeysWith: { a, _ in a }), typed = newName.trimmingCharacters(in: .whitespaces)
        let digits = max(2, String(list.count).count)
        let rename: ((Int, MediaItem) -> String)? = naming == 2 && !typed.isEmpty ? { n, _ in "\(typed) \(String(format: "%0\(digits)d", n + 1))" } : nil
        batch.run(list, library: library, suffix: naming == 1, folder: folder, rename: rename) { i, url, progress in
            guard let (f, o) = plan[i.id] else { throw CancellationError() }
            return try await MediaConverter.convert(url, to: f, options: o, name: AudioPaths.stem(i.originalName), progress: progress)
        }
    }
}
