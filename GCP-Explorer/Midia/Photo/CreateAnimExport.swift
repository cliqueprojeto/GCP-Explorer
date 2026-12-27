import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Leitura

/// Quadros de GIF, APNG, WebP ou HEICS, com os tempos do arquivo.
final class AnimatedFrames: @unchecked Sendable {
    let source: CGImageSource, delays: [Double]
    var count: Int { delays.count }
    var total: Double { delays.reduce(0, +) }
    init?(_ url: URL) {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Fotos HEIC e TIFF com várias imagens não são animação.
        let type = CGImageSourceGetType(s).flatMap { UTType($0 as String) }, n = CGImageSourceGetCount(s)
        guard n > 1, let id = type?.identifier, ["com.compuserve.gif", "public.png", "org.webmproject.webp", "public.heics"].contains(id) else { return nil }
        source = s; delays = (0..<n).map { Self.delay(s, $0) }
    }
    private static func delay(_ s: CGImageSource, _ i: Int) -> Double {
        guard let p = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any] else { return 0.1 }
        let kinds: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime), (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime), (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime)]
        for (d, a, b) in kinds {
            guard let q = p[d] as? [CFString: Any] else { continue }
            let v = (q[a] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? q[b] as? Double ?? 0
            // Como nos navegadores: até 10 ms vale 100 ms.
            return v <= 0.0105 ? 0.1 : v
        }
        return 0.1
    }
    func image(_ i: Int, max side: Int? = nil) -> CGImage? {
        if let side { return CGImageSourceCreateThumbnailAtIndex(source, i, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) }
        return CGImageSourceCreateImageAtIndex(source, i, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    func index(at t: Double) -> Int {
        var r = total > 0 ? t.truncatingRemainder(dividingBy: total) : 0
        for i in delays.indices { if r < delays[i] - 1e-7 { return i }; r -= delays[i] }
        return max(0, count - 1)
    }
}

// MARK: - Cena

/// Foto (ou quadros) já revelada, com as camadas animadas por cima.
final class AnimScene: @unchecked Sendable {
    let size: CGSize, seconds: Double, delays: [Double]?, layers: [PhotoLayer]
    private let base: [URL], still: CGImage?, folder: URL?, starts: AnimatedFrames?
    private init(size: CGSize, seconds: Double, layers: [PhotoLayer], still: CGImage?, base: [URL], folder: URL?, source: AnimatedFrames?) {
        self.size = size; self.seconds = seconds; self.layers = layers; self.still = still; self.base = base; self.folder = folder; starts = source; delays = source?.delays
    }
    deinit { if let folder { try? FileManager.default.removeItem(at: folder) } }
    var animated: Bool { delays != nil || LayerRenderer.isAnimated(layers) }

    static func isAnimated(_ state: PhotoState, source: URL) -> Bool { LayerRenderer.isAnimated(state.layers) || AnimatedFrames(source) != nil }
    /// Aplica a revelação uma vez por quadro do original e guarda em disco.
    static func make(_ state: PhotoState, source url: URL, side: CGFloat, progress: @escaping (Double) -> Void = { _ in }) async throws -> AnimScene {
        var plain = state; plain.layers = []
        let loop = LayerRenderer.loopSeconds(state.layers)
        guard let src = AnimatedFrames(url) else {
            let im = CreateImageIO.scaled(try await PhotoRenderer.render(plain, source: url, maxPixel: side, time: nil), max: side)
            return AnimScene(size: CGSize(width: im.width, height: im.height), seconds: loop > 0 ? loop : 2, layers: state.layers, still: im, base: [], folder: nil, source: nil)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quadros-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var files: [URL] = [], size = CGSize.zero
        do {
            for i in 0..<src.count {
                try Task.checkCancellation(); progress(Double(i) / Double(src.count))
                guard let f = src.image(i) else { throw MediaFailure.noImage }
                let raw = dir.appendingPathComponent("o\(i).png"), done = dir.appendingPathComponent("f\(i).png")
                try CreateImageIO.data(f, type: .png).write(to: raw)
                let im = CreateImageIO.scaled(try await PhotoRenderer.render(plain, source: raw, maxPixel: side, time: nil), max: side)
                try CreateImageIO.data(im, type: .png).write(to: done); try? FileManager.default.removeItem(at: raw)
                files.append(done); size = CGSize(width: im.width, height: im.height)
            }
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
        let total = src.total, seconds = loop > 0 ? total * max(1, (loop / total).rounded()) : total
        return AnimScene(size: size, seconds: seconds, layers: state.layers, still: nil, base: files, folder: dir, source: src)
    }
    /// Cena só das camadas, com fundo transparente.
    static func layersOnly(_ layers: [PhotoLayer], canvas: CGSize, side: CGFloat) -> AnimScene {
        let k = min(1, side / max(1, max(canvas.width, canvas.height))), z = CGSize(width: max(1, (canvas.width * k).rounded()), height: max(1, (canvas.height * k).rounded())), loop = LayerRenderer.loopSeconds(layers)
        return AnimScene(size: z, seconds: loop > 0 ? loop : 2, layers: layers, still: CreateImageIO.canvas(Int(z.width), Int(z.height))?.makeImage(), base: [], folder: nil, source: nil)
    }
    func frame(_ t: Double) throws -> CGImage {
        let b: CGImage?
        if let still { b = still } else if let starts, let s = CGImageSourceCreateWithURL(base[min(base.count - 1, starts.index(at: t))] as CFURL, nil) { b = CGImageSourceCreateImageAtIndex(s, 0, nil) } else { b = nil }
        guard let b else { throw MediaFailure.noImage }
        return layers.isEmpty ? b : LayerRenderer.composite(layers, over: b, time: t, loop: seconds)
    }
    /// Tempos do próprio arquivo quando ele já é animado; senão quadros iguais no ritmo pedido.
    func plan(fps: Double) -> [(t: Double, ms: Int)] {
        if let delays {
            let total = delays.reduce(0, +)
            var out: [(Double, Int)] = [], t = 0.0
            for _ in 0..<max(1, Int((seconds / max(0.01, total)).rounded())) { for d in delays { out.append((t, Int((d * 1000).rounded()))); t += d } }
            return out
        }
        let n = max(2, Int((seconds * fps).rounded()))
        // O GIF conta em centésimos: o arredondamento acumulado mantém a duração do ciclo.
        var used = 0
        return (0..<n).map { i in 
            let share: Double = seconds * 100 * Double(i + 1) / Double(n), end = Int(share.rounded()) * 10, ms = max(20, end - used), t: Double = Double(i) / Double(n) * seconds
            used += ms; return (t, ms)
        }
    }
}

// MARK: - Gravação

struct AnimOptions: Codable, Equatable {
    enum Format: String, Codable, CaseIterable {
        case gif, webp, apng, heics, mp4
        var title: String { switch self { case .gif: "GIF"; case .webp: "WebP animado"; case .apng: "APNG"; case .heics: "HEIC animado"; case .mp4: "Vídeo MP4" } }
        var ext: String { self == .apng ? "png" : rawValue }
        static var available: [Format] {
            let ids = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
            return allCases.filter { $0 != .heics || ids.contains("public.heics") }
        }
    }
    var format: Format = .gif, side = 480, fps = 15, seconds = 5, quality = 82.0, loop = true
    var background: String?
}
enum AnimExporter {
    static func write(_ scene: AnimScene, _ o: AnimOptions, to url: URL, progress: @escaping (Double) -> Void) async throws {
        let plan = scene.plan(fps: Double(o.fps))
        func frame(_ t: Double) throws -> CGImage { let im = try scene.frame(t); return o.background.map { CreateImageIO.onBackground(im, $0) } ?? im }
        switch o.format {
        case .mp4: try await video(plan, o, to: url, frame: frame, progress: progress)
        case .webp:
            let d = try WebPEncoder.animated(count: plan.count, delays: plan.map(\.ms), colors: o.quality >= 70 ? 256 : o.quality >= 55 ? 128 : 64, dither: 0.5, progress: progress) { try frame(plan[$0].t) }
            try (o.loop ? d : once(d)).write(to: url)
        default:
            let type = o.format == .gif ? "com.compuserve.gif" : o.format == .apng ? "public.png" : "public.heics"
            let dict = o.format == .gif ? kCGImagePropertyGIFDictionary : o.format == .apng ? kCGImagePropertyPNGDictionary : kCGImagePropertyHEICSDictionary
            let loop = o.format == .gif ? kCGImagePropertyGIFLoopCount : o.format == .apng ? kCGImagePropertyAPNGLoopCount : kCGImagePropertyHEICSLoopCount
            let delay = o.format == .gif ? kCGImagePropertyGIFDelayTime : o.format == .apng ? kCGImagePropertyAPNGDelayTime : kCGImagePropertyHEICSDelayTime
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, plan.count, nil) else { throw MediaFailure.noExport }
            // No GIF, sem o campo de repetição, toca uma vez só.
            if o.loop || o.format != .gif { CGImageDestinationSetProperties(dest, [dict: [loop: o.loop ? 0 : 1]] as CFDictionary) }
            for (i, f) in plan.enumerated() {
                try Task.checkCancellation(); progress(Double(i) / Double(plan.count) * 0.7)
                try autoreleasepool { CGImageDestinationAddImage(dest, try frame(f.t), [dict: [delay: Double(f.ms) / 1000], kCGImageDestinationLossyCompressionQuality: o.quality / 100] as CFDictionary) }
            }
            guard CGImageDestinationFinalize(dest) else { throw MediaFailure.noExport }
        }
    }
    /// Uma repetição só: o contador fica no bloco ANIM, logo após o VP8X.
    private static func once(_ d: Data) -> Data { var d = d; let at = 12 + 18 + 8 + 4; if d.count > at { d[at] = 1 }; return d }

    private static func video(_ plan: [(t: Double, ms: Int)], _ o: AnimOptions, to url: URL, frame: (Double) throws -> CGImage, progress: (Double) -> Void) async throws {
        let first = try frame(0), w = max(16, first.width & ~1), h = max(16, first.height & ~1)
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4), rate = Double(w * h) * 8 * (0.4 + o.quality / 100)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(max(600_000, rate))], AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        input.expectsMediaDataInRealTime = false
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaFailure.noExport }
        writer.startSession(atSourceTime: .zero)
        let cycle = Double(plan.reduce(0) { $0 + $1.ms }) / 1000, loops = o.seconds > 0 ? max(1, Int((Double(o.seconds) / cycle).rounded(.up))) : 1
        var ms = 0, done = 0
        do {
            for _ in 0..<loops { for f in plan {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(4)); if writer.status == .failed { throw writer.error ?? MediaFailure.noExport } }
                try autoreleasepool {
                    guard let pool = pixels.pixelBufferPool else { throw writer.error ?? MediaFailure.noExport }
                    var out: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
                    guard let b = out else { throw MediaFailure.noExport }
                    CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
                    guard let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: LayerColor.space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw MediaFailure.noExport }
                    // Os pixels são sRGB: sem a etiqueta, o vídeo sairia mais claro.
                    CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                    CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
                    // Vídeo não tem transparência: fundo branco.
                    c.setFillColor(LayerColor.cg(o.background ?? "#ffffff")); c.fill(CGRect(x: 0, y: 0, width: w, height: h)); c.draw(try frame(f.t), in: CGRect(x: 0, y: 0, width: w, height: h))
                    if !pixels.append(b, withPresentationTime: CMTime(value: CMTimeValue(ms), timescale: 1000)) { throw writer.error ?? MediaFailure.noExport }
                }
                ms += f.ms; done += 1; progress(Double(done) / Double(loops * plan.count))
            } }
        } catch { writer.cancelWriting(); throw error }
        input.markAsFinished(); writer.endSession(atSourceTime: CMTime(value: CMTimeValue(ms), timescale: 1000))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? MediaFailure.noExport }
    }
}

// MARK: - Exportar

struct AnimationExportView: View {
    @ObservedObject var doc: PhotoDocument
    @ObservedObject var library: MediaLibrary
    @State private var o = AnimOptions()
    @State private var scene: AnimScene?
    @State private var failed: String?
    @State private var share: SharePayload?
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                preview
                if let scene, scene.animated { options(scene) }
            }.padding().frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .background(p.background).navigationTitle("Exportar animação").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        .task { await prepare() }
        .onChange(of: o) { UserDefaults.standard.set(try? JSONEncoder().encode(o), forKey: "anim.export") }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .busyOverlay()
    }
    private func prepare() async {
        if scene != nil { return }
        if let d = UserDefaults.standard.data(forKey: "anim.export"), let v = try? JSONDecoder().decode(AnimOptions.self, from: d) { o = v }
        if !AnimOptions.Format.available.contains(o.format) { o.format = .gif }
        let state = doc.state, url = doc.sourceURL
        let t = Task.detached { try await AnimScene.make(state, source: url, side: 320) }
        let r = await withTaskCancellationHandler { await t.result } onCancel: { t.cancel() }
        if Task.isCancelled { return }
        switch r { case .success(let s): scene = s; case .failure(let e): failed = e.localizedDescription }
    }
    @ViewBuilder private var preview: some View {
        if let failed { ContentUnavailableView(failed, systemImage: "exclamationmark.triangle") }
        else if let scene {
            if scene.animated { ScenePlayer(scene: scene).frame(maxWidth: .infinity).frame(height: 280) }
            else { ContentUnavailableView("Nenhuma camada está animada. Escolha uma animação para um texto ou forma.", systemImage: "wand.and.stars") }
        } else { ProgressView().frame(maxWidth: .infinity, minHeight: 280) }
    }
    @ViewBuilder private func options(_ s: AnimScene) -> some View {
        Text("Formato").font(.subheadline)
        ChoiceChips(options: AnimOptions.Format.available.map { ($0, $0.title) }, selection: $o.format)
        Text("Tamanho (lado maior)").font(.subheadline)
        ChoiceChips(options: [320, 480, 720, 1080].map { ($0, "\($0) px") }, selection: $o.side)
        if s.delays == nil { Text("Quadros por segundo").font(.subheadline); ChoiceChips(options: [10, 15, 20, 24, 30].map { ($0, "\($0)") }, selection: $o.fps) }
        if o.format == .mp4 { Text("Duração do vídeo").font(.subheadline); ChoiceChips(options: [0, 5, 10, 15].map { ($0, $0 == 0 ? "1 ciclo" : "\($0) s") }, selection: $o.seconds) }
        else { Toggle("Repetir sem parar", isOn: $o.loop).font(.subheadline) }
        if o.format == .webp || o.format == .heics || o.format == .mp4 { AdjustSlider("Qualidade", value: $o.quality, range: 40...95, neutral: 82, format: LayerInspector.percent) }
        OptionalColorRow(title: "Fundo", color: $o.background, initial: "#ffffff")
        Text(verbatim: summary(s)).font(.caption).foregroundStyle(p.dim)
        Text(s.delays == nil ? "Todas as camadas animadas tocam juntas, em loop, por cima da foto." : "A animação da imagem e as camadas animadas tocam juntas. Ajustes, filtros e retoques valem para todos os quadros.").font(.caption).foregroundStyle(p.dim)
        HStack {
            Button { export(save: true) } label: { Label(library.saveTitle(doc.item), systemImage: "tray.and.arrow.down") }.buttonStyle(.gcpPrimary)
            Button { export(save: false) } label: { Label("Compartilhar", systemImage: "square.and.arrow.up") }.buttonStyle(.gcp)
        }
    }
    private func summary(_ s: AnimScene) -> String {
        let big = max(s.size.width, s.size.height), full = max(doc.canvasSize.width, doc.canvasSize.height), side = full > 0 ? min(CGFloat(o.side), full) : CGFloat(o.side), k = side / max(1, big)
        let len = o.format == .mp4 && o.seconds > 0 ? (Double(o.seconds) / s.seconds).rounded(.up) * s.seconds : s.seconds
        return "\(Int((s.size.width * k).rounded())) × \(Int((s.size.height * k).rounded())) px · \(String(format: "%.1f", len)) s · \(s.plan(fps: Double(o.fps)).count) \(L("quadros"))"
    }
    private func export(save: Bool) {
        let opt = o, state = doc.state, url = doc.sourceURL, name = doc.name
        Busy.shared.run("Gerando a animação…") {
            let out = try CreateImageIO.temp("\(name) \(L("animação")).\(opt.format.ext)")
            let report: @Sendable (Double) -> Void = { v in Task { @MainActor in Busy.shared.progress = v } }
            let t = Task.detached(priority: .userInitiated) {
                let s = try await AnimScene.make(state, source: url, side: CGFloat(opt.side)) { report($0 * 0.4) }
                let from = s.delays == nil ? 0.0 : 0.4
                try await AnimExporter.write(s, opt, to: out) { report(from + $0 * (1 - from)) }
            }
            try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
            if save { _ = try library.addExport(out, name: out.lastPathComponent, from: doc.item); Busy.shared.say(library.savedText(doc.item)) } else { share = SharePayload(urls: [out]) }
        }
    }
}
/// Toca a cena em tempo real, sem gravar nada.
private struct ScenePlayer: View {
    let scene: AnimScene
    @State private var image: UIImage?
    var body: some View {
        ZStack { if let image { Image(uiImage: image).resizable().scaledToFit() } }
            .accessibilityLabel(Text("Prévia da animação"))
            .task {
                let t0 = Date(), s = scene
                while !Task.isCancelled {
                    let t = Date().timeIntervalSince(t0).truncatingRemainder(dividingBy: max(0.05, s.seconds))
                    if let im = await Task.detached(operation: { try? s.frame(t) }).value { image = UIImage(cgImage: im) }
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
    }
}

// MARK: - Tocar

/// Toca GIF, APNG, WebP e HEICS com os tempos do arquivo; toque pausa e continua.
struct AnimatedImageView: View {
    let url: URL
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var paused: Bool?
    var body: some View {
        AnimatedPlayer(url: url, paused: paused ?? still).onTapGesture { paused = !(paused ?? still) }
            .accessibilityLabel(Text("Imagem animada")).accessibilityAddTraits([.isImage, .isButton]).accessibilityHint(Text("Toque para pausar ou continuar"))
    }
}
private struct AnimatedPlayer: UIViewRepresentable {
    let url: URL, paused: Bool
    func makeUIView(context: Context) -> AnimatedPlayerView { let v = AnimatedPlayerView(); v.load(url); return v }
    func updateUIView(_ v: AnimatedPlayerView, context: Context) { v.load(url); v.paused = paused }
    static func dismantleUIView(_ v: AnimatedPlayerView, coordinator: ()) { v.stop() }
    func sizeThatFits(_ size: ProposedViewSize, uiView v: AnimatedPlayerView, context: Context) -> CGSize? {
        guard let z = v.image?.size, z.width > 0, z.height > 0 else { return nil }
        let k = min((size.width ?? z.width) / z.width, (size.height ?? z.height) / z.height)
        return k.isFinite && k > 0 ? CGSize(width: z.width * k, height: z.height * k) : nil
    }
}
final class AnimatedPlayerView: UIImageView {
    private var url: URL?, frames: AnimatedFrames?, link: CADisplayLink?
    private var clock = 0.0, last: CFTimeInterval = 0, shown = -1, wanted = -1
    private let cache = NSCache<NSNumber, UIImage>(), queue = DispatchQueue(label: "quadros", qos: .userInitiated)
    var paused = false { didSet { if paused != oldValue { link?.isPaused = paused; last = 0 } } }

    func load(_ u: URL) {
        if u == url { return }
        stop(); url = u; frames = nil; image = nil; clock = 0; last = 0; shown = -1; wanted = -1; cache.removeAllObjects(); cache.totalCostLimit = 120 << 20
        contentMode = .scaleAspectFit; isUserInteractionEnabled = true
        queue.async { [weak self] in
            let f = AnimatedFrames(u), first = (f?.image(0, max: 1600) ?? CreateImageIO.load(u, max: 2000)).map { UIImage(cgImage: $0) }
            DispatchQueue.main.async { guard let self, self.url == u else { return }; self.image = first; self.frames = f; self.shown = 0; self.invalidateIntrinsicContentSize(); if f != nil { self.start() } }
        }
    }
    private func start() {
        // O elo guarda referência fraca para não prender a tela.
        let l = CADisplayLink(target: Weak(self), selector: #selector(Weak.tick(_:))); l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 60)
        l.isPaused = paused; l.add(to: .main, forMode: .common); link = l
    }
    func stop() { link?.invalidate(); link = nil }
    fileprivate func step(_ l: CADisplayLink) {
        guard let frames, window != nil else { last = 0; return }
        if last > 0 { clock += min(0.25, l.timestamp - last) }
        last = l.timestamp
        let i = frames.index(at: clock)
        if i != shown { if let im = cache.object(forKey: NSNumber(value: i)) { image = im; shown = i } else { decode(i) } }
        let n = (i + 1) % frames.count
        if cache.object(forKey: NSNumber(value: n)) == nil { decode(n) }
    }
    private func decode(_ i: Int) {
        guard wanted != i, let frames, let u = url else { return }
        wanted = i
        queue.async { [weak self] in
            let im = frames.image(i, max: 1600).map { UIImage(cgImage: $0) }
            DispatchQueue.main.async { guard let self, self.url == u else { return }; if let im { self.cache.setObject(im, forKey: NSNumber(value: i), cost: Int(im.size.width * im.size.height) * 4) }; if self.wanted == i { self.wanted = -1 } }
        }
    }
    private final class Weak: NSObject { weak var v: AnimatedPlayerView?; init(_ v: AnimatedPlayerView) { self.v = v }; @objc func tick(_ l: CADisplayLink) { if let v { v.step(l) } else { l.invalidate() } } }
}
