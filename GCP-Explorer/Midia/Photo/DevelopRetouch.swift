import CoreGraphics
import Foundation

// Correções de retrato, trocar cor, olhos vermelhos e céu (porta de beauty.js e retouch.js).
// Trabalham sobre pixels e viram um remendo (PixelEdit.patch): o original não muda.

struct FaceGeometry: Equatable {
    struct Eye: Equatable { var x: Double, y: Double, r: Double }
    struct Part: Equatable { var x: Double, y: Double, w: Double, h: Double }
    var box: CGRect
    var leftEye: Eye, rightEye: Eye
    var leftBrow: Part, rightBrow: Part
    var noseTop: Double
    var nose: Part
    var mouth: CGRect

    /// Pontos médios de um rosto de frente a partir da caixa.
    init(box b: CGRect) {
        box = b
        let x = Double(b.minX), y = Double(b.minY), w = Double(b.width), h = Double(b.height)
        leftEye = Eye(x: x + w * 0.31, y: y + h * 0.42, r: w * 0.062); rightEye = Eye(x: x + w * 0.69, y: y + h * 0.42, r: w * 0.062)
        leftBrow = Part(x: x + w * 0.29, y: y + h * 0.33, w: w * 0.27, h: h * 0.05); rightBrow = Part(x: x + w * 0.71, y: y + h * 0.33, w: w * 0.27, h: h * 0.05)
        noseTop = y + h * 0.44; nose = Part(x: x + w * 0.5, y: y + h * 0.62, w: w * 0.26, h: 0)
        mouth = CGRect(x: x + w * 0.32, y: y + h * 0.72, width: w * 0.36, height: h * 0.13)
    }
    func shifted(_ dx: Double, _ dy: Double) -> FaceGeometry {
        var f = self
        f.box = box.offsetBy(dx: -dx, dy: -dy); f.mouth = mouth.offsetBy(dx: -dx, dy: -dy)
        f.leftEye.x -= dx; f.rightEye.x -= dx; f.leftBrow.x -= dx; f.rightBrow.x -= dx; f.nose.x -= dx
        f.leftEye.y -= dy; f.rightEye.y -= dy; f.leftBrow.y -= dy; f.rightBrow.y -= dy; f.nose.y -= dy; f.noseTop -= dy
        return f
    }
    func scaled(_ k: Double) -> FaceGeometry {
        var f = self
        f.box = box.applying(CGAffineTransform(scaleX: k, y: k)); f.mouth = mouth.applying(CGAffineTransform(scaleX: k, y: k))
        for p in [\FaceGeometry.leftEye, \.rightEye] { f[keyPath: p].x *= k; f[keyPath: p].y *= k; f[keyPath: p].r *= k }
        for p in [\FaceGeometry.leftBrow, \.rightBrow, \.nose] { f[keyPath: p].x *= k; f[keyPath: p].y *= k; f[keyPath: p].w *= k; f[keyPath: p].h *= k }
        f.noseTop *= k
        return f
    }
}

enum RetouchKind: String, CaseIterable, Identifiable {
    case beautify, smooth, pimples, spots
    case tone_even, tone_light, tone_tan, tone_rosy, tone_warm, tone_cool
    case eyes_bright, eyes_big, dark_circles, eye_color
    case brow_define, brow_lift
    case teeth, lips
    case face_slim, face_long
    case nose_small, nose_long, nose_flat, nose_thin
    case slim, widen
    case hair
    var id: String { rawValue }
    /// Nome e explicação (português).
    var text: (name: String, hint: String) {
        switch self {
        case .beautify: ("Embelezar", "Tudo de uma vez: pele, manchas, olhos, olheiras e dentes, com suavidade.")
        case .smooth: ("Pele lisa", "Suaviza a pele mantendo a textura e os detalhes.")
        case .pimples: ("Espinhas", "Encontra e apaga espinhas e pontinhos.")
        case .spots: ("Manchas", "Uniformiza manchas e marcas da pele.")
        case .tone_even: ("Menos vermelho", "Tira vermelhidão e uniformiza o tom.")
        case .tone_light: ("Clarear", "Clareia a pele com naturalidade.")
        case .tone_tan: ("Bronzear", "Dá um bronzeado dourado.")
        case .tone_rosy: ("Rosado", "Um tom saudável e rosado.")
        case .tone_warm: ("Mais quente", "Esquenta só a pele.")
        case .tone_cool: ("Mais frio", "Esfria só a pele.")
        case .eyes_bright: ("Olhos vivos", "Clareia a íris e o branco dos olhos.")
        case .eyes_big: ("Aumentar olhos", "Aumenta os olhos com suavidade.")
        case .dark_circles: ("Olheiras", "Clareia as olheiras.")
        case .eye_color: ("Cor dos olhos", "Troca a cor da íris pela cor escolhida abaixo.")
        case .brow_define: ("Realçar", "Escurece e define as sobrancelhas.")
        case .brow_lift: ("Erguer", "Ergue as sobrancelhas um pouco.")
        case .teeth: ("Clarear dentes", "Tira o amarelado dos dentes.")
        case .lips: ("Cor dos lábios", "Pinta os lábios com a cor escolhida abaixo.")
        case .face_slim: ("Afinar rosto", "Afina as bochechas e a mandíbula.")
        case .face_long: ("Alongar rosto", "Alonga o queixo e a parte de baixo do rosto.")
        case .nose_small: ("Diminuir", "Diminui o nariz.")
        case .nose_long: ("Alongar", "Alonga o nariz para baixo.")
        case .nose_flat: ("Achatar", "Encurta e alarga a ponta do nariz.")
        case .nose_thin: ("Afinar", "Afina as laterais do nariz.")
        case .slim: ("Emagrecer", "Afina o corpo de cada pessoa.")
        case .widen: ("Engordar", "Alarga o corpo de cada pessoa.")
        case .hair: ("Mudar cor", "Pinta o cabelo com a cor escolhida abaixo.")
        }
    }
    static let sections: [(name: String, kinds: [RetouchKind])] = [
        ("Pele", [.beautify, .smooth, .pimples, .spots]),
        ("Tom de pele", [.tone_even, .tone_light, .tone_tan, .tone_rosy, .tone_warm, .tone_cool]),
        ("Olhos", [.eyes_bright, .eyes_big, .dark_circles, .eye_color]),
        ("Sobrancelhas", [.brow_define, .brow_lift]),
        ("Boca", [.teeth, .lips]),
        ("Rosto", [.face_slim, .face_long]),
        ("Nariz", [.nose_small, .nose_long, .nose_flat, .nose_thin]),
        ("Corpo", [.slim, .widen]),
        ("Cabelo", [.hair]),
    ]
}
enum RetouchBrush: String, CaseIterable, Identifiable {
    case push, bloat, pinch, heal, soften
    var id: String { rawValue }
    var text: (name: String, hint: String) {
        switch self {
        case .push: ("Deformar", "Arraste para empurrar a imagem (afinar, ajustar contornos).")
        case .bloat: ("Inflar", "Clique ou pinte para aumentar o que está sob o pincel.")
        case .pinch: ("Encolher", "Clique ou pinte para diminuir o que está sob o pincel.")
        case .heal: ("Corretor", "Pinte sobre espinhas, manchas ou marcas para apagar.")
        case .soften: ("Alisar", "Pinte para alisar a pele só onde quiser.")
        }
    }
}

/// Recorte em ponto flutuante (0–255), três planos.
struct Planes {
    let x: Int, y: Int, w: Int, h: Int
    var r: [Float], g: [Float], b: [Float]
    var n: Int { w * h }

    init?(_ img: PixelImage, _ rect: CGRect, pad: Double = 0) {
        guard rect.width.isFinite, rect.height.isFinite, rect.minX.isFinite, rect.minY.isFinite else { return nil }
        let W = Double(img.width), H = Double(img.height)
        let x0 = Int(max(0, min(W - 1, rect.minX - rect.width * pad)).rounded(.down)), y0 = Int(max(0, min(H - 1, rect.minY - rect.height * pad)).rounded(.down))
        let x1 = Int(min(W, max(0, rect.maxX + rect.width * pad)).rounded(.up)), y1 = Int(min(H, max(0, rect.maxY + rect.height * pad)).rounded(.up))
        guard x1 - x0 >= 4, y1 - y0 >= 4 else { return nil }
        x = x0; y = y0; w = x1 - x0; h = y1 - y0
        r = [Float](repeating: 0, count: w * h); g = r; b = r
        for j in 0..<h { for i in 0..<w {
            let q = ((y0 + j) * img.width + x0 + i) * 4, p = j * w + i
            r[p] = Float(img.data[q]); g[p] = Float(img.data[q + 1]); b[p] = Float(img.data[q + 2])
        } }
    }
    func paste(_ img: inout PixelImage) {
        func u(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v + 0.5))) }
        for j in 0..<h { for i in 0..<w {
            let q = ((y + j) * img.width + x + i) * 4, p = j * w + i
            img.data[q] = u(r[p]); img.data[q + 1] = u(g[p]); img.data[q + 2] = u(b[p])
        } }
    }
    func blurred(_ rad: Int) -> Planes {
        var o = self
        o.r = PixelMath.blur3(r, w, h, rad); o.g = PixelMath.blur3(g, w, h, rad); o.b = PixelMath.blur3(b, w, h, rad)
        return o
    }
    @inline(__always) func luma(_ p: Int) -> Float { 0.299 * r[p] + 0.587 * g[p] + 0.114 * b[p] }
}

enum PixelMath {
    static func blur3(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        guard r >= 1 else { return a }
        var c = a
        for _ in 0..<3 { c = GrayOps.box(c, w, h, r) }
        return c
    }
    @inline(__always) static func clamp(_ v: Float, _ a: Float = 0, _ b: Float = 1) -> Float { v < a ? a : v > b ? b : v }
    @inline(__always) static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = clamp((x - a) / (b - a)); return t * t * (3 - 2 * t) }
    @inline(__always) static func hsl(_ r0: Float, _ g0: Float, _ b0: Float) -> (h: Float, s: Float, l: Float) {
        let r = r0 / 255, g = g0 / 255, b = b0 / 255
        let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2
        if mx - mn < 1e-6 { return (0, 0, l) }
        let d = mx - mn, s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        let h: Float
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        return (h * 60, s, l)
    }
    @inline(__always) static func rgb(_ h0: Float, _ s: Float, _ l: Float) -> (Float, Float, Float) {
        if s <= 0 { return (l * 255, l * 255, l * 255) }
        var h = h0.truncatingRemainder(dividingBy: 360); if h < 0 { h += 360 }
        h /= 360
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
        @inline(__always) func f(_ t0: Float) -> Float {
            var t = t0; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        return (f(h + 1 / 3) * 255, f(h) * 255, f(h - 1 / 3) * 255)
    }
    @inline(__always) static func skin(_ r: Float, _ g: Float, _ b: Float) -> Float {
        let y = 0.299 * r + 0.587 * g + 0.114 * b
        if y < 30 || y > 250 { return 0 }
        let cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b, cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
        let dcb: Float = cb < 77 ? 77 - cb : cb > 127 ? cb - 127 : 0, dcr: Float = cr < 133 ? 133 - cr : cr > 175 ? cr - 175 : 0
        return clamp(1 - (dcb + dcr) / 9) * smooth(30, 55, y)
    }
    static func hueDistance(_ a: Float, _ b: Float) -> Float { let d = abs(a - b).truncatingRemainder(dividingBy: 360); return d > 180 ? 360 - d : d }
    /// Lab (D65) de um pixel sRGB.
    static let linear: [Float] = (0..<256).map { let v = Float($0) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func lab(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> SIMD3<Float> {
        let R = linear[Int(r)], G = linear[Int(g)], B = linear[Int(b)]
        func f(_ t: Float) -> Float { t > 0.008856 ? cbrtf(t) : 7.787 * t + 16 / 116 }
        let x = f((0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047), y = f(0.2126 * R + 0.7152 * G + 0.0722 * B), z = f((0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883)
        return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
    }
}

enum Retouch {
    typealias M = PixelMath

    // MARK: Cores

    static let named: [(names: [String], hex: UInt32, tol: Float)] = [
        (["vermelho", "vermelha", "red", "rojo", "roja"], 0xe02424, 28), (["laranja", "orange", "naranja"], 0xff8a00, 22), (["amarelo", "amarela", "yellow", "amarillo"], 0xffd400, 22),
        (["dourado", "gold", "dorado"], 0xd4a017, 20), (["verde", "green"], 0x2ecc40, 48), (["ciano", "cyan", "turquesa", "aqua"], 0x00c8d6, 26), (["azul", "blue"], 0x2f6bff, 34),
        (["anil", "indigo", "marinho", "navy"], 0x2b2f8f, 26), (["roxo", "roxa", "purple", "morado", "violeta", "lilas"], 0x8e44ff, 34), (["magenta", "fucsia"], 0xe600c3, 26),
        (["rosa", "pink"], 0xff4fa3, 26), (["marrom", "brown", "castanho", "cafe"], 0x8b5a2b, 22), (["branco", "white", "blanco"], 0xffffff, 36), (["preto", "black", "negro"], 0x111111, 36),
        (["cinza", "gray", "grey", "gris"], 0x808080, 36), (["prata", "silver", "plata"], 0xc0c0c0, 36),
    ]
    struct Tone { var h: Float, s: Float, l: Float, tol: Float = 36; var gray: Bool { s < 0.12 } }
    /// Nome (pt/en/es) ou #rrggbb.
    static func tone(_ v: String) -> Tone? {
        let s = v.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
        var hex: UInt32?, tol: Float = 36
        let d = s.hasPrefix("#") ? String(s.dropFirst()) : s
        if d.count == 6, let n = UInt32(d, radix: 16) { hex = n } else if let c = named.first(where: { c in c.names.contains(s) || s.split(whereSeparator: { " -".contains($0) }).contains { c.names.contains(String($0)) } }) { hex = c.hex; tol = c.tol }
        guard let n = hex else { return nil }
        let c = M.hsl(Float((n >> 16) & 255), Float((n >> 8) & 255), Float(n & 255))
        return Tone(h: c.h, s: c.s, l: c.l, tol: tol)
    }
    static func dominant(_ img: PixelImage) -> Tone? {
        var bins = [Float](repeating: 0, count: 36)
        let n = img.width * img.height
        for p in stride(from: 0, to: n, by: max(1, n / 400_000)) {
            let c = M.hsl(Float(img.data[p * 4]), Float(img.data[p * 4 + 1]), Float(img.data[p * 4 + 2]))
            if c.s >= 0.25, c.l >= 0.08, c.l <= 0.92 { bins[Int(c.h / 10) % 36] += c.s }
        }
        var score = bins
        for i in 0..<36 { score[i] += (bins[(i + 35) % 36] + bins[(i + 1) % 36]) * 0.5 }
        guard let i = score.indices.max(by: { score[$0] < score[$1] }), score[i] > 0 else { return nil }
        return Tone(h: Float(i) * 10 + 5, s: 0.7, l: 0.5)
    }
    /// Troca uma faixa de tons por outra cor, mantendo luz e textura. Devolve quantos pixels mudaram.
    static func recolor(_ img: inout PixelImage, from f: Tone, to t: Tone, tolerance: Float?, strength: Float, mask: [UInt8]? = nil) -> Int {
        guard !f.gray else { return 0 }
        let tol = max(6, min(90, tolerance ?? f.tol)), w = img.width, h = img.height
        var counts = [Int](repeating: 0, count: h)
        img.data.withUnsafeMutableBufferPointer { d0 in counts.withUnsafeMutableBufferPointer { c0 in
            let d = GrayOps.Unsafe(d0), c = GrayOps.Unsafe(c0)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for p in (y * w)..<((y + 1) * w) {
                    let mk = mask.map { Float($0[p]) / 255 } ?? 1
                    if mk <= 0 { continue }
                    let i = p * 4, r = Float(d.p[i]), g = Float(d.p[i + 1]), b = Float(d.p[i + 2]), q = M.hsl(r, g, b)
                    let dh = M.hueDistance(q.h, f.h)
                    if dh >= tol { continue }
                    let k: Float = (1 - M.smooth(tol * 0.6, tol, dh)) * M.smooth(0.04, 0.14, q.s) * M.smooth(0.008, 0.045, q.l) * (1 - M.smooth(0.93, 0.995, q.l)) * strength * mk
                    if k <= 0.003 { continue }
                    let o: (Float, Float, Float)
                    if t.gray { o = M.rgb(0, 0, M.clamp(q.l + (t.l - 0.5) * 0.6)) } else {
                        var s = (q.h - f.h).truncatingRemainder(dividingBy: 360); if s > 180 { s -= 360 }; if s < -180 { s += 360 }
                        o = M.rgb(t.h + s * 0.45, M.clamp(q.s * 0.65 + t.s * 0.35 * min(1, q.s / 0.35)), M.clamp(q.l + (t.l - f.l) * 0.35 * k))
                    }
                    d.p[i] = UInt8(M.clamp(r + (o.0 - r) * k, 0, 255)); d.p[i + 1] = UInt8(M.clamp(g + (o.1 - g) * k, 0, 255)); d.p[i + 2] = UInt8(M.clamp(b + (o.2 - b) * k, 0, 255))
                    if k > 0.25 { c.p[y] += 1 }
                }
            }
        } }
        return counts.reduce(0, +)
    }

    // MARK: Pele

    static func faceSkin(_ a: Planes, _ f: FaceGeometry) -> [Float] {
        var m = [Float](repeating: 0, count: a.n)
        let cx = Double(f.box.midX), cy = Double(f.box.minY + f.box.height * 0.52), rx = Double(f.box.width) * 0.62, ry = Double(f.box.height) * 0.66
        for y in 0..<a.h { for x in 0..<a.w {
            let e = pow((Double(x) - cx) / rx, 2) + pow((Double(y) - cy) / ry, 2)
            if e < 1 { let p = y * a.w + x; m[p] = M.skin(a.r[p], a.g[p], a.b[p]) * Float(min(1, (1 - e) * 3)) }
        } }
        func cut(_ ex: Double, _ ey: Double, _ rx: Double, _ ry: Double, squared: Bool = true) {
            guard rx > 0, ry > 0 else { return }
            for y in max(0, Int(ey - ry))..<max(max(0, Int(ey - ry)), min(a.h, Int(ey + ry) + 1)) { for x in max(0, Int(ex - rx))..<max(max(0, Int(ex - rx)), min(a.w, Int(ex + rx) + 1)) {
                let q = pow((Double(x) - ex) / rx, 2) + pow((Double(y) - ey) / ry, 2)
                if q < 1 { m[y * a.w + x] *= Float(squared ? q * q : q) }
            } }
        }
        for b in [f.leftBrow, f.rightBrow] { cut(b.x, b.y, b.w * 0.62, b.h * 1.4 + 3) }
        cut(f.nose.x, f.nose.y - f.nose.w * 0.05, f.nose.w * 0.75, f.nose.w * 0.42)
        cut(Double(f.mouth.midX), Double(f.mouth.midY), Double(f.mouth.width) * 0.62, Double(f.mouth.height) * 0.8)
        for e in [f.leftEye, f.rightEye] { cut(e.x, e.y, e.r * 2, e.r * 1.4, squared: false) }
        return m
    }
    static func skinMask(_ a: Planes) -> [Float] { (0..<a.n).map { M.skin(a.r[$0], a.g[$0], a.b[$0]) } }

    private static let planes: [WritableKeyPath<Planes, [Float]>] = [\.r, \.g, \.b]

    static func smooth(_ a: Planes, _ mask: [Float], _ amount: Float, _ scale: Double) -> Planes {
        let r1 = max(2, Int((4 * scale).rounded())), big = a.blurred(r1), fine = a.blurred(1), mf = M.blur3(mask, a.w, a.h, max(2, r1))
        var o = a
        for c in planes {
            let s = a[keyPath: c], bg = big[keyPath: c], fn = fine[keyPath: c]
            var d = s
            for p in 0..<a.n {
                let k = mf[p] * amount
                if k <= 0.004 { continue }
                let edge = M.smooth(14, 40, abs(s[p] - bg[p]))
                d[p] = s[p] + (bg[p] + (s[p] - fn[p]) * 0.55 - s[p]) * k * (1 - edge * 0.85)
            }
            o[keyPath: c] = d
        }
        return o
    }
    static func even(_ a: Planes, _ mask: [Float], _ amount: Float, _ scale: Double) -> Planes {
        let mid = a.blurred(max(2, Int((6 * scale).rounded()))), large = a.blurred(max(4, Int((22 * scale).rounded()))), mf = M.blur3(mask, a.w, a.h, max(1, Int((6 * scale).rounded())))
        var o = a
        for c in planes {
            let m = mid[keyPath: c], l = large[keyPath: c]
            var d = a[keyPath: c]
            for p in 0..<a.n where mf[p] * amount > 0.004 { d[p] -= (m[p] - l[p]) * mf[p] * amount * 0.9 }
            o[keyPath: c] = d
        }
        return o
    }
    /// Pontos pequenos, mais escuros ou mais vermelhos que a pele em volta.
    static func blemishes(_ a: Planes, _ mask: [Float], _ scale: Double) -> [Float] {
        let R = max(3, Int((7 * scale).rounded())), n = a.n
        var lum = a.r, red = a.r
        for p in 0..<n { lum[p] = a.luma(p); red[p] -= (a.g[p] + a.b[p]) * 0.5 }
        let lb = M.blur3(lum, a.w, a.h, R), rb = M.blur3(red, a.w, a.h, R), lim = Float(9 + 4 * min(1.5, scale))
        var spot = [UInt8](repeating: 0, count: n)
        for p in 0..<n where mask[p] >= 0.55 { if lb[p] - lum[p] > lim || red[p] - rb[p] > 12 { spot[p] = 255 } }
        let maxA = max(12, Int(pow(Double(R) * 2.2, 2)))
        var out = [Float](repeating: 0, count: n)
        for c in Regions.components(spot, a.w, a.h) {
            let bw = c.maxX - c.minX + 1, bh = c.maxY - c.minY + 1, L = Double(max(bw, bh))
            let compact = L <= Double(R) * 2.6 && L <= 2.6 * Double(min(bw, bh)) && Double(c.pixels.count) >= 0.28 * Double(bw * bh)
            if c.pixels.count >= 2, c.pixels.count <= maxA, compact { for q in c.pixels { out[q] = 1 } }
        }
        return M.blur3(out, a.w, a.h, max(1, Int((1.5 * scale).rounded()))).map { $0 > 0.078 ? min(1, $0 * 4) : 0 }
    }
    /// Troca os pontos pela pele em volta, devolvendo a textura fina.
    static func heal(_ a: Planes, _ spots: [Float], _ scale: Double) -> Planes {
        guard spots.contains(where: { $0 > 0.01 }) else { return a }
        var R = max(3, Int((6 * scale).rounded()))
        let keep: [Float] = spots.map { $0 > 0.12 ? 0 : 1 }
        // Manchas maiores que o alcance pedem um raio maior.
        var kb = M.blur3(keep, a.w, a.h, R)
        while R < 200, zip(spots, kb).contains(where: { $0 > 0.5 && $1 < 0.02 }) { R *= 2; kb = M.blur3(keep, a.w, a.h, R) }
        let fine = a.blurred(1)
        var o = a
        for c in planes {
            let s = a[keyPath: c], f = fine[keyPath: c]
            var wc = s
            for p in 0..<a.n { wc[p] *= keep[p] }
            let sb = M.blur3(wc, a.w, a.h, R)
            var d = s
            for p in 0..<a.n where spots[p] > 0.01 && kb[p] >= 0.02 { d[p] = s[p] + (sb[p] / kb[p] + (s[p] - f[p]) * 0.35 - s[p]) * spots[p] }
            o[keyPath: c] = d
        }
        return o
    }
    static func skinTone(_ a: Planes, _ mask: [Float], dl: Float = 0, warm: Float = 0, ds: Float = 0, red: Float = 0) -> Planes {
        let mf = M.blur3(mask, a.w, a.h, 3)
        return map(a) { p, r, g, b in
            let k = mf[p]
            if k <= 0.004 { return nil }
            var (h, s, l) = M.hsl(r, g, b)
            if red > 0 {
                var dh = (h - 26 + 540).truncatingRemainder(dividingBy: 360) - 180
                if h < 20 || h > 340 { dh *= 1 - red * 0.6; h = 26 + dh }
                s *= 1 - red * 0.25
            }
            h += warm * 6; s = M.clamp(s * (1 + ds * 0.6 + warm * 0.15)); l = M.clamp(l + dl * 0.12 * (1 - abs(l - 0.5)))
            return (M.rgb(h, s, l), k)
        }
    }
    /// Aplica `f` a cada pixel: devolve a cor nova e o quanto misturar.
    private static func map(_ a: Planes, _ f: (Int, Float, Float, Float) -> ((Float, Float, Float), Float)?) -> Planes {
        var o = a
        for p in 0..<a.n { if let (c, k) = f(p, a.r[p], a.g[p], a.b[p]) { o.r[p] += (c.0 - a.r[p]) * k; o.g[p] += (c.1 - a.g[p]) * k; o.b[p] += (c.2 - a.b[p]) * k } }
        return o
    }

    // MARK: Regiões do rosto

    private static func ellipse(_ a: Planes, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ f: (Int, Float) -> Void) {
        guard rx > 0, ry > 0 else { return }
        let x0 = max(0, Int(cx - rx)), x1 = min(a.w - 1, Int(cx + rx) + 1), y0 = max(0, Int(cy - ry)), y1 = min(a.h - 1, Int(cy + ry) + 1)
        guard x1 >= x0, y1 >= y0 else { return }
        for y in y0...y1 { for x in x0...x1 {
            let e = pow((Double(x) - cx) / rx, 2) + pow((Double(y) - cy) / ry, 2)
            if e < 1 { f(y * a.w + x, Float((1 - e) * (1 - e))) }
        } }
    }
    private static func paint(_ a: Planes, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ f: (Float, Float, Float, Float) -> ((Float, Float, Float), Float)?) -> Planes {
        var o = a
        ellipse(a, cx, cy, rx, ry) { p, w in
            if let (c, k) = f(a.r[p], a.g[p], a.b[p], w) { o.r[p] = a.r[p] + (c.0 - a.r[p]) * k; o.g[p] = a.g[p] + (c.1 - a.g[p]) * k; o.b[p] = a.b[p] + (c.2 - a.b[p]) * k }
        }
        return o
    }
    static func eyeColor(_ a: Planes, _ e: FaceGeometry.Eye, _ c: Tone, _ amount: Float) -> Planes {
        paint(a, e.x, e.y, e.r, e.r) { r, g, b, w in
            let (h, s, l) = M.hsl(r, g, b)
            if l < 0.07 || (l > 0.72 && s < 0.25) || (l > 0.4 && M.skin(r, g, b) > 0.6 && s > 0.2) { return nil }
            let k = w.squareRoot() * amount * M.smooth(0.07, 0.14, l) * (1 - M.smooth(0.62, 0.8, l))
            return (M.rgb(c.h + (h - c.h) * 0.08, M.clamp(max(s, c.s * 0.75)), M.clamp(l * 0.92 + c.l * 0.12)), k)
        }
    }
    static func brighten(_ a: Planes, _ e: FaceGeometry.Eye, _ amount: Float) -> Planes {
        paint(a, e.x, e.y, e.r * 1.9, e.r * 1.15) { r, g, b, w in
            let (h, s, l) = M.hsl(r, g, b), k = w * amount
            if l > 0.45, s < 0.45, M.skin(r, g, b) < 0.5 { return (M.rgb(h, s * (1 - 0.7 * k), M.clamp(l + 0.1 * k, 0, 0.97)), 0.9) }
            if l < 0.5 {
                let f = 1 + 0.18 * k
                func q(_ v: Float) -> Float { M.clamp((v - 128) * f + 128 + 6 * k + 14 * k, 0, 255) }
                return ((q(r), q(g), q(b)), 1)
            }
            return nil
        }
    }
    static func darkCircles(_ a: Planes, _ e: FaceGeometry.Eye, _ amount: Float) -> Planes {
        let cy = e.y + e.r * 1.9, rx = e.r * 2, ry = e.r * 1.05
        var s = (Float(0), Float(0), Float(0)), n: Float = 0
        ellipse(a, e.x, cy + ry * 1.6, rx * 0.8, ry * 0.6) { p, _ in s.0 += a.r[p]; s.1 += a.g[p]; s.2 += a.b[p]; n += 1 }
        guard n > 0 else { return a }
        s = (s.0 / n, s.1 / n, s.2 / n)
        let rl = 0.299 * s.0 + 0.587 * s.1 + 0.114 * s.2
        return paint(a, e.x, cy, rx, ry) { r, g, b, w in
            let l = 0.299 * r + 0.587 * g + 0.114 * b
            if M.skin(r, g, b) < 0.25 || l >= rl { return nil }
            let gain = rl / max(1, l)
            return ((min(255, r * gain) * 0.6 + s.0 * 0.4, min(255, g * gain) * 0.6 + s.1 * 0.4, min(255, b * gain) * 0.6 + s.2 * 0.4), w * amount * 0.85)
        }
    }
    static func teeth(_ a: Planes, _ m: CGRect, _ amount: Float) -> Planes {
        let cx = Double(m.midX), cy = Double(m.midY), w = Double(m.width), h = Double(m.height)
        var sl: Float = 0, ss: Float = 0, n: Float = 0
        ellipse(a, cx, cy, w * 0.9, h * 1.3) { p, k in if k < 0.2 { let c = M.hsl(a.r[p], a.g[p], a.b[p]); sl += c.l; ss += c.s; n += 1 } }
        let L = n > 0 ? sl / n : 0.55, S = n > 0 ? ss / n : 0.4
        return paint(a, cx, cy, w * 0.52, h * 0.6) { r, g, b, w in
            let (h, s, l) = M.hsl(r, g, b)
            if l < 0.42 || (s > 0.55 && (h < 25 || h > 330)) || ((h > 330 || h < 15) && s > 0.3) { return nil }
            let t = M.smooth(L - 0.02, L + 0.1, l) * (1 - M.smooth(S * 0.75, S * 1.05, s))
            if t <= 0 { return nil }
            let k = w * amount * M.smooth(0.42, 0.6, l) * t
            return (M.rgb(h, s * (1 - 0.75 * k), M.clamp(l + 0.08 * k, 0, 0.97)), 1)
        }
    }
    static func lips(_ a: Planes, _ m: CGRect, _ c: Tone, _ amount: Float) -> Planes {
        paint(a, Double(m.midX), Double(m.midY), Double(m.width) * 0.55, Double(m.height) * 0.62) { r, g, b, w in
            let (h, s, l) = M.hsl(r, g, b)
            guard h > 330 || h < 22, s > 0.18, l > 0.15, l < 0.75 else { return nil }
            return (M.rgb(c.h, M.clamp(s * 0.6 + c.s * 0.4), M.clamp(l * 0.85 + c.l * 0.15)), pow(w, 0.6) * amount * M.smooth(0.18, 0.32, s))
        }
    }
    static func brows(_ a: Planes, _ q: FaceGeometry.Part, _ amount: Float) -> Planes {
        var s = (Float(0), Float(0), Float(0)), n: Float = 0
        ellipse(a, q.x, q.y, q.w / 2, q.h / 2) { p, _ in if M.skin(a.r[p], a.g[p], a.b[p]) < 0.5 { s.0 += a.r[p]; s.1 += a.g[p]; s.2 += a.b[p]; n += 1 } }
        let t = n > 0 ? (s.0 / n * 0.8, s.1 / n * 0.8, s.2 / n * 0.8) : (Float(56), Float(44), Float(36))
        return paint(a, q.x, q.y, q.w / 2, q.h / 2) { r, g, b, w in ((min(r, t.0), min(g, t.1), min(b, t.2)), w * amount * (0.35 + 0.65 * (1 - M.skin(r, g, b)))) }
    }
    static func hair(_ a: Planes, _ mask: [Float], _ c: Tone, _ amount: Float) -> Planes {
        let mf = M.blur3(mask, a.w, a.h, 2)
        return map(a) { p, r, g, b in
            let k = mf[p] * amount
            if k <= 0.004 { return nil }
            let (_, s, l) = M.hsl(r, g, b)
            let tl = c.gray ? M.clamp(l * 0.5 + c.l * 0.5) : M.clamp(l * 0.75 + c.l * 0.3 - 0.03)
            return (M.rgb(c.h, c.gray ? 0 : M.clamp(max(s, c.s * 0.55)), tl), k)
        }
    }

    // MARK: Deformação

    enum Warp {
        case bloat(cx: Double, cy: Double, r: Double, s: Double)
        case squeeze(cx: Double, cy: Double, rx: Double, ry: Double, s: Double)
        case stretch(cx: Double, cy: Double, rx: Double, ry: Double, ay: Double, s: Double)
        case push(x: Double, y: Double, dx: Double, dy: Double, r: Double)
    }
    static func warp(_ a: Planes, _ ops: [Warp]) -> Planes {
        var o = a
        for y in 0..<a.h { for x in 0..<a.w {
            var sx = Double(x), sy = Double(y), moved = false
            for op in ops {
                switch op {
                case let .bloat(cx, cy, r, s):
                    let dx = sx - cx, dy = sy - cy, d = (dx * dx + dy * dy).squareRoot() / max(1, r)
                    if d < 1 { let w = (1 - d * d) * (1 - d * d), f = 1 - s * w; sx = cx + dx * f; sy = cy + dy * f; moved = true }
                case let .squeeze(cx, cy, rx, ry, s):
                    let e = pow((sx - cx) / rx, 2) + pow((sy - cy) / ry, 2)
                    if e < 1 { sx = cx + (sx - cx) * (1 + s * (1 - e) * (1 - e)); moved = true }
                case let .stretch(cx, cy, rx, ry, ay, s):
                    let e = pow((sx - cx) / rx, 2) + pow((sy - cy) / ry, 2)
                    if e < 1 { sy = ay + (sy - ay) * (1 - s * (1 - e) * (1 - e)); moved = true }
                case let .push(px, py, dx, dy, r):
                    let d = hypot(sx - px, sy - py) / max(1, r)
                    if d < 1 { let w = (1 - d * d) * (1 - d * d); sx -= dx * w; sy -= dy * w; moved = true }
                }
            }
            guard moved else { continue }
            sx = max(0, min(Double(a.w) - 1.001, sx)); sy = max(0, min(Double(a.h) - 1.001, sy))
            let x0 = Int(sx), y0 = Int(sy), fx = Float(sx - Double(x0)), fy = Float(sy - Double(y0)), q = y0 * a.w + x0, p = y * a.w + x
            for c in planes {
                a[keyPath: c].withUnsafeBufferPointer { s in
                    let t = s[q] * (1 - fx) + s[q + 1] * fx, u = s[q + a.w] * (1 - fx) + s[q + a.w + 1] * fx
                    o[keyPath: c][p] = t * (1 - fy) + u * fy
                }
            }
        } }
        return o
    }

    // MARK: Correções prontas

    /// Aplica a correção em todos os rostos (ou na pele, ou nos corpos). Falso = nada para corrigir.
    static func apply(_ kind: RetouchKind, _ img: inout PixelImage, faces: [FaceGeometry], people: [CGRect], hairMask: [UInt8]? = nil, amount: Double, color: String?) -> Bool {
        let a = max(0.05, min(1, amount)), af = Float(a)
        var changed = false
        if kind == .hair {
            guard let hm = hairMask, let c = tone(color ?? "castanho"), let box = Regions.bounds(hm, img.width, img.height, 20), let p = Planes(img, box, pad: 0.05) else { return false }
            var m = [Float](repeating: 0, count: p.n)
            for y in 0..<p.h { for x in 0..<p.w { m[y * p.w + x] = Float(hm[(p.y + y) * img.width + p.x + x]) / 255 } }
            hair(p, m, c, af).paste(&img)
            return true
        }
        if kind.rawValue.hasPrefix("tone_") {
            let whole = CGRect(x: 0, y: 0, width: img.width, height: img.height)
            let areas = faces.isEmpty ? [whole] : merged(faces.map { $0.box.insetBy(dx: -$0.box.width * 0.6, dy: -$0.box.height * 0.6) } + people).map { $0.intersection(whole) }
            for r in areas {
                guard let p = Planes(img, r) else { continue }
                let m = skinMask(p), o: Planes
                switch kind {
                case .tone_light: o = skinTone(p, m, dl: af)
                case .tone_tan: o = skinTone(p, m, dl: -0.6 * af, warm: 0.7 * af, ds: 0.25 * af)
                case .tone_rosy: o = skinTone(p, m, dl: 0.1 * af, warm: -0.25 * af, ds: 0.3 * af)
                case .tone_warm: o = skinTone(p, m, warm: af)
                case .tone_cool: o = skinTone(p, m, warm: -af)
                default: o = skinTone(p, m, red: af)
                }
                o.paste(&img); changed = true
            }
            return changed
        }
        if kind == .slim || kind == .widen {
            let H = CGFloat(img.height)
            let bodies = !people.isEmpty ? people : faces.map { CGRect(x: $0.box.midX - $0.box.width * 1.4, y: $0.box.minY, width: $0.box.width * 2.8, height: max(8, min(H - $0.box.minY, $0.box.height * 7))) }
            for b in bodies {
                guard let p = Planes(img, b, pad: 0.25) else { continue }
                let s = (kind == .slim ? 0.14 : -0.12) * a
                warp(p, [.squeeze(cx: Double(b.midX) - Double(p.x), cy: Double(b.minY + b.height * 0.58) - Double(p.y), rx: Double(b.width) * 0.7, ry: Double(b.height) * 0.62, s: s)]).paste(&img)
                changed = true
            }
            return changed
        }
        for F in faces {
            guard var r = Planes(img, F.box, pad: 0.45) else { continue }
            let f = F.shifted(Double(r.x), Double(r.y)), sc = max(0.6, Double(f.box.width) / 220), eyes = [f.leftEye, f.rightEye], brs = [f.leftBrow, f.rightBrow]
            let bw = Double(f.box.width), bh = Double(f.box.height), cx = Double(f.box.midX), by = Double(f.box.minY), nl = f.nose.y - f.noseTop
            switch kind {
            case .beautify:
                r = heal(r, blemishes(r, faceSkin(r, f), sc), sc)
                r = smooth(r, faceSkin(r, f), 0.5 * af, sc)
                r = even(r, faceSkin(r, f), 0.35 * af, sc)
                for e in eyes { r = brighten(r, e, 0.45 * af); r = darkCircles(r, e, 0.35 * af) }
                r = teeth(r, f.mouth, 0.4 * af)
            case .smooth: r = smooth(r, faceSkin(r, f), af, sc)
            case .pimples:
                r = heal(r, blemishes(r, faceSkin(r, f), sc), sc)
                if a > 0.6 { r = heal(r, blemishes(r, faceSkin(r, f), sc * 1.3), sc * 1.3) }
            case .spots:
                r = even(r, faceSkin(r, f), af, sc)
                r = heal(r, blemishes(r, faceSkin(r, f), sc * 1.6), sc * 1.6)
            case .eyes_bright: for e in eyes { r = brighten(r, e, af) }
            case .eyes_big: r = warp(r, eyes.map { .bloat(cx: $0.x, cy: $0.y, r: $0.r * 2.6, s: 0.22 * a) })
            case .dark_circles: for e in eyes { r = darkCircles(r, e, af) }
            case .eye_color: if let c = tone(color ?? "azul") { for e in eyes { r = eyeColor(r, e, c, min(1, 0.45 + af * 0.55)) } }
            case .teeth: r = teeth(r, f.mouth, af)
            case .lips: if let c = tone(color ?? "vermelho") { r = lips(r, f.mouth, c, af) }
            case .brow_define: for b in brs { r = brows(r, b, af) }
            case .brow_lift: r = warp(r, brs.map { .push(x: $0.x, y: $0.y + $0.h, dx: 0, dy: -$0.h * 1.1 * a, r: $0.w * 0.75) })
            case .face_slim: r = warp(r, [.squeeze(cx: cx, cy: by + bh * 0.72, rx: bw * 0.62, ry: bh * 0.45, s: 0.16 * a)])
            case .face_long: r = warp(r, [.stretch(cx: cx, cy: by + bh * 0.9, rx: bw * 0.6, ry: bh * 0.42, ay: f.nose.y, s: 0.12 * a)])
            case .nose_small: r = warp(r, [.bloat(cx: f.nose.x, cy: (f.noseTop + f.nose.y * 2) / 3, r: f.nose.w * 1.6, s: -0.3 * a)])
            case .nose_long: r = warp(r, [.stretch(cx: f.nose.x, cy: f.nose.y, rx: f.nose.w * 0.95, ry: max(4, nl * 0.75), ay: f.noseTop, s: 0.16 * a)])
            case .nose_flat: r = warp(r, [.squeeze(cx: f.nose.x, cy: f.nose.y, rx: f.nose.w * 1.1, ry: f.nose.w * 0.8, s: -0.14 * a), .stretch(cx: f.nose.x, cy: f.nose.y, rx: f.nose.w, ry: max(4, nl * 0.7), ay: f.noseTop, s: -0.12 * a)])
            case .nose_thin: r = warp(r, [.squeeze(cx: f.nose.x, cy: (f.noseTop + f.nose.y) / 2, rx: f.nose.w * 1.15, ry: max(6, nl * 0.9), s: 0.18 * a)])
            default: break
            }
            r.paste(&img); changed = true
        }
        return changed
    }
    /// Junta caixas que se cruzam: a pele não é corrigida duas vezes.
    private static func merged(_ a: [CGRect]) -> [CGRect] {
        var o: [CGRect] = []
        for r in a { var r = r; while let i = o.firstIndex(where: { $0.intersects(r) }) { r = r.union(o.remove(at: i)) }; o.append(r) }
        return o
    }
    /// Pincel manual. Pontos em pixels da imagem; `radius` em pixels; força 0–1.
    static func brush(_ b: RetouchBrush, _ img: inout PixelImage, points: [CGPoint], radius r: Double, strength k: Double) {
        guard let first = points.first else { return }
        if b == .heal || b == .soften {
            var box = CGRect(origin: first, size: .zero)
            for p in points { box = box.union(CGRect(origin: p, size: .zero)) }
            guard let a = Planes(img, box.insetBy(dx: -r * 2.5 - 8, dy: -r * 2.5 - 8)) else { return }
            var m = [Float](repeating: 0, count: a.n)
            for q in resample(points, r / 3) {
                let cx = Double(q.x) - Double(a.x), cy = Double(q.y) - Double(a.y)
                for y in max(0, Int(cy - r))..<max(max(0, Int(cy - r)), min(a.h, Int(cy + r) + 1)) { for x in max(0, Int(cx - r))..<max(max(0, Int(cx - r)), min(a.w, Int(cx + r) + 1)) {
                    let d = hypot(Double(x) - cx, Double(y) - cy) / r
                    if d < 1 { m[y * a.w + x] = max(m[y * a.w + x], Float(d <= 0.6 ? 1 : 1 - (d - 0.6) / 0.4)) }
                } }
            }
            let sc = max(0.6, r / 30)
            (b == .heal ? heal(a, m, sc) : smooth(a, m, Float(0.35 + 0.6 * k), sc)).paste(&img)
            return
        }
        let pts = resample(points, r / 3)
        if b == .push {
            for i in 1..<max(1, pts.count) {
                let p = pts[i - 1], q = pts[i], box = CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -r - 4, dy: -r - 4)
                guard let a = Planes(img, box) else { continue }
                warp(a, [.push(x: Double(p.x) - Double(a.x), y: Double(p.y) - Double(a.y), dx: Double(q.x - p.x) * (0.5 + k * 0.6), dy: Double(q.y - p.y) * (0.5 + k * 0.6), r: r)]).paste(&img)
            }
        } else {
            for q in pts {
                guard let a = Planes(img, CGRect(x: q.x, y: q.y, width: 0, height: 0).insetBy(dx: -r - 4, dy: -r - 4)) else { continue }
                warp(a, [.bloat(cx: Double(q.x) - Double(a.x), cy: Double(q.y) - Double(a.y), r: r, s: (b == .bloat ? 1 : -1) * (0.04 + 0.12 * k))]).paste(&img)
            }
        }
    }
    static func resample(_ p: [CGPoint], _ step: Double) -> [CGPoint] {
        guard var last = p.first else { return [] }
        var o = [last]
        for q in p.dropFirst() {
            let d = Double(hypot(q.x - last.x, q.y - last.y)), n = Int(d / max(1, step))
            if n < 1 { continue }
            for i in 1...n { let t = CGFloat(Double(i) * max(1, step) / d); o.append(CGPoint(x: last.x + (q.x - last.x) * t, y: last.y + (q.y - last.y) * t)) }
            last = o[o.count - 1]
        }
        return o
    }

    // MARK: Olhos vermelhos

    @inline(__always) private static func redWeight(_ r: Float, _ g: Float, _ b: Float) -> Float {
        let mx = max(g, b)
        return r < 70 ? 0 : M.smooth(1.55, 2.3, r / max(1, mx)) * M.smooth(30, 80, r - mx)
    }
    /// Corrige dentro da caixa; devolve quantos pixels mudaram.
    static func fixRedEye(_ img: inout PixelImage, _ box: CGRect) -> Int {
        let r = box.intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height)).integral
        guard r.width > 1, r.height > 1 else { return 0 }
        var n = 0
        for y in Int(r.minY)..<min(img.height, Int(r.maxY)) { for x in Int(r.minX)..<min(img.width, Int(r.maxX)) {
            let i = (y * img.width + x) * 4, R = Float(img.data[i]), G = Float(img.data[i + 1]), B = Float(img.data[i + 2])
            let e = Float(pow((CGFloat(x) - r.midX) / (r.width / 2), 2) + pow((CGFloat(y) - r.midY) / (r.height / 2), 2))
            let w = redWeight(R, G, B) * (1 - M.smooth(0.75, 1.05, e))
            if w <= 0.02 { continue }
            let dark = 1 - 0.22 * w
            img.data[i] = UInt8(M.clamp((R + ((G + B) / 2 - R) * w) * dark, 0, 255)); img.data[i + 1] = UInt8(G * dark); img.data[i + 2] = UInt8(B * dark)
            if w > 0.3 { n += 1 }
        } }
        return n
    }
    /// Pares de pupilas vermelhas (redondas, do mesmo tamanho, lado a lado).
    static func findRedEyes(_ img: PixelImage) -> [CGRect] {
        let n = img.width * img.height
        var red = [UInt8](repeating: 0, count: n)
        for p in 0..<n where redWeight(Float(img.data[p * 4]), Float(img.data[p * 4 + 1]), Float(img.data[p * 4 + 2])) > 0.45 { red[p] = 255 }
        let minA = max(6, Double(n) * 1.5e-6), maxA = max(900, Double(n) * 0.004)
        let blobs: [(CGRect, Double)] = Regions.components(red, img.width, img.height).compactMap { c in
            let w = Double(c.maxX - c.minX + 1), h = Double(c.maxY - c.minY + 1), a = Double(c.pixels.count)
            guard a >= minA, a <= maxA, w / h >= 0.5, w / h <= 2, a / (w * h) >= 0.45 else { return nil }
            return (CGRect(x: Double(c.minX), y: Double(c.minY), width: w, height: h), a)
        }
        var pick = Set<Int>()
        for i in blobs.indices { for j in blobs.indices where j > i {
            let (a, aa) = blobs[i], (b, ba) = blobs[j], size = (a.width + b.width) / 2, dx = abs(a.midX - b.midX)
            if max(aa, ba) / min(aa, ba) < 3.2, abs(a.midY - b.midY) < size * 1.6, dx > size * 1.5, dx < size * 12 { pick.insert(i); pick.insert(j) }
        } }
        return pick.map { blobs[$0].0.insetBy(dx: -blobs[$0].0.width * 0.45, dy: -blobs[$0].0.height * 0.45) }
    }
}
