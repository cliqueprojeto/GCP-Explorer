import CoreGraphics
import Foundation

/// Transformação extra de entrada, saída e repetição.
struct FilmAnimState {
    var dx = 0.0, dy = 0.0, s = 1.0, r = 0.0, a = 1.0, reveal = 1.0, blur = 0.0, glow = 0.0

    init(_ o: FilmOverlay, _ local: Double) {
        typealias M = FilmMath
        let tau = Double.pi * 2
        let inD = min(o.inDur, o.len / 2), outD = min(o.outDur, o.len / 2)
        let pi = inD > 0 ? M.clamp(local / inD) : 1
        let po = outD > 0 ? M.clamp((o.len - local) / outD) : 1
        switch o.animIn {
        case "fade": a *= pi
        case "pop": s *= pi < 1 ? max(0.01, M.easeOutBack(pi)) : 1; a *= min(1, pi * 3)
        case "slideUp": dy += (1 - M.easeInOut(pi)) * 0.25; a *= pi
        case "slideLeft": dx += (1 - M.easeInOut(pi)) * 0.4; a *= pi
        case "slideRight": dx -= (1 - M.easeInOut(pi)) * 0.4; a *= pi
        case "zoom": s *= 0.3 + 0.7 * M.easeInOut(pi); a *= pi
        case "bounce": s *= pi < 1 ? max(0.01, M.easeOutElastic(pi)) : 1
        case "spin": r += (1 - M.easeInOut(pi)) * -Double.pi; s *= max(0.01, pi)
        case "drop": dy -= (1 - M.easeOutBack(pi)) * 0.5
        case "blur": blur = (1 - pi) * 18; a *= pi
        case "typewriter", "drawon": reveal = M.clamp(local / max(0.5, min(o.len * 0.6, Double(o.text.isEmpty ? 20 : o.text.count) * 0.07)))
        default: break
        }
        switch o.animOut {
        case "fade": a *= po
        case "pop": s *= po < 1 ? max(0.01, po) : 1; a *= po
        case "slideDown": dy += (1 - po) * 0.25; a *= po
        case "slideLeft": dx -= (1 - po) * 0.4; a *= po
        case "slideRight": dx += (1 - po) * 0.4; a *= po
        case "zoom": s *= 1 + (1 - po) * 0.6; a *= po
        case "spin": r += (1 - po) * .pi; s *= max(0.01, po)
        default: break
        }
        switch o.loop {
        case "pulse": s *= 1 + 0.06 * sin(local * tau * 1.1)
        case "float": dy += 0.012 * sin(local * tau * 0.6)
        case "shake": let k = (local * 30).rounded(.down); dx += (M.rnd(k) - 0.5) * 0.012; dy += (M.rnd(k + 7) - 0.5) * 0.012
        case "wiggle": r += 0.09 * sin(local * tau * 2.2)
        case "spin": r += local * tau * 0.35
        case "blink": a *= sin(local * tau * 0.9) > -0.3 ? 1 : 0.15
        case "glow": glow = 0.6 + 0.4 * sin(local * tau * 0.8)
        case "heartbeat":
            let ph = (local * 1.2).truncatingRemainder(dividingBy: 1)
            s *= 1 + (ph < 0.12 ? sin(ph / 0.12 * .pi) * 0.12 : ph < 0.28 ? sin((ph - 0.12) / 0.16 * .pi) * 0.08 : 0)
        default: break
        }
    }
}

/// Caixa do elemento no quadro (pixels, origem em cima), para tocar, arrastar, escalar e girar.
struct FilmBox: Equatable {
    var center: CGPoint
    /// Retângulo relativo ao centro, antes da rotação.
    var rect: CGRect
    var angle: CGFloat
    var full = false
    var transform: CGAffineTransform { CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle) }
    var corners: [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)].map { $0.applying(transform) }
    }
    func contains(_ p: CGPoint, slop: CGFloat = 0) -> Bool { rect.insetBy(dx: -slop, dy: -slop).contains(p.applying(transform.inverted())) }
}

enum FilmOverlayDraw {
    private static let tau = CGFloat.pi * 2
    private static func clamp(_ v: CGFloat, _ a: CGFloat = 0, _ b: CGFloat = 1) -> CGFloat { min(b, max(a, v)) }

    /// Desenha um elemento; efeitos que leem o quadro (desfocar/pixelizar) ficam com o compositor.
    @discardableResult
    static func draw(_ x: FilmCanvas, _ o: FilmOverlay, local: Double) -> FilmBox? {
        let W = x.width, H = x.height, U = min(W, H)
        let st = FilmAnimState(o, local), kv = o.values(at: local)
        let cx = CGFloat(kv.x + st.dx) * W, cy = CGFloat(kv.y + st.dy) * H
        let sc = CGFloat(max(0.01, kv.scale * st.s))
        let alpha = FilmMath.clamp(kv.opacity * st.a)
        let angle = CGFloat(kv.rot * .pi / 180 + st.r)
        x.save()
        defer { x.restore() }
        x.setAlpha(alpha)
        var box = CGRect.zero
        switch o.kind {
        case .frame:
            frame(x, W, H, U, o, local)
            return FilmBox(center: .zero, rect: CGRect(x: 0, y: 0, width: W, height: H), angle: 0, full: true)
        case .progress: return progress(x, W, H, U, o, local)
        case .draw:
            let n = o.points.count / 2
            guard n > 1 else { return nil }
            let shown = max(2, Int((Double(n) * st.reveal).rounded()))
            let ox = CGFloat(kv.x - 0.5 + st.dx) * W, oy = CGFloat(kv.y - 0.5 + st.dy) * H
            func pt(_ i: Int) -> CGPoint { CGPoint(x: CGFloat(o.points[2 * i]) * W, y: CGFloat(o.points[2 * i + 1]) * H) }
            var r = CGRect(origin: pt(0), size: .zero)
            for i in 1..<n { r = r.union(CGRect(origin: pt(i), size: .zero)) }
            let mid = CGPoint(x: r.midX, y: r.midY)
            x.translate(mid.x + ox, mid.y + oy); x.rotate(angle); x.scale(sc, sc); x.translate(-mid.x, -mid.y)
            let p = CGMutablePath()
            p.move(to: pt(0))
            for i in 1..<shown {
                // curva suave passando pelos pontos médios
                let a = pt(i - 1), b = pt(i)
                p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
            }
            p.addLine(to: pt(shown - 1))
            x.stroke(o.color); x.roundLines(); x.lineWidth(CGFloat(o.width) * U)
            if o.marker { x.multiplyAlpha(0.4); x.lineWidth(CGFloat(o.width) * U * 3.2); x.cg.setLineCap(.butt) }
            x.strokePath(p)
            let rr = r.offsetBy(dx: -mid.x, dy: -mid.y).insetBy(dx: -8, dy: -8)
            return FilmBox(center: CGPoint(x: mid.x + ox, y: mid.y + oy), rect: CGRect(x: rr.minX * sc, y: rr.minY * sc, width: rr.width * sc, height: rr.height * sc), angle: angle)
        default: break
        }
        if o.kind == .shape, ["blur", "pixelate", "spotlight"].contains(o.shape) {
            let w = CGFloat(o.w) * W * sc, h = CGFloat(o.h) * H * sc
            if o.shape == "spotlight" {
                let p = CGMutablePath()
                p.addRect(CGRect(x: 0, y: 0, width: W, height: H))
                p.addEllipse(in: CGRect(x: cx - w / 2, y: cy - h / 2, width: max(1, w), height: max(1, h)))
                x.fill("rgba(0,0,0,\(0.62 * o.dim))"); x.fillPath(p, evenOdd: true)
            }
            return FilmBox(center: CGPoint(x: cx, y: cy), rect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), angle: 0)
        }
        x.translate(cx, cy); x.rotate(angle); x.scale(sc, sc)
        let s = CGFloat(o.size) * U
        switch o.kind {
        case .emoji:
            x.font("sans", s); x.align(.center); x.fill("#ffffff")
            if st.glow > 0 { x.shadow("rgba(255,255,255,.9)", 30 * CGFloat(st.glow) * U / 1080) }
            x.text(o.emoji, 0, s * 0.02)
            box = CGRect(x: -s * 0.6, y: -s * 0.6, width: s * 1.2, height: s * 1.2)
        case .icon:
            if !o.bg.isEmpty, o.bg != "none" { x.fill(o.bg); x.circle(0, 0, s * 0.62) }
            x.icon(o.icon, o.color, side: s * 0.76)
            box = CGRect(x: -s * 0.65, y: -s * 0.65, width: s * 1.3, height: s * 1.3)
        case .social: box = social(x, s, o, local, alpha)
        case .cursor: box = cursor(x, s, o, CGFloat(local))
        case .keys: box = keys(x, s, o, CGFloat(local))
        case .text: box = text(x, W, H, o, local, st)
        case .shape: box = shape(x, W, H, U, o, st)
        default: break
        }
        return FilmBox(center: CGPoint(x: cx, y: cy), rect: CGRect(x: box.minX * sc, y: box.minY * sc, width: box.width * sc, height: box.height * sc), angle: angle)
    }

    /// Só a caixa, sem pintar em lugar nenhum visível.
    static func box(_ o: FilmOverlay, local: Double, size: CGSize) -> FilmBox? {
        guard let cg = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: FilmColor.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        return draw(FilmCanvas(cg, width: size.width, height: size.height), o, local: local)
    }

    // MARK: Botões, teclas e cursores

    private static func social(_ x: FilmCanvas, _ s: CGFloat, _ o: FilmOverlay, _ local: Double, _ alpha: Double) -> CGRect {
        let d = FilmCatalog.social.first { $0.id == o.social } ?? FilmCatalog.social[0]
        let label = o.text.isEmpty ? L(d.label) : o.text, fg = d.fg
        x.font("sans", s * 0.5, weight: 800)
        let w = x.measure(label) + s * 1.5
        x.shadow("rgba(0,0,0,.35)", s * 0.4, y: s * 0.08)
        x.fill(o.bg.isEmpty ? d.bg : o.bg); x.fillRound(-w / 2, -s / 2, w, s, s / 2)
        x.noShadow()
        x.icon(d.icon, fg, side: s * 0.56, at: CGPoint(x: -w / 2 + s * 0.56, y: 0))
        x.fill(fg); x.align(.left); x.text(label, -w / 2 + s, s * 0.03)
        let t0 = o.inDur + 0.6
        if d.id == "subscribe", local > t0, local < t0 + 0.8 {
            let k = CGFloat((local - t0) / 0.8)
            x.setAlpha(alpha * Double(1 - k)); x.stroke("#ffffff"); x.lineWidth(s * 0.06)
            x.strokeRound(-w / 2 - k * s * 0.3, -s / 2 - k * s * 0.3, w + k * s * 0.6, s + k * s * 0.6, s)
        }
        return CGRect(x: -w / 2, y: -s / 2, width: w, height: s)
    }

    private static func keys(_ x: FilmCanvas, _ s: CGFloat, _ o: FilmOverlay, _ local: CGFloat) -> CGRect {
        let parts = o.keys.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        x.font("sans", s * 0.5, weight: 700); x.align(.center)
        let ws = parts.map { max(s, x.measure($0) + s * 0.6) }, gap = s * 0.45
        let total = ws.reduce(0, +) + gap * CGFloat(max(0, parts.count - 1))
        var px = -total / 2
        for (i, p) in parts.enumerated() {
            let press = clamp((local - 0.15 - CGFloat(i) * 0.12) / 0.15), dy = -s * 0.08 * (1 - press)
            x.fill("rgba(0,0,0,.45)"); x.fillRound(px, -s / 2 + s * 0.08, ws[i], s, s * 0.18)
            x.fill("#f8fafc"); x.fillRound(px, -s / 2 + dy, ws[i], s, s * 0.18)
            x.stroke("#cbd5e1"); x.lineWidth(s * 0.04); x.strokeRound(px, -s / 2 + dy, ws[i], s, s * 0.18)
            x.fill("#0f172a"); x.text(p, px + ws[i] / 2, dy + s * 0.02)
            px += ws[i]
            if i < parts.count - 1 { x.fill("#ffffff"); x.text("+", px + gap / 2, 0); px += gap }
        }
        return CGRect(x: -total / 2, y: -s / 2, width: total, height: s * 1.1)
    }

    private static func cursor(_ x: FilmCanvas, _ s: CGFloat, _ o: FilmOverlay, _ local: CGFloat) -> CGRect {
        let acc = o.accent.isEmpty ? "#ffd60a" : o.accent
        let base = o.clicks.flatMap { o.click == "double" ? [$0, $0 + 0.22] : [$0] }
        let phases = base.map { local - CGFloat($0) }.filter { $0 >= 0 && $0 < 0.6 }
        let a0 = Double(x.alpha)
        if o.halo { x.fill(acc); x.setAlpha(a0 * 0.32); x.circle(0, 0, s * 0.62); x.setAlpha(a0) }
        if o.click != "none" {
            for d in phases {
                let k = d / 0.6
                if o.click == "ring" || o.click == "tap" {
                    x.setAlpha(a0 * 0.55 * Double(1 - k)); x.fill(acc); x.circle(0, 0, s * (0.18 + k * 0.55))
                } else {
                    x.stroke(acc); x.lineWidth(s * 0.07)
                    for off in [CGFloat(0), 0.25] {
                        let kk = clamp(k - off)
                        if kk <= 0 || kk >= 1 { continue }
                        x.setAlpha(a0 * Double(1 - kk)); x.strokeCircle(0, 0, s * (0.15 + kk * 0.85))
                    }
                }
                x.setAlpha(a0)
            }
        }
        x.save()
        if phases.contains(where: { $0 < 0.14 }) { x.scale(0.86, 0.86) }
        x.shadow("rgba(0,0,0,.45)", s * 0.18, y: s * 0.05)
        if o.cursor == "touch" {
            x.fill("rgba(255,255,255,.6)"); x.circle(0, 0, s * 0.3)
            x.noShadow(); x.stroke("rgba(0,0,0,.35)"); x.lineWidth(s * 0.035); x.strokeCircle(0, 0, s * 0.3)
        } else {
            let hand = o.cursor == "hand", dark = o.cursor == "arrowDark", k = s / (hand ? 20 : 18.3)
            let path = hand ? FilmPaths.cursorHand : FilmPaths.cursorArrow
            x.scale(k, k)
            if hand { x.translate(-6.5, 0) }
            x.fill(dark ? "#111111" : o.color); x.fillPath(path)
            x.noShadow(); x.stroke(dark ? "#ffffff" : "#111111"); x.lineWidth(1.1); x.roundLines(); x.strokePath(path)
        }
        x.restore()
        if o.click == "right", !phases.isEmpty {
            let mw = s * 0.42, mh = s * 0.62, mx = s * 0.75, my = s * 0.55
            x.fill("#f8fafc"); x.fillRound(mx, my, mw, mh, mw / 2)
            x.save(); x.clip(FilmPaths.round(mx, my, mw, mh, mw / 2)); x.fill(acc); x.fillRect(mx + mw / 2, my, mw / 2, mh * 0.42); x.restore()
            x.stroke("#111111"); x.lineWidth(s * 0.03); x.strokeRound(mx, my, mw, mh, mw / 2)
            x.strokePath(x.lines([(mx, my + mh * 0.42), (mx + mw, my + mh * 0.42)])); x.strokePath(x.lines([(mx + mw / 2, my), (mx + mw / 2, my + mh * 0.42)]))
        }
        return CGRect(x: -s * 0.6, y: -s * 0.6, width: s * 1.9, height: s * 1.9)
    }

    // MARK: Textos

    private static func text(_ x: FilmCanvas, _ W: CGFloat, _ H: CGFloat, _ o: FilmOverlay, _ local: Double, _ st: FilmAnimState) -> CGRect {
        var s = CGFloat(o.size) * H
        let source = o.style == "date" && o.text.isEmpty ? dateText() : o.text
        let lines = source.components(separatedBy: "\n")
        var shown = lines
        if o.animIn == "typewriter", st.reveal < 1 { shown = String(source.prefix(Int((Double(source.count) * st.reveal).rounded()))).components(separatedBy: "\n") }
        func font(_ size: CGFloat, _ weight: Double? = nil, italic: Bool = false) { x.font(o.font, size, weight: weight ?? o.weight, italic: italic) }
        let col = o.color, acc = o.accent.isEmpty ? "#ff3b30" : o.accent, rnd = FilmMath.rnd
        let joined = shown.joined(separator: " ")
        // Larga demais para o quadro (retrato): encolhe para caber.
        if !["ticker", "breaking", "roll", "score"].contains(o.style) {
            font(s)
            let extra: CGFloat = ["lower", "badge", "location", "step", "callout", "tag", "price"].contains(o.style) ? 2 : 0.4
            let w = (lines.map { x.measure($0) }.max() ?? 0) * (o.style == "comic" ? 1.5 : 1) + s * extra + (o.style == "cinematic" ? s * 0.35 * CGFloat(source.count) : 0)
            if w > W * 0.96 { s *= W * 0.96 / w }
        }
        font(s)
        x.align(.center)
        let lh = s * 1.18, mw = max(s, lines.map { x.measure($0) }.max() ?? 0), th = lh * CGFloat(lines.count)
        func rows(_ f: (String, CGFloat) -> Void, _ shift: CGFloat? = nil) {
            for (i, l) in shown.enumerated() { f(l, (CGFloat(i) - CGFloat(lines.count - 1) / 2) * lh + (shift ?? s * 0.04)) }
        }
        switch o.style {
        case "lower":
            font(s, 800); let w1 = x.measure(o.text)
            font(s * 0.62, 500); let w2 = x.measure(o.sub)
            let w = max(w1, w2) + s * 1.2, h = s * 2.1, rv = CGFloat(FilmMath.easeInOut(FilmMath.clamp(local / 0.5)))
            x.fill(acc); x.fillRect(-w / 2, -h / 2, s * 0.22, h)
            x.fill("rgba(10,12,20,.82)"); x.fillRect(-w / 2 + s * 0.22, -h / 2, (w - s * 0.22) * rv, h)
            x.save(); x.clipRect(-w / 2, -h / 2, w * rv, h)
            x.align(.left); x.fill(col)
            font(s, 800); x.text(o.text, -w / 2 + s * 0.6, -h * 0.18)
            x.multiplyAlpha(0.85); font(s * 0.62, 500); x.text(o.sub, -w / 2 + s * 0.6, h * 0.25)
            x.restore()
            return CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        case "breaking":
            let tag = o.tag.isEmpty ? L("URGENTE") : o.tag
            font(s * 0.8, 900); let tw = x.measure(tag) + s
            font(s, 700); let w = max(W * 0.86, x.measure(o.text) + tw + s * 2), h = s * 1.8
            x.fill("rgba(255,255,255,.96)"); x.fillRect(-w / 2, -h / 2, w, h)
            x.fill(acc); x.fillRect(-w / 2, -h / 2, tw, h)
            x.fill("#ffffff"); font(s * 0.8, 900); x.text(tag, -w / 2 + tw / 2, 0)
            x.fill("#111111"); x.align(.left); font(s, 700); x.text(joined, -w / 2 + tw + s * 0.6, s * 0.03)
            return CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        case "ticker":
            let h = s * 1.7, w = W * 1.02
            x.fill(acc); x.fillRect(-w / 2, -h / 2, w, h)
            x.save(); x.clipRect(-w / 2, -h / 2, w, h)
            x.fill(col); x.align(.left); font(s, 700)
            let tw = max(1, x.measure(o.text + "   "))
            // entra pela direita e segue em repetição contínua
            var px = w / 2 - CGFloat(local) * W * 0.12
            while px < -w / 2 - tw { px += tw }
            while px < w / 2 { x.text(o.text, px, s * 0.04); px += tw }
            x.restore()
            return CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        case "badge":
            font(s, 900); let w = x.measure(o.text) + s * 2.2, h = s * 1.7
            x.fill(acc); x.fillRound(-w / 2, -h / 2, w, h, s * 0.3)
            x.fill("#ffffff"); x.circle(-w / 2 + s * 0.75, 0, s * 0.28)
            x.align(.left); x.fill(col); x.text(o.text, -w / 2 + s * 1.3, s * 0.04)
            return CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        case "callout", "tag", "price":
            let price = o.style == "price", w = mw + s * 1.4, h = th + s * (price ? 1.4 : 0.9)
            x.shadow("rgba(0,0,0,.35)", s * 0.5)
            x.fill(acc); x.fillRound(-w / 2, -h / 2, w, h, o.style == "tag" ? h / 2 : s * 0.3)
            x.noShadow()
            if o.style == "callout" { x.fillPath(x.lines([(-s * 0.5, h / 2 - 1), (0, h / 2 + s * 0.7), (s * 0.5, h / 2 - 1)], close: true)) }
            x.fill(col)
            if price { font(s * 0.45, 800); x.text(o.sub, 0, -h / 2 + s * 0.55); font(s, 900); x.text(joined, 0, s * 0.3) }
            else { rows { x.text($0, 0, $1) } }
            return CGRect(x: -w / 2, y: -h / 2, width: w, height: h + (o.style == "callout" ? s * 0.7 : 0))
        case "step":
            let r = s * 0.85
            x.fill(acc); x.circle(-mw / 2 - r * 1.3, 0, r)
            x.fill("#ffffff"); font(s, 900); x.text(o.num, -mw / 2 - r * 1.3, s * 0.04)
            x.fill(col); x.align(.left); x.shadow("rgba(0,0,0,.6)", s * 0.3); font(s); x.text(joined, -mw / 2, s * 0.04)
            return CGRect(x: -mw / 2 - r * 2.4, y: -r, width: mw + r * 2.4, height: r * 2)
        case "counter", "timer":
            let k = FilmMath.clamp(local / max(0.2, o.len - 0.3))
            let v = o.style == "counter" ? (o.from + (o.to - o.from) * FilmMath.easeInOut(k)).rounded() : max(0, (o.from - local).rounded(.up))
            let t = o.prefix + Int(v).formatted(.number.locale(AppLanguage.locale)) + o.suffix
            x.shadow("rgba(0,0,0,.6)", s * 0.25); x.fill(col); x.text(t, 0, 0)
            let w = x.measure(t)
            return CGRect(x: -w / 2, y: -s * 0.6, width: w, height: s * 1.2)
        case "score":
            font(s * 0.8, 800)
            let cw = max(s * 4.2, max(x.measure(o.text), x.measure(o.text2)) + s * 2), h = s * 1.6
            x.fill(acc); x.fillRound(-cw, -h / 2, cw * 2, h, s * 0.25)
            x.fill("#ffffff"); x.fillRect(-s * 1.4, -h / 2, s * 2.8, h)
            x.fill(col); x.text(o.text, -(cw + s * 1.4) / 2, s * 0.04); x.text(o.text2, (cw + s * 1.4) / 2, s * 0.04)
            x.fill("#111111"); font(s, 900); x.text("\(o.s1) - \(o.s2)", 0, s * 0.05)
            return CGRect(x: -cw, y: -h / 2, width: cw * 2, height: h)
        case "location":
            x.align(.left); font(s, 700)
            let w = x.measure(o.text) + s * 1.8, h = s * 1.6, px = -w / 2 + s * 0.8
            x.fill("rgba(0,0,0,.55)"); x.fillRound(-w / 2, -h / 2, w, h, h / 2)
            let p = CGMutablePath()
            p.addArc(center: CGPoint(x: px, y: -s * 0.12), radius: s * 0.32, startAngle: .pi, endAngle: 0, clockwise: false)
            p.addLine(to: CGPoint(x: px, y: s * 0.45)); p.closeSubpath()
            x.fill(acc); x.fillPath(p)
            x.fill(col); x.text(joined, -w / 2 + s * 1.4, s * 0.04)
            return CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        case "comic":
            let r = mw * 0.75 + s * 0.6, p = FilmPaths.star(0, 0, r, 12, 0.72)
            x.fill(acc); x.fillPath(p); x.lineWidth(s * 0.08); x.stroke("#111111"); x.strokePath(p)
            x.lineWidth(s * 0.16); x.stroke("#ffffff"); x.strokeText(joined, 0, s * 0.04)
            x.fill(col); x.text(joined, 0, s * 0.04)
            return CGRect(x: -r, y: -r * 0.8, width: r * 2, height: r * 1.6)
        case "quote", "chapter":
            x.shadow("rgba(0,0,0,.6)", s * 0.35); x.fill(col)
            rows({ x.text($0, 0, $1) }, o.sub.isEmpty ? 0 : -s * 0.4)
            if o.style == "chapter" { x.fill(acc); x.fillRect(-mw / 2, th / 2 - s * 0.15, mw, max(2, s * 0.05)) }
            if !o.sub.isEmpty { font(s * 0.55, 400, italic: o.style == "quote"); x.multiplyAlpha(0.85); x.fill(col); x.text(o.sub, 0, th / 2 + s * 0.5) }
            return CGRect(x: -mw / 2, y: -th / 2 - s * 0.4, width: mw, height: th + s * 1.4)
        case "roll":
            let total = th + H, top = H / 2 - CGFloat(local / max(1, o.len)) * total + th * 0 + lh / 2
            x.fill(col); x.shadow("rgba(0,0,0,.6)", s * 0.3)
            for (i, l) in lines.enumerated() {
                font(s * (i % 3 == 0 ? 0.75 : 1), i % 3 == 0 ? 400 : 700)
                x.text(l, 0, top + CGFloat(i) * lh)
            }
            return CGRect(x: -mw / 2, y: -H / 2, width: mw, height: H)
        default: break
        }
        if o.shadow || o.style == "horror" { x.shadow("rgba(0,0,0,.7)", s * 0.3, y: s * 0.04) }
        if !o.box.isEmpty {
            let w = mw + s * 0.9, h = th + s * 0.5
            x.noShadow(); x.fill(o.box); x.fillRound(-w / 2, -h / 2, w, h, s * 0.25)
        }
        switch o.style {
        case "neon":
            x.shadow(col, s * CGFloat(0.5 + 0.6 * (st.glow > 0 ? st.glow : 0.8))); x.fill("#ffffff"); rows { x.text($0, 0, $1) }; rows { x.text($0, 0, $1) }
            x.shadow(col, s * 0.2); x.fill(col); x.multiplyAlpha(0.35); rows { x.text($0, 0, $1) }
        case "outline": x.lineWidth(s * 0.08); x.stroke(col); rows { x.strokeText($0, 0, $1) }
        case "glitch":
            let j = (local * 12).rounded(.down)
            x.cg.setBlendMode(.plusLighter)
            x.fill("rgba(255,0,80,.9)"); rows { x.text($0, CGFloat(rnd(j) - 0.5) * s * 0.25, $1) }
            x.fill("rgba(0,220,255,.9)"); rows { x.text($0, -CGFloat(rnd(j + 3) - 0.5) * s * 0.25, $1) }
            x.cg.setBlendMode(.normal); x.fill(col); rows { x.text($0, 0, $1) }
        case "horror": x.multiplyAlpha(rnd((local * 14).rounded(.down)) > 0.12 ? 1 : 0.25); x.fill(col); rows { x.text($0, 0, $1) }
        case "cinematic": x.spacing(s * 0.35); x.fill(col); rows { x.text($0, s * 0.17, $1) }
        default:
            if st.glow > 0 { x.shadow(col, s * CGFloat(st.glow)) }
            x.fill(col); rows { x.text($0, 0, $1) }
        }
        return CGRect(x: -mw / 2 - s * 0.4, y: -th / 2 - s * 0.2, width: mw + s * 0.8, height: th + s * 0.4)
    }
    private static func dateText() -> String {
        Date().formatted(.dateTime.day(.twoDigits).month(.twoDigits).year().hour().minute().locale(AppLanguage.locale))
    }

    // MARK: Formas

    private static func shape(_ x: FilmCanvas, _ W: CGFloat, _ H: CGFloat, _ U: CGFloat, _ o: FilmOverlay, _ st: FilmAnimState) -> CGRect {
        let w = CGFloat(o.w) * W, h = CGFloat(o.h) * H, lw = max(1, CGFloat(o.stroke) * U), m = min(w, h)
        let rv = o.animIn == "drawon" ? CGFloat(st.reveal) : 1
        x.lineWidth(lw); x.stroke(o.color); x.fill(o.color); x.roundLines()
        let r = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        func paint(_ p: CGPath, _ fill: Bool) { fill ? x.fillPath(p) : x.strokePath(p) }
        switch o.shape {
        case "highlight": x.multiplyAlpha(0.38); x.fillRect(-w / 2, -h / 2, w * rv, h)
        case "rect", "roundrect":
            let p = FilmPaths.round(-w / 2, -h / 2, w, h, o.shape == "roundrect" ? m * 0.2 : 0)
            if !o.fill, rv < 1 { x.cg.setLineDash(phase: 0, lengths: [max(0.1, 2 * (w + h) * rv), 99999]) }
            paint(p, o.fill)
        case "ellipse":
            let p = CGMutablePath()
            p.addRelativeArc(center: .zero, radius: 1, startAngle: -.pi / 2, delta: tau * rv, transform: CGAffineTransform(scaleX: w / 2, y: h / 2))
            paint(p, o.fill)
        case "arrow", "line":
            let l = w * rv
            x.lineWidth(lw * 1.4); x.strokePath(x.lines([(-w / 2, 0), (-w / 2 + l, 0)]))
            if o.shape == "arrow", rv > 0.7 { let hs = lw * 4; x.fillPath(x.lines([(-w / 2 + l + lw, 0), (-w / 2 + l - hs, -hs * 0.7), (-w / 2 + l - hs, hs * 0.7)], close: true)) }
            return CGRect(x: -w / 2, y: -lw * 4, width: w, height: lw * 8)
        case "star": paint(FilmPaths.star(0, 0, m / 2), o.fill)
        case "heart": x.fillPath(FilmPaths.heart(0, h * 0.1, m * 0.55))
        case "burst": x.fillPath(FilmPaths.star(0, 0, m / 2, 14, 0.7))
        case "speech":
            x.fillRound(-w / 2, -h / 2, w, h * 0.8, h * 0.25)
            x.fillPath(x.lines([(-w * 0.2, h * 0.28), (-w * 0.32, h / 2), (-w * 0.02, h * 0.28)], close: true))
        case "check", "cross":
            let r = m / 2, ok = o.shape == "check"
            x.fill(ok ? "#16a34a" : "#dc2626"); x.circle(0, 0, r); x.stroke("#ffffff"); x.lineWidth(r * 0.22)
            if ok { x.strokePath(x.lines([(-r * 0.45, 0), (-r * 0.1, r * 0.35), (r * 0.5, -r * 0.35)])) }
            else { x.strokePath(x.lines([(-r * 0.4, -r * 0.4), (r * 0.4, r * 0.4)])); x.strokePath(x.lines([(r * 0.4, -r * 0.4), (-r * 0.4, r * 0.4)])) }
        default: break
        }
        return r
    }

    private static func progress(_ x: FilmCanvas, _ W: CGFloat, _ H: CGFloat, _ U: CGFloat, _ o: FilmOverlay, _ local: Double) -> FilmBox {
        let pr = CGFloat(FilmMath.clamp(local / max(0.05, o.len - 1.0 / 30)))
        let h = max(2, CGFloat(o.h) * H), bw = W * clamp(CGFloat(o.w), 0.05, 1)
        let bx = clamp(CGFloat(o.x) * W - bw / 2, 0, W - bw), y = clamp(CGFloat(o.y) * H - h / 2, 0, H - h), r = o.round ? h / 2 : 0
        x.fill(o.bg.isEmpty || o.bg == "#ffffff" ? "rgba(255,255,255,.25)" : o.bg); x.fillRound(bx, y, bw, h, r)
        if pr > 0 { x.fill(o.color); x.fillRound(bx, y, max(o.round ? h : 1, bw * pr), h, r) }
        if o.label {
            let inside = h >= U * 14 / 1080, t = "\(Int((pr * 100).rounded()))%"
            x.font("sans", inside ? max(10, min(h * 0.8, U * 0.05)) : U * 0.03, weight: 800); x.fill("#ffffff"); x.shadow("rgba(0,0,0,.6)", 4)
            if inside { x.align(.right); x.text(t, bx + max(x.measure(t) + 8, bw * pr) - 6, y + h / 2) }
            else { x.align(.center); x.text(t, clamp(bx + bw * pr, U * 0.04, W - U * 0.04), y > H / 2 ? y - U * 0.025 : y + h + U * 0.025) }
        }
        return FilmBox(center: CGPoint(x: bx + bw / 2, y: y + h / 2), rect: CGRect(x: -bw / 2, y: -h / 2 - 6, width: bw, height: h + 12), angle: 0)
    }

    // MARK: Molduras

    private static func two(_ n: Double) -> String { String(format: "%02d", Int(n)) }
    private static func frame(_ x: FilmCanvas, _ W: CGFloat, _ H: CGFloat, _ U: CGFloat, _ o: FilmOverlay, _ time: Double) {
        let col = o.color, local = CGFloat(time), custom = !col.isEmpty && col != "#ffffff"
        func mod(_ v: Double, _ m: Double) -> Double { v.truncatingRemainder(dividingBy: m) }
        switch o.frame {
        case "viewfinder":
            let m = U * 0.05, l = U * 0.08
            x.stroke(col); x.lineWidth(max(2, U * 0.006))
            for (cx, cy, sx, sy) in [(m, m, 1, 1), (W - m, m, -1, 1), (m, H - m, 1, -1), (W - m, H - m, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                x.strokePath(x.lines([(cx, cy + sy * l), (cx, cy), (cx + sx * l, cy)]))
            }
            x.font("mono", U * 0.04, weight: 700)
            if sin(local * tau * 0.8) > -0.2 { x.fill("#ff2d2d"); x.circle(m * 1.9, m * 1.9, U * 0.014) }
            x.fill(col); x.text("REC", m * 1.9 + U * 0.03, m * 1.9)
            x.align(.right); x.text("\(two(time / 3600)):\(two(mod(time / 60, 60))):\(two(mod(time, 60))):\(two(mod(time * 30, 30)))", W - m * 1.9, m * 1.9)
            x.align(.left); x.text("4K  60FPS", m * 1.9, H - m * 1.9)
            x.lineWidth(max(1, U / 1080)); x.multiplyAlpha(0.6)
            x.strokePath(x.lines([(W / 2 - U * 0.03, H / 2), (W / 2 + U * 0.03, H / 2)])); x.strokePath(x.lines([(W / 2, H / 2 - U * 0.03), (W / 2, H / 2 + U * 0.03)]))
        case "film":
            let sw = U * 0.07, hole = sw * 0.42, step = hole * 1.9
            x.fill("#0b0b0b"); x.fillRect(0, 0, sw, H); x.fillRect(W - sw, 0, sw, H); x.fill("#e9e2d0")
            var y = -step + (local * 60 * U / 1080).truncatingRemainder(dividingBy: step)
            while y < H { x.fillRound(sw * 0.29, y, hole, hole * 0.75, 2); x.fillRound(W - sw * 0.71, y, hole, hole * 0.75, 2); y += step }
        case "polaroid":
            let b = U * 0.05
            x.fill("#f7f5ef"); x.fillRect(0, 0, W, b); x.fillRect(0, 0, b, H); x.fillRect(W - b, 0, b, H); x.fillRect(0, H - b * 3.2, W, b * 3.2)
            if !o.text.isEmpty { x.fill("#333333"); x.font("hand", U * 0.06); x.align(.center); x.text(o.text, W / 2, H - b * 1.6) }
        case "border": let b = U * 0.03; x.stroke(col); x.lineWidth(b); x.strokeRound(b / 2, b / 2, W - b, H - b, U * 0.04)
        case "live":
            let m = U * 0.045, s = U * 0.05, label = o.text.isEmpty ? L("AO VIVO") : o.text, a = Double(x.alpha)
            x.font("sans", s * 0.62, weight: 800)
            let bw = x.measure(label) + s * 1.3
            x.fill(custom ? col : "#e11d48"); x.fillRound(m, m, bw, s, s * 0.18)
            x.fill("#ffffff"); x.setAlpha(a * (0.55 + 0.45 * abs(sin(time * 3)))); x.circle(m + s * 0.42, m + s / 2, s * 0.16); x.setAlpha(a)
            x.text(label, m + s * 0.75, m + s / 2)
            let views = String(format: "👁 %.1fK", 1.2 + (time * 3).rounded(.down) * 0.1)
            x.font("sans", s * 0.55, weight: 700)
            let vw = x.measure(views) + s * 0.6
            x.fill("rgba(0,0,0,.55)"); x.fillRound(m + bw + s * 0.2, m, vw, s, s * 0.18)
            x.fill("#ffffff"); x.text(views, m + bw + s * 0.5, m + s / 2)
        case "rec":
            let m = U * 0.04, s = U * 0.05
            x.stroke("rgba(239,68,68,\(0.55 + 0.35 * abs(sin(time * 2.5))))"); x.lineWidth(U * 0.012); x.strokeRect(U * 0.006, U * 0.006, W - U * 0.012, H - U * 0.012)
            x.font("mono", s * 0.6, weight: 700)
            if Int(time * 2) % 2 == 0 { x.fill("#ef4444"); x.circle(m + s * 0.3, m + s / 2, s * 0.22) }
            x.fill("#ffffff"); x.shadow("#000000", 4 * U / 1080); x.text(o.text.isEmpty ? L("GRAVANDO") : o.text, m + s * 0.75, m + s / 2)
            x.align(.right); x.text("\(two(time / 3600)):\(two(mod(time / 60, 60))):\(two(mod(time, 60)))", W - m - s * 1.4, m + s / 2)
            x.noShadow(); x.stroke("#ffffff"); x.lineWidth(s * 0.07); x.strokeRect(W - m - s * 1.1, m + s * 0.22, s, s * 0.56)
            x.fill("#ffffff"); x.fillRect(W - m - s * 1.05, m + s * 0.28, s * 0.7, s * 0.44); x.fillRect(W - m - s * 0.08, m + s * 0.38, s * 0.08, s * 0.24)
        case "breaking":
            let bh = U * 0.075, y = H - bh * 1.9, label = o.text.isEmpty ? L("URGENTE") : o.text
            x.font("sans", bh * 0.5, weight: 900)
            let lw = x.measure(label) + bh * 0.8
            x.fill("rgba(255,255,255,.96)"); x.fillRect(0, y, W, bh)
            x.fill("#0f172a"); x.fillRect(0, y + bh, W, bh * 0.7)
            x.fill(custom ? col : "#dc2626"); x.fillRect(0, y - bh * 0.15, lw, bh * 1.3)
            x.fill("#ffffff"); x.text(label, bh * 0.4, y + bh / 2)
            x.save(); x.clipRect(lw, y, W - lw, bh); x.fill("#0f172a"); x.font("sans", bh * 0.42, weight: 800); x.text(o.text2, lw + bh * 0.4, y + bh / 2); x.restore()
            x.save(); x.clipRect(0, y + bh, W, bh * 0.7)
            let tick = o.text3 + "   •   "
            x.font("sans", bh * 0.34, weight: 600); x.fill("#ffffff")
            let tw = max(1, x.measure(tick))
            var xx = -(local * U * 0.18).truncatingRemainder(dividingBy: tw)
            while xx < W { x.text(tick, xx, y + bh * 1.35); xx += tw }
            x.restore()
        case "cctv":
            x.fill("rgba(20,60,30,.22)"); x.fillRect(0, 0, W, H)
            let line = max(1, U / 1080)
            x.fill("rgba(0,0,0,.16)"); x.cg.fill(stride(from: CGFloat(0), to: H, by: 3 * line).map { CGRect(x: 0, y: $0, width: W, height: line) })
            let c = CGPoint(x: W / 2, y: H / 2)
            x.radial(c, U * 0.35, c, hypot(W, H) * 0.6, [(0, "rgba(0,0,0,0)"), (1, "rgba(0,0,0,.7)")])
            let m = U * 0.045
            x.font("mono", U * 0.04, weight: 700); x.fill("#e5e7eb"); x.shadow("#000000", 3 * line); x.baseline(.top)
            x.text(o.text.isEmpty ? "CAM 01" : o.text, m, m)
            let sec = 3 * 3600 + 12 * 60 + Int(time)
            x.align(.right); x.text(String(format: "01/01/2026 %02d:%02d:%02d", sec / 3600 % 24, sec / 60 % 60, sec % 60), W - m, m)
            x.baseline(.bottom); x.align(.left); if Int(time * 1.5) % 2 == 0 { x.text("● REC", m, H - m) }
        case "call":
            let m = U * 0.035, s = U * 0.055, name = o.text.isEmpty ? L("Você") : o.text
            x.stroke("#22c55e"); x.lineWidth(U * 0.008); x.strokeRound(m * 0.5, m * 0.5, W - m, H - m, U * 0.04)
            x.font("sans", s * 0.5, weight: 700)
            let nw = x.measure(name) + s * 1.2, ny = H - m * 1.5 - s / 2
            x.fill("rgba(0,0,0,.6)"); x.fillRound(m * 1.5, H - m * 1.5 - s, nw, s, s * 0.25)
            x.fill("#ffffff"); x.text(name, m * 1.5 + s * 0.85, ny)
            x.fill("#22c55e"); x.circle(m * 1.5 + s * 0.45, ny, s * 0.14 + s * 0.06 * abs(sin(local * 7)))
            let bx = W / 2, by = H - m * 1.5 - s * 0.6
            for (c, k) in [("#374151", -1.4), ("#374151", 0), ("#ef4444", 1.4)] as [(String, CGFloat)] { x.fill(c); x.circle(bx + k * s, by, s * 0.5) }
            x.icon("mic", "#ffffff", side: s * 0.56, at: CGPoint(x: bx - 1.4 * s, y: by))
            x.stroke("#ffffff"); x.lineWidth(s * 0.08); x.roundLines()
            x.strokeRect(bx - s * 0.22, by - s * 0.14, s * 0.32, s * 0.28); x.strokePath(x.lines([(bx + s * 0.1, by), (bx + s * 0.25, by - s * 0.1), (bx + s * 0.25, by + s * 0.1)], close: true))
            let p = CGMutablePath(); p.move(to: CGPoint(x: bx + 1.4 * s - s * 0.22, y: by + s * 0.05)); p.addQuadCurve(to: CGPoint(x: bx + 1.4 * s + s * 0.22, y: by + s * 0.05), control: CGPoint(x: bx + 1.4 * s, y: by - s * 0.15))
            x.strokePath(p)
        case "story":
            let m = U * 0.03, n = 3, gap = U * 0.008, bw = (W - m * 2 - gap * CGFloat(n - 1)) / CGFloat(n), p = CGFloat(FilmMath.clamp(time / max(1, o.len))) * CGFloat(n)
            for i in 0..<n {
                let bx = m + CGFloat(i) * (bw + gap)
                x.fill("rgba(255,255,255,.35)"); x.fillRound(bx, m, bw, U * 0.006, U * 0.003)
                x.fill("#ffffff"); x.fillRound(bx, m, bw * clamp(p - CGFloat(i)), U * 0.006, U * 0.003)
            }
            let av = U * 0.05, ay = m * 2 + av / 2
            x.save(); x.clip(CGPath(ellipseIn: CGRect(x: m, y: ay - av / 2, width: av, height: av), transform: nil))
            x.linear(CGPoint(x: m, y: ay - av), CGPoint(x: m + av, y: ay + av), [(0, "#f59e0b"), (1, "#db2777")]); x.restore()
            x.fill("#ffffff"); x.font("sans", U * 0.032, weight: 700); x.shadow("rgba(0,0,0,.5)", 4 * U / 1080); x.text(o.text.isEmpty ? L("@seuperfil") : o.text, m + av * 1.25, ay)
            x.noShadow(); x.stroke("rgba(255,255,255,.8)"); x.lineWidth(U * 0.003); x.strokeRound(m, H - m - U * 0.07, W - m * 2 - U * 0.1, U * 0.07, U * 0.035)
            x.strokePath(FilmPaths.heart(W - m - U * 0.045, H - m - U * 0.03, U * 0.028))
        case "binoculars":
            let r = min(W * 0.27, H * 0.42), full = CGRect(x: 0, y: 0, width: W, height: H)
            func eye(_ c: CGFloat) -> CGPath { let p = CGMutablePath(); p.addRect(full); p.addEllipse(in: CGRect(x: c - r, y: H / 2 - r, width: 2 * r, height: 2 * r)); return p }
            x.save(); x.clip(eye(W / 2 - r * 0.78), evenOdd: true); x.fill("rgba(0,0,0,.92)"); x.fillPath(eye(W / 2 + r * 0.78), evenOdd: true); x.restore()
        case "neonframe":
            let b = U * 0.035, c = custom ? col : "#00e5ff"
            x.shadow(c, U * 0.04 * (0.7 + 0.3 * sin(local * 5))); x.stroke(c); x.lineWidth(U * 0.008); x.strokeRound(b, b, W - b * 2, H - b * 2, U * 0.05)
        case "tv":
            let k = max(1, U / 720), c = CGPoint(x: W / 2, y: H / 2)
            x.fill("rgba(0,0,0,.18)"); x.cg.fill(stride(from: (local * 40).truncatingRemainder(dividingBy: 4) * k, to: H, by: 4 * k).map { CGRect(x: 0, y: $0, width: W, height: 1.4 * k) })
            x.radial(c, U * 0.3, c, hypot(W, H) * 0.55, [(0, "rgba(0,0,0,0)"), (1, "rgba(0,0,0,.85)")])
        case "vhs":
            let k = max(1, U / 1080)
            x.fill("rgba(255,255,255,.05)"); x.cg.fill(stride(from: CGFloat(0), to: H, by: 3 * k).map { CGRect(x: 0, y: $0, width: W, height: k) })
            x.fill("rgba(255,255,255,.08)"); x.fillRect(0, (local * 0.15).truncatingRemainder(dividingBy: 1) * H, W, U * 0.03)
            x.font("mono", U * 0.045, weight: 700); x.fill("#f2f2f2"); x.shadow("#000000", 4 * k); x.baseline(.top); x.text("PLAY ▶", U * 0.05, U * 0.05)
            x.align(.right); x.baseline(.bottom); x.text(o.text.isEmpty ? "JAN. 01 1998" : o.text, W - U * 0.05, H - U * 0.05)
        case "comic":
            let b = U * 0.025, g = U * 0.02
            x.stroke("#111111"); x.lineWidth(b); x.strokeRect(b / 2, b / 2, W - b, H - b); x.fill("rgba(0,0,0,.12)")
            for (row, y) in stride(from: CGFloat(0), to: H, by: g).enumerated() {
                for xx in stride(from: row % 2 == 1 ? g / 2 : 0, to: W, by: g) {
                    let d = min(xx, W - xx, y, H - y)
                    if d < U * 0.12 { x.circle(xx, y, U * 0.004 * (1 - d / (U * 0.12)) + U / 2160) }
                }
            }
        case "cinema": x.fill("#000000"); x.fillRect(0, 0, W, H * 0.12); x.fillRect(0, H * 0.88, W, H * 0.12)
        case "phone":
            let b = U * 0.025
            x.stroke("#111111"); x.lineWidth(b * 2); x.strokeRound(b, b, W - b * 2, H - b * 2, U * 0.08)
            x.fill("#111111"); x.fillRound(W / 2 - U * 0.12, b * 0.6, U * 0.24, U * 0.04, U * 0.02)
        default: break
        }
    }

    // MARK: Cartelas e textos do clipe

    static let backgrounds: [String: [String]] = [
        "night": ["#0f1029", "#2b1055", "#7597de"], "sunset": ["#ff5f6d", "#ffc371"], "ocean": ["#00c6ff", "#0072ff"], "forest": ["#134e5e", "#71b280"],
        "berry": ["#8e2de2", "#ff0080"], "gold": ["#2a1c0e", "#c79a4b"], "black": ["#000000", "#000000"], "white": ["#f4f4f2", "#ffffff"],
    ]
    static func titleBackground(_ x: FilmCanvas, _ id: String, _ time: Double) {
        let W = x.width, H = x.height, local = CGFloat(time)
        let cols = backgrounds[id] ?? ["#0f1029", "#7597de"], sh = 0.5 - 0.5 * cos(local * 0.38)
        x.linear(CGPoint(x: -sh * 0.3 * W, y: 0), CGPoint(x: W * (1 + sh * 0.3), y: H), cols.enumerated().map { (CGFloat($0.offset) / CGFloat(cols.count - 1), $0.element) })
        if id != "black", id != "white" {
            x.radial(CGPoint(x: W * (0.5 + 0.1 * sin(local * 0.5)), y: H * 0.4), 0, CGPoint(x: W * 0.5, y: H * 0.5), max(W, H) * 0.7, [(0, "rgba(255,255,255,.18)"), (1, "rgba(255,255,255,0)")])
        }
    }

    static func clipText(_ x: FilmCanvas, _ tx: FilmText, font fam: String, accent: String, light: Bool, local: Double, length: Double) {
        guard !tx.text.isEmpty || !tx.sub.isEmpty else { return }
        let W = x.width, H = x.height, style = tx.style, main = tx.text, sub = tx.sub
        var base = min(W, H) * (style == "minimal" ? 0.055 : style == "lower" ? 0.06 : 0.1)
        // textos longos encolhem para caber
        x.font(style == "typewriter" ? "mono" : style == "cinema" ? "serif" : fam, base, weight: style == "bold" ? 900 : 700)
        let widest = x.measure(style == "bold" ? main.uppercased() : main) * (style == "cinema" ? 1.55 : style == "bold" ? 1.15 : style == "minimal" ? 1.15 : 1.05)
        let room = W * (style == "minimal" || style == "lower" ? 0.86 : 0.92)
        if style != "credits", widest > room { base *= room / widest }
        let a = CGFloat(FilmMath.ease(FilmMath.clamp(local / 0.7))), o = CGFloat(FilmMath.ease(FilmMath.clamp((length - local) / 0.5))), alpha = Double(min(a, o))
        let ink = light ? "#141414" : "#ffffff"
        var y = tx.pos == "top" ? H * 0.2 : tx.pos == "bottom" ? H * 0.8 : H * 0.5
        x.save(); defer { x.restore() }
        x.align(.center); x.fill(ink)
        func shadow() { if !light { x.shadow("rgba(0,0,0,.55)", base * 0.25, y: base * 0.04) } }
        switch style {
        case "credits":
            let extra = sub.components(separatedBy: CharacterSet(charactersIn: "\n·|")).map { $0.trimmingCharacters(in: .whitespaces) }
            let lines = [main, ""] + extra, lh = base * 0.75
            let y0 = H + lh - CGFloat(local / max(0.5, length)) * (CGFloat(lines.count) * lh + H * 0.62)
            shadow()
            for (i, l) in lines.enumerated() { x.font(fam, i == 0 ? base * 0.8 : base * 0.45, weight: i == 0 ? 800 : 400); x.text(l, W / 2, y0 + CGFloat(i) * lh) }
            return
        case "lower":
            x.setAlpha(alpha); x.align(.left)
            let pad = base * 0.5
            x.font(fam, base, weight: 700); let w1 = x.measure(main)
            x.font(fam, base * 0.55); let w2 = x.measure(sub)
            let bw = max(w1, w2) + pad * 2.4, bh = base * (sub.isEmpty ? 1.5 : 2.1), bx = W * 0.05 - (1 - a) * (bw + W * 0.05), by = H * 0.78 - bh / 2
            x.fill("rgba(10,12,20,.72)"); x.fillRound(bx, by, bw, bh, base * 0.2)
            x.fill(accent); x.fillRect(bx, by, base * 0.14, bh)
            x.fill("#ffffff"); x.font(fam, base, weight: 700); x.text(main, bx + pad * 1.2, by + (sub.isEmpty ? bh / 2 : bh * 0.36))
            if !sub.isEmpty { x.setAlpha(alpha * 0.85); x.font(fam, base * 0.55); x.text(sub, bx + pad * 1.2, by + bh * 0.72) }
            return
        case "bold":
            x.setAlpha(alpha); shadow()
            x.font(fam, base * 1.15, weight: 900)
            let t = main.uppercased(), w = x.measure(t), off = (1 - a) * W * 0.25
            x.text(t, W / 2 - off, y); x.noShadow()
            x.fill(accent); x.fillRect(W / 2 - w / 2 * a, y + base * 0.72, w * a, base * 0.12)
            if !sub.isEmpty { x.fill(ink); x.font(fam, base * 0.42, weight: 600); x.text(sub.uppercased(), W / 2 + off, y + base * 1.25) }
            return
        case "typewriter":
            x.font("mono", base * 0.85, weight: 500); shadow()
            let n = Int(FilmMath.clamp(local / 1.4) * Double(main.count))
            let w = x.measure(main + " ")
            x.setAlpha(Double(o)); x.align(.left)
            x.text(String(main.prefix(n)) + (Int(local * 2.5) % 2 == 0 ? "▍" : ""), (W - w) / 2, y)
            if !sub.isEmpty, n >= main.count { x.align(.center); x.setAlpha(Double(o) * FilmMath.clamp((local - 1.4) / 0.6)); x.font("mono", base * 0.4); x.text(sub, W / 2, y + base * 0.95) }
            return
        case "minimal":
            x.setAlpha(alpha); x.align(.left); x.font(fam, base, weight: 300); x.spacing(base * 0.08); shadow()
            x.text(main, W * 0.06, H * 0.86 - (sub.isEmpty ? 0 : base * 0.6))
            if !sub.isEmpty { x.setAlpha(alpha * 0.8); x.font(fam, base * 0.6); x.text(sub, W * 0.06, H * 0.86 + base * 0.25) }
            return
        case "cinema":
            x.setAlpha(alpha); shadow(); x.font("serif", base * 0.95); x.spacing(base * (0.12 + 0.25 * a)); x.text(main, W / 2 + base * 0.1, y)
        case "neon":
            x.setAlpha(alpha * (local < 0.6 && sin(local * 60) <= 0 ? 0.35 : 1))
            x.font(fam, base * 1.05, weight: 800)
            x.shadow("#ff2bd6", base * 0.6); x.stroke("#ff7ae8"); x.lineWidth(base * 0.05); x.strokeText(main, W / 2, y)
            x.shadow("#22e4ff", base * 0.6); x.fill("#ffffff"); x.text(main, W / 2, y)
        default:
            x.setAlpha(alpha); y += (1 - a) * base * 0.6; shadow(); x.font(fam, base, weight: 700); x.text(main, W / 2, y)
        }
        if !sub.isEmpty {
            x.noShadow(); if !light { x.shadow("rgba(0,0,0,.4)", base * 0.12) }
            x.spacing(0); x.setAlpha(alpha * 0.85); x.font(style == "cinema" ? "serif" : fam, base * 0.42); x.fill(ink); x.text(sub, W / 2, y + base * 0.95)
        }
    }
}
