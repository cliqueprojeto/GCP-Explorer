import Combine
import SwiftUI
import UIKit

/// Edição guardada de cada foto: um arquivo por item, na pasta das edições.
enum PhotoStateStore {
    private static let folder: URL = {
        let u = PhotoRasters.folder.appendingPathComponent("estados", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static let queue = DispatchQueue(label: "gcp.photo-state")
    static func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }
    static func has(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }
    static func load(_ id: UUID) throws -> PhotoState? {
        try queue.sync {
            guard let d = try? Data(contentsOf: url(id)) else { return nil }
            return try JSONDecoder().decode(PhotoState.self, from: d)
        }
    }
    /// Grava fora da MainActor; estado vazio apaga o arquivo.
    static func save(_ s: PhotoState, _ id: UUID, failed: @escaping @Sendable (Error) -> Void) {
        queue.async {
            do {
                if s == PhotoState() { if has(id) { try FileManager.default.removeItem(at: url(id)) } }
                else { try JSONEncoder().encode(s).write(to: url(id), options: .atomic) }
            } catch { failed(error) }
        }
    }
    static func flush() { queue.sync {} }
    /// Limpa remendos que nenhuma edição usa. Se um arquivo não puder ser lido, nada é apagado.
    static func clean() {
        queue.async {
            guard let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
            var keep = Set<String>()
            for f in all where f.pathExtension == "json" {
                // Pelo texto: vale também para arquivos citados pelas camadas e por estados de versões futuras.
                guard let d = try? Data(contentsOf: f) else { return }
                for m in String(decoding: d, as: UTF8.self).matches(of: #/[0-9A-Fa-f-]{36}\.png/#) { keep.insert(String(m.output)) }
            }
            PhotoRasters.collect(keeping: keep.union(["estados"]))
        }
    }
}

/// Revelação copiada e predefinições do usuário.
@MainActor
final class DevelopShelf: ObservableObject {
    static let shared = DevelopShelf()
    @Published var copied: DevelopSettings?
    let presets = JSONStore<[DevelopPreset]>("develop-presets.json", default: [])
}

enum EditTool: String, CaseIterable, Identifiable {
    case adjust, filters, crop, draw, stickers, comic, remove, retouch, vignette, lens, layers
    var id: String { rawValue }
    var name: String {
        switch self {
        case .adjust: "Ajustes"
        case .filters: "Filtros"
        case .crop: "Cortar"
        case .draw: "Desenhar"
        case .stickers: "Figurinhas"
        case .comic: "HQ"
        case .remove: "Remover"
        case .retouch: "Correções"
        case .vignette: "Vinheta"
        case .lens: "Lente"
        case .layers: "Camadas"
        }
    }
    var icon: String {
        switch self {
        case .adjust: "slider.vertical.3"
        case .filters: "camera.filters"
        case .crop: "crop.rotate"
        case .draw: "pencil.tip"
        case .stickers: "face.smiling"
        case .comic: "bubble.left"
        case .remove: "eraser"
        case .retouch: "wand.and.stars"
        case .vignette: "circle.dashed"
        case .lens: "camera.aperture"
        case .layers: "square.3.layers.3d"
        }
    }
    /// Camadas são do módulo Criar: ele recebe os toques.
    var creates: Bool { self == .draw || self == .stickers || self == .layers }
}

/// O que um toque na foto faz agora.
enum CanvasMode: Equatable {
    enum Pick: Equatable { case white, recolor, colorKey, maskColor(UUID, UUID), maskObject(UUID) }
    enum Select: String, CaseIterable { case tap, wand, brush, box }
    case view, maskBrush(UUID, UUID), pick(Pick), select, retouch, redEye
}

struct PhotoHistogram: Equatable {
    var r = [Float](repeating: 0, count: 256), g = [Float](repeating: 0, count: 256), b = [Float](repeating: 0, count: 256)
    /// Percentual de pixels estourados.
    var low = 0.0, high = 0.0
    init() {}
    init(_ i: CGImage) {
        guard let p = PixelImage(i, space: i.colorSpace, width: min(i.width, 512), height: max(1, i.height * min(i.width, 512) / max(1, i.width))) else { return }
        let n = p.width * p.height
        var lo = 0, hi = 0, tot = 0
        for k in 0..<n where p.data[k * 4 + 3] > 127 {
            let R = Int(p.data[k * 4]), G = Int(p.data[k * 4 + 1]), B = Int(p.data[k * 4 + 2])
            r[R] += 1; g[G] += 1; b[B] += 1; tot += 1
            if min(R, G, B) <= 1 { lo += 1 }; if max(R, G, B) >= 254 { hi += 1 }
        }
        let t = Double(max(1, tot))
        low = Double(lo) / t * 100; high = Double(hi) / t * 100
        // As pontas (recorte) não achatam o resto do gráfico.
        let top = max(1, max(r[2..<253].max() ?? 1, g[2..<253].max() ?? 1, b[2..<253].max() ?? 1))
        for k in 0..<256 { r[k] = min(1, r[k] / top); g[k] = min(1, g[k] / top); b[k] = min(1, b[k] / top) }
    }
}

@MainActor
final class EditorSession: ObservableObject {
    let doc: PhotoDocument
    let library: MediaLibrary
    let url: URL
    @Published var tool: EditTool? = .adjust { didSet { if tool != oldValue { toolChanged(oldValue) } } }
    @Published var mode = CanvasMode.view
    @Published private(set) var info: PhotoSourceInfo?
    @Published private(set) var image: CGImage?
    @Published private(set) var original: CGImage?
    @Published private(set) var overlay: CGImage?
    @Published private(set) var histogram = PhotoHistogram()
    @Published private(set) var failure: String?
    @Published var comparing = false
    @Published var split = false
    @Published var splitAt = 0.5
    @Published var showClip = false { didSet { refresh() } }
    // Zoom e posição do palco
    @Published var zoom: CGFloat = 1
    @Published var pan = CGSize.zero
    var fitted = CGSize(width: 1, height: 1)
    // Máscaras
    @Published var maskID: UUID? { didSet { if maskID != oldValue { updateOverlay() } } }
    @Published var showMask = true { didSet { updateOverlay() } }
    @Published var brushSize = 0.08
    @Published var brushFeather = 50.0
    @Published var brushFlow = 100.0
    @Published var erasing = false
    // Remover
    @Published var selectTool = CanvasMode.Select.tap
    @Published var selection: [UInt8]? { didSet { updateOverlay() } }
    @Published private(set) var elements: [PhotoVision.Element] = []
    @Published var picked: Set<UUID> = []
    @Published var tolerance = 32.0 { didSet { rewand() } }
    @Published var contiguous = true { didSet { rewand() } }
    private var lastWand: (CGPoint, base: [UInt8]?, erase: Bool)?
    // Cores escolhidas na foto
    @Published var keyColor: String?
    @Published var keySeed: CGPoint?
    @Published var recolorFrom: String?
    // Pincel de correção
    @Published var retouchBrush = RetouchBrush.heal
    @Published var retouchStrength = 60.0
    @Published var redEyeSize = 0.05

    private(set) var work: PixelImage?
    private(set) var workImage: CGImage?
    private var workKey: DevelopSettings?
    private var loop: Task<Void, Never>?
    private var dirty = false
    private var overlayTask: Task<Void, Never>?
    private var originalKey: PhotoGeometry?
    private var bag = Set<AnyCancellable>()
    private var saver: Task<Void, Never>?
    private var interacting = false
    static let editSize: CGFloat = 4096
    static let workSize: CGFloat = 1600

    init(item: MediaItem, library: MediaLibrary) {
        self.library = library
        url = library.file(for: item)
        doc = PhotoDocument(item: item, url: url, name: item.originalName)
        do { if let s = try PhotoStateStore.load(item.id) { doc.state = s } } catch { library.error = L("A edição guardada desta foto não pôde ser lida.") }
        doc.$state.dropFirst().removeDuplicates().sink { [weak self] _ in
            // @Published avisa antes de trocar o valor.
            Task { @MainActor in self?.changed() }
        }.store(in: &bag)
        // Repassa as mudanças do documento para os painéis.
        doc.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        NotificationCenter.default.publisher(for: .gcpFlush).sink { [weak self] _ in self?.save() }.store(in: &bag)
        PhotoStateStore.clean()
    }
    var s: DevelopSettings { doc.state.develop }
    /// Alteração única, com desfazer.
    func edit(_ change: (inout DevelopSettings) -> Void) { doc.commit { change(&$0.develop) } }
    /// Ligação para deslizantes: o gesto inteiro vira um passo de desfazer.
    func bind<T>(_ path: WritableKeyPath<DevelopSettings, T>) -> Binding<T> {
        Binding { self.doc.state.develop[keyPath: path] } set: { self.doc.state.develop[keyPath: path] = $0 }
    }
    func gesture(_ on: Bool) {
        interacting = on
        if on { doc.beginGesture() } else { doc.endGesture(); refresh() }
    }

    // MARK: Desenho

    private func changed() {
        updateSize()
        refresh()
        saver?.cancel()
        saver = Task { [weak self] in try? await Task.sleep(for: .milliseconds(600)); if !Task.isCancelled { self?.save() } }
    }
    func save() {
        saver?.cancel(); saver = nil
        guard let id = doc.item?.id, info != nil else { return }
        PhotoStateStore.save(doc.state, id) { e in Task { @MainActor in MediaLibrary.shared.error = e.localizedDescription } }
    }
    func close() { loop?.cancel(); overlayTask?.cancel(); save(); PhotoStateStore.flush(); PhotoRenderer.purge() }

    /// Ao cortar, o palco mostra o quadro inteiro.
    var stageGeometry: PhotoGeometry {
        var g = s.geometry
        if tool == .crop { g.crop = CGRect(x: 0, y: 0, width: 1, height: 1); g.resizeW = nil; g.resizeH = nil }
        return g
    }
    var stageSize: CGSize { info.map { stageGeometry.output($0.size) } ?? CGSize(width: 4, height: 3) }
    private func updateSize() {
        guard let info else { return }
        let c = s.geometry.output(info.size)
        if doc.canvasSize != c { doc.canvasSize = c }
    }
    func refresh() {
        dirty = true
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while let self, self.dirty, !Task.isCancelled { self.dirty = false; await self.draw() }
            self?.loop = nil
        }
    }
    private func draw() async {
        do {
            if info == nil {
                let u = url
                info = try await PhotoRenderer.work { try PhotoRenderer.info(u) }
                updateSize()
            }
            let st = doc.state, g = stageGeometry, cropping = tool == .crop, u = url, clip = showClip
            let scale = UIScreen.main.scale, want = max(fitted.width, fitted.height) * scale
            let size: CGFloat = interacting ? min(1100, max(600, want)) : min(6000, max(900, want * max(1, zoom)))
            let r: (CGImage, PhotoHistogram, CGImage?) = try await PhotoRenderer.work {
                var i = try PhotoRenderer.develop(st.develop, url: u, maxPixel: size, geometry: cropping ? g : nil)
                let h = PhotoHistogram(i)
                if !cropping { i = try PhotoRenderer.layered(st.layers, over: i) }
                return (i, h, clip ? Self.clipping(i) : nil)
            }
            image = r.0; histogram = r.1; failure = nil
            if clip { overlay = r.2 } else { updateOverlay() }
            if originalKey != g || original == nil {
                var o = DevelopSettings(); o.geometry = g; o.lens = st.develop.lens
                let base = o
                original = try await PhotoRenderer.work { try PhotoRenderer.develop(base, url: u, maxPixel: 2048) }
                originalKey = g
            }
        } catch is CancellationError {} catch { failure = error.localizedDescription }
    }
    /// Vermelho = luzes estouradas; azul = sombras sem detalhe.
    nonisolated static func clipping(_ i: CGImage) -> CGImage? {
        let k = min(1, 1200 / Double(max(i.width, i.height)))
        guard var p = PixelImage(i, space: i.colorSpace, width: max(1, Int(Double(i.width) * k)), height: max(1, Int(Double(i.height) * k))) else { return nil }
        for q in 0..<(p.width * p.height) {
            let a = q * 4, hi = max(p.data[a], p.data[a + 1], p.data[a + 2]) >= 254, lo = min(p.data[a], p.data[a + 1], p.data[a + 2]) <= 1
            p.data[a] = hi ? 255 : 0; p.data[a + 1] = 0; p.data[a + 2] = !hi && lo ? 255 : 0; p.data[a + 3] = hi || lo ? 255 : 0
        }
        return p.cgImage(space: PhotoRenderer.srgb)
    }
    private func toolChanged(_ old: EditTool?) {
        mode = .view; selection = nil; picked = []
        if tool != .adjust { maskID = nil }
        if old == .crop || tool == .crop { zoom = 1; pan = .zero; refresh() }
        updateOverlay()
    }

    // MARK: Coordenadas

    /// Ponto do palco (0–1) → ponto na foto original (0–1).
    func toPhoto(_ p: CGPoint) -> CGPoint { mapper()(p) }
    private func mapper() -> (CGPoint) -> CGPoint {
        guard let info else { return { $0 } }
        let m = stageGeometry.matrix(info.size), l = s.lens.map { LensModel($0, size: info.size) }
        return { p in let q = PhotoGeometry.apply(m, p); return l?.map(q) ?? q }
    }
    func fromPhoto(_ p: CGPoint) -> CGPoint {
        guard let info else { return p }
        let q = s.lens.map { LensModel($0, size: info.size).unmap(p) } ?? p
        return PhotoGeometry.apply(PhotoGeometry.inverse(stageGeometry.matrix(info.size)), q)
    }
    /// Largura no palco (0–1) → fração da largura da foto original.
    func lengthToPhoto(_ v: CGFloat) -> Double {
        guard let info else { return Double(v) }
        let g = stageGeometry, f = g.frame(info.size)
        return Double(v * f.width * g.crop.width / info.size.width)
    }

    // MARK: Sobreposição de máscara e seleção

    func updateOverlay() {
        overlayTask?.cancel()
        if showClip { return }
        guard let info else { overlay = nil; return }
        let size = PhotoSize.fit(stageSize, 900), u = url, st = s, sel = selection, geo = stageGeometry
        var mask: LocalMask?
        if tool == .adjust, showMask, let m = s.masks.first(where: { $0.id == maskID }), !m.parts.isEmpty { mask = m }
        if tool == .remove, let sel, let w = work {
            let map = mapper(), W = w.width, H = w.height
            overlayTask = Task { [weak self] in
                let i = try? await PhotoRenderer.work { () -> CGImage? in
                    let ow = Int(size.width), oh = Int(size.height)
                    var v = [UInt8](repeating: 0, count: ow * oh)
                    for y in 0..<oh { for x in 0..<ow {
                        let p = map(CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(ow), y: (CGFloat(y) + 0.5) / CGFloat(oh)))
                        let X = Int(p.x * CGFloat(W)), Y = Int(p.y * CGFloat(H))
                        if X >= 0, Y >= 0, X < W, Y < H { v[y * ow + x] = sel[Y * W + X] }
                    } }
                    return Self.tinted(v, ow, oh)
                }
                if !Task.isCancelled { self?.overlay = i ?? nil }
            }
            return
        }
        guard let mask else { overlay = nil; return }
        overlayTask = Task { [weak self] in
            let i = try? await PhotoRenderer.work { () -> CGImage? in
                var d = st; d.geometry = geo
                let src = try PhotoRenderer.source(u, d, maxPixel: min(1200, max(info.size.width, info.size.height)))
                let v = try DevelopEngine.get().maskOverlay(mask, settings: d, source: src, target: size)
                return Self.tinted(v, Int(size.width), Int(size.height))
            }
            if !Task.isCancelled { self?.overlay = i ?? nil }
        }
    }
    nonisolated static func tinted(_ v: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        var p = PixelImage(width: w, height: h)
        for i in 0..<min(v.count, w * h) { let a = Int(v[i]) * 140 / 255; p.data[i * 4] = UInt8(a); p.data[i * 4 + 1] = UInt8(a * 40 / 255); p.data[i * 4 + 2] = UInt8(a * 70 / 255); p.data[i * 4 + 3] = UInt8(a) }
        return p.cgImage(space: PhotoRenderer.srgb)
    }

    // MARK: Pixels para detecção

    /// Foto com os remendos atuais, em tamanho de detecção.
    func loadWork() async throws -> PixelImage {
        var key = DevelopSettings(); key.edits = s.edits; key.raw = s.raw
        if let work, workKey == key { return work }
        let r = try await PhotoRenderer.pixels(url, key, maxPixel: Self.workSize)
        let p = try await PhotoRenderer.work { PixelImage(r.image, space: r.space) }
        guard let p else { throw MediaFailure.noImage }
        if let w = work, w.width != p.width || w.height != p.height { selection = nil }
        work = p; workImage = r.image; workKey = key; elements = []; picked = []; lastWand = nil
        return p
    }
    func color(at p: CGPoint) async -> [UInt8]? {
        guard let w = try? await loadWork() else { return nil }
        let q = toPhoto(p), x = Int(q.x * CGFloat(w.width)), y = Int(q.y * CGFloat(w.height))
        guard x >= 0, y >= 0, x < w.width, y < w.height else { return nil }
        var s = [0, 0, 0], n = 0
        for yy in max(0, y - 2)...min(w.height - 1, y + 2) { for xx in max(0, x - 2)...min(w.width - 1, x + 2) { let i = (yy * w.width + xx) * 4; for c in 0..<3 { s[c] += Int(w.data[i + c]) }; n += 1 } }
        return s.map { UInt8($0 / n) }
    }
    static func hex(_ c: [UInt8]) -> String { String(format: "#%02x%02x%02x", c[0], c[1], c[2]) }

    // MARK: Toques

    /// Toque simples no palco (0–1).
    func tap(_ p: CGPoint) {
        switch mode {
        case .pick(let what):
            Task {
                guard let c = await color(at: p) else { return }
                switch what {
                case .white:
                    let v = DevelopSettings.neutral(c.map { Double($0) / 255 })
                    edit { $0[.temperature] = v.temperature; $0[.tint] = v.tint }
                case .recolor: recolorFrom = Self.hex(c)
                case .colorKey: keyColor = Self.hex(c); keySeed = toPhoto(p)
                case .maskColor(let m, let part): editPart(m, part) { $0.color = c.map { Double($0) / 255 } }
                case .maskObject(let m): await maskObject(m, toPhoto(p))
                }
                mode = .view
            }
        case .select: Task { await select(at: toPhoto(p)) }
        case .redEye:
            let q = toPhoto(p), r = lengthToPhoto(redEyeSize)
            pixelEdit("Olhos vermelhos", empty: "Não há vermelho de flash nesse ponto. Clique no centro do olho.") { img, _ in
                let W = Double(img.width), H = Double(img.height)
                return Retouch.fixRedEye(&img, CGRect(x: Double(q.x) * W - r * W / 2, y: Double(q.y) * H - r * W / 2, width: r * W, height: r * W)) > 0
            }
        case .retouch: stroke([p])
        case .maskBrush: stroke([p])
        case .view: break
        }
    }
    /// Traço terminado (pontos do palco, 0–1).
    func stroke(_ pts: [CGPoint]) {
        let q = pts.map(toPhoto), size = lengthToPhoto(brushSize)
        guard !q.isEmpty else { return }
        switch mode {
        case .maskBrush(let m, let part):
            let b = BrushStroke(size: size, feather: brushFeather, flow: brushFlow / 100, erase: erasing, points: q)
            editPart(m, part) { $0.strokes.append(b) }
        case .select where selectTool == .box: selectBox(q)
        case .select:
            guard let w = work else { return }
            var one = [UInt8](repeating: 0, count: w.width * w.height)
            PhotoRasters.stroke(BrushStroke(size: size, feather: 10, flow: 1, erase: false, points: q), into: &one, w.width, w.height)
            merge(one, erase: erasing)
        case .retouch:
            let k = retouchStrength / 100, b = retouchBrush
            pixelEdit(b.text.name, empty: "Nada mudou aqui.") { img, _ in
                let W = Double(img.width), H = Double(img.height)
                Retouch.brush(b, &img, points: q.map { CGPoint(x: Double($0.x) * W, y: Double($0.y) * H) }, radius: size * W / 2, strength: k)
                return true
            }
        default: break
        }
    }

    // MARK: Seleção

    func detect() {
        Busy.shared.run("Procurando elementos…") { [self] in
            let w = try await loadWork()
            guard let i = workImage else { return }
            let e = try await PhotoRenderer.work { PhotoVision.elements(i, pixels: w) }
            elements = e
            if e.isEmpty { Busy.shared.say(L("Nenhum elemento encontrado. Use a varinha ou o pincel.")) }
        }
    }
    func toggle(_ e: PhotoVision.Element) {
        guard let w = work, e.w == w.width, e.h == w.height else { return }
        if picked.contains(e.id) { picked.remove(e.id); merge(e.mask, erase: true) } else { picked.insert(e.id); merge(e.mask, erase: false) }
    }
    private func merge(_ m: [UInt8], erase: Bool) {
        var s = selection ?? [UInt8](repeating: 0, count: m.count)
        guard s.count == m.count else { selection = erase ? nil : m; return }
        for i in 0..<s.count { s[i] = erase ? min(s[i], 255 - m[i]) : max(s[i], m[i]) }
        selection = s.contains { $0 > 20 } ? s : nil
    }
    func clearSelection() { selection = nil; picked = []; lastWand = nil }
    func invertSelection() { if let s = selection { selection = s.map { 255 - $0 }; picked = [] } }
    private func select(at q: CGPoint) async {
        guard let w = try? await loadWork() else { return }
        let x = Int(q.x * CGFloat(w.width)), y = Int(q.y * CGFloat(w.height))
        guard x >= 0, y >= 0, x < w.width, y < w.height else { return }
        switch selectTool {
        case .tap:
            if elements.isEmpty, let i = workImage { elements = (try? await PhotoRenderer.work { PhotoVision.elements(i, pixels: w) }) ?? [] }
            // O menor elemento sob o dedo.
            let hit = elements.filter { $0.mask[y * w.width + x] > 100 }.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
            if let hit { toggle(hit) } else { await wand(x, y, w) }
        case .wand: await wand(x, y, w)
        case .brush: stroke([fromPhoto(q)])
        case .box: break
        }
    }
    private func wand(_ x: Int, _ y: Int, _ w: PixelImage) async {
        lastWand = (CGPoint(x: x, y: y), selection, erasing)
        await runWand(w)
    }
    private func runWand(_ w: PixelImage) async {
        guard let l = lastWand else { return }
        let t = tolerance, c = contiguous
        guard let m = try? await PhotoRenderer.work({ Regions.wand(w, Int(l.0.x), Int(l.0.y), tolerance: t, contiguous: c) }), t == tolerance, c == contiguous else { return }
        selection = l.base; merge(m, erase: l.erase)
    }
    /// Mudar a tolerância refaz o último toque da varinha.
    private func rewand() { if lastWand != nil, let w = work { Task { await runWand(w) } } }
    private func selectBox(_ q: [CGPoint]) {
        guard let a = q.first, let b = q.last, let w = work else { return }
        let r = CGRect(x: min(a.x, b.x) * CGFloat(w.width), y: min(a.y, b.y) * CGFloat(w.height), width: abs(a.x - b.x) * CGFloat(w.width), height: abs(a.y - b.y) * CGFloat(w.height))
        guard r.width > 3, r.height > 3 else { return }
        let erase = erasing, img = workImage
        Task {
            // Um assunto dentro da caixa vale mais que a caixa inteira.
            let m = try? await PhotoRenderer.work { () -> [UInt8] in
                if let c = img?.cropping(to: r), let s = PhotoVision.subjects(c, instances: false).first {
                    var o = [UInt8](repeating: 0, count: w.width * w.height)
                    let x0 = Int(r.integral.minX), y0 = Int(r.integral.minY)
                    for y in 0..<c.height { for x in 0..<c.width where y + y0 < w.height && x + x0 < w.width { o[(y + y0) * w.width + x + x0] = s[y * c.width + x] } }
                    if Double(Regions.area(o)) > Double(c.width * c.height) * 0.03 { return o }
                }
                return PhotoVision.rectMask(r, w.width, w.height)
            }
            if let m { merge(m, erase: erase) }
        }
    }

    // MARK: Edições de pixels

    /// Roda uma correção sobre os pixels e guarda só o que mudou, como passo desfazível.
    func pixelEdit(_ name: String, empty: String, amount: Double = 1, _ body: @escaping (inout PixelImage, CGImage) throws -> Bool) {
        var base = DevelopSettings(); base.edits = s.edits; base.raw = s.raw
        let u = url
        Busy.shared.run(name) { [self] in
            let r = try await PhotoRenderer.pixels(u, base, maxPixel: Self.editSize)
            let e = try await PhotoRenderer.work { () -> PixelEdit? in
                guard let a = PixelImage(r.image, space: r.space) else { throw MediaFailure.noImage }
                var b = a
                guard try body(&b, r.image) else { return nil }
                try Task.checkCancellation()
                return try PixelEdit.patch(name, before: a, after: b, space: r.space, amount: amount)
            }
            guard let e else { Busy.shared.say(L(empty)); return }
            edit { $0.edits.append(e) }
            clearSelection()
        }
    }
    func removeSelection(strength: Double) {
        guard let sel = selection, let w = work else { Busy.shared.say(L("Selecione algo primeiro")); return }
        fill("Remover objeto", strength) { img, _ in GrayOps.resize(sel, w.width, w.height, img.width, img.height) }
    }
    func fill(_ name: String, _ strength: Double, _ mask: @escaping (PixelImage, CGImage) throws -> [UInt8]?) {
        pixelEdit(name, empty: "Nada encontrado nesta foto.", amount: strength / 100) { img, cg in
            guard let m = try mask(img, cg), Regions.area(m) > 0 else { return false }
            img = try ContentFill.remove(img, m, space: PhotoRenderer.space(cg)) { p in Task { @MainActor in Busy.shared.progress = p } }
            return true
        }
    }
    /// Recorte com transparência; troca o recorte anterior.
    func cutout(_ name: String, empty: String, _ mask: @escaping (PixelImage, CGImage, CGColorSpace) throws -> (alpha: [UInt8], image: PixelImage?)?) {
        var base = DevelopSettings(); base.edits = s.edits.filter { $0.kind == .patch }; base.raw = s.raw
        let u = url, old = s.edits.last { $0.kind == .alpha }
        Busy.shared.run(name) { [self] in
            let r = try await PhotoRenderer.pixels(u, base, maxPixel: Self.editSize)
            let e = try await PhotoRenderer.work { () -> [PixelEdit]? in
                guard let a = PixelImage(r.image, space: r.space) else { throw MediaFailure.noImage }
                guard let m = try mask(a, r.image, r.space), Regions.area(m.alpha) > 0 else { return nil }
                try Task.checkCancellation()
                var out: [PixelEdit] = []
                // Bordas sem a cor do fundo antigo.
                if let p = try PixelEdit.patch("Limpeza das bordas", before: a, after: m.image ?? Regions.decontaminate(a, m.alpha), space: r.space) { out.append(p) }
                var e = PixelEdit(.alpha, name, file: try PhotoRasters.save(gray: m.alpha, width: a.width, height: a.height))
                if let old { e.backdrop = old.backdrop; e.color = old.color; e.image = old.image }
                return out + [e]
            }
            guard let e else { Busy.shared.say(L(empty)); return }
            edit { $0.edits.removeAll { $0.kind == .alpha }; $0.edits += e }
            clearSelection()
        }
    }

    // MARK: Máscaras locais

    func editMask(_ id: UUID, _ f: (inout LocalMask) -> Void) { edit { d in if let i = d.masks.firstIndex(where: { $0.id == id }) { f(&d.masks[i]) } } }
    func editPart(_ mask: UUID, _ part: UUID, _ f: (inout MaskPart) -> Void) { editMask(mask) { m in if let i = m.parts.firstIndex(where: { $0.id == part }) { f(&m.parts[i]) } } }
    /// Alteração contínua (dentro de um gesto).
    func livePart(_ mask: UUID, _ part: UUID, _ f: (inout MaskPart) -> Void) {
        guard let i = s.masks.firstIndex(where: { $0.id == mask }), let j = s.masks[i].parts.firstIndex(where: { $0.id == part }) else { return }
        f(&doc.state.develop.masks[i].parts[j])
    }
    /// Cria a máscara (ou soma uma parte a `to`) do tipo pedido.
    func addMask(_ kind: MaskPart.Kind, to: UUID? = nil, mode partMode: MaskPart.Mode = .add) {
        func insert(_ p: MaskPart) {
            var p = p; p.mode = partMode
            if let to { editMask(to) { $0.parts.append(p) }; maskID = to } else {
                var m = LocalMask(); m.name = L("Máscara") + " \(s.masks.count + 1)"; m.parts = [p]
                edit { $0.masks.append(m) }
                maskID = m.id
            }
            guard let id = maskID else { return }
            switch kind {
            case .brush: erasing = false; mode = .maskBrush(id, p.id)
            case .color: mode = .pick(.maskColor(id, p.id))
            default: mode = .view
            }
        }
        switch kind {
        case .subject, .background, .people, .sky:
            Busy.shared.run("Criando a máscara…") { [self] in
                let w = try await loadWork()
                guard let i = workImage else { return }
                let m = try await PhotoRenderer.work { () -> [UInt8]? in
                    switch kind {
                    case .people: return PhotoVision.people(i, instances: false).first
                    case .sky: return Regions.sky(w).map { Regions.refine(w, $0, space: PhotoRenderer.space(i)) }
                    case .background: return PhotoVision.subjects(i, instances: false).first.map { $0.map { 255 - $0 } }
                    default: return PhotoVision.subjects(i, instances: false).first
                    }
                }
                guard let m else { Busy.shared.say(L("Nada encontrado nesta foto.")); return }
                var p = MaskPart(kind)
                p.raster = try PhotoRasters.save(gray: m, width: w.width, height: w.height)
                insert(p)
            }
        case .object:
            if let to { mode = .pick(.maskObject(to)) } else {
                var m = LocalMask(); m.name = L("Máscara") + " \(s.masks.count + 1)"
                edit { $0.masks.append(m) }
                maskID = m.id; mode = .pick(.maskObject(m.id))
            }
        default: insert(MaskPart(kind))
        }
    }
    private func maskObject(_ id: UUID, _ q: CGPoint) async {
        guard let w = try? await loadWork(), let i = workImage else { return }
        let x = Int(q.x * CGFloat(w.width)), y = Int(q.y * CGFloat(w.height)), t = tolerance
        guard x >= 0, y >= 0, x < w.width, y < w.height else { return }
        do {
            let m = try await PhotoRenderer.work { () -> [UInt8] in
                let e = PhotoVision.elements(i, pixels: w).filter { $0.mask[y * w.width + x] > 100 }.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
                return e?.mask ?? Regions.wand(w, x, y, tolerance: t, contiguous: true)
            }
            var p = MaskPart(.object)
            p.raster = try PhotoRasters.save(gray: m, width: w.width, height: w.height)
            editMask(id) { $0.parts.append(p) }
        } catch { library.error = error.localizedDescription }
    }

    // MARK: Ações gerais

    func enhance() {
        let raw = s.raw, edits = s.edits
        Busy.shared.run("Aprimorar") { [self] in
            var base = DevelopSettings(); base.raw = raw; base.edits = edits
            let r = try await PhotoRenderer.pixels(url, base, maxPixel: 512)
            guard let p = PixelImage(r.image, space: r.space) else { throw MediaFailure.noImage }
            let v = DevelopSettings.autoValues(p)
            edit { for (k, x) in v { $0[k] = x } }
            Busy.shared.say(L("Imagem aprimorada"))
        }
    }
    func straighten() {
        Busy.shared.run("Endireitar automaticamente") { [self] in
            _ = try await loadWork()
            guard let i = workImage, let info else { return }
            // Mede já com os giros de 90° e o espelho.
            var g = PhotoGeometry(); g.mirror = s.geometry.mirror; g.turns = s.geometry.turns
            var d = DevelopSettings(); d.geometry = g; d.edits = s.edits; d.raw = s.raw
            let u = url, set = d
            let a = try await PhotoRenderer.work { () -> Double? in
                let t = g.isIdentity ? i : try PhotoRenderer.develop(set, url: u, maxPixel: 1200)
                return PhotoVision.horizon(t)
            }
            guard let a else { Busy.shared.say(L("A foto já parece reta.")); return }
            edit { $0.geometry.angle = max(-45, min(45, (a * 10).rounded() / 10)); $0.geometry.constrain(info.size) }
            Busy.shared.say(L("Endireitar") + ": " + String(format: "%.1f°", a))
        }
    }
    func revert() { doc.commit { $0 = PhotoState() }; clearSelection(); maskID = nil; mode = .view }
}
