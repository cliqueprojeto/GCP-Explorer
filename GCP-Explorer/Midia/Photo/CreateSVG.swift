import CoreGraphics
import CoreText
import Foundation
import UIKit

/// SVG reduzido: o suficiente para a coleção de figurinhas (caminhos, formas, texto, grupos e transformações).
final class MiniSVG: NSObject, XMLParserDelegate {
    private struct Paint { var fill: String? = "#000000", stroke: String?, width: CGFloat = 1, cap = CGLineCap.butt, join = CGLineJoin.miter, dash: [CGFloat] = [], strokeAlpha: CGFloat = 1 }
    private enum Op {
        case shape(CGPath, Paint, CGFloat, CGAffineTransform)
        case text(String, TextStyle, Paint, CGFloat, CGAffineTransform)
    }
    private struct TextStyle { var p = CGPoint.zero, size: CGFloat = 16, italic = false, serif = false, spacing: CGFloat = 0, paintFirst = false }
    private struct State { var paint = Paint(), alpha: CGFloat = 1, t = CGAffineTransform.identity }

    private(set) var viewBox = CGRect(x: 0, y: 0, width: 24, height: 24)
    private var ops: [Op] = []
    private var stack: [State] = [State()]
    private var pendingText: (TextStyle, State)?
    private var chars = ""
    private static let cache: NSCache<NSString, MiniSVG> = { let c = NSCache<NSString, MiniSVG>(); c.countLimit = 600; return c }()

    static func parse(_ s: String) -> MiniSVG {
        if let hit = cache.object(forKey: s as NSString) { return hit }
        let v = MiniSVG()
        let p = XMLParser(data: Data(s.utf8))
        p.delegate = v; p.parse()
        cache.setObject(v, forKey: s as NSString)
        return v
    }
    var aspect: CGFloat { viewBox.width / max(1, viewBox.height) }

    func draw(in ctx: CGContext, rect: CGRect) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / max(1, viewBox.width), y: rect.height / max(1, viewBox.height))
        ctx.translateBy(x: -viewBox.minX, y: -viewBox.minY)
        for op in ops {
            ctx.saveGState()
            switch op {
            case .shape(let path, let p, let alpha, let t):
                ctx.concatenate(t); ctx.setAlpha(alpha)
                if let f = p.fill { ctx.addPath(path); ctx.setFillColor(LayerColor.cg(f)); ctx.fillPath() }
                stroke(path, p, in: ctx)
            case .text(let s, let st, let p, let alpha, let t):
                ctx.concatenate(t); ctx.setAlpha(alpha)
                let font = st.serif ? LayerFont.make("hand", size: st.size, bold: true, italic: st.italic) : LayerFont.make("display", size: st.size, bold: true, italic: st.italic)
                let line = LayerFont.line(s, font: font, kern: st.spacing), w = LayerFont.width(line) - st.spacing
                let at = CGPoint(x: st.p.x - w / 2, y: st.p.y + CTFontGetCapHeight(font) / 2)
                let o = LayerFont.outline(line, at: at)
                if st.paintFirst { stroke(o.path, p, in: ctx) }
                if let f = p.fill { ctx.addPath(o.path); ctx.setFillColor(LayerColor.cg(f)); ctx.fillPath() }
                if !st.paintFirst { stroke(o.path, p, in: ctx) }
                LayerFont.draw(o.color, in: ctx, at: at)
            }
            ctx.restoreGState()
        }
    }
    private func stroke(_ path: CGPath, _ p: Paint, in ctx: CGContext) {
        guard let s = p.stroke, p.width > 0 else { return }
        ctx.setStrokeColor(LayerColor.cg(s, alpha: p.strokeAlpha)); ctx.setLineWidth(p.width); ctx.setLineCap(p.cap); ctx.setLineJoin(p.join)
        ctx.setLineDash(phase: 0, lengths: p.dash)
        ctx.addPath(path); ctx.strokePath()
    }

    // MARK: Leitura

    private static func nums(_ s: String?) -> [CGFloat] {
        guard let s else { return [] }
        return s.split { " ,".contains($0) }.compactMap { Double($0).map { CGFloat($0) } }
    }
    func parser(_ parser: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        var s = stack.last ?? State()
        func n(_ k: String, _ d: CGFloat = 0) -> CGFloat { a[k].flatMap { Double($0) }.map { CGFloat($0) } ?? d }
        if let v = a["fill"] { s.paint.fill = v == "none" ? nil : v }
        if let v = a["stroke"] { s.paint.stroke = v == "none" ? nil : v }
        if a["stroke-width"] != nil { s.paint.width = n("stroke-width", 1) }
        if let v = a["stroke-linecap"] { s.paint.cap = v == "round" ? .round : v == "square" ? .square : .butt }
        if let v = a["stroke-linejoin"] { s.paint.join = v == "round" ? .round : v == "bevel" ? .bevel : .miter }
        if let v = a["stroke-dasharray"] { s.paint.dash = Self.nums(v) }
        if a["stroke-opacity"] != nil { s.paint.strokeAlpha = n("stroke-opacity", 1) }
        if a["opacity"] != nil { s.alpha *= n("opacity", 1) }
        if let v = a["transform"] { s.t = Self.transform(v).concatenating(s.t) }
        stack.append(s)
        var path: CGPath?
        switch e {
        case "svg":
            let v = Self.nums(a["viewBox"])
            if v.count == 4 { viewBox = CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) }
        case "path": path = SVGPath.parse(a["d"] ?? "")
        case "rect":
            let r = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
            let rx = min(a["rx"] != nil ? n("rx") : n("ry"), r.width / 2, r.height / 2)
            path = rx > 0 ? CGPath(roundedRect: r, cornerWidth: rx, cornerHeight: rx, transform: nil) : CGPath(rect: r, transform: nil)
        case "circle": path = CGPath(ellipseIn: CGRect(x: n("cx") - n("r"), y: n("cy") - n("r"), width: 2 * n("r"), height: 2 * n("r")), transform: nil)
        case "ellipse": path = CGPath(ellipseIn: CGRect(x: n("cx") - n("rx"), y: n("cy") - n("ry"), width: 2 * n("rx"), height: 2 * n("ry")), transform: nil)
        case "line": let p = CGMutablePath(); p.move(to: CGPoint(x: n("x1"), y: n("y1"))); p.addLine(to: CGPoint(x: n("x2"), y: n("y2"))); path = p
        case "polygon", "polyline":
            let v = Self.nums(a["points"]), p = CGMutablePath()
            for i in stride(from: 0, to: v.count - 1, by: 2) { let q = CGPoint(x: v[i], y: v[i + 1]); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } }
            if e == "polygon" { p.closeSubpath() }
            path = p
        case "text":
            let t = TextStyle(p: CGPoint(x: n("x"), y: n("y")), size: n("font-size", 16), italic: a["font-style"] == "italic", serif: a["font-family"]?.contains("Comic") == true, spacing: n("letter-spacing"), paintFirst: a["paint-order"] == "stroke")
            pendingText = (t, s); chars = ""
        default: break
        }
        if let path { ops.append(.shape(path, s.paint, s.alpha, s.t)) }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if pendingText != nil { chars += string } }
    func parser(_ parser: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "text", let (t, s) = pendingText { ops.append(.text(chars, t, s.paint, s.alpha, s.t)); pendingText = nil }
        if stack.count > 1 { stack.removeLast() }
    }
    private static func transform(_ s: String) -> CGAffineTransform {
        var t = CGAffineTransform.identity
        for part in s.split(separator: ")") {
            let kv = part.split(separator: "(")
            guard kv.count == 2 else { continue }
            let v = nums(String(kv[1])), name = kv[0].trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            var m = CGAffineTransform.identity
            switch name {
            case "rotate" where v.count >= 1:
                let a = v[0] * .pi / 180
                if v.count >= 3 { m = CGAffineTransform(translationX: v[1], y: v[2]).rotated(by: a).translatedBy(x: -v[1], y: -v[2]) } else { m = CGAffineTransform(rotationAngle: a) }
            case "translate" where v.count >= 1: m = CGAffineTransform(translationX: v[0], y: v.count > 1 ? v[1] : 0)
            case "scale" where v.count >= 1: m = CGAffineTransform(scaleX: v[0], y: v.count > 1 ? v[1] : v[0])
            case "skewX" where v.count >= 1: m = CGAffineTransform(a: 1, b: 0, c: tan(v[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            default: break
            }
            t = m.concatenating(t)
        }
        return t
    }
}

enum SVGPath {
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath(), u = Array(d.utf8)
        var i = 0
        func skip() { while i < u.count, u[i] == 32 || u[i] == 44 || u[i] == 10 || u[i] == 9 { i += 1 } }
        func number() -> CGFloat? {
            skip()
            let start = i
            var dot = false, exp = false
            if i < u.count, u[i] == 45 || u[i] == 43 { i += 1 }
            while i < u.count {
                let c = u[i]
                if c >= 48 && c <= 57 { i += 1 }
                else if c == 46, !dot, !exp { dot = true; i += 1 }
                else if c == 101 || c == 69, !exp { exp = true; i += 1; if i < u.count, u[i] == 45 || u[i] == 43 { i += 1 } }
                else { break }
            }
            guard i > start, let v = Double(String(decoding: u[start..<i], as: UTF8.self)) else { i = start; return nil }
            return CGFloat(v)
        }
        /// As marcas dos arcos podem vir coladas ("a1 1 0 01.5.5").
        func flag() -> Bool? { skip(); guard i < u.count, u[i] == 48 || u[i] == 49 else { return nil }; i += 1; return u[i - 1] == 49 }
        var at = CGPoint.zero, start = CGPoint.zero, control: CGPoint?, cmd: UInt8 = 0
        while true {
            skip()
            guard i < u.count else { break }
            if (u[i] >= 65 && u[i] <= 90) || (u[i] >= 97 && u[i] <= 122) { cmd = u[i]; i += 1 }
            else if cmd == 0 { break }
            let rel = cmd >= 97, up = Character(UnicodeScalar(rel ? cmd - 32 : cmd))
            func pt() -> CGPoint? { guard let x = number(), let y = number() else { return nil }; return rel ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y) }
            let before = i
            var next: CGPoint?
            switch up {
            case "M": guard let p = pt() else { return path }; path.move(to: p); at = p; start = p; cmd = rel ? 108 : 76
            case "L": guard let p = pt() else { return path }; path.addLine(to: p); at = p
            case "H": guard let x = number() else { return path }; at.x = rel ? at.x + x : x; path.addLine(to: at)
            case "V": guard let y = number() else { return path }; at.y = rel ? at.y + y : y; path.addLine(to: at)
            case "C": guard let a = pt(), let b = pt(), let p = pt() else { return path }; path.addCurve(to: p, control1: a, control2: b); at = p; next = b
            case "S":
                guard let b = pt(), let p = pt() else { return path }
                let a = control.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                path.addCurve(to: p, control1: a, control2: b); at = p; next = b
            case "Q": guard let a = pt(), let p = pt() else { return path }; path.addQuadCurve(to: p, control: a); at = p; next = a
            case "T":
                guard let p = pt() else { return path }
                let a = control.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                path.addQuadCurve(to: p, control: a); at = p; next = a
            case "A":
                guard let rx = number(), let ry = number(), let rot = number(), let large = flag(), let sweep = flag(), let p = pt() else { return path }
                arc(path, from: at, to: p, rx: rx, ry: ry, rot: rot, large: large, sweep: sweep); at = p
            case "Z": path.closeSubpath(); at = start; cmd = 0; control = nil; continue
            default: return path
            }
            control = next
            if i == before { break }
        }
        return path
    }
    private static func arc(_ path: CGMutablePath, from a: CGPoint, to b: CGPoint, rx: CGFloat, ry: CGFloat, rot: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rx), ry = abs(ry)
        if rx < 1e-6 || ry < 1e-6 || a == b { path.addLine(to: b); return }
        let f = rot * .pi / 180, dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x1 = cos(f) * dx + sin(f) * dy, y1 = -sin(f) * dx + cos(f) * dy
        let l = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
        if l > 1 { rx *= sqrt(l); ry *= sqrt(l) }
        let num = max(0, rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1), den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let k = (large == sweep ? -1 : 1) * sqrt(num / max(1e-12, den))
        let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
        let c = CGPoint(x: cos(f) * cx1 - sin(f) * cy1 + (a.x + b.x) / 2, y: sin(f) * cx1 + cos(f) * cy1 + (a.y + b.y) / 2)
        let t0 = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        var dt = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - t0
        if sweep, dt < 0 { dt += 2 * .pi } else if !sweep, dt > 0 { dt -= 2 * .pi }
        let m = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: f).scaledBy(x: rx, y: ry)
        path.addRelativeArc(center: .zero, radius: 1, startAngle: t0, delta: dt, transform: m)
    }
}

// MARK: - Coleção

/// Emojis, selos, ícones, balões, formas, setas e molduras do desktop.
final class StickerCatalog: @unchecked Sendable {
    static let shared = StickerCatalog()
    struct Badge { let svg: String, max: Double, base: Double, name: String }
    static let emojiOrder: [(String, String)] = [("smileys", "Carinhas"), ("people", "Pessoas"), ("animals", "Natureza"), ("food", "Comidas"), ("travel", "Lugares"),
                                                 ("activities", "Atividades"), ("objects", "Objetos"), ("symbols", "Símbolos"), ("flags", "Bandeiras")]
    static let badgeCats: [(String, String)] = [("badges", "Selos"), ("celebrate", "Comemorações"), ("social", "Redes sociais"), ("notices", "Avisos")]
    static let vectorCats: [(String, String)] = [("bubbles", "Balões"), ("shapes", "Formas"), ("arrows", "Setas"), ("frames", "Molduras")]

    let emoji: [String: [String]]
    let vectors: [String: [(id: String, svg: String, name: String)]]
    let icons: [(id: String, svg: String, name: String)]
    let badges: [String: Badge]
    let badgeOrder = ["pill", "ribbon", "stamp", "burst", "tag", "circle", "label", "script"]
    let badgeLists: [String: [LayerBadge]]
    let palettes: [[String]]
    private let iconIndex: [String: Int]

    private init() {
        let o = (try? JSONSerialization.jsonObject(with: Data(CreateStickerData.json.utf8))) as? [String: Any] ?? [:]
        emoji = o["emoji"] as? [String: [String]] ?? [:]
        let vec = o["vec"] as? [String: [[String]]] ?? [:]
        vectors = vec.mapValues { $0.filter { $0.count == 3 }.map { (id: $0[0], svg: $0[1], name: $0[2]) } }
        icons = (o["icons"] as? [[String]] ?? []).filter { $0.count == 3 }.map { (id: $0[0], svg: $0[1], name: $0[2]) }
        iconIndex = Dictionary(icons.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        badges = (o["badges"] as? [String: [String: Any]] ?? [:]).compactMapValues { v in
            guard let svg = v["svg"] as? String, let m = v["max"] as? Double, let b = v["base"] as? Double else { return nil }
            return Badge(svg: svg, max: m, base: b, name: v["name"] as? String ?? "")
        }
        badgeLists = (o["lists"] as? [String: [[String]]] ?? [:]).mapValues { $0.filter { $0.count == 4 }.map { LayerBadge(shape: $0[1], text: $0[0], bg: $0[2], fg: $0[3]) } }
        palettes = o["pal"] as? [[String]] ?? []
    }

    func vectorName(_ cat: String, _ id: String) -> String { L(vectors[cat]?.first { $0.id == id }?.name ?? id) }
    func iconName(_ id: String) -> String { L(iconIndex[id].map { icons[$0].name } ?? id) }

    func svg(_ s: LayerSticker, color: String) -> MiniSVG? {
        switch s {
        case .vector(let cat, let id):
            guard let v = vectors[cat]?.first(where: { $0.id == id }) else { return nil }
            return .parse(v.svg.replacingOccurrences(of: "$C", with: color))
        case .icon(let id):
            guard let i = iconIndex[id] else { return nil }
            return .parse("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"-1 -1 26 26\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"1.9\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\(icons[i].svg.replacingOccurrences(of: "currentColor", with: color))</svg>")
        case .badge(let b):
            guard let t = badges[b.shape] ?? badges["pill"] else { return nil }
            let text = b.shape == "label" ? b.text.uppercased() : b.text
            // Mede de verdade em vez de estimar: o texto sempre cabe no selo.
            let w = Double(LayerFont.width(LayerFont.line(text, font: LayerFont.make(b.shape == "script" ? "hand" : "display", size: 100, bold: true, italic: false), kern: 0))) / 100
            let size = max(8, min(t.base, t.max / max(0.1, w)))
            let safe = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return .parse(t.svg.replacingOccurrences(of: "$B", with: b.bg).replacingOccurrences(of: "$F", with: b.fg).replacingOccurrences(of: "$S", with: String(format: "%.1f", size)).replacingOccurrences(of: "$T", with: safe))
        case .emoji, .symbol: return nil
        }
    }
    func aspect(_ s: LayerSticker) -> CGFloat {
        if case .symbol(let n) = s { return Self.symbol(n, color: "#000000", side: 100).map { CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? 1 }
        return svg(s, color: "#000000")?.aspect ?? 1
    }
    static func symbol(_ name: String, color: String, side: CGFloat) -> CGImage? {
        let c = LayerColor.rgba(color)
        let conf = UIImage.SymbolConfiguration(pointSize: max(8, side), weight: .semibold)
        guard let im = UIImage(systemName: name, withConfiguration: conf)?.withTintColor(UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a), renderingMode: .alwaysOriginal) else { return nil }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        return UIGraphicsImageRenderer(size: im.size, format: f).image { _ in im.draw(at: .zero) }.cgImage
    }
    static let symbols: [String] = ["heart.fill", "star.fill", "bolt.fill", "flame.fill", "crown.fill", "sparkles", "checkmark.seal.fill", "exclamationmark.triangle.fill", "hand.thumbsup.fill", "hand.point.up.left.fill", "bell.fill", "camera.fill", "video.fill", "music.note", "mic.fill", "headphones", "play.circle.fill", "location.fill", "mappin.and.ellipse", "airplane", "car.fill", "bicycle", "gift.fill", "cart.fill", "tag.fill", "creditcard.fill", "calendar", "clock.fill", "envelope.fill", "phone.fill", "message.fill", "wifi", "lock.fill", "key.fill", "house.fill", "building.2.fill", "leaf.fill", "tree.fill", "sun.max.fill", "moon.stars.fill", "cloud.rain.fill", "snowflake", "drop.fill", "pawprint.fill", "fish.fill", "ladybug.fill", "cup.and.saucer.fill", "fork.knife", "birthday.cake.fill", "gamecontroller.fill", "trophy.fill", "soccerball", "figure.run", "graduationcap.fill", "book.fill", "paintpalette.fill", "theatermasks.fill", "ticket.fill", "flag.fill", "globe.americas.fill", "person.2.fill", "eye.fill", "quote.bubble.fill", "arrow.right.circle.fill", "arrowshape.turn.up.right.fill", "xmark.octagon.fill", "questionmark.circle.fill", "info.circle.fill"]
}
