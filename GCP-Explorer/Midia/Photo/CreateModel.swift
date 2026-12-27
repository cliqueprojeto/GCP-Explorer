import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Camada sobre a foto. Posição (centro) e tamanho são frações da imagem; espessuras, letras e
/// raios são milésimos do menor lado ("u"), então a camada é idêntica em qualquer resolução.
struct PhotoLayer: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case text, rect, ellipse, line, arrow, pen, highlighter, counter, blur, pixelate, spotlight, sticker, image, balloon
        var title: String {
            switch self {
            case .text: "Texto"
            case .rect: "Retângulo"
            case .ellipse: "Elipse"
            case .line: "Linha"
            case .arrow: "Seta"
            case .pen: "Caneta"
            case .highlighter: "Marca-texto"
            case .counter: "Numeração"
            case .blur: "Desfocar"
            case .pixelate: "Pixelizar"
            case .spotlight: "Destaque"
            case .sticker: "Figurinha"
            case .image: "Imagem"
            case .balloon: "Balões"
            }
        }
        var icon: String {
            switch self {
            case .text: "textformat"
            case .rect: "rectangle"
            case .ellipse: "circle"
            case .line: "line.diagonal"
            case .arrow: "arrow.up.right"
            case .pen: "pencil.tip"
            case .highlighter: "highlighter"
            case .counter: "1.circle"
            case .blur: "drop"
            case .pixelate: "squareshape.split.3x3"
            case .spotlight: "eye"
            case .sticker: "face.smiling"
            case .image: "photo"
            case .balloon: "bubble.left"
            }
        }
        var isLine: Bool { self == .line || self == .arrow }
        var isStroke: Bool { self == .pen || self == .highlighter }
        var isEffect: Bool { self == .blur || self == .pixelate || self == .spotlight }
    }

    var id = UUID()
    var kind: Kind = .text
    var name = ""
    var x = 0.5, y = 0.5, w = 0.3, h = 0.2
    /// Graus, sentido horário.
    var rotation = 0.0
    var opacity = 1.0
    var hidden = false, locked = false, flipH = false, flipV = false
    var blend: LayerBlend = .normal
    var color = "#ff3b30"
    var lineWidth = 8.0
    var style = LayerStyle()
    var anim: LayerAnimation?
    var text = LayerText()
    var shape = LayerShape()
    /// Traços: pontos na caixa local (0…1). Linhas e setas: dois pontos.
    var points: [LayerPoint] = []
    var tip: BrushTip = .round
    var hardness = 0.75, flow = 1.0, tipAngle = 35.0
    var sticker: LayerSticker?
    var asset: String?
    var adjust = LayerAdjust()
    /// Desfocar/pixelizar: intensidade em u; destaque: escurecimento 0…100.
    var strength = 14.0
    var round = false
    var balloon = LayerBalloon()

    init(kind: Kind = .text) { self.kind = kind }

    var title: String {
        if !name.isEmpty { return name }
        switch kind {
        case .text:
            let first = text.string.split(separator: "\n").first.map { String($0.prefix(40)) } ?? ""
            return first.isEmpty ? L(kind.title) : first
        case .counter: return "\(L(kind.title)) \(text.string)"
        case .sticker: return sticker?.label ?? L(kind.title)
        default: return L(kind.title)
        }
    }
    var animated: Bool { !hidden && anim != nil && !kind.isEffect }
    /// Uma foto ou figurinha não estica: os cantos mantêm a proporção.
    var keepsAspect: Bool { kind == .text || kind == .image || kind == .sticker || kind == .counter }
}

struct LayerPoint: Codable, Equatable { var x = 0.0, y = 0.0, p = 1.0 }

struct LayerStyle: Codable, Equatable {
    var shadow = false
    var shadowColor = "#0000006b"
    /// u; nil = proporcional à espessura do traço.
    var shadowSize: Double?
    var glow: String?
    var glowSize = 18.0
    var outline: String?
    var outlineWidth = 4.0
    /// Relevo (0 = desligado), em u.
    var bevel = 0.0
    var needsSprite: Bool { glow != nil || outline != nil || bevel > 0 }
}

struct LayerAdjust: Codable, Equatable, Hashable {
    /// −100…100 (blur 0…100, hue −180…180)
    var brightness = 0.0, contrast = 0.0, saturation = 0.0, hue = 0.0, blur = 0.0
    var isIdentity: Bool { self == LayerAdjust() }
}

struct LayerText: Codable, Equatable {
    enum Align: String, Codable, CaseIterable { case left, center, right }
    struct Burst: Codable, Equatable { var fill = "#ffd60a", stroke = "#111111" }
    var string = ""
    var font = "sans"
    var size = 60.0
    var bold = false, italic = false
    var align: Align = .center
    var upper = false
    var spacing = 0.0
    var lineHeight = 1.25
    /// Largura máxima (fração da imagem) antes de quebrar; 0 = só nas quebras digitadas.
    var maxWidth = 0.92
    var outline: String?
    var outlineWidth = 0.125
    var background: String?
    var backgroundRadius = 0.25
    var frame: String?
    var gradient: [String]?
    var extrude = 0.0
    var extrudeColor = "#111111"
    var skew = 0.0
    var glow: String?
    var burst: Burst?
    /// Arco: −100 (para baixo) … 100 (para cima).
    var curve = 0.0
    var shown: String { upper ? string.uppercased() : string }
}

struct LayerShape: Codable, Equatable {
    enum Arrow: String, Codable, CaseIterable {
        case tapered, block, line
        var title: String { self == .tapered ? "Afilada" : self == .block ? "Bloco" : "Linha" }
    }
    var fill: String?
    var radius = 0.0
    var dash = false
    var gloss = false
    var edge: String?
    var edgeWidth: Double?
    var arrow: Arrow = .tapered
    var openHead = false, both = false, curve = false
}

struct LayerBalloon: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case speech, thought, shout, whisper, caption, electric, round, scream
        var title: String {
            switch self {
            case .speech: "Fala"
            case .thought: "Pensamento"
            case .shout: "Grito"
            case .whisper: "Sussurro"
            case .caption: "Recordatório"
            case .electric: "Rádio/robô"
            case .round: "Arredondado"
            case .scream: "Berro"
            }
        }
    }
    var kind: Kind = .speech
    var fill = "#ffffff", stroke = "#111111"
    var strokeWidth = 4.0
    var tail = true
    /// Ponta do rabicho em relação ao centro, em frações da caixa (gira e escala com o balão).
    var tailX = 0.18, tailY = 0.95
}

enum LayerSticker: Codable, Equatable {
    case emoji(String)
    case symbol(String)
    /// Coleção própria: categoria e id de CreateStickerData.
    case vector(cat: String, id: String)
    case icon(String)
    case badge(LayerBadge)
    var label: String {
        switch self {
        case .emoji(let s), .symbol(let s): s
        case .vector(let cat, let id): StickerCatalog.shared.vectorName(cat, id)
        case .icon(let id): StickerCatalog.shared.iconName(id)
        case .badge(let b): b.text
        }
    }
}
struct LayerBadge: Codable, Equatable, Hashable {
    var shape = "pill", text = "PROMOÇÃO", bg = "#ff3b5c", fg = "#ffffff"
}

enum LayerBlend: String, Codable, CaseIterable {
    case normal, multiply, screen, overlay, darken, lighten
    case colorDodge = "color-dodge", colorBurn = "color-burn", hardLight = "hard-light", softLight = "soft-light"
    case difference, exclusion, hue, saturation, color, luminosity
    var cg: CGBlendMode {
        switch self {
        case .normal: .normal
        case .multiply: .multiply
        case .screen: .screen
        case .overlay: .overlay
        case .darken: .darken
        case .lighten: .lighten
        case .colorDodge: .colorDodge
        case .colorBurn: .colorBurn
        case .hardLight: .hardLight
        case .softLight: .softLight
        case .difference: .difference
        case .exclusion: .exclusion
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        }
    }
    var title: String {
        switch self {
        case .normal: "Normal"
        case .multiply: "Multiplicar"
        case .screen: "Tela"
        case .overlay: "Sobrepor"
        case .darken: "Escurecer"
        case .lighten: "Clarear"
        case .colorDodge: "Subexposição de cor"
        case .colorBurn: "Superexposição de cor"
        case .hardLight: "Luz direta"
        case .softLight: "Luz suave"
        case .difference: "Diferença"
        case .exclusion: "Exclusão"
        case .hue: "Matiz"
        case .saturation: "Saturação"
        case .color: "Cor"
        case .luminosity: "Luminosidade"
        }
    }
}

// MARK: - Atalhos de criação (também usados pela assistente de IA)

extension PhotoLayer {
    /// Texto com centro em x,y (0…1); `size` em milésimos do menor lado (60 ≈ título médio).
    static func text(_ string: String, x: Double = 0.5, y: Double = 0.5, size: Double = 60, color: String = "#ffffff") -> PhotoLayer {
        var l = PhotoLayer(kind: .text)
        l.x = x; l.y = y; l.color = color
        l.text.string = string; l.text.size = size; l.text.bold = true
        l.style.shadow = true
        return l
    }
    /// Forma na caixa de centro x,y e tamanho w,h (frações). Linhas e setas vão do canto superior esquerdo ao inferior direito;
    /// use `.line(from:to:)` para escolher as pontas.
    static func shape(kind: Kind, x: Double = 0.5, y: Double = 0.5, w: Double = 0.4, h: Double = 0.3, color: String = "#ff3b30", fill: String? = nil, lineWidth: Double = 8) -> PhotoLayer {
        var l = PhotoLayer(kind: kind)
        l.x = x; l.y = y; l.w = w; l.h = h; l.color = color; l.lineWidth = lineWidth
        l.shape.fill = fill
        if kind.isLine { l.points = [LayerPoint(x: 0, y: 0), LayerPoint(x: 1, y: 1)] }
        if kind == .text || kind == .counter { l.text.string = "1"; l.text.bold = true }
        if kind == .spotlight { l.strength = 55 }
        return l
    }
    static func line(_ kind: Kind = .arrow, from a: CGPoint, to b: CGPoint, color: String = "#ff3b30", lineWidth: Double = 10) -> PhotoLayer {
        var l = PhotoLayer(kind: kind.isLine ? kind : .arrow)
        l.color = color; l.lineWidth = lineWidth
        l.setAbsolute([(a, 1), (b, 1)])
        return l
    }
    static func balloon(_ kind: LayerBalloon.Kind = .speech, text: String? = nil, x: Double = 0.5, y: Double = 0.4, canvas: CGSize) -> PhotoLayer {
        var l = PhotoLayer(kind: .balloon)
        let u = max(1, min(canvas.width, canvas.height)) / 1000
        let bw = 340.0, bh = kind == .caption ? bw * 0.32 : bw * 0.62
        l.x = x; l.y = y
        l.w = bw * u / max(1, canvas.width); l.h = bh * u / max(1, canvas.height)
        l.color = "#111111"
        l.balloon.kind = kind
        l.balloon.strokeWidth = 4
        l.balloon.tail = kind != .caption
        if kind == .caption { l.balloon.fill = "#fff3b0" }
        l.text.string = text ?? defaultBalloonText(kind)
        l.text.font = kind == .shout || kind == .scream ? "comicbold" : kind == .electric ? "poster" : "letter"
        l.text.bold = true
        l.text.size = (kind == .caption ? 26 : 31) * (kind == .shout || kind == .scream ? 1.1 : 1)
        l.text.upper = kind != .caption && kind != .whisper
        l.text.lineHeight = 1.15
        l.text.align = kind == .caption ? .left : .center
        return l
    }
    private static func defaultBalloonText(_ k: LayerBalloon.Kind) -> String {
        switch k {
        case .caption: L("Enquanto isso…")
        case .shout, .scream: L("Cuidado!")
        case .thought: L("Hmm…")
        default: L("Olá!")
        }
    }
    /// Figurinha com largura `w` (fração do menor lado).
    static func sticker(_ s: LayerSticker, x: Double = 0.5, y: Double = 0.5, size: Double = 0.24, color: String = "#ff3b30", canvas: CGSize) -> PhotoLayer {
        var l = PhotoLayer(kind: .sticker)
        l.sticker = s; l.color = color; l.x = x; l.y = y
        l.fit(aspect: StickerCatalog.shared.aspect(s), width: size * min(canvas.width, canvas.height), canvas: canvas)
        return l
    }
    /// Imagem já guardada em LayerAssets, cabendo em `size` da imagem.
    static func image(_ asset: String, pixels: CGSize, x: Double = 0.5, y: Double = 0.5, size: Double = 0.8, canvas: CGSize) -> PhotoLayer {
        var l = PhotoLayer(kind: .image)
        l.asset = asset; l.x = x; l.y = y
        let k = min(canvas.width * size / max(1, pixels.width), canvas.height * size / max(1, pixels.height))
        l.w = pixels.width * k / max(1, canvas.width); l.h = pixels.height * k / max(1, canvas.height)
        return l
    }
    mutating func fit(aspect: CGFloat, width: CGFloat, canvas: CGSize) {
        w = width / max(1, canvas.width); h = width / max(0.05, aspect) / max(1, canvas.height)
    }
}

// MARK: - Geometria

extension PhotoLayer {
    /// Caixa sem rotação, em pixels do `canvas` (textos medem o próprio conteúdo).
    func box(in canvas: CGSize) -> CGRect {
        var s = CGSize(width: w * canvas.width, height: h * canvas.height)
        let u = min(canvas.width, canvas.height) / 1000
        if kind == .text { s = TextLayout(self, canvas: canvas).size }
        else if kind == .counter { let d = max(s.width, s.height); s = CGSize(width: d, height: d) }
        else if kind.isLine || kind.isStroke { s.width = max(s.width, u); s.height = max(s.height, u) }
        return CGRect(x: x * canvas.width - s.width / 2, y: y * canvas.height - s.height / 2, width: s.width, height: s.height)
    }
    func center(in canvas: CGSize) -> CGPoint { CGPoint(x: x * canvas.width, y: y * canvas.height) }

    /// Ponto da imagem → espaço da camada sem rotação.
    func unrotate(_ p: CGPoint, in canvas: CGSize) -> CGPoint {
        p.rotated(around: center(in: canvas), degrees: -rotation)
    }
    /// Pontos absolutos (frações da imagem) já com a rotação aplicada.
    func absolutePoints(in canvas: CGSize) -> [CGPoint] {
        let b = CGRect(x: x * canvas.width - w * canvas.width / 2, y: y * canvas.height - h * canvas.height / 2, width: w * canvas.width, height: h * canvas.height)
        let c = center(in: canvas)
        return points.map {
            var q = CGPoint(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height)
            if flipH { q.x = 2 * c.x - q.x }
            if flipV { q.y = 2 * c.y - q.y }
            q = q.rotated(around: c, degrees: rotation)
            return CGPoint(x: q.x / canvas.width, y: q.y / canvas.height)
        }
    }
    /// Redefine a caixa a partir de pontos absolutos (frações), zerando a rotação.
    mutating func setAbsolute(_ pts: [(CGPoint, Double)]) {
        guard let first = pts.first?.0 else { return }
        var r = CGRect(origin: first, size: .zero)
        for (p, _) in pts { r = r.union(CGRect(origin: p, size: .zero)) }
        rotation = 0; flipH = false; flipV = false
        x = r.midX; y = r.midY; w = r.width; h = r.height
        points = pts.map { p, k in
            LayerPoint(x: r.width > 1e-9 ? (p.x - r.minX) / r.width : 0.5, y: r.height > 1e-9 ? (p.y - r.minY) / r.height : 0.5, p: k)
        }
    }

    func hit(_ p: CGPoint, in canvas: CGSize, tolerance t: CGFloat) -> Bool {
        if hidden || locked { return false }
        let u = min(canvas.width, canvas.height) / 1000
        if kind.isStroke || kind.isLine {
            let pts = absolutePoints(in: canvas).map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
            let reach = t + lineWidth * u * (kind == .arrow && shape.arrow != .line ? 1.6 : 0.6)
            if pts.count == 1 { return p.distance(pts[0]) <= reach }
            for i in 1..<max(1, pts.count) where p.distance(toSegment: pts[i - 1], pts[i]) <= reach { return true }
            return false
        }
        let q = unrotate(p, in: canvas), b = box(in: canvas)
        guard b.insetBy(dx: -t, dy: -t).contains(q) else { return false }
        if (kind == .rect || kind == .ellipse), shape.fill == nil {
            let e = t + lineWidth * u
            if kind == .rect { return b.width < e * 2.5 || b.height < e * 2.5 || !b.insetBy(dx: e, dy: e).contains(q) }
            let d = hypot((q.x - b.midX) / max(1, b.width / 2), (q.y - b.midY) / max(1, b.height / 2))
            return abs(d - 1) * min(b.width, b.height) / 2 <= e
        }
        return true
    }

    /// Reposiciona tudo ao mudar a página (colagens).
    mutating func duplicateOffset() { x = min(1, x + 0.03); y = min(1, y + 0.03) }
    func duplicated() -> PhotoLayer {
        var c = self
        c.id = UUID(); c.duplicateOffset(); c.locked = false
        if !name.isEmpty { c.name = "\(name) \(L("(cópia)"))" }
        return c
    }
}

extension CGPoint {
    func distance(_ o: CGPoint) -> CGFloat { hypot(x - o.x, y - o.y) }
    func rotated(around c: CGPoint, degrees: Double) -> CGPoint {
        if degrees == 0 { return self }
        let a = degrees * .pi / 180, dx = x - c.x, dy = y - c.y
        return CGPoint(x: c.x + dx * cos(a) - dy * sin(a), y: c.y + dx * sin(a) + dy * cos(a))
    }
    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        let t = l > 0 ? max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / l)) : 0
        return hypot(x - a.x - t * dx, y - a.y - t * dy)
    }
}

/// Sorteio reproduzível (o mesmo do desktop: mulberry32).
struct SeededRandom {
    private var a: UInt32
    init(_ seed: UInt32) { a = seed }
    init(_ id: UUID) {
        a = id.uuidString.utf8.reduce(7) { ($0 &* 31) &+ UInt32($1) }
    }
    mutating func next() -> Double {
        a = a &+ 0x6d2b79f5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4294967296
    }
}

// MARK: - Cores

enum LayerColor {
    static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static func rgba(_ css: String) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let s = css.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("rgb"), let i = s.firstIndex(of: "("), let j = s.lastIndex(of: ")") {
            let v = s[s.index(after: i)..<j].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if v.count >= 3 { return (v[0] / 255, v[1] / 255, v[2] / 255, v.count > 3 ? v[3] : 1) }
        }
        var hex = String(s.drop { $0 == "#" })
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard let v = UInt64(hex, radix: 16) else { return (0, 0, 0, 1) }
        if hex.count == 8 { return (CGFloat(v >> 24 & 255) / 255, CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255) }
        return (CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255, 1)
    }
    static func cg(_ css: String, alpha: CGFloat = 1) -> CGColor {
        let c = rgba(css)
        return CGColor(colorSpace: space, components: [c.r, c.g, c.b, c.a * alpha]) ?? CGColor(gray: 0, alpha: 1)
    }
    static func lighter(_ css: String, _ k: CGFloat) -> CGColor {
        let c = rgba(css)
        return CGColor(colorSpace: space, components: [c.r + (1 - c.r) * k, c.g + (1 - c.g) * k, c.b + (1 - c.b) * k, c.a]) ?? cg(css)
    }
    /// Contraste WCAG entre duas cores.
    static func contrast(_ a: String, _ b: String) -> Double {
        func lum(_ s: String) -> Double {
            let c = rgba(s)
            func f(_ v: CGFloat) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
        }
        let x = lum(a), y = lum(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

// MARK: - Imagens das camadas

/// PNG/JPEG das camadas de imagem e figurinhas próprias, guardados pelo conteúdo; o estado da foto só leva o nome.
enum LayerAssets {
    static let folder: URL = {
        let u = URL.applicationSupportDirectory.appendingPathComponent("MediaLibrary/LayerAssets", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static let cache: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 300 << 20; return c }()

    static func url(_ id: String) -> URL { folder.appendingPathComponent((id as NSString).lastPathComponent) }
    static func image(_ id: String) -> CGImage? {
        if let hit = cache.object(forKey: id as NSString) { return hit }
        guard let src = CGImageSourceCreateWithURL(url(id) as CFURL, nil), let im = thumbnail(src, max: 4096) else { return nil }
        cache.setObject(im, forKey: id as NSString, cost: im.bytesPerRow * im.height)
        return im
    }
    static func store(_ data: Data, ext: String) throws -> String {
        let id = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() + "." + ext
        let u = url(id)
        if !FileManager.default.fileExists(atPath: u.path) { try data.write(to: u, options: .atomic) }
        return id
    }
    static func store(_ image: CGImage) throws -> String {
        let id = try store(CreateImageIO.data(image, type: .png), ext: "png")
        cache.setObject(image, forKey: id as NSString, cost: image.bytesPerRow * image.height)
        return id
    }
    /// Importa uma imagem qualquer: já na orientação certa e com até 4096 px.
    static func importImage(_ data: Data) throws -> (id: String, size: CGSize) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let im = thumbnail(src, max: 4096) else { throw MediaFailure.noImage }
        return (try store(im), CGSize(width: im.width, height: im.height))
    }
    static func importImage(_ url: URL) throws -> (id: String, size: CGSize) {
        guard let im = CreateImageIO.load(url, max: 4096) else { throw MediaFailure.noImage }
        return (try store(im), CGSize(width: im.width, height: im.height))
    }
    static func thumbnail(_ src: CGImageSource, max: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                     kCGImageSourceThumbnailMaxPixelSize: max, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

enum CreateImageIO {
    static func load(_ url: URL, max: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return LayerAssets.thumbnail(src, max: max)
    }
    static func data(_ image: CGImage, type: UTType, quality: Double = 0.93, dpi: Double? = nil) throws -> Data {
        let out = NSMutableData()
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let dpi { props[kCGImagePropertyDPIWidth] = dpi; props[kCGImagePropertyDPIHeight] = dpi }
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { throw MediaFailure.noExport }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw MediaFailure.noExport }
        return out as Data
    }
    static func context(_ w: Int, _ h: Int, opaque: Bool = false) -> CGContext? {
        CGContext(data: nil, width: Swift.max(1, w), height: Swift.max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: LayerColor.space,
                  bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)
    }
    /// Contexto com origem no canto superior esquerdo, como na tela.
    static func canvas(_ w: Int, _ h: Int, opaque: Bool = false) -> CGContext? {
        guard let c = context(w, h, opaque: opaque) else { return nil }
        c.translateBy(x: 0, y: CGFloat(c.height)); c.scaleBy(x: 1, y: -1)
        c.interpolationQuality = .high
        return c
    }
    static func scaled(_ im: CGImage, max side: CGFloat) -> CGImage {
        let k = min(1, side / CGFloat(Swift.max(im.width, im.height)))
        if k >= 1 { return im }
        let w = Int((CGFloat(im.width) * k).rounded()), h = Int((CGFloat(im.height) * k).rounded())
        guard let c = context(w, h) else { return im }
        c.interpolationQuality = .high
        c.draw(im, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
        return c.makeImage() ?? im
    }
    static func onBackground(_ im: CGImage, _ color: String) -> CGImage {
        guard let c = context(im.width, im.height, opaque: true) else { return im }
        let r = CGRect(x: 0, y: 0, width: im.width, height: im.height)
        c.setFillColor(LayerColor.cg(color)); c.fill(r); c.draw(im, in: r)
        return c.makeImage() ?? im
    }
    /// Pasta temporária própria para um arquivo com nome legível.
    static func temp(_ name: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "-")
        return d.appendingPathComponent(clean.isEmpty ? "imagem" : clean)
    }
    static func stamp() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HH-mm"
        return f.string(from: Date())
    }
}

extension CGContext {
    /// Desenha uma imagem em pé num contexto com origem em cima.
    func drawUpright(_ im: CGImage, in r: CGRect) {
        saveGState()
        translateBy(x: r.minX, y: r.maxY); scaleBy(x: 1, y: -1)
        draw(im, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        restoreGState()
    }
    var pixelScale: CGFloat { let m = ctm; return max(1e-6, hypot(m.a, m.b)) }
    /// Sombra em unidades do desenho atual; dy positivo = para baixo (o CG ignora a CTM).
    func canvasShadow(dx: CGFloat, dy: CGFloat, blur: CGFloat, color: CGColor) {
        let k = pixelScale
        setShadow(offset: CGSize(width: dx * k, height: -dy * k), blur: blur * k, color: color)
    }
    func noShadow() { setShadow(offset: .zero, blur: 0, color: nil) }
}
