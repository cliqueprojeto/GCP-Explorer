import SwiftUI
import UIKit
import Vision

/// Figurinhas no formato do WhatsApp: WebP 512×512, 16 px de margem, até 100 KB (animada: 500 KB e 10 s).
enum StickerMaker {
    static let side = 512, margin = 16.0, staticMax = 100_000, animMax = 500_000, maxSeconds = 10.0
    struct Result { let data: Data, preview: CGImage, animated: Bool, frames: Int, fps: Int, seconds: Double; var over: Bool { data.count > (animated ? animMax : staticMax) } }
    struct Pose { var s = 1.0, sx = 1.0, sy = 1.0, r = 0.0, dx = 0.0, dy = 0.0, a = 1.0, pivot = 0.0 }

    enum Motion: String, Codable, CaseIterable {
        case pulse, heartbeat, bounce, wiggle, swing, shake, spin, float, jelly, blink, zoom
        var title: String { switch self { case .pulse: "Pulsar"; case .heartbeat: "Coração"; case .bounce: "Quicar"; case .wiggle: "Balançar"; case .swing: "Pêndulo"; case .shake: "Tremer"; case .spin: "Girar"; case .float: "Flutuar"; case .jelly: "Gelatina"; case .blink: "Piscar"; case .zoom: "Surgir" } }
        var seconds: Double { switch self { case .pulse, .blink: 1.2; case .heartbeat: 1.1; case .bounce, .jelly: 1; case .wiggle: 0.8; case .swing: 1.4; case .shake: 0.6; case .spin, .zoom: 1.6; case .float: 2 } }
        func pose(_ p: Double) -> Pose {
            let w = sin(p * 2 * Double.pi)
            func ease(_ v: Double) -> Double { 0.5 - 0.5 * cos(v * Double.pi) }
            func beat(_ c: Double, _ k: Double) -> Double { max(0, 1 - abs(p - c) / k) }
            switch self {
            case .pulse: return Pose(s: 0.9 + 0.1 * ease(0.5 - 0.5 * cos(p * 2 * Double.pi)))
            case .heartbeat: return Pose(s: 0.88 + 0.12 * max(beat(0.12, 0.1), beat(0.34, 0.1) * 0.8))
            case .bounce: let q = p < 0.08 || p > 0.92 ? 0.06 : 0; return Pose(s: 0.86, sx: 1 + q, sy: 1 - q, dy: 0.06 - 0.12 * abs(sin(p * Double.pi)))
            case .wiggle: return Pose(s: 0.9, r: 0.14 * sin(p * 4 * Double.pi))
            case .swing: return Pose(s: 0.88, r: 0.22 * w, pivot: -0.42)
            case .shake: return Pose(s: 0.9, dx: 0.035 * sin(p * 8 * Double.pi), dy: 0.02 * sin(p * 6 * Double.pi + 1))
            case .spin: return Pose(s: 0.8, r: p * 2 * Double.pi)
            case .float: return Pose(s: 0.88, r: 0.04 * sin(p * 2 * Double.pi + 1), dy: 0.05 * w)
            case .jelly: let v = w * exp(-(p * 3).truncatingRemainder(dividingBy: 1) * 0.5); return Pose(s: 0.88, sx: 1 + 0.1 * v, sy: 1 - 0.1 * v)
            case .blink: return Pose(s: 0.92, a: p.truncatingRemainder(dividingBy: 0.5) < 0.36 ? 1 : 0.15)
            case .zoom: return Pose(s: p < 0.4 ? 0.3 + 0.7 * ease(p / 0.4) : 1, a: min(1, p / 0.15))
            }
        }
    }

    /// Recorta as sobras, encaixa no quadro e desenha o contorno branco.
    static func art(_ src: CGImage, outline: Bool, trim: Bool) throws -> CGImage {
        var s = src
        if trim, let b = CreatePixels.visibleBounds(src), let c = src.cropping(to: b) { s = c }
        let S = Double(side), ol = outline ? 9.0 : 0, box = S - margin * 2 - ol * 2, k = min(box / Double(s.width), box / Double(s.height)), w = max(1, Double(s.width) * k), h = max(1, Double(s.height) * k)
        guard let x = CreateImageIO.canvas(side, side) else { throw MediaFailure.noExport }
        let r = CGRect(x: ((S - w) / 2).rounded(), y: ((S - h) / 2).rounded(), width: w, height: h)
        if outline, let sil = CreateImageIO.canvas(Int(w.rounded(.up)), Int(h.rounded(.up))) {
            let all = CGRect(x: 0, y: 0, width: w, height: h)
            sil.drawUpright(s, in: all); sil.setBlendMode(.sourceIn); sil.setFillColor(CGColor(gray: 1, alpha: 1)); sil.fill(CGRect(x: 0, y: 0, width: sil.width, height: sil.height))
            if let white = sil.makeImage(), let ring = CreateImageIO.canvas(side, side) {
                for (n, d) in [(32, ol), (16, ol / 2)] { for a in 0..<n { let t = Double(a) / Double(n) * 2 * Double.pi; ring.drawUpright(white, in: r.offsetBy(dx: cos(t) * d, dy: sin(t) * d)) } }
                if let im = ring.makeImage() { x.saveGState(); x.canvasShadow(dx: 0, dy: 2, blur: 6, color: CGColor(gray: 0, alpha: 0.28)); x.drawUpright(im, in: CGRect(x: 0, y: 0, width: S, height: S)); x.restoreGState() }
            }
        }
        x.drawUpright(s, in: r)
        guard let im = x.makeImage() else { throw MediaFailure.noExport }
        return im
    }
    static func still(_ src: CGImage, outline: Bool, trim: Bool) throws -> Result {
        let a = try art(src, outline: outline, trim: trim)
        var d = Data()
        // Menos cores até caber no limite.
        for c in [256, 160, 112, 80, 56, 40, 28, 20, 14, 10] { try Task.checkCancellation(); d = try WebPEncoder.still(a, colors: c, dither: c > 100 ? 0 : 0.15); if d.count <= staticMax { break } }
        return Result(data: d, preview: a, animated: false, frames: 1, fps: 0, seconds: 0)
    }
    static func moving(_ src: CGImage, _ m: Motion, speed: Double, outline: Bool, trim: Bool) throws -> Result {
        let a = try art(src, outline: outline, trim: trim), S = Double(side)
        return try fit(min(maxSeconds, m.seconds / max(0.25, speed)), first: a) { p in
            let q = m.pose(p)
            guard let x = CreateImageIO.canvas(side, side) else { throw MediaFailure.noExport }
            x.setAlpha(q.a); x.translateBy(x: S / 2 + q.dx * S, y: S / 2 + q.dy * S + q.pivot * S); x.rotate(by: q.r); x.scaleBy(x: q.s * q.sx, y: q.s * q.sy)
            x.drawUpright(a, in: CGRect(x: -S / 2, y: -S / 2 - q.pivot * S, width: S, height: S))
            guard let im = x.makeImage() else { throw MediaFailure.noExport }
            return im
        }
    }
    /// Camadas animadas (ou GIF): a mesma caixa de recorte em todos os quadros, para nada pular.
    static func scene(_ s: AnimScene, outline: Bool, trim: Bool) throws -> Result {
        let secs = min(maxSeconds, max(0.5, s.seconds)), whole = CGRect(origin: .zero, size: s.size)
        var box = trim ? CGRect.null : whole
        if trim { for i in 0..<24 { try Task.checkCancellation(); try autoreleasepool { if let b = CreatePixels.visibleBounds(try s.frame(Double(i) / 24 * secs)) { box = box.union(b) } } } }
        if box.isNull { throw MediaFailure.noImage }
        box = box.insetBy(dx: -2, dy: -2).intersection(whole).integral
        func frame(_ p: Double) throws -> CGImage { guard let c = try s.frame(p * secs).cropping(to: box) else { throw MediaFailure.noImage }; return try art(c, outline: outline, trim: false) }
        return try fit(secs, first: try frame(0), frame)
    }
    private static func fit(_ secs: Double, first: CGImage, _ frame: (Double) throws -> CGImage) throws -> Result {
        var best: Result?
        for (fps, colors) in [(15, 128), (12, 96), (12, 64), (10, 48), (10, 32), (8, 24), (8, 16), (6, 16), (5, 10)] {
            let n = max(2, Int((secs * Double(fps)).rounded())), ms = Int((secs * 1000 / Double(n)).rounded(.down))
            let d = try WebPEncoder.animated(count: n, delays: Array(repeating: ms, count: n), colors: colors) { try frame(Double($0) / Double(n)) }
            let r = Result(data: d, preview: first, animated: true, frames: n, fps: fps, seconds: secs); best = r
            if !r.over { break }
        }
        guard let best else { throw MediaFailure.noExport }
        return best
    }
    /// Remove o fundo com o Vision (no aparelho, sem internet).
    static func cutout(_ im: CGImage) throws -> CGImage {
        let req = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: im)
        try handler.perform([req])
        guard let o = req.results?.first, !o.allInstances.isEmpty else { throw MediaFailure.unsupported(L("Nenhum objeto em destaque foi encontrado na foto.")) }
        let b = CIImage(cvPixelBuffer: try o.generateMaskedImage(ofInstances: o.allInstances, from: handler, croppedToInstancesExtent: true))
        guard let out = LayerRenderer.ci.createCGImage(b, from: b.extent, format: .RGBA8, colorSpace: LayerColor.space) else { throw MediaFailure.noExport }
        return out
    }
    /// Ícone do pacote: PNG 96×96 até 50 KB.
    static func tray(_ im: CGImage) throws -> Data {
        guard let x = CreateImageIO.canvas(96, 96) else { throw MediaFailure.noExport }
        x.drawUpright(im, in: CGRect(x: 0, y: 0, width: 96, height: 96))
        guard let t = x.makeImage() else { throw MediaFailure.noExport }
        return try CreateImageIO.data(t, type: .png)
    }
}

struct StickerPack: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable { var id = UUID(); var animated: Bool }
    var name = "", author = "", items: [Item] = [], key = UUID()
}
@MainActor
final class StickerPackStore: ObservableObject {
    static let shared = StickerPackStore()
    private let store = JSONStore<StickerPack>("sticker-pack.json", default: StickerPack())
    @Published var pack = StickerPack() { didSet { store.value = pack } }
    private var folder: URL { MediaLibrary.shared.dataFile("StickerPack") }
    private init() { pack = store.value }
    var title: String { pack.name.isEmpty ? L("Minhas figurinhas") : pack.name }
    func file(_ i: StickerPack.Item) -> URL { folder.appendingPathComponent("\(i.id).webp") }
    func icon(_ i: StickerPack.Item) -> URL { folder.appendingPathComponent("\(i.id).png") }
    func add(_ r: StickerMaker.Result) throws {
        if let f = pack.items.first, f.animated != r.animated { throw MediaFailure.unsupported(L("O WhatsApp não mistura figurinhas estáticas e animadas no mesmo pacote.")) }
        if pack.items.count >= 30 { throw MediaFailure.unsupported(L("O pacote já tem 30 figurinhas, o máximo do WhatsApp.")) }
        if r.over { throw MediaFailure.unsupported(L("A figurinha passou do limite de tamanho do WhatsApp.")) }
        let i = StickerPack.Item(animated: r.animated)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try r.data.write(to: file(i), options: .atomic); try StickerMaker.tray(r.preview).write(to: icon(i), options: .atomic)
        pack.items.append(i)
    }
    func remove(_ i: StickerPack.Item) { pack.items.removeAll { $0.id == i.id }; try? FileManager.default.removeItem(at: file(i)); try? FileManager.default.removeItem(at: icon(i)) }
    func clear() { for i in pack.items { remove(i) }; pack.key = UUID() }
    private func check() throws { if pack.items.count < 3 { throw MediaFailure.unsupported(L("O WhatsApp pede pelo menos 3 figurinhas por pacote.")) } }
    func archive() throws -> URL {
        try check()
        var files: [(name: String, data: Data)] = [("title.txt", Data(title.utf8)), ("author.txt", Data((pack.author.isEmpty ? "GCP Explorer" : pack.author).utf8)), ("tray.png", try Data(contentsOf: icon(pack.items[0])))]
        for (n, i) in pack.items.enumerated() { files.append((String(format: "%02d.webp", n + 1), try Data(contentsOf: file(i)))) }
        let u = try CreateImageIO.temp("\(title).wastickers"); try StoredZip.make(files).write(to: u); return u
    }
    /// Pacote no formato que o WhatsApp para iOS lê da área de transferência.
    func payload() throws -> Data {
        try check()
        let faces = ["😀", "❤️", "👍", "😂", "🔥", "🎉", "😍", "👏", "🙏", "😎"]
        let list: [[String: Any]] = try pack.items.enumerated().map { n, i in ["image_data": try Data(contentsOf: file(i)).base64EncodedString(), "emojis": [faces[n % faces.count]]] }
        return try JSONSerialization.data(withJSONObject: ["identifier": "gcp.\(pack.key.uuidString)", "name": title, "publisher": pack.author.isEmpty ? "GCP Explorer" : pack.author,
            "tray_image": try Data(contentsOf: icon(pack.items[0])).base64EncodedString(), "animated_sticker_pack": pack.items[0].animated, "stickers": list] as [String: Any])
    }
    func send() async throws {
        let data = try payload()
        guard let url = URL(string: "whatsapp://stickerPack") else { return }
        UIPasteboard.general.setItems([["net.whatsapp.third-party.sticker-pack": data]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        if !(await UIApplication.shared.open(url)) { throw MediaFailure.unsupported(L("WhatsApp não encontrado neste aparelho.")) }
    }
}

struct WhatsAppStickerView: View {
    @ObservedObject var doc: PhotoDocument
    @ObservedObject var library: MediaLibrary
    @StateObject private var packs = StickerPackStore.shared
    enum Source: String, CaseIterable { case photo, cutout, layers; var title: String { switch self { case .photo: "Foto com camadas"; case .cutout: "Só o objeto, sem fundo"; case .layers: "Só as camadas" } } }
    struct Options: Equatable { var source = Source.photo, animated = false, motion: StickerMaker.Motion? = .pulse, speed = 1.0, outline = true, trim = true }
    @State private var o = Options()
    @State private var result: StickerMaker.Result?
    @State private var file: URL?
    @State private var problem: String?
    @State private var working = false
    @State private var share: SharePayload?
    @State private var clearing = false
    @State private var started = false
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    private var moves: Bool { LayerRenderer.isAnimated(doc.state.layers) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { preview; choices; actions; Divider(); packSection }.padding().frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .background(p.background).navigationTitle("Figurinha do WhatsApp").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
        .onAppear { if !started { started = true; if moves { o.animated = true; o.motion = nil } } }
        .task(id: o) { await build() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .confirmationDialog("Esvaziar o pacote de figurinhas?", isPresented: $clearing, titleVisibility: .visible) { Button("Esvaziar", role: .destructive) { packs.clear() } }
        .busyOverlay()
    }
    private func build() async {
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        working = true; problem = nil
        let opt = o, state = doc.state, url = doc.sourceURL, canvas = doc.canvasSize
        let t = Task.detached(priority: .userInitiated) { try await Self.make(opt, state, url, canvas) }
        let r = await withTaskCancellationHandler { await t.result } onCancel: { t.cancel() }
        if Task.isCancelled { return }
        working = false
        do { let v = try r.get(), u = try CreateImageIO.temp("\(doc.name) \(L("figurinha")).webp"); try v.data.write(to: u); result = v; file = u } catch { result = nil; file = nil; problem = error.localizedDescription }
    }
    private static func make(_ o: Options, _ state: PhotoState, _ url: URL, _ canvas: CGSize) async throws -> StickerMaker.Result {
        if o.source == .layers, !state.layers.contains(where: { !$0.hidden }) { throw MediaFailure.unsupported(L("A foto ainda não tem camadas.")) }
        if o.animated, o.motion == nil, o.source != .cutout {
            let s = o.source == .layers ? AnimScene.layersOnly(state.layers, canvas: canvas, side: 640) : try await AnimScene.make(state, source: url, side: 640)
            return try StickerMaker.scene(s, outline: o.outline, trim: o.trim)
        }
        let src: CGImage
        if o.source == .layers {
            let k = min(1, 1024 / max(1, max(canvas.width, canvas.height)))
            guard let im = LayerRenderer.raster(state.layers, size: CGSize(width: canvas.width * k, height: canvas.height * k)) else { throw MediaFailure.noImage }
            src = im
        } else {
            let im = try await PhotoRenderer.render(state, source: url, maxPixel: 1024, time: nil)
            src = o.source == .cutout ? try StickerMaker.cutout(im) : im
        }
        return o.animated ? try StickerMaker.moving(src, o.motion ?? .pulse, speed: o.speed, outline: o.outline, trim: o.trim) : try StickerMaker.still(src, outline: o.outline, trim: o.trim)
    }
    private var preview: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(p.surface)
                if let problem { Text(verbatim: problem).font(.footnote).multilineTextAlignment(.center).padding() }
                else if let file { AnimatedImageView(url: file).padding(8) }
                if working { ProgressView() }
            }.frame(height: 260)
            if let r = result {
                Text(verbatim: "\(r.data.count / 1000) KB / \((r.animated ? StickerMaker.animMax : StickerMaker.staticMax) / 1000) KB · 512 × 512 · WebP" + (r.animated ? " · \(r.frames) \(L("quadros")) · \(String(format: "%.1f", r.seconds)) s" : "")).font(.caption).foregroundStyle(r.over ? .red : p.dim)
            }
        }
    }
    @ViewBuilder private var choices: some View {
        Text("Imagem").font(.subheadline)
        ChoiceChips(options: Source.allCases.map { ($0, $0.title) }, selection: $o.source)
        Text("Tipo").font(.subheadline)
        ChoiceChips(options: [(false, "Estática"), (true, "Animada")], selection: $o.animated)
        if o.animated {
            ChoiceChips(options: (o.source == .cutout ? [] : [(StickerMaker.Motion?.none, "Camadas animadas")]) + StickerMaker.Motion.allCases.map { (Optional($0), $0.title) }, selection: $o.motion)
            if o.motion != nil { Text("Velocidade").font(.subheadline); ChoiceChips(options: [(0.5, "0.5×"), (1.0, "1×"), (1.5, "1.5×"), (2.0, "2×")], selection: $o.speed) }
        }
        Toggle("Contorno branco", isOn: $o.outline).font(.subheadline)
        Toggle("Recortar as sobras transparentes", isOn: $o.trim).font(.subheadline)
        Text("Estática: até 100 KB. Animada: até 500 KB e 10 s. Sempre 512 × 512 px com margem de 16 px.").font(.caption).foregroundStyle(p.dim)
    }
    private var actions: some View {
        HStack {
            Button { if let file { share = SharePayload(urls: [file]) } } label: { Label("Compartilhar", systemImage: "square.and.arrow.up") }.buttonStyle(.gcpPrimary)
            Button { attempt { if let file { _ = try library.addExport(file, name: file.lastPathComponent, from: doc.item); Busy.shared.say(library.savedText(doc.item)) } } } label: { Label(library.saveTitle(doc.item), systemImage: "tray.and.arrow.down") }.buttonStyle(.gcp)
            Button { attempt { if let result { try packs.add(result); Busy.shared.say(L("Figurinha no pacote")) } } } label: { Label("Pôr no pacote", systemImage: "plus") }.buttonStyle(.gcp)
        }.disabled(result == nil || working)
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { library.error = error.localizedDescription } }
    @ViewBuilder private var packSection: some View {
        let n = packs.pack.items.count
        Text(verbatim: "\(L("Pacote de figurinhas")) (\(n)/30)").font(.headline)
        if n == 0 { Text("Nenhuma figurinha ainda. Crie uma e use “Pôr no pacote”.").font(.footnote).foregroundStyle(p.dim) }
        ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(packs.pack.items) { i in
            StickerIcon(url: packs.icon(i)).overlay(alignment: .topTrailing) {
                Button { packs.remove(i) } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.multicolor).frame(width: 40, height: 40, alignment: .topTrailing) }.accessibilityLabel(Text("Excluir figurinha"))
            }
        } } }
        TextField(L("Nome do pacote"), text: $packs.pack.name).textFieldStyle(.roundedBorder)
        TextField(L("Autor"), text: $packs.pack.author).textFieldStyle(.roundedBorder)
        HStack {
            Button { Busy.shared.run("Preparando…") { try await packs.send() } } label: { Label("Adicionar ao WhatsApp", systemImage: "plus.message") }.buttonStyle(.gcpPrimary)
            Button { attempt { share = SharePayload(urls: [try packs.archive()]) } } label: { Label("Exportar .wastickers", systemImage: "shippingbox") }.buttonStyle(.gcp)
            Button("Esvaziar", role: .destructive) { clearing = true }.buttonStyle(.gcp)
        }.disabled(n == 0)
        Text("de 3 a 30, sem misturar tipos").font(.caption).foregroundStyle(p.dim)
    }
}
private struct StickerIcon: View {
    let url: URL
    @State private var im: UIImage?
    var body: some View {
        ZStack { if let im { Image(uiImage: im).resizable().scaledToFit() } }.frame(width: 72, height: 72)
            .task(id: url) { let u = url; im = await Task.detached { UIImage(contentsOfFile: u.path) }.value }
    }
}
