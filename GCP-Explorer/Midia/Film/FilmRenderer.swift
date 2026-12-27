import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import ImageIO
import Metal
import UIKit

/// Fotos do filme, já giradas e em sRGB, com limite de memória.
final class FilmPhotos: @unchecked Sendable {
    static let shared = FilmPhotos()
    private final class Entry { let image: CIImage; init(_ i: CIImage) { image = i } }
    private let cache = NSCache<NSString, Entry>()
    private init() { cache.totalCostLimit = 420_000_000 }

    static func load(_ url: URL, side: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
    func image(_ url: URL, side: Int) -> CIImage? {
        let key = "\(url.path)|\(side)" as NSString
        if let e = cache.object(forKey: key) { return e.image }
        guard let cg = Self.load(url, side: side),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: FilmColor.space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        let r = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.fill(r); ctx.draw(cg, in: r)
        guard let flat = ctx.makeImage() else { return nil }
        let out = CIImage(cgImage: flat, options: [.colorSpace: NSNull()])
        cache.setObject(Entry(out), forKey: key, cost: cg.width * cg.height * 4)
        return out
    }
}

/// Retrato imutável do projeto usado para pintar quadros.
struct FilmScene {
    var project: FilmProject
    var slots: [FilmProject.Slot]
    var total: Double
    var photos: [UUID: URL] = [:]
    /// Orientação de cada vídeo (por mídia).
    var transforms: [UUID: CGAffineTransform] = [:]
    var accent = "#8b9cff"
    var photoSide = 2560

    init(_ p: FilmProject) { project = p; slots = p.layout(); total = slots.last?.end ?? 0 }

    func active(at t: Double) -> [FilmProject.Slot] {
        guard let last = slots.last else { return [] }
        let t = min(max(0, t), last.end - 1e-6)
        return Array(slots.filter { t >= $0.start && t < $0.end }.prefix(2))
    }
}

final class FilmRenderer {
    static let context: CIContext = {
        let o: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false, .highQualityDownsample: true]
        return MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: o) } ?? CIContext(options: o)
    }()

    let size: CGSize
    private var W: CGFloat { size.width }
    private var H: CGFloat { size.height }
    private var U: CGFloat { min(size.width, size.height) }
    private var k: CGFloat { U / 1080 }
    private var full: CGRect { CGRect(origin: .zero, size: size) }
    private var pools: [String: CVPixelBufferPool] = [:]
    private lazy var black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: full)
    private lazy var white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: full)
    private static let noise: CIImage? = {
        let n = 256
        var g = SystemRandomNumberGenerator()
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) { let v = UInt8.random(in: 0...255, using: &g); px[4 * i] = v; px[4 * i + 1] = v; px[4 * i + 2] = v; px[4 * i + 3] = 255 }
        return CIImage(bitmapData: Data(px), bytesPerRow: n * 4, size: CGSize(width: n, height: n), format: .RGBA8, colorSpace: nil)
    }()

    init(size: CGSize) { self.size = size }

    // MARK: Quadro completo

    func frame(_ scene: FilmScene, at t: Double, source: (FilmProject.Slot) -> CIImage?) -> CIImage {
        let p = scene.project, layers = scene.active(at: t)
        var out: CIImage
        if layers.count == 2 {
            let a = layer(scene, layers[0], t, source), b = layer(scene, layers[1], t, source)
            let prog = FilmMath.clamp((t - layers[1].start) / max(1e-6, layers[0].transOut))
            out = transition(layers[0].clip.transition.type, a, b, CGFloat(FilmMath.ease(prog)))
        } else if let one = layers.first { out = layer(scene, one, t, source) } else { out = black }
        if p.vignette > 0 { out = radial([(0, CIColor(red: 0, green: 0, blue: 0, alpha: 0)), (1, CIColor(red: 0, green: 0, blue: 0, alpha: p.vignette))], r0: U * 0.35, r1: hypot(W, H) / 2).composited(over: out) }
        if p.grain > 0, let noise = Self.noise {
            let n = (t * 24).rounded(.down), s = max(1, U / 720)
            let tile = noise.applyingFilter("CIAffineTile", parameters: ["inputTransform": NSValue(cgAffineTransform: CGAffineTransform(scaleX: s, y: s).translatedBy(x: CGFloat(FilmMath.rnd(n)) * 256, y: CGFloat(FilmMath.rnd(n + 9)) * 256))]).cropped(to: full)
            out = tile.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: out]).alpha(CGFloat(p.grain) * 0.5).composited(over: out)
        }
        if p.letterbox {
            let bar = (H * 0.1).rounded()
            out = black.cropped(to: CGRect(x: 0, y: 0, width: W, height: bar)).composited(over: out)
            out = black.cropped(to: CGRect(x: 0, y: H - bar, width: W, height: bar)).composited(over: out)
        }
        return overlays(p.overlays, at: t, over: out).cropped(to: full)
    }

    // MARK: Clipe

    private func layer(_ scene: FilmScene, _ s: FilmProject.Slot, _ t: Double, _ source: (FilmProject.Slot) -> CIImage?) -> CIImage {
        let c = s.clip, local = t - s.start
        var out = black
        switch c.kind {
        case .title: out = paint(scale: 0.25) { FilmOverlayDraw.titleBackground($0, c.background, local) } ?? black
        case .photo: if let url = scene.photos[c.mediaID], let img = FilmPhotos.shared.image(url, side: scene.photoSide) { out = place(img, c, scene, local, s.length) }
        case .video:
            if let raw = source(s) {
                var img = raw.transformed(by: CGAffineTransform(translationX: -raw.extent.minX, y: -raw.extent.minY))
                if let m = scene.transforms[c.mediaID], !m.isIdentity {
                    let h = img.extent.height
                    img = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h).concatenating(CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: 0, ty: 0)).concatenating(CGAffineTransform(scaleX: 1, y: -1)))
                    img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
                }
                out = place(img, c, scene, local, s.length)
            }
        }
        if let tx = c.text, !tx.text.isEmpty || !tx.sub.isEmpty {
            let light = c.kind == .title && c.background == "white"
            if let img = paint({ FilmOverlayDraw.clipText($0, tx, font: scene.project.font, accent: scene.accent, light: light, local: local, length: s.length) }) { out = img.composited(over: out) }
        }
        let d = min(0.6, s.length / 2), left = s.length - local
        if c.entry != "none", local < d { out = transition(c.entry, black, out, CGFloat(FilmMath.ease(local / d))) }
        if c.exit != "none", left < d { out = transition(c.exit, out, black, CGFloat(FilmMath.ease(1 - left / d))) }
        var dark = 1.0
        if c.fadeIn > 0, local < c.fadeIn { dark *= local / c.fadeIn }
        if c.fadeOut > 0, left < c.fadeOut { dark *= left / c.fadeOut }
        if dark < 1 { out = out.alpha(CGFloat(FilmMath.clamp(dark))).composited(over: black) }
        return out.cropped(to: full)
    }

    private func place(_ img: CIImage, _ c: FilmClip, _ scene: FilmScene, _ local: Double, _ len: Double) -> CIImage {
        let rot = ((c.rotation % 360) + 360) % 360, turned = rot == 90 || rot == 270
        let e = img.extent
        guard e.width > 0, e.height > 0 else { return black }
        let sw = turned ? e.height : e.width, sh = turned ? e.width : e.height
        let contain = c.fit == "contain" || (c.fit != "cover" && !c.follow && abs(log((sw / sh) / (W / H))) > 0.28)
        var zoom: CGFloat = 1, dx: CGFloat = 0, dy: CGFloat = 0
        if c.kenBurns {
            let hs = Int(c.id.uuid.0) &* 31 &+ Int(c.id.uuid.5), prog = CGFloat(FilmMath.clamp(local / max(0.1, len)))
            zoom = hs % 2 == 0 ? 1.02 + 0.14 * prog : 1.16 - 0.14 * prog
            let ang = CGFloat((hs >> 3) % 8) * .pi / 4
            dx = cos(ang) * 0.035 * W * (prog - 0.5); dy = sin(ang) * 0.035 * H * (prog - 0.5)
        }
        let upright = img.transformed(by: CGAffineTransform(translationX: -e.midX, y: -e.midY)
            .concatenating(CGAffineTransform(scaleX: c.flipH ? -1 : 1, y: c.flipV ? -1 : 1))
            .concatenating(CGAffineTransform(rotationAngle: -CGFloat(rot) * .pi / 180)))
        var back = black
        if contain {
            // fundo desfocado com a própria imagem
            let ks = max(W / 16 / sw, H / 16 / sh), small = CGRect(x: -W / 32, y: -H / 32, width: W / 16, height: H / 16)
            let blurred = upright.transformed(by: CGAffineTransform(scaleX: ks, y: ks)).cropped(to: small).clampedToExtent().applyingGaussianBlur(sigma: Double(U / 16 * 0.045)).cropped(to: small)
            back = matrix(blurred.transformed(by: CGAffineTransform(scaleX: 16 * 1.12, y: 16 * 1.12).concatenating(CGAffineTransform(translationX: W / 2, y: H / 2))), FilmLooks.product([FilmLooks.brightness(0.55), FilmLooks.saturate(1.2)])).composited(over: black)
        }
        zoom *= CGFloat(c.zoom); dx += CGFloat(c.panX) * W; dy += CGFloat(c.panY) * H
        let s = (contain ? min(W / sw, H / sh) : max(W / sw, H / sh)) * zoom
        let dw = sw * s, dh = sh * s
        if c.follow, !c.track.isEmpty, !contain {
            let at = Self.track(c.track, c.kind == .video ? c.sourceTime(local) : 0), mx = max(0, (dw - W) / 2), my = max(0, (dh - H) / 2)
            dx += min(mx, max(-mx, (0.5 - at.x) * dw)); dy += min(my, max(-my, (0.5 - at.y) * dh))
        }
        var front = upright.transformed(by: CGAffineTransform(scaleX: s, y: s).concatenating(CGAffineTransform(translationX: W / 2 + dx, y: H / 2 - dy))).cropped(to: full)
        let look = c.look.isEmpty ? scene.project.look : c.look
        if let m = FilmLooks.matrix(look, brightness: c.brightness, contrast: c.contrast, saturation: c.saturation) { front = matrix(front, m) }
        if look == "dream" { let e = front.extent; front = front.clampedToExtent().applyingGaussianBlur(sigma: Double(0.6 * max(1, k * 1.5))).cropped(to: e) }
        return front.composited(over: back).cropped(to: full)
    }
    static func track(_ tr: [FilmTrackPoint], _ t: Double) -> CGPoint {
        guard let first = tr.first, let last = tr.last else { return CGPoint(x: 0.5, y: 0.5) }
        if t <= first.t { return CGPoint(x: first.x, y: first.y) }
        for i in 1..<max(1, tr.count) where t <= tr[i].t {
            let a = tr[i - 1], b = tr[i], q = (t - a.t) / max(1e-3, b.t - a.t)
            return CGPoint(x: a.x + (b.x - a.x) * q, y: a.y + (b.y - a.y) * q)
        }
        return CGPoint(x: last.x, y: last.y)
    }

    private func matrix(_ i: CIImage, _ m: FilmLooks.Matrix) -> CIImage {
        i.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: m[0][0], y: m[0][1], z: m[0][2], w: 0), "inputGVector": CIVector(x: m[1][0], y: m[1][1], z: m[1][2], w: 0),
            "inputBVector": CIVector(x: m[2][0], y: m[2][1], z: m[2][2], w: 0), "inputBiasVector": CIVector(x: m[0][3], y: m[1][3], z: m[2][3], w: 0),
        ]).applyingFilter("CIColorClamp")
    }

    // MARK: Elementos

    func overlays(_ list: [FilmOverlay], at t: Double, over base: CIImage) -> CIImage {
        var out = base
        var batch: [FilmOverlay] = []
        func flush() {
            guard !batch.isEmpty else { return }
            let now = batch
            batch = []
            if let img = paint({ x in for o in now { FilmOverlayDraw.draw(x, o, local: t - o.start) } }) { out = img.composited(over: out) }
        }
        for o in list where t >= o.start && t < o.end {
            let local = t - o.start
            if o.kind == .shape, o.shape == "blur" || o.shape == "pixelate" {
                flush()
                let st = FilmAnimState(o, local), v = o.values(at: local), sc = CGFloat(max(0.01, v.scale * st.s)), a = CGFloat(FilmMath.clamp(v.opacity * st.a))
                let w = CGFloat(o.w) * W * sc, h = CGFloat(o.h) * H * sc
                let r = CGRect(x: CGFloat(v.x + st.dx) * W - w / 2, y: H - CGFloat(v.y + st.dy) * H - h / 2, width: w, height: h).intersection(full)
                guard !r.isNull, r.width > 2, r.height > 2, a > 0.01 else { continue }
                var fx = o.shape == "blur" ? out.clampedToExtent().applyingGaussianBlur(sigma: Double(max(4, U * 0.02 * CGFloat(o.amount))))
                    : out.clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(4, U * 0.025 * CGFloat(o.amount)), kCIInputCenterKey: CIVector(x: r.midX, y: r.midY)])
                fx = fx.cropped(to: r)
                if o.round, let m = mask({ $0.cg.fillEllipse(in: CGRect(x: r.minX, y: self.H - r.maxY, width: r.width, height: r.height)) }) { fx = fx.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputMaskImageKey: m, kCIInputBackgroundImageKey: CIImage.empty()]) }
                out = fx.alpha(a).composited(over: out)
            } else if o.animIn == "blur", local < o.inDur {
                flush()
                let sigma = FilmAnimState(o, local).blur * Double(k)
                if let img = paint({ FilmOverlayDraw.draw($0, o, local: local) }) { out = img.applyingGaussianBlur(sigma: sigma).cropped(to: full).composited(over: out) }
            } else { batch.append(o) }
        }
        flush()
        return out
    }

    /// Pinta num bitmap do tamanho do quadro (ou menor, para degradês) e devolve como imagem.
    func paint(scale: CGFloat = 1, _ body: (FilmCanvas) -> Void) -> CIImage? {
        let w = max(2, Int((W * scale).rounded())), h = max(2, Int((H * scale).rounded())), key = "\(w)x\(h)"
        if pools[key] == nil {
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                                          kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pools[key])
        }
        var made: CVPixelBuffer?
        guard let pool = pools[key], CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        guard let data = CVPixelBufferGetBaseAddress(buffer) else { CVPixelBufferUnlockBaseAddress(buffer, []); return nil }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        memset(data, 0, row * h)
        if let cg = CGContext(data: data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: FilmColor.space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            body(FilmCanvas(cg, width: CGFloat(w), height: CGFloat(h)))
            cg.flush()
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let img = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        return scale == 1 ? img : img.clampedToExtent().transformed(by: CGAffineTransform(scaleX: W / CGFloat(w), y: H / CGFloat(h))).cropped(to: full)
    }
    private func mask(_ body: (FilmCanvas) -> Void) -> CIImage? { paint { $0.fill("#ffffff"); body($0) } }

    private func radial(_ stops: [(CGFloat, CIColor)], r0: CGFloat, r1: CGFloat) -> CIImage {
        let f = CIFilter.radialGradient()
        f.center = CGPoint(x: W / 2, y: H / 2); f.radius0 = Float(r0); f.radius1 = Float(r1); f.color0 = stops[0].1; f.color1 = stops[1].1
        return (f.outputImage ?? CIImage.empty()).cropped(to: full)
    }

    // MARK: 45 transições

    func transition(_ type: String, _ a: CIImage, _ b: CIImage, _ p: CGFloat) -> CIImage {
        let sinp = sin(p * .pi), now = p < 0.5 ? a : b
        func over(_ i: CIImage, _ j: CIImage) -> CIImage { i.composited(over: j) }
        func move(_ i: CIImage, _ x: CGFloat, _ y: CGFloat = 0) -> CIImage { i.transformed(by: CGAffineTransform(translationX: x, y: -y)) }
        func zoom(_ i: CIImage, _ s: CGFloat) -> CIImage { i.transformed(by: CGAffineTransform(translationX: -W / 2, y: -H / 2).concatenating(CGAffineTransform(scaleX: s, y: s)).concatenating(CGAffineTransform(translationX: W / 2, y: H / 2))) }
        /// Retângulo com origem em cima.
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: H - y - h, width: max(0, w), height: max(0, h)) }
        func reveal(_ r: CGRect) -> CIImage { r.isEmpty ? a : over(b.cropped(to: r), a) }
        func reveal(_ body: (FilmCanvas) -> Void) -> CIImage {
            guard let m = mask(body) else { return p < 0.5 ? a : b }
            return b.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputMaskImageKey: m, kCIInputBackgroundImageKey: a])
        }
        func blur(_ i: CIImage, _ s: CGFloat) -> CIImage { s < 0.5 ? i : i.clampedToExtent().applyingGaussianBlur(sigma: Double(s * k)).cropped(to: full) }
        func covered(_ x: CGFloat, _ y: CGFloat) -> CIImage {
            // o quadro novo entra com sombra na borda
            let shadow = black.alpha(0.5).applyingGaussianBlur(sigma: Double(15 * k))
            return over(move(b, x, y), over(move(shadow, x, y), move(a, x == 0 ? 0 : -(x > 0 ? 1 : -1) * p * W * 0.3, y == 0 ? 0 : -(y > 0 ? 1 : -1) * p * H * 0.3)))
        }
        func screen(_ top: CIImage, _ bottom: CIImage) -> CIImage { top.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: bottom]) }
        func fit(_ i: CIImage, _ r: CGRect) -> CIImage { r.width < 0.5 ? CIImage.empty() : i.transformed(by: CGAffineTransform(scaleX: r.width / W, y: r.height / H).concatenating(CGAffineTransform(translationX: r.minX, y: r.minY))) }
        let c = CGPoint(x: W / 2, y: H / 2)
        var out: CIImage
        switch type {
        case "none": out = now
        case "black", "white":
            let base = type == "black" ? black : white
            out = over(now.alpha(p < 0.5 ? 1 - p * 2 : p * 2 - 1), base)
        case "flash": out = over(white.alpha(max(0, 1 - abs(p - 0.5) * 4)), now)
        case "slide": out = covered((1 - p) * W, 0)
        case "slideR": out = covered(-(1 - p) * W, 0)
        case "slideUp": out = covered(0, (1 - p) * H)
        case "slideDown": out = covered(0, -(1 - p) * H)
        case "push": out = over(move(b, (1 - p) * W), move(a, -p * W))
        case "pushR": out = over(move(b, -(1 - p) * W), move(a, p * W))
        case "pushUp": out = over(move(b, 0, (1 - p) * H), move(a, 0, -p * H))
        case "pushDown": out = over(move(b, 0, -(1 - p) * H), move(a, 0, p * H))
        case "whip":
            let both = over(move(b, (1 - p) * W), move(a, -p * W)).cropped(to: full)
            out = sinp > 0.03 ? both.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: 60 * sinp * k, kCIInputAngleKey: 0]).cropped(to: full) : both
        case "wipe": out = reveal(rect(0, 0, W * p, H))
        case "wipeR": out = reveal(rect(W * (1 - p), 0, W * p, H))
        case "wipeUp": out = reveal(rect(0, H * (1 - p), W, H * p))
        case "wipeDown": out = reveal(rect(0, 0, W, H * p))
        case "barnH": out = reveal(rect(W / 2 * (1 - p), 0, W * p, H))
        case "barnV": out = reveal(rect(0, H / 2 * (1 - p), W, H * p))
        case "square": let s = max(W, H) * p; out = reveal(rect(W / 2 - s / 2, H / 2 - s / 2, s, s).intersection(full))
        case "wipeDiag": let d = (W + H) * p * 1.05; out = reveal { $0.fillPath($0.lines([(0, 0), (d, 0), (0, d)], close: true)) }
        case "doors": out = over(move(a.cropped(to: CGRect(x: 0, y: 0, width: W / 2, height: H)), -p * W / 2), over(move(a.cropped(to: CGRect(x: W / 2, y: 0, width: W / 2, height: H)), p * W / 2), b))
        case "clock":
            out = reveal { x in
                let q = CGMutablePath()
                q.move(to: c); q.addRelativeArc(center: c, radius: hypot(self.W, self.H), startAngle: -.pi / 2, delta: .pi * 2 * p); q.closeSubpath()
                x.fillPath(q)
            }
        case "blinds": let n = 10, h = H / CGFloat(n); out = reveal { $0.cg.fill((0..<n).map { CGRect(x: 0, y: CGFloat($0) * h, width: self.W, height: h * p) }) }
        case "blindsV": let n = 12, w = W / CGFloat(n); out = reveal { $0.cg.fill((0..<n).map { CGRect(x: CGFloat($0) * w, y: 0, width: w * p, height: self.H) }) }
        case "checker":
            let cw = W / 8, rows = Int(max(1, (8 * H / W).rounded())), ch = H / CGFloat(rows)
            out = reveal { x in
                var r: [CGRect] = []
                for i in 0..<rows { for j in 0..<8 { r.append(CGRect(x: CGFloat(j) * cw, y: CGFloat(i) * ch, width: cw * min(1, max(0, p * 1.5 - CGFloat((i + j) % 2) * 0.5)), height: ch)) } }
                x.cg.fill(r)
            }
        case "dissolve":
            let s = max(4, (U / 22).rounded())
            out = reveal { x in
                var r: [CGRect] = [], i = 0.0
                for y in stride(from: CGFloat(0), to: self.H, by: s) { for xx in stride(from: CGFloat(0), to: self.W, by: s) { if FilmMath.rnd(i) < Double(p) { r.append(CGRect(x: xx, y: y, width: s, height: s)) }; i += 1 } }
                x.cg.setShouldAntialias(false); x.cg.fill(r)
            }
        case "circle": out = reveal { $0.circle(c.x, c.y, hypot(self.W, self.H) * 0.5 * p) }
        case "iris":
            let r = hypot(W, H) * 0.5 * abs(1 - p * 2)
            out = mask { $0.circle(c.x, c.y, r) }.map { now.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputMaskImageKey: $0, kCIInputBackgroundImageKey: black]) } ?? now
        case "diamond": let r = (W + H) * 0.55 * p; out = reveal { $0.fillPath($0.lines([(c.x, c.y - r), (c.x + r, c.y), (c.x, c.y + r), (c.x - r, c.y)], close: true)) }
        case "heart": out = p >= 1 ? b : reveal { $0.fillPath(FilmPaths.heart(c.x, c.y + self.H * 0.1 * p, max(self.W, self.H) * 1.7 * p)) }
        case "star": out = p >= 1 ? b : reveal { $0.fillPath(FilmPaths.star(c.x, c.y, max(self.W, self.H) * 1.45 * p)) }
        case "zoom": out = over(zoom(b, 0.85 + 0.15 * p).alpha(p), zoom(a, 1 + p * 0.5))
        case "zoomOut": out = over(zoom(b, 1.5 - 0.5 * p).alpha(p), a)
        case "zoomBlur":
            out = now
            if sinp > 0.01 { for i in 1..<5 { out = over(zoom(now, 1 + sinp * 0.06 * CGFloat(i)).alpha(0.22), out) } }
        case "blur": out = over(blur(b, (1 - p) * 18).alpha(p), blur(a, p * 18))
        case "spin":
            let ang = (p < 0.5 ? p : p - 1) * .pi * 0.5, s = 1 + sinp * 0.4
            out = over(now.transformed(by: CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: -ang)).concatenating(CGAffineTransform(scaleX: s, y: s)).concatenating(CGAffineTransform(translationX: c.x, y: c.y))), black)
        case "flip":
            let q = max(0.002, abs(cos(p * .pi)))
            out = over(now.transformed(by: CGAffineTransform(translationX: -c.x, y: 0).concatenating(CGAffineTransform(scaleX: q, y: 1)).concatenating(CGAffineTransform(translationX: c.x, y: 0))), black)
        case "cube": out = over(fit(a, rect(0, H * 0.04 * p, W * (1 - p), H * (1 - 0.08 * p))), over(fit(b, rect(W * (1 - p), H * 0.04 * (1 - p), W * p, H * (1 - 0.08 * (1 - p)))), black))
        case "shake":
            let dx = CGFloat(FilmMath.rnd((Double(p) * 30).rounded(.down)) - 0.5) * W * 0.05 * sinp, dy = CGFloat(FilmMath.rnd((Double(p) * 30).rounded(.down) + 77) - 0.5) * H * 0.05 * sinp
            out = over(move(over(b.alpha(p), a).cropped(to: full), dx, dy), black)
        case "glitch":
            out = now
            if sinp > 0.01 {
                for i in 0..<14 {
                    let n = Double(i), y = CGFloat(FilmMath.rnd(n + (Double(p) * 20).rounded(.down) * 31)) * H, h = H * (0.01 + CGFloat(FilmMath.rnd(n * 7)) * 0.06)
                    let off = CGFloat(FilmMath.rnd(n * 3 + (Double(p) * 30).rounded(.down)) - 0.5) * W * 0.25 * sinp
                    out = over(move((FilmMath.rnd(n) < 0.5 ? a : b).cropped(to: rect(0, y, W, h)), off), out)
                }
                let d = W * 0.012 * sinp
                let red = now.applyingFilter("CIColorMatrix", parameters: ["inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)])
                let cyan = now.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0)])
                out = screen(move(cyan, -d).cropped(to: full).alpha(0.35 * sinp), screen(move(red, d).cropped(to: full).alpha(0.35 * sinp), out))
            }
        case "pixelate":
            let s = 1 + sinp * 40 * k
            out = s < 1.5 ? now : now.clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: s, kCIInputCenterKey: CIVector(x: 0, y: 0)]).cropped(to: full)
        case "burn", "leak":
            out = over(b.alpha(p), a)
            let glow = paint(scale: 0.25) { x in
                let w = x.width, h = x.height
                if type == "burn" {
                    let o = CGPoint(x: w * (0.2 + 0.6 * p), y: h * 0.5)
                    x.radial(o, 0, o, max(w, h) * 0.9, [(0, "rgba(255,200,120,\(0.95 * sinp))"), (0.4, "rgba(255,110,40,\(0.6 * sinp))"), (1, "rgba(120,20,0,0)")])
                } else {
                    x.linear(CGPoint(x: w * (p - 0.5), y: 0), CGPoint(x: w * (p + 0.5), y: h), [(0, "rgba(255,90,160,0)"), (0.5, "rgba(255,170,90,\(0.8 * sinp))"), (1, "rgba(255,240,180,0)")])
                }
            }
            if let glow { out = screen(glow, out) }
        default: out = over(b.alpha(p), a)
        }
        return out.cropped(to: full)
    }
}

extension CIImage {
    /// Opacidade (imagens pré-multiplicadas).
    fileprivate func alpha(_ a: CGFloat) -> CIImage {
        a >= 0.999 ? self : applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, a))])
    }
}

/// Visuais do computador (mesmas contas dos filtros CSS), num só cálculo de cor.
enum FilmLooks {
    /// 3 linhas × (r, g, b, soma).
    typealias Matrix = [[CGFloat]]
    static let identity: Matrix = [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]
    static func brightness(_ v: CGFloat) -> Matrix { [[v, 0, 0, 0], [0, v, 0, 0], [0, 0, v, 0]] }
    static func contrast(_ v: CGFloat) -> Matrix { let o = 0.5 - 0.5 * v; return [[v, 0, 0, o], [0, v, 0, o], [0, 0, v, o]] }
    static func saturate(_ s: CGFloat) -> Matrix {
        [[0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0], [0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0], [0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0]]
    }
    static func sepia(_ v: CGFloat) -> Matrix {
        let s = 1 - v
        return [[0.393 + 0.607 * s, 0.769 - 0.769 * s, 0.189 - 0.189 * s, 0], [0.349 - 0.349 * s, 0.686 + 0.314 * s, 0.168 - 0.168 * s, 0], [0.272 - 0.272 * s, 0.534 - 0.534 * s, 0.131 + 0.869 * s, 0]]
    }
    static func hue(_ deg: CGFloat) -> Matrix {
        let c = cos(deg * .pi / 180), s = sin(deg * .pi / 180)
        return [[0.213 + c * 0.787 - s * 0.213, 0.715 - c * 0.715 - s * 0.715, 0.072 - c * 0.072 + s * 0.928, 0],
                [0.213 - c * 0.213 + s * 0.143, 0.715 + c * 0.285 + s * 0.140, 0.072 - c * 0.072 - s * 0.283, 0],
                [0.213 - c * 0.213 - s * 0.787, 0.715 - c * 0.715 + s * 0.715, 0.072 + c * 0.928 + s * 0.072, 0]]
    }
    /// Aplica na ordem dada.
    static func product(_ list: [Matrix]) -> Matrix {
        list.reduce(identity) { acc, m in
            (0..<3).map { r in
                (0..<4).map { c in
                    let v = m[r][0] * acc[0][c] + m[r][1] * acc[1][c] + m[r][2] * acc[2][c]
                    return c == 3 ? v + m[r][3] : v
                }
            }
        }
    }
    static func steps(_ id: String) -> [Matrix] {
        switch id {
        case "cinema": [contrast(1.16), saturate(1.12), sepia(0.08)]
        case "teal": [contrast(1.18), saturate(1.25), hue(-10)]
        case "warm": [sepia(0.22), saturate(1.25), brightness(1.04)]
        case "cool": [hue(14), saturate(1.08), contrast(1.06)]
        case "vivid": [saturate(1.48), contrast(1.12)]
        case "bw": [saturate(0), contrast(1.22)]
        case "sepia": [sepia(0.85), contrast(1.05)]
        case "retro": [sepia(0.38), contrast(0.92), brightness(1.06), saturate(0.82)]
        case "dream": [brightness(1.08), contrast(0.9), saturate(1.18)]
        case "drama": [contrast(1.32), saturate(0.85), brightness(0.95)]
        case "neon": [saturate(1.8), contrast(1.2), hue(18)]
        default: []
        }
    }
    static func matrix(_ id: String, brightness b: Double = 0, contrast c: Double = 0, saturation s: Double = 0) -> Matrix? {
        var m = steps(id)
        if b != 0 { m.append(brightness(1 + CGFloat(b) / 100)) }
        if c != 0 { m.append(contrast(1 + CGFloat(c) / 100)) }
        if s != 0 { m.append(saturate(1 + CGFloat(s) / 100)) }
        return m.isEmpty ? nil : product(m)
    }
}
