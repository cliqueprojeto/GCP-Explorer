import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation

/// Compõe as camadas sobre a foto. Prévia e exportação usam este mesmo código.
enum LayerRenderer {
    static let ci = CIContext(options: [.cacheIntermediates: false])

    /// Compõe as camadas sobre a foto já revelada (extent na origem). `time` nil = estático.
    static func composite(_ layers: [PhotoLayer], over image: CIImage, time: Double? = nil) -> CIImage {
        guard layers.contains(where: { !$0.hidden }), !image.extent.isInfinite, image.extent.width >= 1, image.extent.height >= 1 else { return image }
        let e = image.extent.integral
        guard let ctx = CreateImageIO.context(Int(e.width), Int(e.height)), let data = ctx.data else { return image }
        ci.render(image, toBitmap: data, rowBytes: ctx.bytesPerRow, bounds: e, format: .RGBA8, colorSpace: LayerColor.space)
        ctx.translateBy(x: 0, y: e.height); ctx.scaleBy(x: 1, y: -1)
        draw(layers, in: ctx, size: e.size, time: time)
        guard let out = ctx.makeImage() else { return image }
        return CIImage(cgImage: out).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
    }
    /// Igual, sobre uma CGImage (quadros de animação, colagens).
    static func composite(_ layers: [PhotoLayer], over image: CGImage, time: Double? = nil, loop: Double? = nil) -> CGImage {
        guard let ctx = CreateImageIO.canvas(image.width, image.height) else { return image }
        let s = CGSize(width: image.width, height: image.height)
        ctx.drawUpright(image, in: CGRect(origin: .zero, size: s))
        draw(layers, in: ctx, size: s, time: time, loop: loop)
        return ctx.makeImage() ?? image
    }
    static func isAnimated(_ layers: [PhotoLayer]) -> Bool { layers.contains(where: \.animated) }
    static func loopSeconds(_ layers: [PhotoLayer]) -> Double { LayerAnimator.loopSeconds(layers) }

    /// Só as camadas, com fundo transparente.
    static func raster(_ layers: [PhotoLayer], size: CGSize, time: Double? = nil, loop: Double? = nil) -> CGImage? {
        guard let ctx = CreateImageIO.canvas(Int(size.width.rounded()), Int(size.height.rounded())) else { return nil }
        draw(layers, in: ctx, size: size, time: time, loop: loop)
        return ctx.makeImage()
    }

    /// Desenha num contexto com origem em cima; `size` é o tamanho da foto nesse contexto.
    static func draw(_ layers: [PhotoLayer], in ctx: CGContext, size: CGSize, time: Double? = nil, loop: Double? = nil) {
        let cycle = time == nil ? 0 : loop ?? LayerAnimator.loopSeconds(layers)
        for l in layers where !l.hidden && l.kind != .spotlight {
            let state = time.flatMap { LayerAnimator.state(l, time: $0, loop: cycle) }
            draw(l, state, in: ctx, size: size)
        }
        spotlights(layers, in: ctx, size: size)
    }

    // MARK: Uma camada

    private static func draw(_ base: PhotoLayer, _ st: LayerAnimState?, in ctx: CGContext, size: CGSize) {
        var l = base
        if l.kind == .blur || l.kind == .pixelate { region(l, in: ctx, size: size); return }
        let b = l.box(in: size), c = CGPoint(x: b.midX, y: b.midY), u = min(size.width, size.height) / 1000
        ctx.saveGState(); defer { ctx.restoreGState() }
        var alpha = l.opacity, reveal = 1.0
        if let st {
            let pivot = st.pivot * b.height
            ctx.translateBy(x: c.x + st.dx * b.width, y: c.y + st.dy * b.height + pivot)
            ctx.rotate(by: st.angle)
            ctx.scaleBy(x: st.scale * st.sx, y: st.scale * st.sy)
            ctx.translateBy(x: -c.x, y: -c.y - pivot)
            alpha *= max(0, min(1, st.alpha)); reveal = st.reveal ?? 1
            if st.glow { l.style.glow = l.style.glow ?? l.text.glow ?? l.color }
        }
        if l.rotation != 0 { ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: l.rotation * .pi / 180); ctx.translateBy(x: -c.x, y: -c.y) }
        if l.flipH || l.flipV { ctx.translateBy(x: c.x, y: c.y); ctx.scaleBy(x: l.flipH ? -1 : 1, y: l.flipV ? -1 : 1); ctx.translateBy(x: -c.x, y: -c.y) }

        ctx.setBlendMode(l.kind == .highlighter && l.blend == .normal ? .multiply : l.blend.cg)
        ctx.setAlpha(alpha * (l.kind == .highlighter ? 0.42 : 1))
        if l.style.shadow {
            let s = l.style.shadowSize ?? (l.kind.isLine || l.kind.isStroke || l.kind == .rect || l.kind == .ellipse ? max(3, l.lineWidth) : 6)
            ctx.canvasShadow(dx: max(1, s * 0.35) * u, dy: max(2, s * 0.7) * u, blur: max(4, s * 2.2) * u, color: LayerColor.cg(l.style.shadowColor))
        }
        let bounds = b.insetBy(dx: -padding(l, b, u), dy: -padding(l, b, u))
        // Um só grupo: opacidade, mesclagem e sombra valem para o conjunto.
        let shadowPad = 40 * u + (l.style.shadowSize ?? l.lineWidth) * 4 * u
        ctx.beginTransparencyLayer(in: bounds.insetBy(dx: -shadowPad, dy: -shadowPad), auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer() }
        if reveal < 1, ![.text, .balloon, .line, .arrow, .pen, .highlighter].contains(l.kind) {
            // Sem "caminho": aparece da esquerda para a direita.
            ctx.clip(to: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width * reveal, height: bounds.height))
        }
        if l.style.needsSprite || (st?.hue ?? 0) != 0 {
            if let sprite = sprite(l, box: b, bounds: bounds, reveal: reveal, scale: ctx.pixelScale, size: size, hue: st?.hue ?? 0) {
                let draws = l.style.bevel > 0 || (st?.hue ?? 0) != 0
                styled(l, sprite, in: ctx, bounds: bounds, u: u, draws: draws)
                if draws { return }
            }
        }
        raw(l, box: b, reveal: reveal, in: ctx, size: size, u: u)
    }

    /// Folga em volta da caixa para tudo que passa dela (traço, brilho, rabicho, explosão…).
    static func padding(_ l: PhotoLayer, _ b: CGRect, _ u: CGFloat) -> CGFloat {
        var p = 4 * u
        if l.style.glow != nil { p += l.style.glowSize * 2.2 * u }
        if l.style.outline != nil { p += l.style.outlineWidth * u }
        switch l.kind {
        case .pen: p += l.lineWidth * u * l.tip.spread
        case .highlighter: p += l.lineWidth * u
        case .line, .arrow: p += l.lineWidth * u * 4 + (l.shape.curve ? hypot(b.width, b.height) * 0.3 : 0)
        case .rect, .ellipse, .counter: p += l.lineWidth * u * 2 + (l.shape.edgeWidth ?? 0) * u
        case .text:
            let em = l.text.size * u
            p += em * (0.4 + l.text.outlineWidth) + (l.text.glow != nil ? em : 0) + (l.text.burst != nil ? max(b.width * 0.35, b.height * 0.7) : 0)
            if abs(l.text.curve) >= 1 { p += b.width * 0.6 }
            if l.text.skew != 0 { p += b.height * abs(tan(l.text.skew)) }
        case .balloon:
            p += l.balloon.strokeWidth * u * 2 + max(b.width, b.height) * 0.2
            if l.balloon.tail { p += max(0, abs(l.balloon.tailX) - 0.5) * b.width + max(0, abs(l.balloon.tailY) - 0.5) * b.height + b.height * 0.2 }
        default: break
        }
        return p
    }

    /// A camada sozinha num bitmap do tamanho de `bounds`.
    private static func sprite(_ l: PhotoLayer, box b: CGRect, bounds r: CGRect, reveal: Double, scale: CGFloat, size: CGSize, hue: Double) -> CGImage? {
        let k = min(scale, 4096 / max(r.width, r.height))
        guard let ctx = CreateImageIO.canvas(Int((r.width * k).rounded(.up)), Int((r.height * k).rounded(.up))) else { return nil }
        ctx.scaleBy(x: CGFloat(ctx.width) / r.width, y: CGFloat(ctx.height) / r.height); ctx.translateBy(x: -r.minX, y: -r.minY)
        raw(l, box: b, reveal: reveal, in: ctx, size: size, u: min(size.width, size.height) / 1000)
        guard let im = ctx.makeImage() else { return nil }
        if hue == 0 { return im }
        let f = CIFilter.hueAdjust(); f.inputImage = CIImage(cgImage: im); f.angle = Float(hue * .pi / 180)
        return f.outputImage.flatMap { ci.createCGImage($0, from: CGRect(x: 0, y: 0, width: im.width, height: im.height), format: .RGBA8, colorSpace: LayerColor.space) } ?? im
    }
    private static func tinted(_ im: CGImage, _ color: String) -> CGImage? {
        guard let c = CreateImageIO.context(im.width, im.height) else { return nil }
        let r = CGRect(x: 0, y: 0, width: im.width, height: im.height)
        c.draw(im, in: r); c.setBlendMode(.sourceIn); c.setFillColor(LayerColor.cg(color)); c.fill(r)
        return c.makeImage()
    }
    /// Brilho, contorno e relevo a partir da silhueta.
    private static func styled(_ l: PhotoLayer, _ sprite: CGImage, in ctx: CGContext, bounds r: CGRect, u: CGFloat, draws: Bool) {
        if let glow = l.style.glow, let sil = tinted(sprite, glow) {
            let far = r.width * 3 + 4000 * u
            ctx.saveGState()
            ctx.canvasShadow(dx: 0, dy: 0, blur: 0, color: LayerColor.cg(glow))
            // Desenha a silhueta fora da vista: só a sombra dela cai no lugar.
            let m = ctx.ctm, k = ctx.pixelScale
            ctx.setShadow(offset: CGSize(width: m.a * far, height: m.b * far), blur: max(4, l.style.glowSize) * u * k * 1.4, color: LayerColor.cg(glow))
            for _ in 0..<2 { ctx.drawUpright(sil, in: r.offsetBy(dx: -far, dy: 0)) }
            ctx.restoreGState()
        }
        if let color = l.style.outline, let sil = tinted(sprite, color) {
            let d = max(0.5, l.style.outlineWidth) * u, n = max(16, min(48, Int(d * ctx.pixelScale * 3)))
            for ring in d * ctx.pixelScale > 14 ? [0.5, 1.0] : [1.0] {
                for i in 0..<n {
                    let a = Double(i) / Double(n) * 2 * .pi
                    ctx.drawUpright(sil, in: r.offsetBy(dx: cos(a) * d * ring, dy: sin(a) * d * ring))
                }
            }
        }
        if l.style.bevel > 0 {
            ctx.drawUpright(sprite, in: r)
            let steps = 6, depth = l.style.bevel * u * CGFloat(sprite.width) / r.width
            for (color, sign) in [("#ffffff", 1.0), ("#000000", -1.0)] {
                guard let c = CreateImageIO.context(sprite.width, sprite.height), let sil = tinted(sprite, color) else { continue }
                let full = CGRect(x: 0, y: 0, width: sprite.width, height: sprite.height)
                for i in 1...steps {
                    // Borda = silhueta menos ela mesma deslocada; as faixas somadas dão o degradê.
                    let o = depth * CGFloat(i) / CGFloat(steps) * sign
                    guard let e = CreateImageIO.context(sprite.width, sprite.height) else { break }
                    e.draw(sil, in: full); e.setBlendMode(.destinationOut); e.draw(sil, in: full.offsetBy(dx: o * 0.7, dy: -o * 0.7))
                    if let edge = e.makeImage() { c.setAlpha(0.17); c.draw(edge, in: full) }
                }
                if let im = c.makeImage() { ctx.saveGState(); ctx.setAlpha(sign > 0 ? 0.9 : 0.75); ctx.drawUpright(im, in: r); ctx.restoreGState() }
            }
        } else if draws { ctx.drawUpright(sprite, in: r) }
    }

    // MARK: Conteúdo

    private static func raw(_ l: PhotoLayer, box b: CGRect, reveal: Double, in ctx: CGContext, size: CGSize, u: CGFloat) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let color = LayerColor.cg(l.color)
        ctx.setStrokeColor(color); ctx.setFillColor(color); ctx.setLineWidth(max(0, l.lineWidth * u))
        switch l.kind {
        case .pen, .highlighter:
            var pts = l.points.map { (p: CGPoint(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height), k: CGFloat($0.p)) }
            if reveal < 1 { pts = Array(pts.prefix(max(1, Int((Double(pts.count) * reveal).rounded(.up))))) }
            guard !pts.isEmpty else { return }
            if l.kind == .highlighter { ctx.setLineCap(.square); ctx.addPath(BrushEngine.smoothPath(pts.map(\.p))); ctx.strokePath(); return }
            BrushEngine.draw(.init(points: pts, width: l.lineWidth * u, color: l.color, tip: l.tip, hardness: l.hardness, flow: l.flow, angle: l.tipAngle, seed: l.id, unit: u), in: ctx)
        case .line, .arrow:
            guard l.points.count >= 2 else { return }
            let a = CGPoint(x: b.minX + l.points[0].x * b.width, y: b.minY + l.points[0].y * b.height)
            var z = CGPoint(x: b.minX + l.points[1].x * b.width, y: b.minY + l.points[1].y * b.height)
            if reveal < 1 { let r = max(0.02, reveal); z = CGPoint(x: a.x + (z.x - a.x) * r, y: a.y + (z.y - a.y) * r) }
            LayerShapes.line(l, from: a, to: z, in: ctx, u: u)
        case .rect, .ellipse: LayerShapes.box(l, b, in: ctx, u: u)
        case .counter:
            let r = b.width / 2, ring = max(1.5 * u, r / 6)
            ctx.fillEllipse(in: b)
            ctx.setStrokeColor(LayerColor.cg(l.shape.edge ?? "#ffffff")); ctx.setLineWidth(ring); ctx.strokeEllipse(in: b)
            var fs = r * 1.1
            let s = l.text.string
            var font = LayerFont.make(l.text.font, size: fs, bold: true, italic: false)
            let w = LayerFont.width(LayerFont.line(s, font: font))
            if w > r * 1.5 { fs *= r * 1.5 / w; font = LayerFont.make(l.text.font, size: fs, bold: true, italic: false) }
            LayerFont.drawText(s, font: font, in: ctx, x: b.midX, mid: b.midY, color: LayerColor.cg(l.shape.fill ?? "#ffffff"))
        case .text: text(l, b, reveal, in: ctx, size: size, u: u)
        case .balloon: LayerShapes.balloon(l, b, reveal: reveal, in: ctx, u: u)
        case .image:
            guard let id = l.asset, let im = adjusted(id, l.adjust) else { return }
            ctx.interpolationQuality = .high; ctx.drawUpright(im, in: b)
        case .sticker:
            guard let s = l.sticker else { return }
            switch s {
            case .emoji(let e):
                // Mede uma vez e enquadra o desenho inteiro na caixa.
                let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 100, nil)
                let line = LayerFont.line(e, font: font), w = max(1, LayerFont.width(line)), k = min(b.width / w, b.height / 117)
                ctx.translateBy(x: b.midX, y: b.midY); ctx.scaleBy(x: k, y: -k)
                ctx.textMatrix = .identity; ctx.textPosition = CGPoint(x: -w / 2, y: -34); CTLineDraw(line, ctx)
            case .symbol(let n):
                if let im = StickerCatalog.symbol(n, color: l.color, side: min(2000, max(b.width, b.height) * ctx.pixelScale)) { ctx.drawUpright(im, in: b) }
            default: StickerCatalog.shared.svg(s, color: l.color)?.draw(in: ctx, rect: b)
            }
        case .blur, .pixelate, .spotlight: break
        }
    }

    private static func text(_ l: PhotoLayer, _ b: CGRect, _ reveal: Double, in ctx: CGContext, size: CGSize, u: CGFloat) {
        let t = l.text, lay = TextLayout(l, canvas: size, visible: reveal), em = lay.em, c = CGPoint(x: b.midX, y: b.midY)
        if let burst = t.burst {
            var rnd = SeededRandom(l.id)
            let p = LayerShapes.star(c, rx: b.width * 0.72, ry: b.height * 0.95, n: 14, start: -.pi / 2) { odd in odd ? 0.62 + rnd.next() * 0.08 : 1 + rnd.next() * 0.16 }
            ctx.saveGState()
            ctx.setLineJoin(.miter); ctx.setLineWidth(max(2 * u, em * 0.08)); ctx.setStrokeColor(LayerColor.cg(burst.stroke)); ctx.setFillColor(LayerColor.cg(burst.fill))
            ctx.addPath(p); ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()
        }
        if let bg = t.background {
            ctx.addPath(LayerShapes.rounded(b, em * t.backgroundRadius)); ctx.setFillColor(LayerColor.cg(bg)); ctx.fillPath()
        }
        if let frame = t.frame {
            let w = max(1.5 * u, em * 0.09)
            ctx.saveGState(); ctx.setStrokeColor(LayerColor.cg(frame)); ctx.setLineWidth(w)
            ctx.addPath(LayerShapes.rounded(b.insetBy(dx: w / 2, dy: w / 2), em * 0.12)); ctx.strokePath(); ctx.restoreGState()
        }
        if t.skew != 0 { ctx.translateBy(x: c.x, y: c.y); ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: tan(t.skew), d: 1, tx: 0, ty: 0)); ctx.translateBy(x: -c.x, y: -c.y) }
        let ow = t.outline == nil ? 0 : max(1.5 * u, em * t.outlineWidth)
        ctx.setLineJoin(.round)
        for (path, color) in lay.glyphs(in: b, align: t.align, curve: t.curve) {
            if t.extrude > 0 {
                let steps = max(2, min(40, Int((lay.extrude * ctx.pixelScale).rounded(.up))))
                // Primeiro todo o contorno, depois a cor: a lateral aparece inteira.
                for fill in [false, true] {
                    for k in stride(from: steps, through: 1, by: -1) {
                        let d = lay.extrude * CGFloat(k) / CGFloat(steps)
                        ctx.saveGState(); ctx.translateBy(x: d, y: d)
                        if fill { ctx.setFillColor(LayerColor.cg(t.extrudeColor)); ctx.addPath(path); ctx.fillPath() }
                        else if ow > 0, let o = t.outline { ctx.setLineWidth(ow); ctx.setStrokeColor(LayerColor.cg(o)); ctx.addPath(path); ctx.strokePath() }
                        ctx.restoreGState()
                    }
                }
            }
            if let glow = t.glow {
                ctx.saveGState(); ctx.setFillColor(LayerColor.cg(glow))
                ctx.canvasShadow(dx: 0, dy: 0, blur: em * 0.45, color: LayerColor.cg(glow))
                for _ in 0..<2 { ctx.addPath(path); ctx.fillPath() }
                ctx.restoreGState()
            }
            if ow > 0, let o = t.outline { ctx.setLineWidth(ow); ctx.setStrokeColor(LayerColor.cg(o)); ctx.addPath(path); ctx.strokePath() }
            if let g = t.gradient, g.count > 1 {
                ctx.saveGState(); ctx.addPath(path); ctx.clip()
                LayerShapes.gradient(g.map { LayerColor.cg($0) }, from: CGPoint(x: 0, y: b.minY + lay.pad), to: CGPoint(x: 0, y: b.maxY - lay.pad - lay.extrude), in: ctx)
                ctx.restoreGState()
            } else { ctx.setFillColor(LayerColor.cg(l.color)); ctx.addPath(path); ctx.fillPath() }
            for (run, p) in color { LayerFont.draw([run], in: ctx, at: p) }
        }
    }

    // MARK: Ajustes próprios da imagem

    private static let looks: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 200 << 20; return c }()
    static func adjusted(_ id: String, _ a: LayerAdjust) -> CGImage? {
        guard let im = LayerAssets.image(id) else { return nil }
        if a.isIdentity { return im }
        let key = "\(id)|\(a.brightness)|\(a.contrast)|\(a.saturation)|\(a.hue)|\(a.blur)" as NSString
        if let hit = looks.object(forKey: key) { return hit }
        let r = CGRect(x: 0, y: 0, width: im.width, height: im.height)
        var c = CIImage(cgImage: im)
        let f = CIFilter.colorControls()
        f.inputImage = c; f.brightness = Float(a.brightness / 250); f.contrast = Float(1 + a.contrast / (a.contrast > 0 ? 100 : 160)); f.saturation = Float(1 + a.saturation / 100)
        c = f.outputImage ?? c
        if a.hue != 0 { let h = CIFilter.hueAdjust(); h.inputImage = c; h.angle = Float(a.hue * .pi / 180); c = h.outputImage ?? c }
        if a.blur > 0 {
            // Sem borda clampada: recortes transparentes desfocam também o contorno.
            c = c.applyingGaussianBlur(sigma: a.blur / 100 * Double(min(im.width, im.height)) * 0.06)
        }
        guard let out = ci.createCGImage(c, from: r, format: .RGBA8, colorSpace: LayerColor.space) else { return im }
        looks.setObject(out, forKey: key, cost: out.bytesPerRow * out.height)
        return out
    }

    // MARK: Regiões

    /// Desfoca ou pixeliza o que já está desenhado embaixo (foto e camadas).
    private static func region(_ l: PhotoLayer, in ctx: CGContext, size: CGSize) {
        let b = l.box(in: size), c = CGPoint(x: b.midX, y: b.midY), u = min(size.width, size.height) / 1000
        let m = ctx.ctm, k = ctx.pixelScale
        var spin = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: l.rotation * .pi / 180).translatedBy(x: -c.x, y: -c.y)
        let shape = l.round ? CGPath(ellipseIn: b, transform: &spin) : CGPath(rect: b, transform: &spin)
        let area = shape.boundingBoxOfPath.intersection(CGRect(origin: .zero, size: size))
        guard !area.isEmpty, let whole = ctx.makeImage() else { return }
        let px = area.applying(m).integral  // pixels, origem embaixo
        let H = CGFloat(whole.height), side = max(2, l.strength) * u * k
        let result: CGImage?
        if l.kind == .pixelate {
            // Blocos médios de verdade: reduz com média e amplia sem suavizar.
            let grid = CGRect(x: px.minX, y: H - px.maxY, width: px.width, height: px.height)
            let tw = max(1, Int((grid.width / side).rounded(.up))), th = max(1, Int((grid.height / side).rounded(.up)))
            let cover = CGRect(x: grid.minX, y: grid.minY, width: CGFloat(tw) * side, height: CGFloat(th) * side)
            result = blocks(whole, cover, tw, th)
            guard let small = result else { return }
            ctx.saveGState(); defer { ctx.restoreGState() }
            ctx.setAlpha(l.opacity); ctx.addPath(shape); ctx.clip()
            ctx.concatenate(m.inverted()); ctx.interpolationQuality = .none
            ctx.draw(small, in: CGRect(x: cover.minX, y: H - cover.maxY, width: cover.width, height: cover.height))
            return
        }
        let img = CIImage(cgImage: whole), pad = side * 3
        let src = img.cropped(to: px.insetBy(dx: -pad, dy: -pad).intersection(img.extent)).clampedToExtent()
        result = ci.createCGImage(src.applyingGaussianBlur(sigma: side), from: px, format: .RGBA8, colorSpace: LayerColor.space)
        guard let blurred = result else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setAlpha(l.opacity); ctx.addPath(shape); ctx.clip()
        ctx.concatenate(m.inverted()); ctx.draw(blurred, in: px)
    }
    private static func blocks(_ im: CGImage, _ r: CGRect, _ tw: Int, _ th: Int) -> CGImage? {
        let f = r.intersection(CGRect(x: 0, y: 0, width: im.width, height: im.height)).integral
        guard let crop = im.cropping(to: f), let c = CreateImageIO.canvas(crop.width, crop.height), let data = c.data else { return nil }
        c.drawUpright(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        guard let o = CreateImageIO.context(tw, th), let od = o.data else { return nil }
        let p = data.assumingMemoryBound(to: UInt8.self), q = od.assumingMemoryBound(to: UInt8.self), row = c.bytesPerRow
        let bw = r.width / CGFloat(tw), bh = r.height / CGFloat(th)
        for ty in 0..<th { for tx in 0..<tw {
            let x0 = Int(r.minX + CGFloat(tx) * bw - f.minX), x1 = Int(r.minX + CGFloat(tx + 1) * bw - f.minX)
            let y0 = Int(r.minY + CGFloat(ty) * bh - f.minY), y1 = Int(r.minY + CGFloat(ty + 1) * bh - f.minY)
            let ax = min(max(0, x0), c.width - 1), bx = min(c.width, max(ax + 1, x1)), ay = min(max(0, y0), c.height - 1), by = min(c.height, max(ay + 1, y1))
            var s = (0, 0, 0, 0), n = 0
            // Amostra até 32×32 por bloco: média fiel sem pesar em blocos enormes.
            let sx = max(1, (bx - ax) / 32), sy = max(1, (by - ay) / 32)
            for y in stride(from: ay, to: by, by: sy) { for x in stride(from: ax, to: bx, by: sx) {
                let i = y * row + x * 4
                s.0 += Int(p[i]); s.1 += Int(p[i + 1]); s.2 += Int(p[i + 2]); s.3 += Int(p[i + 3]); n += 1
            } }
            let j = ty * o.bytesPerRow + tx * 4
            q[j] = UInt8(s.0 / n); q[j + 1] = UInt8(s.1 / n); q[j + 2] = UInt8(s.2 / n); q[j + 3] = UInt8(s.3 / n)
        } }
        return o.makeImage()
    }

    /// Holofote: escurece tudo fora das áreas marcadas.
    private static func spotlights(_ layers: [PhotoLayer], in ctx: CGContext, size: CGSize) {
        let spots = layers.filter { $0.kind == .spotlight && !$0.hidden }
        guard let first = spots.first else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        let all = CGRect(origin: .zero, size: size)
        ctx.beginTransparencyLayer(in: all, auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(gray: 0, alpha: max(0, min(1, first.strength / 100)))); ctx.fill(all)
        ctx.setBlendMode(.clear)
        for l in spots {
            let b = l.box(in: size)
            var t = CGAffineTransform(translationX: b.midX, y: b.midY).rotated(by: l.rotation * .pi / 180).translatedBy(x: -b.midX, y: -b.midY)
            ctx.addPath(l.round ? CGPath(ellipseIn: b, transform: &t) : CGPath(rect: b, transform: &t)); ctx.fillPath()
        }
        ctx.endTransparencyLayer()
    }
}

// MARK: - Formas

enum LayerShapes {
    static func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        let k = max(0, min(radius, abs(r.width) / 2, abs(r.height) / 2))
        return k > 0 ? CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) : CGPath(rect: r, transform: nil)
    }
    static func gradient(_ colors: [CGColor], from a: CGPoint, to b: CGPoint, in ctx: CGContext) {
        guard let g = CGGradient(colorsSpace: LayerColor.space, colors: colors as CFArray, locations: nil) else { return }
        ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    static func polygon(_ pts: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        if pts.count > 2 { p.addLines(between: pts); p.closeSubpath() }
        return p
    }
    static func star(_ c: CGPoint, rx: CGFloat, ry: CGFloat, n: Int, start: Double = 0, _ k: (Bool) -> Double) -> CGPath {
        polygon((0..<(n * 2)).map { i in
            let a: CGFloat = start + CGFloat(i) / CGFloat(n) * CGFloat.pi, r: CGFloat = k(i % 2 == 1)
            return CGPoint(x: c.x + cos(a) * rx * r, y: c.y + sin(a) * ry * r)
        })
    }

    static func box(_ l: PhotoLayer, _ b: CGRect, in ctx: CGContext, u: CGFloat) {
        let s = l.shape, w = l.lineWidth * u
        let path = l.kind == .rect ? rounded(b, s.radius * u) : CGPath(ellipseIn: b, transform: nil)
        if let edge = s.edge, w > 0 {
            ctx.setStrokeColor(LayerColor.cg(edge)); ctx.setLineWidth(w + 2 * edgeWidth(l) * u); ctx.addPath(path); ctx.strokePath()
        }
        if let fill = s.fill {
            if s.gloss {
                ctx.saveGState(); ctx.addPath(path); ctx.clip()
                gradient([LayerColor.lighter(fill, 0.35), LayerColor.cg(fill)], from: CGPoint(x: 0, y: b.minY), to: CGPoint(x: 0, y: b.maxY), in: ctx)
                ctx.restoreGState()
            } else { ctx.setFillColor(LayerColor.cg(fill)); ctx.addPath(path); ctx.fillPath() }
        }
        if w > 0 {
            if s.dash { ctx.setLineDash(phase: 0, lengths: [w * 2.5, w * 2]) }
            ctx.setStrokeColor(LayerColor.cg(l.color)); ctx.setLineWidth(w); ctx.addPath(path); ctx.strokePath()
        }
    }
    static func edgeWidth(_ l: PhotoLayer) -> Double { l.shape.edgeWidth ?? max(1.5, l.lineWidth * 0.45) }

    static func line(_ l: PhotoLayer, from a: CGPoint, to b: CGPoint, in ctx: CGContext, u: CGFloat) {
        let s = l.shape, w = max(0.5, l.lineWidth * u), color = LayerColor.cg(l.color)
        let ew = edgeWidth(l) * u, ctrl = CGPoint(x: (a.x + b.x) / 2 - (b.y - a.y) * 0.25, y: (a.y + b.y) / 2 + (b.x - a.x) * 0.25)
        if l.kind == .arrow, s.arrow != .line {
            let path = polygon(fatArrow(from: a, to: b, width: w, block: s.arrow == .block, both: s.both, control: s.curve ? ctrl : nil))
            if let edge = s.edge { ctx.setStrokeColor(LayerColor.cg(edge)); ctx.setLineWidth(2 * ew); ctx.addPath(path); ctx.strokePath() }
            if s.gloss {
                ctx.addPath(path); ctx.clip()
                gradient([LayerColor.lighter(l.color, 0.3), color], from: a, to: b, in: ctx)
            } else { ctx.setFillColor(color); ctx.addPath(path); ctx.fillPath() }
            return
        }
        let arrow = l.kind == .arrow, head = max(7 * u, w * 3.6), cut = arrow && !s.openHead ? head * 0.6 : 0
        // Direções de chegada nas duas pontas (a curva entra pelo ponto de controle).
        func toward(_ p: CGPoint, _ from: CGPoint, _ d: CGFloat) -> CGPoint {
            let n = max(0.001, p.distance(from)); return CGPoint(x: p.x - (p.x - from.x) / n * d, y: p.y - (p.y - from.y) / n * d)
        }
        let inB = s.curve ? ctrl : a, inA = s.curve ? ctrl : b
        let path = CGMutablePath()
        path.move(to: arrow && s.both ? toward(a, inA, cut) : a)
        let end = arrow ? toward(b, inB, cut) : b
        if s.curve { path.addQuadCurve(to: end, control: ctrl) } else { path.addLine(to: end) }
        func heads(_ outline: Bool) {
            guard arrow else { return }
            for (tip, from) in s.both ? [(b, inB), (a, inA)] : [(b, inB)] {
                let t: CGFloat = atan2(tip.y - from.y, tip.x - from.x), h = CGMutablePath()
                func wing(_ o: CGFloat, _ d: CGFloat) -> CGPoint { let a: CGFloat = t + o; return CGPoint(x: tip.x - d * cos(a), y: tip.y - d * sin(a)) }
                let p1 = wing(-0.45, head), p2 = wing(0.45, head)
                if s.openHead { h.move(to: p1); h.addLine(to: tip); h.addLine(to: p2); ctx.addPath(h); ctx.strokePath(); continue }
                h.addLines(between: [tip, p1, wing(0, head * 0.7), p2]); h.closeSubpath()
                ctx.addPath(h)
                if outline { ctx.strokePath() } else { ctx.fillPath() }
            }
        }
        if let edge = s.edge {
            ctx.setStrokeColor(LayerColor.cg(edge)); ctx.setLineWidth(w + 2 * ew); ctx.addPath(path); ctx.strokePath()
            ctx.setLineWidth(s.openHead ? w + 2 * ew : 2 * ew); heads(true)
        }
        ctx.setStrokeColor(color); ctx.setFillColor(color); ctx.setLineWidth(w)
        if s.dash { ctx.setLineDash(phase: 0, lengths: [w * 2.5, w * 2]) }
        ctx.addPath(path); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: []); heads(false)
    }

    /// Seta cheia: "afilada" (fina na cauda) ou "bloco".
    static func fatArrow(from a: CGPoint, to b: CGPoint, width W: CGFloat, block: Bool, both: Bool, control c: CGPoint?) -> [CGPoint] {
        let len = max(1, a.distance(b))
        let headL = min(len * (both ? 0.32 : 0.45), W * (block ? 2.6 : 3.4)), headW = W * (block ? 1.35 : 1.7)
        let end = W * (block ? 0.55 : 0.6), start = both ? end : W * (block ? 0.55 : 0.1)
        func at(_ t: CGFloat) -> (CGPoint, CGPoint) {
            guard let c else { return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), CGPoint(x: b.x - a.x, y: b.y - a.y)) }
            let v = 1 - t
            return (CGPoint(x: v * v * a.x + 2 * v * t * c.x + t * t * b.x, y: v * v * a.y + 2 * v * t * c.y + t * t * b.y),
                    CGPoint(x: 2 * v * (c.x - a.x) + 2 * t * (b.x - c.x), y: 2 * v * (c.y - a.y) + 2 * t * (b.y - c.y)))
        }
        let t0 = both ? headL / len : 0, t1 = 1 - headL / len, n = c == nil ? 2 : 24
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in 0...n {
            let f = CGFloat(i) / CGFloat(n), (p, d) = at(t0 + (t1 - t0) * f), l = max(0.001, hypot(d.x, d.y)), hw = start + (end - start) * f
            left.append(CGPoint(x: p.x - d.y / l * hw, y: p.y + d.x / l * hw)); right.append(CGPoint(x: p.x + d.y / l * hw, y: p.y - d.x / l * hw))
        }
        func head(_ t: CGFloat, _ tip: CGPoint, _ back: CGFloat) -> [CGPoint] {
            let (p, d) = at(t), l = max(0.001, hypot(d.x, d.y)), nx = -d.y / l, ny = d.x / l, wing = block ? 0 : headL * 0.12
            let ux = d.x / l * back * wing, uy = d.y / l * back * wing
            return [CGPoint(x: p.x + nx * headW - ux, y: p.y + ny * headW - uy), tip, CGPoint(x: p.x - nx * headW - ux, y: p.y - ny * headW - uy)]
        }
        var pts = left + head(t1, b, 1) + right.reversed()
        if both { pts += head(t0, a, -1).reversed() }
        return pts
    }

    // MARK: Balões

    static func balloonPath(_ kind: LayerBalloon.Kind, _ b: CGRect, seed: UUID) -> CGPath {
        let c = CGPoint(x: b.midX, y: b.midY), rx = b.width / 2, ry = b.height / 2
        func on(_ a: CGFloat, _ k: CGFloat) -> CGPoint { CGPoint(x: c.x + cos(a) * rx * k, y: c.y + sin(a) * ry * k) }
        var rnd = SeededRandom(seed)
        switch kind {
        case .caption: return CGPath(rect: b, transform: nil)
        case .round: return rounded(b, min(b.width, b.height) * 0.28)
        case .thought:
            let n = max(9, Int(((b.width + b.height) / max(1, min(b.width, b.height) * 0.32)).rounded())), p = CGMutablePath()
            for i in 0...n {
                let q = on(CGFloat(i) / CGFloat(n) * 2 * .pi, 0.86)
                if i == 0 { p.move(to: q); continue }
                p.addQuadCurve(to: q, control: on((CGFloat(i) - 0.5) / CGFloat(n) * 2 * .pi, 1.12 + rnd.next() * 0.1))
            }
            p.closeSubpath(); return p
        case .shout, .scream: return star(c, rx: rx, ry: ry, n: kind == .scream ? 22 : 16) { $0 ? 0.78 + rnd.next() * 0.05 : 1.06 + rnd.next() * 0.18 }
        case .electric: return star(c, rx: rx, ry: ry, n: 16) { $0 ? 0.93 : 1.04 }
        case .speech, .whisper: return CGPath(ellipseIn: b, transform: nil)
        }
    }
    static func tailPath(_ kind: LayerBalloon.Kind, _ b: CGRect, tip: CGPoint) -> CGPath? {
        let c = CGPoint(x: b.midX, y: b.midY), rx = max(1, b.width / 2), ry = max(1, b.height / 2)
        let nx = (tip.x - c.x) / rx, ny = (tip.y - c.y) / ry
        if nx * nx + ny * ny < 1.1 { return nil }
        let a: CGFloat = atan2(ny, nx), spread: CGFloat = kind == .caption ? 0.12 : 0.2, inset: CGFloat = kind == .caption || kind == .round ? 0.92 : 0.8
        func on(_ a: CGFloat) -> CGPoint { CGPoint(x: c.x + cos(a) * rx * inset, y: c.y + sin(a) * ry * inset) }
        let p1 = on(a - spread), p2 = on(a + spread)
        let p = CGMutablePath(); p.move(to: p1)
        if [.shout, .scream, .electric].contains(kind) {
            let m = CGPoint(x: (p1.x + tip.x) / 2, y: (p1.y + tip.y) / 2), dx = -(tip.y - c.y) * 0.08, dy = (tip.x - c.x) * 0.08
            p.addLine(to: CGPoint(x: m.x + dx, y: m.y + dy)); p.addLine(to: CGPoint(x: m.x - dx * 0.4, y: m.y - dy * 0.4)); p.addLine(to: tip); p.addLine(to: p2)
        } else {
            let m = CGPoint(x: (c.x + tip.x) / 2 + (tip.y - c.y) * 0.075, y: (c.y + tip.y) / 2 - (tip.x - c.x) * 0.075)
            p.addQuadCurve(to: tip, control: m); p.addQuadCurve(to: p2, control: m)
        }
        p.closeSubpath()
        return p
    }
    static func balloon(_ l: PhotoLayer, _ box: CGRect, reveal: Double, in ctx: CGContext, u: CGFloat) {
        let k = l.balloon, sw = k.strokeWidth * u, t = l.text, em = t.size * u
        let card = k.kind == .caption || k.kind == .round
        let padX = box.width * (card ? 0.08 : 0.17), padY = box.height * (card ? 0.1 : 0.2)
        var font = LayerFont.make(t.font, size: em, bold: t.bold, italic: t.italic), size = em
        var lines = TextLayout.wrap(t.shown, font: font, kern: t.spacing * em, limit: max(4, box.width - padX * 2))
        // O texto sempre cabe: o balão cresce até 40% e depois a letra diminui.
        var b = box, total = CGFloat(lines.count) * size * t.lineHeight
        if total + padY * 2 > b.height { let g = min(box.height * 0.4, total + padY * 2 - b.height); b = b.insetBy(dx: 0, dy: -g / 2) }
        while total + padY * 1.4 > b.height, size > em * 0.3 {
            size *= 0.93; font = LayerFont.make(t.font, size: size, bold: t.bold, italic: t.italic)
            lines = TextLayout.wrap(t.shown, font: font, kern: t.spacing * size, limit: max(4, box.width - padX * 2)); total = CGFloat(lines.count) * size * t.lineHeight
        }
        let body = balloonPath(k.kind, b, seed: l.id)
        var parts: [CGPath] = [body]
        if k.tail {
            let tip = CGPoint(x: box.midX + k.tailX * box.width, y: box.midY + k.tailY * box.height)
            if k.kind == .thought {
                let a = atan2(tip.y - b.midY, tip.x - b.midX), e = CGPoint(x: b.midX + cos(a) * b.width * 0.48, y: b.midY + sin(a) * b.height * 0.48), r0 = min(b.width, b.height) * 0.11
                for i in 0..<3 {
                    let f = Double(i + 1) / 3.2, r = r0 * (1 - Double(i) * 0.28)
                    parts.append(CGPath(ellipseIn: CGRect(x: e.x + (tip.x - e.x) * f - r, y: e.y + (tip.y - e.y) * f - r, width: 2 * r, height: 2 * r), transform: nil))
                }
            } else if let p = tailPath(k.kind, b, tip: tip) { parts.append(p) }
        }
        // Traço dobrado por baixo do preenchimento: balão e rabicho viram uma forma só.
        if sw > 0 {
            ctx.setStrokeColor(LayerColor.cg(k.stroke)); ctx.setLineWidth(sw * 2)
            if k.kind == .whisper { ctx.setLineCap(.butt); ctx.setLineDash(phase: 0, lengths: [sw * 3, sw * 2.2]) }
            for p in parts { ctx.addPath(p); ctx.strokePath() }
            ctx.setLineDash(phase: 0, lengths: [])
        }
        ctx.setFillColor(LayerColor.cg(k.fill))
        for p in parts { ctx.addPath(p); ctx.fillPath() }
        var left = reveal < 1 ? Int((Double(t.shown.count) * reveal).rounded(.up)) : Int.max
        for (i, s) in lines.enumerated() {
            let part = left == Int.max ? s : String(s.prefix(max(0, left)))
            if left != Int.max { left -= s.count + 1 }
            let x = t.align == .left ? b.minX + padX : t.align == .right ? b.maxX - padX : b.midX
            LayerFont.drawText(part, font: font, in: ctx, x: x, mid: b.midY - total / 2 + (CGFloat(i) + 0.5) * size * t.lineHeight, align: t.align, color: LayerColor.cg(l.color), kern: t.spacing * size)
        }
    }
}
