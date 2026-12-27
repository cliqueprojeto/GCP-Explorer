import CoreGraphics
import Foundation

// Ajustes não destrutivos (porta de adjust.js + develop.js + vignette.js + lens.js).
// Raios e grão são relativos ao lado maior: prévia, miniatura e exportação ficam iguais.

extension KeyedDecodingContainer {
    /// Campo ausente ou ilegível vira o padrão: versões antigas continuam abrindo.
    func v<T: Decodable>(_ k: Key, _ d: T) -> T { ((try? decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
    func o<T: Decodable>(_ k: Key) -> T? { (try? decodeIfPresent(T.self, forKey: k)) ?? nil }
}

enum AdjustKey: String, CaseIterable, Codable, Identifiable {
    case exposure, brightness, contrast, highlights, shadows, whites, blacks
    case temperature, tint, saturation, vibrance, hue
    case clarity, sharpness, blur
    case vignette, grain, fade
    var id: String { rawValue }
    var label: String {
        switch self {
        case .exposure: "Exposição"
        case .brightness: "Brilho"
        case .contrast: "Contraste"
        case .highlights: "Realces"
        case .shadows: "Sombras"
        case .whites: "Brancos"
        case .blacks: "Pretos"
        case .temperature: "Temperatura"
        case .tint: "Matiz verde/magenta"
        case .saturation: "Saturação"
        case .vibrance: "Vibração"
        case .hue: "Tom"
        case .clarity: "Clareza"
        case .sharpness: "Nitidez"
        case .blur: "Desfoque"
        case .vignette: "Vinheta"
        case .grain: "Granulação"
        case .fade: "Esmaecer"
        }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .hue: -180...180
        case .sharpness: 0...150
        case .blur, .grain, .fade: 0...100
        default: -100...100
        }
    }
    static let light: [AdjustKey] = [.exposure, .brightness, .contrast, .highlights, .shadows, .whites, .blacks]
    static let color: [AdjustKey] = [.temperature, .tint, .saturation, .vibrance, .hue]
    static let detail: [AdjustKey] = [.clarity, .sharpness, .blur]
    static let effects: [AdjustKey] = [.grain, .fade]
}

struct CurvePoint: Codable, Equatable {
    var x: Double, y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}
enum CurveChannel: String, CaseIterable, Codable { case rgb, r, g, b }

struct ParametricCurve: Codable, Equatable {
    var highlights = 0.0, lights = 0.0, darks = 0.0, shadows = 0.0
    var s1 = 25.0, s2 = 50.0, s3 = 75.0
    var active: Bool { highlights != 0 || lights != 0 || darks != 0 || shadows != 0 }
}

struct GradeRegion: Codable, Equatable {
    var h: Double, s = 0.0, l = 0.0
    var active: Bool { s != 0 || l != 0 }
}
struct ColorGrade: Codable, Equatable {
    var shadows = GradeRegion(h: 220), mids = GradeRegion(h: 40), highs = GradeRegion(h: 45), global = GradeRegion(h: 30)
    var blend = 50.0, balance = 0.0
    var active: Bool { shadows.active || mids.active || highs.active || global.active }
}

struct VignetteConfig: Codable, Equatable {
    enum Style: String, Codable, CaseIterable { case highlight, color, paint, blur }
    enum Shape: String, Codable, CaseIterable { case oval, circle, rect, hbars, vbars }
    var style = Style.highlight, shape = Shape.oval
    var mid = 50.0, round = 0.0, feather = 50.0, high = 0.0, cx = 0.0, cy = 0.0, angle = 0.0
    var color = "#000000", invert = false

    static func make(_ change: (inout VignetteConfig) -> Void) -> VignetteConfig { var v = VignetteConfig(); change(&v); return v }
    static let presets: [(id: String, name: String, amount: Double, config: VignetteConfig)] = [
        ("classic", "Clássica", 35, VignetteConfig()),
        ("soft", "Suave", 22, make { $0.feather = 85; $0.mid = 40 }),
        ("dramatic", "Dramática", 70, make { $0.mid = 30; $0.feather = 35; $0.round = 20 }),
        ("white", "Branca", -45, make { $0.style = .paint; $0.color = "#ffffff"; $0.feather = 75 }),
        ("cinema", "Cinema", 70, make { $0.shape = .hbars; $0.mid = 72; $0.feather = 18; $0.style = .paint }),
        ("spot", "Holofote", 60, make { $0.shape = .circle; $0.mid = 18; $0.feather = 70 }),
        ("focus", "Luz central", -38, make { $0.invert = true; $0.shape = .circle; $0.mid = 30; $0.feather = 70 }),
        ("dream", "Sonho", 55, make { $0.style = .blur; $0.mid = 35; $0.feather = 80 }),
        ("tilt", "Miniatura", 75, make { $0.style = .blur; $0.shape = .hbars; $0.mid = 42; $0.feather = 55 }),
        ("warm", "Quente", 45, make { $0.style = .paint; $0.color = "#7a3b10"; $0.feather = 70 }),
        ("cool", "Fria", 45, make { $0.style = .paint; $0.color = "#0e2c5a"; $0.feather = 70 }),
        ("frame", "Moldura", 60, make { $0.shape = .rect; $0.round = -60; $0.mid = 78; $0.feather = 12; $0.style = .paint }),
    ]
}

/// Ajustes da revelação do arquivo cru (CIRAWFilter).
struct RawSettings: Codable, Equatable {
    var exposure = 0.0, boost = 1.0, shadowBoost = 0.0
    var noiseLuma: Double?, noiseColor: Double?, sharpness: Double?, contrast: Double?, detail: Double?
    var temperature: Double?, tint: Double?
    var lensCorrection = false
}

// MARK: Máscaras locais

struct BrushStroke: Codable, Equatable {
    /// Diâmetro como fração da largura; pontos normalizados (0–1) na foto original.
    var size = 0.06, feather = 50.0, flow = 1.0, erase = false
    var points: [CGPoint] = []
}

struct MaskPart: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case subject, sky, background, people, object, brush, linear, radial, luminance, color }
    enum Mode: String, Codable, CaseIterable { case add, subtract, intersect }
    var id = UUID()
    var kind: Kind
    var mode = Mode.add
    var invert = false
    // linear: x0,y0→x1,y1 · radial: x0,y0 centro, x1,y1 raios
    var x0 = 0.5, y0 = 0.05, x1 = 0.5, y1 = 0.55, rot = 0.0
    var feather = 50.0
    var lo = 60.0, hi = 100.0
    var color: [Double]? = nil
    var tol = 30.0
    var strokes: [BrushStroke] = []
    /// Contorno (cinza 8 bits) na pasta de edições.
    var raster: String? = nil

    init(_ kind: Kind) {
        self.kind = kind
        switch kind {
        case .radial: x0 = 0.5; y0 = 0.5; x1 = 0.25; y1 = 0.25
        case .luminance: feather = 30
        case .color: feather = 40
        default: break
        }
    }
    var usesRaster: Bool { switch kind { case .subject, .sky, .background, .people, .object, .brush: true; default: false } }
}
extension MaskPart {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Kind.self, forKey: .kind))
        id = c.v(.id, UUID()); mode = c.v(.mode, .add); invert = c.v(.invert, false)
        x0 = c.v(.x0, x0); y0 = c.v(.y0, y0); x1 = c.v(.x1, x1); y1 = c.v(.y1, y1); rot = c.v(.rot, 0)
        feather = c.v(.feather, feather); lo = c.v(.lo, 60); hi = c.v(.hi, 100); color = c.o(.color); tol = c.v(.tol, 30)
        strokes = c.v(.strokes, []); raster = c.o(.raster)
    }
}

enum LocalKey: String, CaseIterable, Codable {
    case temperature, tint, exposure, contrast, highlights, shadows, whites, blacks, clarity, dehaze, saturation
    var label: String { self == .dehaze ? "Remover névoa" : (AdjustKey(rawValue: rawValue)?.label ?? rawValue) }
}

struct LocalMask: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "", on = true, amount = 100.0
    var adj: [String: Double] = [:]
    var parts: [MaskPart] = []
    var active: Bool { on && !parts.isEmpty && adj.values.contains { $0 != 0 } }
    subscript(_ k: LocalKey) -> Double {
        get { adj[k.rawValue] ?? 0 }
        set { adj[k.rawValue] = newValue == 0 ? nil : newValue }
    }
    static let effects: [(name: String, values: [LocalKey: Double])] = [
        ("Clarear", [.exposure: 35, .shadows: 20]),
        ("Escurecer", [.exposure: -35, .highlights: -20]),
        ("Céu dramático", [.exposure: -25, .highlights: -40, .contrast: 25, .dehaze: 30, .saturation: 15, .temperature: -8]),
        ("Destacar assunto", [.exposure: 15, .contrast: 15, .clarity: 25, .saturation: 12]),
        ("Suavizar", [.clarity: -45, .contrast: -10, .exposure: 5]),
        ("Aquecer", [.temperature: 35, .tint: 5]),
        ("Esfriar", [.temperature: -35]),
        ("Apagar o fundo", [.saturation: -55, .exposure: -15, .clarity: -20]),
        ("Luz dourada", [.temperature: 30, .exposure: 12, .highlights: -15, .saturation: 10]),
    ]
}
extension LocalMask {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(id: c.v(.id, UUID()), name: c.v(.name, ""), on: c.v(.on, true), amount: c.v(.amount, 100), adj: c.v(.adj, [:]), parts: c.v(.parts, []))
    }
}

// MARK: Geometria

/// Foto → espelho → giros de 90° → perspectiva → endireitar → recorte.
struct PhotoGeometry: Codable, Equatable {
    var mirror = false
    var turns = 0
    /// Graus, sentido horário.
    var angle = 0.0
    /// -100…100. Vertical + afina o alto; horizontal + afina a direita.
    var perspV = 0.0, perspH = 0.0
    /// Recorte normalizado no quadro já girado (90°).
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var aspect: String? = nil
    /// Tamanho final em pixels (Redimensionar).
    var resizeW: Int? = nil, resizeH: Int? = nil

    var isIdentity: Bool { self == PhotoGeometry() }
    func frame(_ s: CGSize) -> CGSize { turns % 2 == 0 ? s : CGSize(width: s.height, height: s.width) }
    /// Tamanho final para a foto de tamanho `s`.
    func output(_ s: CGSize) -> CGSize {
        if let w = resizeW, let h = resizeH, w > 0, h > 0 { return CGSize(width: w, height: h) }
        let f = frame(s)
        return CGSize(width: max(1, (f.width * crop.width).rounded()), height: max(1, (f.height * crop.height).rounded()))
    }

    mutating func rotate(right: Bool) {
        turns = (turns + (right ? 1 : 3)) % 4
        let c = crop
        crop = right ? CGRect(x: 1 - c.maxY, y: c.minX, width: c.height, height: c.width) : CGRect(x: c.minY, y: 1 - c.maxX, width: c.height, height: c.width)
        (perspV, perspH) = right ? (-perspH, perspV) : (perspH, -perspV)
        swap(&resizeW, &resizeH)
        aspect = nil
    }
    mutating func flip(horizontal: Bool) {
        mirror.toggle()
        turns = (horizontal ? (4 - turns) : (6 - turns)) % 4
        angle = -angle
        if horizontal { perspH = -perspH; crop.origin.x = 1 - crop.maxX } else { perspV = -perspV; crop.origin.y = 1 - crop.maxY }
    }

    /// Matriz 3×3 (por linhas): ponto normalizado do resultado → ponto normalizado da foto.
    func matrix(_ s: CGSize) -> [Double] {
        let f = frame(s), W = Double(f.width), H = Double(f.height)
        // resultado (0–1) → quadro centrado em pixels
        let c = crop
        let A = [Double(c.width) * W, 0, Double(c.minX) * W - W / 2, 0, Double(c.height) * H, Double(c.minY) * H - H / 2, 0, 0, 1]
        let a = -angle * .pi / 180, cs = cos(a), sn = sin(a)
        let R = [cs, -sn, 0, sn, cs, 0, 0, 0, 1]
        // perspectiva inversa: linhas que convergem são abertas
        let kv = perspV / 100 * 0.7, kh = perspH / 100 * 0.7
        let P: [Double] = [1, 0, 0, 0, 1, 0, -kh / W, kv / H, 1]
        // quadro centrado → normalizado
        let N = [1 / W, 0, 0.5, 0, 1 / H, 0.5, 0, 0, 1]
        // desfaz giros e espelho (coordenadas normalizadas)
        let T: [Double]
        switch turns % 4 {
        case 1: T = [0, 1, 0, -1, 0, 1, 0, 0, 1]
        case 2: T = [-1, 0, 1, 0, -1, 1, 0, 0, 1]
        case 3: T = [0, -1, 1, 1, 0, 0, 0, 0, 1]
        default: T = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        }
        let M: [Double] = mirror ? [-1, 0, 1, 0, 1, 0, 0, 0, 1] : [1, 0, 0, 0, 1, 0, 0, 0, 1]
        return Self.mul(M, Self.mul(T, Self.mul(N, Self.mul(P, Self.mul(R, A)))))
    }
    static func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        var o = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { o[i * 3 + j] += a[i * 3 + k] * b[k * 3 + j] } } }
        return o
    }
    static func apply(_ m: [Double], _ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = m[6] * x + m[7] * y + m[8]
        return CGPoint(x: (m[0] * x + m[1] * y + m[2]) / w, y: (m[3] * x + m[4] * y + m[5]) / w)
    }
    static func inverse(_ m: [Double]) -> [Double] {
        let a = m[0], b = m[1], c = m[2], d = m[3], e = m[4], f = m[5], g = m[6], h = m[7], i = m[8]
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(det) > 1e-18 else { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        let k = 1 / det
        return [(e * i - f * h) * k, (c * h - b * i) * k, (b * f - c * e) * k, (f * g - d * i) * k, (a * i - c * g) * k, (c * d - a * f) * k, (d * h - e * g) * k, (b * g - a * h) * k, (a * e - b * d) * k]
    }
    /// O recorte cabe inteiro na foto (sem cantos vazios)?
    func inside(_ s: CGSize) -> Bool {
        let m = matrix(s)
        for (x, y) in [(0.0, 0.0), (1, 0), (0, 1), (1, 1)] {
            let p = Self.apply(m, CGPoint(x: x, y: y)), w = m[6] * x + m[7] * y + m[8]
            if w <= 0 || p.x < -0.0005 || p.y < -0.0005 || p.x > 1.0005 || p.y > 1.0005 { return false }
        }
        return true
    }
    /// Encolhe o recorte em torno do centro até não sobrar canto vazio.
    mutating func constrain(_ s: CGSize) {
        crop.origin.x = max(0, min(1 - crop.width, crop.minX)); crop.origin.y = max(0, min(1 - crop.height, crop.minY))
        if inside(s) { return }
        let full = crop
        // O centro precisa estar dentro; senão aproxima do meio.
        for step in 0..<12 {
            let t = CGFloat(step) / 11
            let c = CGPoint(x: full.midX + (0.5 - full.midX) * t, y: full.midY + (0.5 - full.midY) * t)
            func set(_ k: CGFloat) { crop = CGRect(x: c.x - full.width * k / 2, y: c.y - full.height * k / 2, width: full.width * k, height: full.height * k) }
            set(0.05)
            guard inside(s) else { continue }
            var lo: CGFloat = 0.05, hi: CGFloat = 1
            for _ in 0..<22 { let m = (lo + hi) / 2; set(m); if inside(s) { lo = m } else { hi = m } }
            set(lo)
            return
        }
        crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    }
}
extension PhotoGeometry {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init()
        mirror = c.v(.mirror, false); turns = ((c.v(.turns, 0) % 4) + 4) % 4; angle = c.v(.angle, 0); perspV = c.v(.perspV, 0); perspH = c.v(.perspH, 0)
        crop = c.v(.crop, crop); aspect = c.o(.aspect); resizeW = c.o(.resizeW); resizeH = c.o(.resizeH)
    }
}

// MARK: Edições de pixels (remoções, retoques, céu, transparência)

struct PixelEdit: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        /// Remendo pronto (PNG com alfa) numa região.
        case patch
        /// Transparência (cinza: branco fica) com fundo opcional.
        case alpha
    }
    enum Backdrop: String, Codable, CaseIterable { case transparent, color, blur, gradient, image }
    var id = UUID()
    var kind: Kind
    /// Nome em português (chave de tradução).
    var name: String
    var on = true
    var amount = 1.0
    var file: String? = nil
    var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    // alpha
    var backdrop = Backdrop.transparent
    var color = "#ffffff"
    var image: String? = nil

    init(_ kind: Kind, _ name: String, file: String? = nil, rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        self.kind = kind; self.name = name; self.file = file; self.rect = rect
    }
}
extension PixelEdit {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Kind.self, forKey: .kind), c.v(.name, ""), file: c.o(.file), rect: c.v(.rect, CGRect(x: 0, y: 0, width: 1, height: 1)))
        id = c.v(.id, UUID()); on = c.v(.on, true); amount = c.v(.amount, 1)
        backdrop = c.v(.backdrop, .transparent); color = c.v(.color, "#ffffff"); image = c.o(.image)
    }
}

// MARK: Conjunto

struct DevelopSettings: Codable, Equatable {
    /// Ajustes básicos por nome (os mesmos do desktop); zero não é guardado.
    var adjust: [String: Double] = [:]
    /// Filtro (id de PhotoFilters); nil = nenhum.
    var filterID: String? = nil
    var filterStrength = 100.0
    var comicLines = 50.0, comicDots = 50.0

    var pc = ParametricCurve()
    var curveRGB = Self.ident, curveR = Self.ident, curveG = Self.ident, curveB = Self.ident
    var hslHue = Self.zeros, hslSat = Self.zeros, hslLum = Self.zeros
    var bwOn = false, bwMix = Self.bwDefault
    var grade = ColorGrade()
    var texture = 0.0, dehaze = 0.0
    var sharpRadius = 10.0, sharpDetail = 25.0, sharpMask = 0.0
    var nrLum = 0.0, nrColor = 0.0
    var grainSize = 25.0, grainRough = 50.0
    var vig: VignetteConfig? = nil
    var lens: LensSettings? = nil
    var masks: [LocalMask] = []

    var raw: RawSettings? = nil
    var geometry = PhotoGeometry()
    var edits: [PixelEdit] = []

    static let ident = [CurvePoint(0, 0), CurvePoint(1, 1)]
    static let zeros = [Double](repeating: 0, count: 8)
    static let bwDefault: [Double] = [-10, 0, 20, -20, -20, -30, -10, 10]

    init() {}

    subscript(_ k: AdjustKey) -> Double {
        get { adjust[k.rawValue] ?? 0 }
        set { adjust[k.rawValue] = newValue == 0 ? nil : newValue }
    }
    func curve(_ c: CurveChannel) -> [CurvePoint] { switch c { case .rgb: curveRGB; case .r: curveR; case .g: curveG; case .b: curveB } }
    mutating func setCurve(_ c: CurveChannel, _ p: [CurvePoint]) {
        switch c { case .rgb: curveRGB = p; case .r: curveR = p; case .g: curveG = p; case .b: curveB = p }
    }

    /// Só cor e luz: o que se copia de uma foto para outra (sem recorte nem remendos).
    var transferable: DevelopSettings {
        var d = self
        d.edits = []; d.geometry = PhotoGeometry(); d.raw = nil
        // Contornos feitos pela detecção pertencem à foto de origem.
        for i in d.masks.indices { d.masks[i].parts.removeAll { $0.raster != nil } }
        d.masks.removeAll { $0.parts.isEmpty }
        return d
    }
    /// Cola a revelação mantendo recorte, remendos e o ajuste cru desta foto.
    mutating func paste(_ other: DevelopSettings) {
        var d = other.transferable
        d.edits = edits; d.geometry = geometry; d.raw = raw
        self = d
    }

    // MARK: Nomes do desktop (assistente)

    /// Números aceitos por `set(key:value:)`, com os nomes do desktop.
    static let settableKeys: [String] = AdjustKey.allCases.map(\.rawValue) + extraKeys.map(\.0) + ["filterStrength", "lines", "dots", "straighten", "rotate"]
    private static let extraKeys: [(String, WritableKeyPath<DevelopSettings, Double>, ClosedRange<Double>)] = [
        ("texture", \.texture, -100...100), ("dehaze", \.dehaze, -100...100),
        ("sharpRadius", \.sharpRadius, 5...30), ("sharpDetail", \.sharpDetail, 0...100), ("sharpMask", \.sharpMask, 0...100),
        ("nrLum", \.nrLum, 0...100), ("nrColor", \.nrColor, 0...100), ("grainSize", \.grainSize, 0...100), ("grainRough", \.grainRough, 0...100),
        ("pc.highlights", \.pc.highlights, -100...100), ("pc.lights", \.pc.lights, -100...100), ("pc.darks", \.pc.darks, -100...100), ("pc.shadows", \.pc.shadows, -100...100),
        ("grade.blend", \.grade.blend, 0...100), ("grade.balance", \.grade.balance, -100...100),
    ]
    /// Ajusta um valor pelo nome usado no desktop. Também aceita `hsl.hue.0`…`hsl.lum.7`. Falso = nome desconhecido.
    @discardableResult
    mutating func set(key: String, value: Double) -> Bool {
        func c(_ r: ClosedRange<Double>) -> Double { min(r.upperBound, max(r.lowerBound, value.isFinite ? value : 0)) }
        if let k = AdjustKey(rawValue: key) { self[k] = c(k.range); return true }
        if let e = Self.extraKeys.first(where: { $0.0 == key }) { self[keyPath: e.1] = c(e.2); return true }
        switch key {
        case "filterStrength": filterStrength = c(0...100); return true
        case "lines": comicLines = c(0...100); return true
        case "dots": comicDots = c(0...100); return true
        case "straighten": geometry.angle = c(-45...45); return true
        case "rotate": for _ in 0..<((((Int(c(-360...360)) / 90) % 4) + 4) % 4) { geometry.rotate(right: true) }; return true
        default: break
        }
        let p = key.split(separator: ".")
        if p.count == 3, p[0] == "hsl", let i = Int(p[2]) ?? Self.bandIDs.firstIndex(of: String(p[2])), (0..<8).contains(i) {
            switch p[1] {
            case "hue": hslHue[i] = c(-100...100)
            case "sat": hslSat[i] = c(-100...100)
            case "lum": hslLum[i] = c(-100...100)
            default: return false
            }
            return true
        }
        return false
    }
    static let bandIDs = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
    static let bandNames = ["Vermelho", "Laranja", "Amarelo", "Verde", "Ciano", "Azul", "Roxo", "Magenta"]
    static let bandColors: [UInt32] = [0xff453a, 0xff9f0a, 0xffd60a, 0x30d158, 0x40c8e0, 0x0a84ff, 0x8e5cf7, 0xff2d92]
}
extension DevelopSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        adjust = c.v(.adjust, [:]); filterID = c.o(.filterID); filterStrength = c.v(.filterStrength, 100)
        comicLines = c.v(.comicLines, 50); comicDots = c.v(.comicDots, 50)
        pc = c.v(.pc, pc)
        curveRGB = Self.points(c.v(.curveRGB, Self.ident)); curveR = Self.points(c.v(.curveR, Self.ident)); curveG = Self.points(c.v(.curveG, Self.ident)); curveB = Self.points(c.v(.curveB, Self.ident))
        hslHue = Self.eight(c.v(.hslHue, Self.zeros), Self.zeros); hslSat = Self.eight(c.v(.hslSat, Self.zeros), Self.zeros); hslLum = Self.eight(c.v(.hslLum, Self.zeros), Self.zeros)
        bwOn = c.v(.bwOn, false); bwMix = Self.eight(c.v(.bwMix, Self.bwDefault), Self.bwDefault)
        grade = c.v(.grade, grade)
        texture = c.v(.texture, 0); dehaze = c.v(.dehaze, 0)
        sharpRadius = c.v(.sharpRadius, 10); sharpDetail = c.v(.sharpDetail, 25); sharpMask = c.v(.sharpMask, 0)
        nrLum = c.v(.nrLum, 0); nrColor = c.v(.nrColor, 0); grainSize = c.v(.grainSize, 25); grainRough = c.v(.grainRough, 50)
        vig = c.o(.vig); lens = c.o(.lens); masks = c.v(.masks, []); raw = c.o(.raw); geometry = c.v(.geometry, PhotoGeometry()); edits = c.v(.edits, [])
    }
    private static func eight(_ a: [Double], _ d: [Double]) -> [Double] { a.count == 8 ? a : d }
    private static func points(_ a: [CurvePoint]) -> [CurvePoint] { a.count >= 2 ? a : ident }
}

// MARK: Predefinições da Revelação

struct DevelopPreset: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var settings: DevelopSettings

    /// Mistura a predefinição (k de 0 a 2) sobre `base`, só nos campos que ela define.
    func applied(to base: DevelopSettings, k: Double) -> DevelopSettings {
        var o = base
        let p = settings, z = DevelopSettings()
        func lerp(_ c: [CurvePoint]) -> [CurvePoint] { c.map { CurvePoint($0.x, min(1, max(0, $0.x + ($0.y - $0.x) * k))) } }
        for (key, v) in p.adjust { o.adjust[key] = max(-100, min(100, (v * k).rounded())) }
        if p.pc != z.pc { o.pc = p.pc; o.pc.highlights *= k; o.pc.lights *= k; o.pc.darks *= k; o.pc.shadows *= k }
        for c in CurveChannel.allCases where p.curve(c) != z.curve(c) { o.setCurve(c, lerp(p.curve(c))) }
        if p.hslHue != z.hslHue || p.hslSat != z.hslSat || p.hslLum != z.hslLum {
            o.hslHue = p.hslHue.map { $0 * k }; o.hslSat = p.hslSat.map { $0 * k }; o.hslLum = p.hslLum.map { $0 * k }
        }
        if p.bwOn { o.bwOn = k > 0.15; o.bwMix = p.bwMix }
        if p.grade != z.grade {
            o.grade = p.grade
            for path in [\ColorGrade.shadows, \.mids, \.highs, \.global] { o.grade[keyPath: path].s = min(100, p.grade[keyPath: path].s * k); o.grade[keyPath: path].l *= k }
        }
        if p.texture != 0 { o.texture = p.texture * k }
        if p.dehaze != 0 { o.dehaze = p.dehaze * k }
        return o
    }

    private static func make(_ id: String, _ name: String, _ a: [AdjustKey: Double], _ change: (inout DevelopSettings) -> Void = { _ in }) -> DevelopPreset {
        var d = DevelopSettings()
        for (k, v) in a { d[k] = v }
        change(&d)
        return DevelopPreset(id: id, name: name, settings: d)
    }
    private static func g(_ h: Double, _ s: Double) -> GradeRegion { GradeRegion(h: h, s: s) }
    private static func pts(_ v: [(Double, Double)]) -> [CurvePoint] { v.map { CurvePoint($0.0, $0.1) } }

    static let builtin: [DevelopPreset] = [
        make("golden_hour", "Hora dourada", [.temperature: 24, .tint: 6, .vibrance: 18, .highlights: -18, .shadows: 16]) { $0.grade.highs = g(42, 30); $0.grade.shadows = g(25, 12) },
        make("teal_orange", "Azul e laranja", [.contrast: 14, .vibrance: 10]) {
            $0.grade.shadows = g(190, 38); $0.grade.highs = g(32, 34); $0.grade.balance = -10
            $0.hslHue = [0, -8, 0, 0, 8, -6, 0, 0]; $0.hslSat = [0, 14, 0, -24, 10, 12, 0, 0]
        },
        make("faded_matte", "Fosco desbotado", [.contrast: -14, .saturation: -10]) { $0.curveRGB = pts([(0, 0.1), (0.25, 0.27), (0.75, 0.76), (1, 0.95)]) },
        make("crisp_landscape", "Paisagem nítida", [.contrast: 12, .highlights: -30, .shadows: 24, .vibrance: 22, .clarity: 18]) {
            $0.dehaze = 14; $0.texture = 16; $0.hslSat = [0, 6, 10, 14, 10, 18, 0, 0]; $0.hslLum = [0, 0, 0, -8, 0, -14, 0, 0]
        },
        make("soft_portrait", "Retrato suave", [.exposure: 6, .contrast: -6, .clarity: -18, .vibrance: 6]) { $0.texture = -24; $0.hslLum = [6, 10, 4, 0, 0, 0, 0, 0]; $0.hslSat = [-4, -8, 0, 0, 0, 0, 0, 0] },
        make("moody", "Sombrio", [.exposure: -10, .contrast: 18, .highlights: -40, .shadows: -6, .saturation: -18]) { $0.grade.shadows = g(215, 22); $0.grade.mids = g(200, 8); $0.pc.darks = -16; $0.pc.shadows = 10 },
        make("bright_airy", "Claro e leve", [.exposure: 22, .contrast: -10, .highlights: -24, .shadows: 30, .whites: 10, .vibrance: 8]) { $0.pc.lights = 10; $0.pc.darks = 8 },
        make("cinematic", "Cinematográfico", [.contrast: 20, .highlights: -26, .saturation: -10]) {
            $0.grade.shadows = g(185, 30); $0.grade.highs = g(38, 26); $0.pc.highlights = -10; $0.pc.shadows = 8; $0.curveRGB = pts([(0, 0.04), (0.5, 0.5), (1, 0.96)])
        },
        make("selenium", "Viragem selênio", [.contrast: 20]) { $0.bwOn = true; $0.grade.shadows = g(270, 16); $0.grade.highs = g(40, 8) },
        make("sepia_print", "Cópia sépia", [.contrast: 10]) { $0.bwOn = true; $0.bwMix = [10, 20, 20, -10, -20, -20, 0, 10]; $0.grade.global = g(35, 32); $0.grade.shadows = g(25, 18) },
        make("hc_bw", "P&B de alto contraste", [.contrast: 40, .clarity: 24, .whites: 14, .blacks: -18]) { $0.bwOn = true; $0.bwMix = [20, 10, 30, -20, -30, -50, -10, 10]; $0.texture = 18 },
        make("soft_bw", "P&B suave", [.contrast: -12, .highlights: -20, .shadows: 20]) { $0.bwOn = true; $0.bwMix = [0, 10, 10, 0, 0, -10, 0, 0]; $0.curveRGB = pts([(0, 0.06), (1, 0.96)]) },
        make("urban", "Urbano", [.contrast: 24, .clarity: 30, .vibrance: -10, .saturation: -16]) { $0.texture = 20; $0.dehaze = 10; $0.grade.shadows = g(200, 14) },
        make("autumn", "Outono", [.temperature: 16, .vibrance: 14]) { $0.hslHue = [0, -10, -16, -40, 0, 0, 0, 0]; $0.hslSat = [10, 24, 18, -10, 0, -14, 0, 0] },
        make("vivid_food", "Comida vibrante", [.exposure: 6, .contrast: 10, .vibrance: 26, .clarity: 10]) { $0.texture = 12; $0.hslSat = [16, 18, 12, 8, 0, 0, 0, 0] },
        make("night_city", "Cidade à noite", [.highlights: -30, .shadows: 20, .temperature: -16, .vibrance: 18]) { $0.dehaze = 12; $0.grade.shadows = g(230, 26); $0.grade.highs = g(30, 20) },
        make("pastel_dream", "Sonho pastel", [.exposure: 10, .contrast: -20, .saturation: -12]) { $0.curveRGB = pts([(0, 0.12), (1, 0.97)]); $0.grade.shadows = g(280, 16); $0.grade.highs = g(330, 14) },
        make("cross_process", "Processo cruzado", [.contrast: 16, .saturation: 10]) {
            $0.curveR = pts([(0, 0), (0.25, 0.2), (0.75, 0.82), (1, 1)]); $0.curveG = pts([(0, 0), (0.3, 0.27), (0.7, 0.76), (1, 1)]); $0.curveB = pts([(0, 0.12), (1, 0.86)])
        },
    ]
}

/// Balanços de branco prontos (temperatura, matiz).
let developWhiteBalances: [(name: String, t: Double, i: Double)] = [
    ("Como foi feita", 0, 0), ("Luz do dia", 6, 2), ("Nublado", 16, 4), ("Sombra", 26, 6), ("Tungstênio", -46, 6), ("Fluorescente", -24, 22), ("Flash", 10, 0),
]
