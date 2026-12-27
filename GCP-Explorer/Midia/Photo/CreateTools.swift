import SwiftUI

enum DrawTool: String, Codable, CaseIterable, Identifiable {
    case select, pen, highlighter, eraser, line, arrow, rect, ellipse, text, counter, blur, pixelate, spotlight
    var id: Self { self }
    var kind: PhotoLayer.Kind? { PhotoLayer.Kind(rawValue: rawValue) }
    var title: String { self == .select ? "Selecionar" : self == .eraser ? "Borracha" : kind?.title ?? rawValue }
    var icon: String { self == .select ? "cursorarrow" : self == .eraser ? "eraser" : kind?.icon ?? "pencil" }
    var isFreehand: Bool { self == .pen || self == .highlighter || self == .eraser }
}

/// Ferramenta e valores padrão das próximas camadas; compartilhado entre painéis e a foto.
@MainActor
final class CreateTools: ObservableObject {
    static let shared = CreateTools()
    struct Defaults: Codable, Equatable {
        var color = "#ff3b30"
        var tip: BrushTip = .round
        var penWidth = 8.0, highlighterWidth = 34.0, shapeWidth = 8.0, eraserSize = 50.0
        var hardness = 0.75, flow = 1.0, angle = 35.0
        var opacity = 1.0
        var shadow = false
        var shape = LayerShape()
        var text = LayerText(string: "", bold: true)
        var strength = 14.0, dim = 55.0, round = false
        var counter = 1
        var pencilOnly = false
        var recent: [String] = []
    }
    @Published var tool: DrawTool = .select { didSet { if tool != .select { previous = tool } } }
    @Published var d: Defaults { didSet { if d != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(d), forKey: "create.tools") } } }
    /// Camada com o texto aberto para edição.
    @Published var editing: UUID?
    @Published var badge: UUID?
    private(set) var previous: DrawTool = .pen
    private init() {
        d = UserDefaults.standard.data(forKey: "create.tools").flatMap { try? JSONDecoder().decode(Defaults.self, from: $0) } ?? Defaults()
    }
    static let palette: [String] = ["#ff3b30", "#ff9f0a", "#ffd60a", "#30d158", "#00c7be", "#0a84ff", "#5e5ce6", "#bf5af2", "#ff375f", "#8e5b3a", "#ffffff", "#8e8e93", "#111111"]
    func remember(_ c: String) {
        guard !Self.palette.contains(c), d.recent.first != c else { return }
        d.recent = Array(([c] + d.recent.filter { $0 != c }).prefix(6))
    }

    /// Nova camada com os valores atuais.
    func layer(_ kind: PhotoLayer.Kind) -> PhotoLayer {
        var l = PhotoLayer(kind: kind)
        l.color = d.color; l.opacity = d.opacity; l.style.shadow = d.shadow && !kind.isEffect
        switch kind {
        case .pen: l.lineWidth = d.penWidth; l.tip = d.tip; l.hardness = d.hardness; l.flow = d.flow; l.tipAngle = d.angle
        case .highlighter: l.lineWidth = d.highlighterWidth
        case .line, .arrow: l.lineWidth = d.shapeWidth; l.shape = d.shape; l.shape.fill = nil
        case .rect, .ellipse: l.lineWidth = d.shapeWidth; l.shape = d.shape
        case .text: l.text = d.text
        case .counter: l.text = LayerText(string: String(d.counter), bold: true); l.shape.fill = LayerColor.contrast(d.color, "#ffffff") > 1.8 ? "#ffffff" : "#111111"
        case .blur, .pixelate: l.strength = d.strength; l.round = d.round
        case .spotlight: l.strength = d.dim; l.round = d.round
        default: break
        }
        return l
    }
}

@MainActor
extension PhotoDocument {
    var selection: PhotoLayer? { selectedLayer.flatMap { id in state.layers.first { $0.id == id } } }
    /// Tamanho usado nas contas das camadas mesmo antes de a foto terminar de abrir.
    var layerCanvas: CGSize { canvasSize.width > 0 && canvasSize.height > 0 ? canvasSize : CGSize(width: 1000, height: 1000) }

    func addLayer(_ l: PhotoLayer, select: Bool = true) {
        commit { $0.layers.append(l) }
        if select { selectedLayer = l.id; CreateTools.shared.tool = .select }
    }
    func updateLayer(_ id: UUID?, _ change: (inout PhotoLayer) -> Void) {
        commit { s in if let i = s.layers.firstIndex(where: { $0.id == id }) { change(&s.layers[i]) } }
    }
    /// Dentro de beginGesture/endGesture.
    func liveLayer(_ id: UUID?, _ change: (inout PhotoLayer) -> Void) {
        if let i = state.layers.firstIndex(where: { $0.id == id }) { change(&state.layers[i]) }
    }
    func deleteLayer(_ id: UUID?) {
        commit { $0.layers.removeAll { $0.id == id } }
        if selectedLayer == id { selectedLayer = nil }
    }
    func duplicateLayer(_ id: UUID?) {
        guard let i = state.layers.firstIndex(where: { $0.id == id }) else { return }
        let c = state.layers[i].duplicated()
        commit { $0.layers.insert(c, at: i + 1) }
        selectedLayer = c.id
    }
    func moveLayer(_ id: UUID?, by step: Int) {
        guard let i = state.layers.firstIndex(where: { $0.id == id }) else { return }
        let j = max(0, min(state.layers.count - 1, i + step))
        if i != j { commit { $0.layers.insert($0.layers.remove(at: i), at: j) } }
    }
    /// Junta camadas numa só imagem recortada no que é visível.
    func mergeLayers(_ ids: [UUID], name: String) {
        let picked = state.layers.filter { ids.contains($0.id) }.map { var l = $0; l.hidden = false; return l }
        guard let last = state.layers.lastIndex(where: { ids.contains($0.id) }), !picked.isEmpty else { return }
        let size = layerCanvas, k = min(1, 4096 / max(size.width, size.height)), s = CGSize(width: size.width * k, height: size.height * k)
        do {
            guard let im = LayerRenderer.raster(picked, size: s), let r = CreatePixels.visibleBounds(im), let crop = im.cropping(to: r) else { throw MediaFailure.noImage }
            var l = PhotoLayer(kind: .image)
            l.asset = try LayerAssets.store(crop); l.name = name
            l.x = r.midX / s.width; l.y = r.midY / s.height; l.w = r.width / s.width; l.h = r.height / s.height
            commit { st in
                st.layers.insert(l, at: last + 1)
                st.layers.removeAll { ids.contains($0.id) }
            }
            selectedLayer = l.id
        } catch { MediaLibrary.shared.error = error.localizedDescription }
    }
    func addImage(_ asset: String, _ pixels: CGSize, name: String, size: Double = 0.5) {
        var l = PhotoLayer.image(asset, pixels: pixels, size: size, canvas: layerCanvas)
        l.name = name
        addLayer(l)
    }
}

enum CreatePixels {
    /// Menor retângulo (origem em cima) com pixels não transparentes.
    static func visibleBounds(_ im: CGImage, threshold: UInt8 = 2) -> CGRect? {
        guard let c = CreateImageIO.canvas(im.width, im.height), let data = c.data else { return nil }
        c.drawUpright(im, in: CGRect(x: 0, y: 0, width: im.width, height: im.height))
        let p = data.assumingMemoryBound(to: UInt8.self)
        var x0 = im.width, x1 = -1, y0 = im.height, y1 = -1
        for y in 0..<im.height {
            let row = p + y * c.bytesPerRow
            var a = 0
            while a < im.width, row[a * 4 + 3] <= threshold { a += 1 }
            if a == im.width { continue }
            var b = im.width - 1
            while b > a, row[b * 4 + 3] <= threshold { b -= 1 }
            x0 = min(x0, a); x1 = max(x1, b); y0 = min(y0, y); y1 = max(y1, y)
        }
        return x1 < 0 ? nil : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
}

/// Apaga pedaços de traços à mão, dividindo-os quando preciso.
enum StrokeEraser {
    static func erase(_ layers: [PhotoLayer], at p: CGPoint, radius r: CGFloat, canvas: CGSize) -> [PhotoLayer] {
        var out: [PhotoLayer] = []
        for l in layers {
            guard l.kind.isStroke, !l.hidden, !l.locked else { out.append(l); continue }
            let u = min(canvas.width, canvas.height) / 1000, reach = r + l.lineWidth * u * 0.4
            let raw = l.absolutePoints(in: canvas).map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
            guard zip(raw, raw.dropFirst()).contains(where: { p.distance(toSegment: $0, $1) <= reach }) || (raw.count == 1 && raw[0].distance(p) <= reach) else { out.append(l); continue }
            let pts = zip(raw, l.points).map { (p: $0, k: CGFloat($1.p)) }
            let fine = BrushEngine.resample(pts, step: max(0.5, min(reach * 0.35, 6 * u)))
            var runs: [[(p: CGPoint, k: CGFloat)]] = [[]]
            for q in fine { if q.p.distance(p) <= reach { if !(runs.last?.isEmpty ?? true) { runs.append([]) } } else { runs[runs.count - 1].append(q) } }
            var first = true
            for run in runs where run.count > 1 {
                var n = l
                if !first { n.id = UUID() }
                first = false
                n.setAbsolute(run.map { (CGPoint(x: $0.p.x / canvas.width, y: $0.p.y / canvas.height), Double($0.k)) })
                out.append(n)
            }
        }
        return out
    }
}
