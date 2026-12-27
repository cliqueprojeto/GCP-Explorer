import CoreGraphics
import CoreText
import UIKit

/// Contexto 2D com origem no canto superior esquerdo, no estilo do Canvas usado pelo app de computador.
/// Medidas e estados iguais permitem portar os desenhos um a um.
final class FilmCanvas {
    enum Align { case left, center, right }
    enum Baseline { case top, middle, bottom }
    private struct State {
        var align = Align.left, baseline = Baseline.middle
        var font = CTFontCreateUIFontForLanguage(.system, 12, nil)!
        var spacing: CGFloat = 0
        var shadow: CGColor?, blur: CGFloat = 0, shadowY: CGFloat = 0
        var fill = CGColor(gray: 0, alpha: 1), stroke = CGColor(gray: 0, alpha: 1)
    }
    let cg: CGContext
    let width, height: CGFloat
    private var state = State()
    private var stack: [State] = []
    private(set) var alpha: CGFloat = 1
    private var alphas: [CGFloat] = []
    private let base: CGAffineTransform

    init(_ cg: CGContext, width: CGFloat, height: CGFloat) {
        self.cg = cg; self.width = width; self.height = height
        cg.translateBy(x: 0, y: height); cg.scaleBy(x: 1, y: -1)
        cg.interpolationQuality = .medium
        base = cg.ctm
    }
    /// Bitmap próprio (cartões, medidas).
    convenience init?(size: CGSize, opaque: Bool = false) {
        guard size.width >= 1, size.height >= 1,
              let cg = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                 space: FilmColor.space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        self.init(cg, width: size.width, height: size.height)
    }

    // estado
    func save() { cg.saveGState(); stack.append(state); alphas.append(alpha) }
    func restore() { cg.restoreGState(); if let s = stack.popLast() { state = s }; if let a = alphas.popLast() { alpha = a } }
    func setAlpha(_ a: Double) { alpha = CGFloat(min(1, max(0, a))); cg.setAlpha(alpha) }
    func multiplyAlpha(_ a: Double) { setAlpha(Double(alpha) * a) }
    func resetTransform() { cg.concatenate(cg.ctm.inverted()); cg.concatenate(base) }
    func translate(_ x: CGFloat, _ y: CGFloat) { cg.translateBy(x: x, y: y) }
    func rotate(_ a: CGFloat) { cg.rotate(by: a) }
    func scale(_ x: CGFloat, _ y: CGFloat) { cg.scaleBy(x: x, y: y) }
    func fill(_ css: String) { fill(FilmColor.parse(css)) }
    func fill(_ c: CGColor) { state.fill = c; cg.setFillColor(c) }
    func stroke(_ css: String) { let c = FilmColor.parse(css); state.stroke = c; cg.setStrokeColor(c) }
    func lineWidth(_ w: CGFloat) { cg.setLineWidth(w) }
    func roundLines() { cg.setLineCap(.round); cg.setLineJoin(.round) }
    func font(_ family: String, _ size: CGFloat, weight: Double = 400, italic: Bool = false) { state.font = FilmFonts.font(family, max(1, size), weight, italic) }
    func align(_ a: Align) { state.align = a }
    func baseline(_ b: Baseline) { state.baseline = b }
    func spacing(_ s: CGFloat) { state.spacing = s }
    func shadow(_ css: String, _ blur: CGFloat, y: CGFloat = 0) {
        state.shadow = FilmColor.parse(css); state.blur = blur; state.shadowY = y
        cg.setShadow(offset: CGSize(width: 0, height: -y), blur: blur, color: state.shadow)
    }
    func noShadow() { state.shadow = nil; cg.setShadow(offset: .zero, blur: 0, color: nil) }

    // formas
    func fillRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { cg.fill(CGRect(x: x, y: y, width: w, height: h)) }
    func strokeRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { cg.stroke(CGRect(x: x, y: y, width: w, height: h)) }
    func fillPath(_ p: CGPath, evenOdd: Bool = false) { cg.addPath(p); cg.fillPath(using: evenOdd ? .evenOdd : .winding) }
    func strokePath(_ p: CGPath) { cg.addPath(p); cg.strokePath() }
    func clip(_ p: CGPath, evenOdd: Bool = false) { cg.addPath(p); cg.clip(using: evenOdd ? .evenOdd : .winding) }
    func clipRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { cg.clip(to: CGRect(x: x, y: y, width: w, height: h)) }
    func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
    func strokeCircle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { cg.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
    func fillRound(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) { fillPath(FilmPaths.round(x, y, w, h, r)) }
    func strokeRound(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) { strokePath(FilmPaths.round(x, y, w, h, r)) }
    func lines(_ pts: [(CGFloat, CGFloat)], close: Bool = false) -> CGPath {
        let p = CGMutablePath()
        for (i, q) in pts.enumerated() { i == 0 ? p.move(to: CGPoint(x: q.0, y: q.1)) : p.addLine(to: CGPoint(x: q.0, y: q.1)) }
        if close { p.closeSubpath() }
        return p
    }
    func linear(_ a: CGPoint, _ b: CGPoint, _ stops: [(CGFloat, String)]) {
        guard let g = gradient(stops) else { return }
        cg.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func radial(_ a: CGPoint, _ r0: CGFloat, _ b: CGPoint, _ r1: CGFloat, _ stops: [(CGFloat, String)]) {
        guard let g = gradient(stops) else { return }
        cg.drawRadialGradient(g, startCenter: a, startRadius: r0, endCenter: b, endRadius: r1, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    private func gradient(_ stops: [(CGFloat, String)]) -> CGGradient? {
        CGGradient(colorsSpace: FilmColor.space, colors: stops.map { FilmColor.parse($0.1) } as CFArray, locations: stops.map(\.0))
    }
    /// Ícone 24×24 (caminhos vetoriais) centrado em (0,0).
    func icon(_ name: String, _ css: String, side: CGFloat, at c: CGPoint = .zero) {
        guard let paths = FilmPaths.icon(name) else { return }
        save()
        translate(c.x - side / 2, c.y - side / 2); scale(side / 24, side / 24)
        stroke(css); fill(css); lineWidth(1.75); roundLines()
        for p in paths { p.filled ? fillPath(p.path) : strokePath(p.path) }
        restore()
    }

    // texto
    private func line(_ s: String, _ color: CGColor?, stroke: CGFloat? = nil) -> CTLine {
        var a: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): state.font]
        if let color { a[.init(kCTForegroundColorAttributeName as String)] = color }
        if state.spacing != 0 { a[.init(kCTKernAttributeName as String)] = state.spacing }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: a))
    }
    func measure(_ s: String) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line(s, nil), nil, nil, nil)) }
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat) { draw(s, x, y, color: state.fill, mode: .fill) }
    func strokeText(_ s: String, _ x: CGFloat, _ y: CGFloat) { draw(s, x, y, color: nil, mode: .stroke) }
    private func draw(_ s: String, _ x: CGFloat, _ y: CGFloat, color: CGColor?, mode: CGTextDrawingMode) {
        guard !s.isEmpty else { return }
        let l = line(s, color)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(l, &ascent, &descent, nil))
        let cap = CTFontGetCapHeight(state.font)
        let dx: CGFloat = state.align == .left ? 0 : state.align == .center ? -w / 2 : -w
        let dy: CGFloat = state.baseline == .middle ? cap / 2 : state.baseline == .top ? ascent : -descent
        cg.saveGState()
        cg.translateBy(x: x + dx, y: y + dy); cg.scaleBy(x: 1, y: -1)
        cg.textMatrix = .identity
        cg.textPosition = .zero
        if mode == .stroke {
            // contorno unido: caminho dos glifos
            cg.setLineJoin(.round)
            for run in (CTLineGetGlyphRuns(l) as? [CTRun]) ?? [] {
                let n = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs); CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
                let attrs = CTRunGetAttributes(run) as NSDictionary
                let f = attrs[kCTFontAttributeName as String].map { $0 as! CTFont } ?? state.font
                for i in 0..<n {
                    var t = CGAffineTransform(translationX: pos[i].x, y: pos[i].y)
                    if let g = CTFontCreatePathForGlyph(f, glyphs[i], &t) { cg.addPath(g) }
                }
            }
            cg.strokePath()
        } else { CTLineDraw(l, cg) }
        cg.restoreGState()
    }
}

enum FilmColor {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let lock = NSLock()
    private static var cache: [String: CGColor] = [:]
    /// "#rgb", "#rrggbb", "#rrggbbaa", "rgba(r,g,b,a)".
    static func parse(_ css: String) -> CGColor {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[css] { return c }
        let c = make(css)
        if cache.count > 2000 { cache.removeAll() }
        cache[css] = c
        return c
    }
    private static func make(_ css: String) -> CGColor {
        let s = css.trimmingCharacters(in: .whitespaces).lowercased()
        func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> CGColor {
            CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, min(1, max(0, a))]) ?? CGColor(gray: 0, alpha: a)
        }
        if s == "transparent" { return rgb(0, 0, 0, 0) }
        if s.hasPrefix("rgb") {
            let n = s.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return n.count >= 3 ? rgb(n[0], n[1], n[2], n.count > 3 ? n[3] : 1) : rgb(0, 0, 0, 1)
        }
        var h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard let v = UInt32(h, radix: 16) else { return rgb(255, 255, 255, 1) }
        if h.count == 8 { return rgb(Double(v >> 24 & 255), Double(v >> 16 & 255), Double(v >> 8 & 255), Double(v & 255) / 255) }
        return rgb(Double(v >> 16 & 255), Double(v >> 8 & 255), Double(v & 255), 1)
    }
}

enum FilmFonts {
    private static let lock = NSLock()
    private static var cache: [String: CTFont] = [:]
    static func font(_ family: String, _ size: CGFloat, _ weight: Double, _ italic: Bool) -> CTFont {
        let key = "\(family)|\((size * 4).rounded())|\(weight)|\(italic)"
        lock.lock(); defer { lock.unlock() }
        if let f = cache[key] { return f }
        if cache.count > 400 { cache.removeAll() }
        let w: UIFont.Weight = weight >= 900 ? .black : weight >= 800 ? .heavy : weight >= 700 ? .bold : weight >= 600 ? .semibold : weight >= 500 ? .medium : weight <= 300 ? .light : .regular
        let bold = weight >= 600
        var f: UIFont
        switch family {
        case "serif": f = UIFont(name: bold ? "Georgia-Bold" : italic ? "Georgia-Italic" : "Georgia", size: size) ?? .systemFont(ofSize: size, weight: w)
        case "mono": f = UIFont(name: bold ? "CourierNewPS-BoldMT" : "CourierNewPSMT", size: size) ?? .monospacedSystemFont(ofSize: size, weight: w)
        case "hand": f = UIFont(name: bold ? "SnellRoundhand-Bold" : "SnellRoundhand", size: size) ?? .italicSystemFont(ofSize: size)
        case "impact": f = UIFont(name: "AvenirNextCondensed-Heavy", size: size) ?? .systemFont(ofSize: size, weight: .black)
        case "round":
            let base = UIFont.systemFont(ofSize: size, weight: w)
            f = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        default: f = .systemFont(ofSize: size, weight: w)
        }
        if italic, family != "serif", let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) { f = UIFont(descriptor: d, size: size) }
        let ct = f as CTFont
        cache[key] = ct
        return ct
    }
}

enum FilmPaths {
    static func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        let w = max(0, w), h = max(0, h), c = max(0, min(r, w / 2, h / 2))
        return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: c, cornerHeight: c, transform: nil)
    }
    static func star(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ n: Int = 5, _ inner: CGFloat = 0.45) -> CGPath {
        let p = CGMutablePath()
        for i in 0..<(n * 2) {
            let rr = i % 2 == 1 ? r * inner : r, a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(n)
            let q = CGPoint(x: cx + cos(a) * rr, y: cy + sin(a) * rr)
            i == 0 ? p.move(to: q) : p.addLine(to: q)
        }
        p.closeSubpath()
        return p
    }
    static func heart(_ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: cx, y: cy + s * 0.35))
        p.addCurve(to: CGPoint(x: cx, y: cy - s * 0.45), control1: CGPoint(x: cx - s * 1.1, y: cy - s * 0.35), control2: CGPoint(x: cx - s * 0.45, y: cy - s * 1.05))
        p.addCurve(to: CGPoint(x: cx, y: cy + s * 0.35), control1: CGPoint(x: cx + s * 0.45, y: cy - s * 1.05), control2: CGPoint(x: cx + s * 1.1, y: cy - s * 0.35))
        p.closeSubpath()
        return p
    }

    private static let lock = NSLock()
    private static var icons: [String: [(path: CGPath, filled: Bool)]] = [:]
    static func icon(_ name: String) -> [(path: CGPath, filled: Bool)]? {
        lock.lock(); defer { lock.unlock() }
        if let p = icons[name] { return p }
        guard let src = FilmIcons.shapes[name] else { return nil }
        let out = src.split(separator: "|").map { part -> (path: CGPath, filled: Bool) in
            let filled = part.hasPrefix("F")
            return (svg(String(filled ? part.dropFirst() : part)), filled)
        }
        icons[name] = out
        return out
    }
    static let cursorArrow = svg("M0 0L0 16L3.8 12.4L6.4 18.3L9 17.2L6.5 11.4L11.6 11.4Z")
    static let cursorHand = svg("M5 1.6C5 .7 5.7 0 6.5 0S8 .7 8 1.6V8.2c.3-.5.8-.8 1.4-.8.8 0 1.4.5 1.5 1.2.3-.4.8-.6 1.3-.6.8 0 1.5.6 1.5 1.4.3-.3.7-.4 1.1-.4.9 0 1.5.7 1.5 1.5V15c0 2.8-2.2 5-5 5H9.6c-1.6 0-3.1-.8-4-2.1L2.3 13.3c-.5-.7-.4-1.6.3-2.1.7-.5 1.6-.4 2.1.3L5 12V1.6z")

    /// Caminho SVG (M L H V C S Q T A Z, absolutos e relativos).
    static func svg(_ d: String) -> CGPath {
        let p = CGMutablePath(), s = Array(d.unicodeScalars)
        var i = 0, cmd: Character = "M", cur = CGPoint.zero, first = CGPoint.zero, ctrl = CGPoint.zero, last: Character = " "
        func skip() { while i < s.count, s[i] == " " || s[i] == "," || s[i] == "\n" { i += 1 } }
        func number() -> CGFloat {
            skip()
            var t = "", dot = false
            if i < s.count, s[i] == "-" || s[i] == "+" { t.unicodeScalars.append(s[i]); i += 1 }
            while i < s.count, (s[i].value >= 48 && s[i].value <= 57) || (s[i] == "." && !dot) { if s[i] == "." { dot = true }; t.unicodeScalars.append(s[i]); i += 1 }
            return CGFloat(Double(t) ?? 0)
        }
        func flag() -> Bool { skip(); defer { i += 1 }; return i < s.count && s[i] == "1" }
        while true {
            skip()
            guard i < s.count else { break }
            if CharacterSet.letters.contains(s[i]) { cmd = Character(s[i]); i += 1 }
            let before = i
            let rel = cmd.isLowercase, o = rel ? cur : .zero
            func pt() -> CGPoint { let x = number(), y = number(); return CGPoint(x: o.x + x, y: o.y + y) }
            switch Character(cmd.lowercased()) {
            case "m": cur = pt(); first = cur; p.move(to: cur); cmd = rel ? "l" : "L"; last = "m"; continue
            case "l": cur = pt(); p.addLine(to: cur)
            case "h": cur.x = o.x + number(); p.addLine(to: cur)
            case "v": cur.y = o.y + number(); p.addLine(to: cur)
            case "c": let a = pt(), b = pt(); cur = pt(); ctrl = b; p.addCurve(to: cur, control1: a, control2: b)
            case "s":
                let a = last == "c" || last == "s" ? CGPoint(x: 2 * cur.x - ctrl.x, y: 2 * cur.y - ctrl.y) : cur
                let b = pt(); cur = pt(); ctrl = b; p.addCurve(to: cur, control1: a, control2: b)
            case "q": let a = pt(); cur = pt(); ctrl = a; p.addQuadCurve(to: cur, control: a)
            case "t": let a = last == "q" || last == "t" ? CGPoint(x: 2 * cur.x - ctrl.x, y: 2 * cur.y - ctrl.y) : cur; cur = pt(); ctrl = a; p.addQuadCurve(to: cur, control: a)
            case "a": let rx = number(), ry = number(), rot = number(), large = flag(), sweep = flag(), to = pt(); arc(p, cur, to, rx, ry, rot, large, sweep); cur = to
            case "z": p.closeSubpath(); cur = first
            default: i += 1
            }
            last = Character(cmd.lowercased())
            if i == before, last != "z" { break }
        }
        return p
    }
    private static func arc(_ p: CGMutablePath, _ a: CGPoint, _ b: CGPoint, _ rx0: CGFloat, _ ry0: CGFloat, _ deg: CGFloat, _ large: Bool, _ sweep: Bool) {
        var rx = abs(rx0), ry = abs(ry0)
        guard rx > 0, ry > 0, a != b else { p.addLine(to: b); return }
        let f = deg * .pi / 180, dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x1 = cos(f) * dx + sin(f) * dy, y1 = -sin(f) * dx + cos(f) * dy
        let l = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
        if l > 1 { rx *= sqrt(l); ry *= sqrt(l) }
        let num = max(0, rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1), den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let k = (large == sweep ? -1 : 1) * sqrt(den > 0 ? num / den : 0)
        let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
        let c = CGPoint(x: cos(f) * cx1 - sin(f) * cy1 + (a.x + b.x) / 2, y: sin(f) * cx1 + cos(f) * cy1 + (a.y + b.y) / 2)
        let t0 = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        var dt = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - t0
        if sweep, dt < 0 { dt += 2 * .pi } else if !sweep, dt > 0 { dt -= 2 * .pi }
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: f).scaledBy(x: rx, y: ry)
        p.addRelativeArc(center: .zero, radius: 1, startAngle: t0, delta: dt, transform: t)
    }
}
