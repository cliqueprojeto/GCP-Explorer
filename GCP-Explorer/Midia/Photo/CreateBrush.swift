import CoreGraphics
import Foundation

/// As 13 pontas do desktop: 7 de caneta e 6 de pincel de pixels.
enum BrushTip: String, Codable, CaseIterable, Identifiable {
    case round, marker, calligraphy, brush, pencil, spray, neon
    case hard, soft, square, flat, airbrush, chalk
    var id: Self { self }
    var title: String {
        switch self {
        case .round: "Caneta"
        case .marker: "Marcador"
        case .calligraphy: "Caligrafia"
        case .brush: "Pincel"
        case .pencil: "Lápis"
        case .spray, .airbrush: "Spray"
        case .neon: "Neon"
        case .hard: "Redonda"
        case .soft: "Suave"
        case .square: "Quadrada"
        case .flat: "Chata"
        case .chalk: "Giz"
        }
    }
    /// Pontas de pixels aceitam dureza, fluxo e (chata) ângulo.
    var isPixel: Bool { [.hard, .soft, .square, .flat, .airbrush, .chalk].contains(self) }
    /// Quanto o traço passa da linha central, em larguras.
    var spread: CGFloat { self == .spray ? 1.75 : self == .neon ? 2.8 : self == .calligraphy ? 0.65 : 0.6 }
}

/// Desenha um traço (pontos em pixels, com pressão 0…1).
enum BrushEngine {
    struct Stroke {
        var points: [(p: CGPoint, k: CGFloat)]
        var width: CGFloat
        var color: String
        var tip: BrushTip
        var hardness = 0.75, flow = 1.0, angle = 35.0
        var seed = UUID()
        /// Pixels da imagem por unidade u: texturas ficam iguais em qualquer resolução.
        var unit: CGFloat = 1
    }

    static func smoothPath(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = p.first else { return path }
        path.move(to: first)
        if p.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)); return path }
        for i in 1..<max(1, p.count - 1) {
            path.addQuadCurve(to: CGPoint(x: (p[i].x + p[i + 1].x) / 2, y: (p[i].y + p[i + 1].y) / 2), control: p[i])
        }
        path.addLine(to: p[p.count - 1])
        return path
    }

    static func resample(_ pts: [(p: CGPoint, k: CGFloat)], step: CGFloat) -> [(p: CGPoint, k: CGFloat)] {
        guard pts.count > 1, let first = pts.first, let last = pts.last else { return pts }
        var out = [first], carry: CGFloat = 0
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i], seg = a.p.distance(b.p)
            guard seg > 0 else { continue }
            var t = step - carry
            while t <= seg {
                let f = t / seg
                out.append((CGPoint(x: a.p.x + (b.p.x - a.p.x) * f, y: a.p.y + (b.p.y - a.p.y) * f), a.k + (b.k - a.k) * f))
                t += step
            }
            carry = seg - (t - step)
        }
        out.append(last)
        return out
    }

    static func draw(_ s: Stroke, in ctx: CGContext) {
        guard !s.points.isEmpty, s.width > 0 else { return }
        let w = s.width, color = LayerColor.cg(s.color), pts = s.points.map(\.p)
        let varied = (s.points.map(\.k).max() ?? 1) - (s.points.map(\.k).min() ?? 1) > 0.04 || s.points.count == 1 && s.points[0].k < 0.95
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setStrokeColor(color); ctx.setFillColor(color); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        switch s.tip {
        case .round:
            if varied { variable(resample(smoothed(s.points), step: max(0.5, w * 0.12)), in: ctx) { max(0.3 * s.unit, w * (0.25 + 0.75 * $0.k)) } }
            else { ctx.addPath(smoothPath(pts)); ctx.strokePath() }
        case .marker:
            ctx.setLineCap(.square); ctx.setLineJoin(.bevel); ctx.setAlpha(0.88)
            ctx.addPath(smoothPath(pts)); ctx.strokePath()
        case .neon:
            let path = smoothPath(pts)
            ctx.saveGState()
            ctx.canvasShadow(dx: 0, dy: 0, blur: w * 2.2, color: color); ctx.addPath(path); ctx.strokePath()
            ctx.canvasShadow(dx: 0, dy: 0, blur: w * 0.8, color: color); ctx.addPath(path); ctx.strokePath()
            ctx.restoreGState()
            ctx.setLineWidth(max(0.5, w * 0.38)); ctx.setStrokeColor(LayerColor.cg("#ffffffeb")); ctx.addPath(path); ctx.strokePath()
        case .calligraphy:
            let a = -40 * Double.pi / 180
            let r = resample(smoothed(s.points), step: max(0.6, w * 0.18))
            let path = CGMutablePath()
            for i in 1..<max(1, r.count) {
                let k0 = 0.35 + 0.65 * r[i - 1].k, k1 = 0.35 + 0.65 * r[i].k
                let d0 = CGPoint(x: cos(a) * w * 0.55 * k0, y: sin(a) * w * 0.55 * k0), d1 = CGPoint(x: cos(a) * w * 0.55 * k1, y: sin(a) * w * 0.55 * k1)
                let p = r[i - 1].p, q = r[i].p
                var quad = [CGPoint(x: p.x - d0.x, y: p.y - d0.y), CGPoint(x: p.x + d0.x, y: p.y + d0.y), CGPoint(x: q.x + d1.x, y: q.y + d1.y), CGPoint(x: q.x - d1.x, y: q.y - d1.y)]
                // Mesmo sentido em todos os pedaços: sem buracos onde o traço vira.
                if (quad[1].x - quad[0].x) * (quad[2].y - quad[1].y) - (quad[1].y - quad[0].y) * (quad[2].x - quad[1].x) < 0 { quad.reverse() }
                path.addLines(between: quad); path.closeSubpath()
            }
            ctx.addPath(path); ctx.fillPath()
            ctx.setLineWidth(max(0.5, w * 0.08))
            if r.count == 1 {
                let p = r[0].p, d = CGPoint(x: cos(a) * w * 0.55, y: sin(a) * w * 0.55)
                ctx.setLineWidth(max(1, w * 0.12)); ctx.move(to: CGPoint(x: p.x - d.x, y: p.y - d.y)); ctx.addLine(to: CGPoint(x: p.x + d.x, y: p.y + d.y))
            } else { ctx.addPath(path) }
            ctx.strokePath()
        case .brush:
            let r = resample(smoothed(s.points), step: max(0.5, w * 0.12))
            var acc: [CGFloat] = [0]
            for i in 1..<max(1, r.count) { acc.append(acc[i - 1] + r[i - 1].p.distance(r[i].p)) }
            let total = acc.last ?? 0, ramp = min(total * 0.3, w * 6)
            var i = -1
            variable(r, in: ctx) { pt in
                i += 1
                let k = ramp > 0 ? min(1, min(acc[i], total - acc[i]) / ramp) : 1
                return max(0.4 * s.unit, w * (0.18 + 0.82 * sin(k * .pi / 2)) * (0.3 + 0.7 * pt.k))
            }
        case .pencil:
            var rnd = SeededRandom(s.seed)
            let r = resample(s.points, step: max(0.6 * s.unit, w * 0.18))
            for _ in 0..<3 {
                ctx.setAlpha(0.42); ctx.setLineWidth(max(0.4 * s.unit, w * 0.45))
                for (i, pt) in r.enumerated() {
                    let q = CGPoint(x: pt.p.x + (rnd.next() - 0.5) * w * 0.5, y: pt.p.y + (rnd.next() - 0.5) * w * 0.5)
                    if i == 0 || rnd.next() < 0.04 { ctx.move(to: q) } else { ctx.addLine(to: q) }
                }
                if r.count == 1, let p = r.first?.p { ctx.addLine(to: CGPoint(x: p.x + w * 0.2, y: p.y)) }
                ctx.strokePath()
            }
        case .spray:
            var rnd = SeededRandom(s.seed)
            let radius = w * 1.6, dot = max(0.6 * s.unit, w * 0.07), per = max(6, min(60, Int((w / max(0.01, s.unit) * 1.4).rounded())))
            for pt in resample(s.points, step: max(0.6 * s.unit, w * 0.18)) {
                for _ in 0..<per {
                    let a = rnd.next() * 2 * .pi, d = sqrt(rnd.next()) * radius * (0.35 + rnd.next() * 0.65) * (0.4 + 0.6 * pt.k)
                    ctx.setAlpha(0.35 + rnd.next() * 0.65)
                    ctx.fill(CGRect(x: pt.p.x + cos(a) * d, y: pt.p.y + sin(a) * d, width: dot, height: dot))
                }
            }
        case .hard, .soft, .square, .flat, .airbrush, .chalk:
            stamps(s, in: ctx)
        }
    }

    private static func smoothed(_ pts: [(p: CGPoint, k: CGFloat)]) -> [(p: CGPoint, k: CGFloat)] {
        guard pts.count > 2 else { return pts }
        var out = [pts[0]]
        for i in 1..<(pts.count - 1) {
            let a = out[out.count - 1], c = pts[i], b = i == pts.count - 2 ? pts[i + 1].p : CGPoint(x: (c.p.x + pts[i + 1].p.x) / 2, y: (c.p.y + pts[i + 1].p.y) / 2)
            for t: CGFloat in [0.25, 0.5, 0.75, 1] {
                let v: CGFloat = 1 - t, f0: CGFloat = v * v, f1: CGFloat = 2 * v * t, f2: CGFloat = t * t
                let x: CGFloat = f0 * a.p.x + f1 * c.p.x + f2 * b.x, y: CGFloat = f0 * a.p.y + f1 * c.p.y + f2 * b.y
                out.append((CGPoint(x: x, y: y), a.k + (c.k - a.k) * t))
            }
        }
        return out
    }
    /// Trechos curtos com espessura própria.
    private static func variable(_ r: [(p: CGPoint, k: CGFloat)], in ctx: CGContext, width: ((p: CGPoint, k: CGFloat)) -> CGFloat) {
        let ws = r.map(width)
        if r.count == 1 { let d = ws[0]; ctx.fillEllipse(in: CGRect(x: r[0].p.x - d / 2, y: r[0].p.y - d / 2, width: d, height: d)); return }
        for i in 1..<r.count {
            ctx.setLineWidth((ws[i] + ws[i - 1]) / 2); ctx.move(to: r[i - 1].p); ctx.addLine(to: r[i].p); ctx.strokePath()
        }
    }

    // MARK: Carimbos

    private static func hash(_ x: Int, _ y: Int, _ s: Int = 0) -> CGFloat {
        var h = Int32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ s &* 2246822519)
        h = (h ^ Int32(bitPattern: UInt32(bitPattern: h) >> 13)) &* 1274126177
        let v = UInt32(bitPattern: h)
        return CGFloat(v ^ (v >> 16)) / 4294967296
    }
    private static func noise(_ x: Int, _ y: Int, _ scale: CGFloat) -> CGFloat {
        let fx = CGFloat(x) / scale, fy = CGFloat(y) / scale, ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
        let tx = fx - CGFloat(ix), ty = fy - CGFloat(iy), sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
        let a = hash(ix, iy, 7), b = hash(ix + 1, iy, 7), c = hash(ix, iy + 1, 7), d = hash(ix + 1, iy + 1, 7)
        return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy
    }
    static func coverage(_ tip: BrushTip, dx: CGFloat, dy: CGFloat, r: CGFloat, hardness: CGFloat, angle: Double) -> CGFloat {
        let hard = tip == .soft ? min(hardness, 0.12) : hardness
        let d: CGFloat
        switch tip {
        case .square: d = max(abs(dx), abs(dy)) / r
        case .flat:
            let a = angle * .pi / 180, uu = dx * cos(a) + dy * sin(a), v = -dx * sin(a) + dy * cos(a)
            d = hypot(uu, v / 0.28) / r
        default: d = hypot(dx, dy) / r
        }
        if d > 1 { return 0 }
        var k = d <= hard ? 1 : 1 - (d - hard) / max(0.001, 1 - hard)
        if tip == .soft { k = k * k * (3 - 2 * k) }
        return k
    }
    /// O traço vira uma máscara (máximo dos carimbos, sem escurecer onde se cruza) pintada com a cor.
    private static func stamps(_ s: Stroke, in ctx: CGContext) {
        let k = ctx.pixelScale
        let pts = resample(smoothed(s.points), step: max(0.7 / k, s.width * (s.tip == .flat ? 0.05 : 0.08)))
        var b = CGRect.null
        for p in pts { b = b.union(CGRect(x: p.p.x, y: p.p.y, width: 0.001, height: 0.001)) }
        b = b.insetBy(dx: -s.width / 2 - 1, dy: -s.width / 2 - 1).intersection(ctx.boundingBoxOfClipPath)
        guard !b.isEmpty else { return }
        let q = min(1, sqrt(12_000_000 / max(1, b.width * b.height * k * k))) * k
        let w = Int((b.width * q).rounded(.up)), h = Int((b.height * q).rounded(.up))
        guard w > 0, h > 0 else { return }
        var mask = [UInt8](repeating: 0, count: w * h)
        let top = max(0.05, min(1, s.flow)) * 255, r0 = max(0.6, s.width / 2 * q), texture = max(1, s.unit * q)
        let tw = 96
        // Perfil do carimbo pré-calculado: a conta por pixel vira uma consulta.
        var profile = [CGFloat](repeating: 0, count: tw * tw)
        for y in 0..<tw { for x in 0..<tw {
            profile[y * tw + x] = coverage(s.tip, dx: (CGFloat(x) + 0.5) / 48 - 1, dy: (CGFloat(y) + 0.5) / 48 - 1, r: 1, hardness: s.hardness, angle: s.angle)
        } }
        let varying = s.tip != .airbrush
        mask.withUnsafeMutableBufferPointer { m in
            for (i, pt) in pts.enumerated() {
                let r = max(0.6, varying ? r0 * (0.3 + 0.7 * pt.k) : r0), cx = (pt.p.x - b.minX) * q, cy = (pt.p.y - b.minY) * q
                let x0 = max(0, Int(cx - r)), x1 = min(w - 1, Int(cx + r)), y0 = max(0, Int(cy - r)), y1 = min(h - 1, Int(cy + r))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    let fy: CGFloat = (CGFloat(y) + 0.5 - cy) / r, py = min(tw - 1, max(0, Int((fy + 1) * 48)))
                    for x in x0...x1 {
                        let fx: CGFloat = (CGFloat(x) + 0.5 - cx) / r, px = min(tw - 1, max(0, Int((fx + 1) * 48)))
                        var c = profile[py * tw + px]
                        if c <= 0 { continue }
                        if s.tip == .airbrush {
                            let d = hypot(CGFloat(x) - cx, CGFloat(y) - cy) / r
                            c = hash(Int(CGFloat(x) / texture), Int(CGFloat(y) / texture), i & 1023) < 0.07 * (1.2 - d) ? 1 : 0
                        }
                        let v = UInt8(min(255, c * top)), j = y * w + x
                        if v > m[j] { m[j] = v }
                    }
                }
            }
            if s.tip == .chalk {
                // O grão fica preso ao papel, não ao traço.
                let grain = max(1.5, s.width / max(0.01, s.unit) / 10)
                for y in 0..<h { for x in 0..<w where m[y * w + x] > 0 {
                    let gx = Int((CGFloat(x) / q + b.minX) / s.unit), gy = Int((CGFloat(y) / q + b.minY) / s.unit)
                    let n = noise(gx, gy, grain) * 0.6 + hash(gx, gy, 3) * 0.4
                    let t = max(0, min(1, (n - 0.32) / 0.3))
                    m[y * w + x] = UInt8(CGFloat(m[y * w + x]) * t * t * (3 - 2 * t))
                } }
            }
        }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let gray = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
        let r = CGRect(x: b.minX, y: b.minY, width: CGFloat(w) / q, height: CGFloat(h) / q)
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.clip(to: CGRect(x: 0, y: 0, width: r.width, height: r.height), mask: gray)
        ctx.setFillColor(LayerColor.cg(s.color)); ctx.fill(CGRect(x: 0, y: 0, width: r.width, height: r.height))
        ctx.restoreGState()
    }
}
