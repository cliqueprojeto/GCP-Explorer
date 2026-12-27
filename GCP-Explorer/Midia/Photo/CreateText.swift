import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Fontes do desktop (arquivos em Resources/Fonts) mais as do sistema ("ios:Família").
enum LayerFont {
    struct Option: Identifiable { let id: String, title: String }
    static let options: [Option] = [
        ("sans", "Sem serifa"), ("mono", "Monoespaçada"), ("serif", "Com serifa"), ("display", "Impacto"), ("hand", "À mão"),
        ("comic", "Quadrinhos"), ("comicbold", "Quadrinhos pesado"), ("letter", "Letreiramento"), ("impact", "Impacto condensada"),
        ("poster", "Cartaz"), ("marker", "Marcador"), ("script", "Cursiva"), ("elegant", "Elegante com serifa"),
    ].map { Option(id: $0.0, title: $0.1) }
    static func title(_ id: String) -> String {
        id.hasPrefix("ios:") ? String(id.dropFirst(4)) : L(options.first { $0.id == id }?.title ?? id)
    }
    /// id → (arquivo, substituta do sistema se o arquivo faltar)
    private static let files: [String: (String, String)] = [
        "hand": ("ComicNeue-Bold", "ChalkboardSE-Bold"), "letter": ("ComicNeue-Bold", "ChalkboardSE-Bold"),
        "comic": ("Bangers-Regular", "MarkerFelt-Wide"), "comicbold": ("LuckiestGuy-Regular", "MarkerFelt-Wide"),
        "impact": ("Anton-Regular", "AvenirNextCondensed-Heavy"), "poster": ("BebasNeue-Regular", "DINCondensed-Bold"),
        "marker": ("PermanentMarker-Regular", "MarkerFelt-Thin"), "script": ("Pacifico-Regular", "SnellRoundhand-Bold"),
        "elegant": ("PlayfairDisplay", "Didot"),
    ]
    private static let descriptors: [String: CTFontDescriptor] = {
        var out: [String: CTFontDescriptor] = [:]
        for (_, v) in files where out[v.0] == nil {
            guard let u = Bundle.main.url(forResource: v.0, withExtension: "ttf", subdirectory: "Fonts") ?? Bundle.main.url(forResource: v.0, withExtension: "ttf") else { continue }
            out[v.0] = (CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor])?.first
        }
        return out
    }()
    static var bundledFontsAvailable: Bool { descriptors.count == Set(files.values.map(\.0)).count }

    static func make(_ id: String, size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        let size = max(0.5, size)
        var slant = CGAffineTransform(a: 1, b: 0, c: italic ? 0.21 : 0, d: 1, tx: 0, ty: 0)
        if let f = files[id] {
            if var d = descriptors[f.0] {
                if id == "elegant", bold { d = CTFontDescriptorCreateCopyWithVariation(d, 0x77676874 as CFNumber, 800) }
                return CTFontCreateWithFontDescriptor(d, size, &slant)
            }
            return CTFontCreateWithName(f.1 as CFString, size, &slant)
        }
        if id.hasPrefix("ios:") {
            var traits: UIFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.traitBold) }
            if italic { traits.insert(.traitItalic) }
            let d = UIFontDescriptor(fontAttributes: [.family: String(id.dropFirst(4))])
            return UIFont(descriptor: d.withSymbolicTraits(traits) ?? d, size: size) as CTFont
        }
        let base: UIFont
        switch id {
        case "mono": base = .monospacedSystemFont(ofSize: size, weight: bold ? .heavy : .medium)
        case "serif":
            let d = UIFont.systemFont(ofSize: size, weight: bold ? .heavy : .medium).fontDescriptor
            base = UIFont(descriptor: d.withDesign(.serif) ?? d, size: size)
        case "display": base = .systemFont(ofSize: size, weight: .black)
        default: base = .systemFont(ofSize: size, weight: bold ? .heavy : .medium)
        }
        return italic ? CTFontCreateCopyWithAttributes(base as CTFont, size, &slant, nil) : base as CTFont
    }

    static func line(_ s: String, font: CTFont, kern: CGFloat = 0) -> CTLine {
        var a: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorFromContextAttributeName as String): true]
        if kern != 0 { a[.init(kCTKernAttributeName as String)] = kern }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: a))
    }
    static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

    /// Contornos (y para baixo, origem na linha de base) e os trechos com emoji, que não têm contorno.
    static func outline(_ line: CTLine, at p: CGPoint) -> (path: CGPath, color: [CTRun]) {
        let path = CGMutablePath()
        var color: [CTRun] = []
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let any = attrs[kCTFontAttributeName as String] else { continue }
            let font = any as! CTFont // o CoreText sempre põe um CTFont aqui
            if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) { color.append(run); continue }
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs); CTRunGetPositions(run, CFRange(location: 0, length: 0), &pos)
            for i in 0..<n {
                var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: p.x + pos[i].x, ty: p.y - pos[i].y)
                if let g = CTFontCreatePathForGlyph(font, glyphs[i], &t) { path.addPath(g) }
            }
        }
        return (path, color)
    }
    static func draw(_ runs: [CTRun], in ctx: CGContext, at p: CGPoint) {
        guard !runs.isEmpty else { return }
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y); ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity; ctx.textPosition = .zero
        for r in runs { CTRunDraw(r, ctx, CFRange(location: 0, length: 0)) }
        ctx.restoreGState()
    }
    /// Texto simples centrado verticalmente em `mid` (legendas, selos, contador).
    static func drawText(_ s: String, font: CTFont, in ctx: CGContext, x: CGFloat, mid: CGFloat, align: LayerText.Align = .center, color: CGColor, kern: CGFloat = 0) {
        let l = line(s, font: font, kern: kern), w = width(l)
        let px = align == .center ? x - w / 2 : align == .right ? x - w : x
        let p = CGPoint(x: px, y: mid + CTFontGetCapHeight(font) / 2)
        let o = outline(l, at: p)
        ctx.setFillColor(color); ctx.addPath(o.path); ctx.fillPath()
        draw(o.color, in: ctx, at: p)
    }
}

/// Quebra, mede e posiciona o texto de uma camada.
struct TextLayout {
    struct Line { let line: CTLine, width: CGFloat }
    let lines: [Line]
    let size: CGSize
    let pad: CGFloat, extrude: CGFloat, em: CGFloat, lineHeight: CGFloat
    let font: CTFont
    let spacing: CGFloat

    init(_ l: PhotoLayer, canvas: CGSize, visible: Double? = nil) {
        let u = min(canvas.width, canvas.height) / 1000, t = l.text
        em = max(1, t.size * u)
        let font = LayerFont.make(t.font, size: em, bold: t.bold, italic: t.italic)
        self.font = font
        let kern = t.spacing * em
        spacing = kern
        pad = t.background != nil || t.frame != nil ? em * 0.4 : t.burst != nil ? em * 0.15 : 0
        extrude = t.extrude * em
        let limit = t.maxWidth > 0 ? t.maxWidth * canvas.width : 0
        var out = Self.wrap(t.shown, font: font, kern: kern, limit: limit).map { s -> Line in
            let c = LayerFont.line(s, font: font, kern: kern)
            return Line(line: c, width: LayerFont.width(c))
        }
        let w = out.map(\.width).max() ?? 0
        lineHeight = em * t.lineHeight
        size = CGSize(width: max(em * 0.3, w) + pad * 2 + extrude, height: CGFloat(max(1, out.count)) * lineHeight + pad * 2 + extrude)
        if let visible, visible < 1 {
            // Letra a letra: a caixa não muda, só o que aparece.
            var left = Int((Double(t.shown.count) * visible).rounded(.up))
            out = Self.wrap(t.shown, font: font, kern: kern, limit: limit).map { s in
                let part = String(s.prefix(max(0, left))); left -= s.count + 1
                let c = LayerFont.line(part, font: font, kern: kern)
                return Line(line: c, width: LayerFont.width(LayerFont.line(s, font: font, kern: kern)))
            }
        }
        lines = out
    }

    static func wrap(_ text: String, font: CTFont, kern: CGFloat, limit: CGFloat) -> [String] {
        func width(_ s: String) -> CGFloat { LayerFont.width(LayerFont.line(s, font: font, kern: kern)) }
        var out: [String] = []
        for para in text.components(separatedBy: "\n") {
            if limit <= 0 || width(para) <= limit { out.append(para); continue }
            var line = ""
            for word in para.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
                let test = line.isEmpty ? word : line + " " + word
                if width(test) <= limit { line = test; continue }
                if !line.isEmpty { out.append(line); line = "" }
                // Palavra maior que a linha: quebra por letras.
                var rest = word
                while width(rest) > limit, rest.count > 1 {
                    var n = rest.count - 1
                    while n > 1, width(String(rest.prefix(n))) > limit { n -= max(1, n / 8) }
                    out.append(String(rest.prefix(n))); rest = String(rest.dropFirst(n))
                }
                line = rest
            }
            out.append(line)
        }
        return out.isEmpty ? [""] : out
    }

    /// Contorno de todas as linhas dentro da caixa `b`.
    func glyphs(in b: CGRect, align: LayerText.Align, curve: Double) -> [(path: CGPath, color: [(CTRun, CGPoint)])] {
        let cap = CTFontGetCapHeight(font), inner = b.insetBy(dx: pad, dy: pad)
        return lines.enumerated().map { i, l in
            let right = inner.maxX - extrude
            let x = align == .left ? inner.minX : align == .right ? right - l.width : inner.minX + (right - inner.minX - l.width) / 2
            let y = inner.minY + (CGFloat(i) + 0.5) * lineHeight + cap / 2
            let o = LayerFont.outline(l.line, at: CGPoint(x: x, y: y))
            let color = o.color.map { ($0, CGPoint(x: x, y: y)) }
            return (abs(curve) < 1 ? o.path : Self.bend(o.path, around: CGPoint(x: b.midX, y: b.midY), width: size.width, curve: curve), color)
        }
    }
    /// Dobra os contornos sobre um arco (arco completo de até 180°).
    static func bend(_ path: CGPath, around c: CGPoint, width: CGFloat, curve: Double) -> CGPath {
        let angle = curve / 100 * .pi, r = width / angle
        func map(_ p: CGPoint) -> CGPoint {
            let a = (p.x - c.x) / r, rr = r - (p.y - c.y)
            return CGPoint(x: c.x + rr * sin(a), y: c.y + r - rr * cos(a))
        }
        let out = CGMutablePath()
        var at = CGPoint.zero, start = CGPoint.zero
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: at = p[0]; start = at; out.move(to: map(at))
            case .addLineToPoint:
                let from = at, to = p[0], n = max(1, Int(from.distance(to) / max(1, width / 60)))
                for i in 1...n { let k = CGFloat(i) / CGFloat(n); out.addLine(to: map(CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k))) }
                at = to
            case .addQuadCurveToPoint: out.addQuadCurve(to: map(p[1]), control: map(p[0])); at = p[1]
            case .addCurveToPoint: out.addCurve(to: map(p[2]), control1: map(p[0]), control2: map(p[1])); at = p[2]
            case .closeSubpath: out.closeSubpath(); at = start
            @unknown default: break
            }
        }
        return out
    }
}
