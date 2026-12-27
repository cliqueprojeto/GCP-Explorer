import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Detecção no aparelho (Vision), com alternativas por cor quando o Vision não responde.
enum PhotoVision {
    struct Element: Identifiable, @unchecked Sendable {
        enum Kind { case subject, person, text, face, animal, area }
        let id = UUID()
        var kind: Kind
        var label: String
        /// 0–1, origem no alto.
        var box: CGRect
        var mask: [UInt8]
        let w: Int, h: Int
    }
    private static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
    private static func gray(_ b: CVPixelBuffer, _ w: Int, _ h: Int) -> [UInt8]? {
        let i = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()])
        guard i.extent.width > 0, let e = try? DevelopEngine.get() else { return nil }
        let s = i.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / i.extent.width, y: CGFloat(h) / i.extent.height))
        var f = [Float](repeating: 0, count: w * h)
        f.withUnsafeMutableBytes { p in if let q = p.baseAddress { e.ci.render(s, toBitmap: q, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .Rf, colorSpace: nil) } }
        return f.map { UInt8(max(0, min(1, $0)) * 255) }
    }

    /// Assuntos destacados do fundo; `instances` separa cada um.
    static func subjects(_ img: CGImage, instances: Bool) -> [[UInt8]] {
        let r = VNGenerateForegroundInstanceMaskRequest(), h = VNImageRequestHandler(cgImage: img)
        guard (try? h.perform([r])) != nil, let o = r.results?.first, !o.allInstances.isEmpty else { return [] }
        let sets: [IndexSet] = instances ? o.allInstances.map { IndexSet(integer: $0) } : [o.allInstances]
        return sets.compactMap { s in (try? o.generateScaledMaskForImage(forInstances: s, from: h)).flatMap { gray($0, img.width, img.height) } }
    }
    static func people(_ img: CGImage, instances: Bool) -> [[UInt8]] {
        if instances {
            let r = VNGeneratePersonInstanceMaskRequest(), h = VNImageRequestHandler(cgImage: img)
            if (try? h.perform([r])) != nil, let o = r.results?.first, !o.allInstances.isEmpty {
                return o.allInstances.compactMap { i in (try? o.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: h)).flatMap { gray($0, img.width, img.height) } }
            }
        }
        let r = VNGeneratePersonSegmentationRequest(); r.qualityLevel = .accurate; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        guard (try? VNImageRequestHandler(cgImage: img).perform([r])) != nil, let b = r.results?.first?.pixelBuffer, let m = gray(b, img.width, img.height) else { return [] }
        return Double(Regions.area(m)) > Double(m.count) * 0.002 ? [m] : []
    }

    /// Rostos em pixels da imagem e caixas de corpo.
    static func faces(_ img: CGImage, pixels: PixelImage) -> (faces: [FaceGeometry], people: [CGRect], estimated: Bool) {
        let fr = VNDetectFaceLandmarksRequest(), br = VNDetectHumanRectanglesRequest()
        br.upperBodyOnly = false
        let hd = VNImageRequestHandler(cgImage: img)
        try? hd.perform([fr]); try? hd.perform([br])
        let W = CGFloat(img.width), H = CGFloat(img.height), size = CGSize(width: W, height: H)
        func px(_ r: CGRect) -> CGRect { let f = flip(r); return CGRect(x: f.minX * W, y: f.minY * H, width: f.width * W, height: f.height * H) }
        var out: [FaceGeometry] = []
        for o in fr.results ?? [] {
            var b = px(o.boundingBox)
            // O Vision vai da sobrancelha ao queixo; as correções contam a testa.
            b = CGRect(x: b.minX, y: b.minY - b.height * 0.18, width: b.width, height: b.height * 1.18)
            var f = FaceGeometry(box: b)
            if let L = o.landmarks {
                func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] { (r?.pointsInImage(imageSize: size) ?? []).map { CGPoint(x: $0.x, y: H - $0.y) } }
                func rect(_ p: [CGPoint]) -> CGRect? {
                    guard let a = p.first else { return nil }
                    return p.reduce(CGRect(origin: a, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                }
                func eye(_ r: VNFaceLandmarkRegion2D?, _ pupil: VNFaceLandmarkRegion2D?) -> FaceGeometry.Eye? {
                    guard let e = rect(pts(r)) else { return nil }
                    let c = pts(pupil).first ?? CGPoint(x: e.midX, y: e.midY)
                    return .init(x: Double(c.x), y: Double(c.y), r: Double(e.width) * 0.24)
                }
                func brow(_ r: VNFaceLandmarkRegion2D?) -> FaceGeometry.Part? { rect(pts(r)).map { .init(x: Double($0.midX), y: Double($0.midY), w: Double($0.width) * 1.1, h: max(Double($0.height) * 1.5, Double(b.height) * 0.04)) } }
                let e = [eye(L.leftEye, L.leftPupil), eye(L.rightEye, L.rightPupil)].compactMap { $0 }.sorted { $0.x < $1.x }
                if e.count == 2 { f.leftEye = e[0]; f.rightEye = e[1] }
                let w = [brow(L.leftEyebrow), brow(L.rightEyebrow)].compactMap { $0 }.sorted { $0.x < $1.x }
                if w.count == 2 { f.leftBrow = w[0]; f.rightBrow = w[1] }
                if let n = rect(pts(L.nose)) { f.noseTop = Double(rect(pts(L.noseCrest))?.minY ?? n.minY); f.nose = .init(x: Double(n.midX), y: Double(n.maxY - n.height * 0.18), w: Double(n.width), h: 0) }
                if let m = rect(pts(L.outerLips)) { f.mouth = m.insetBy(dx: -m.width * 0.04, dy: -m.height * 0.08) }
            }
            out.append(f)
        }
        var people = (br.results ?? []).map { px($0.boundingBox) }
        // Corpo pela silhueta, quando não há caixa.
        if people.isEmpty, !out.isEmpty { people = self.people(img, instances: true).compactMap { Regions.bounds($0, img.width, img.height, 127) } }
        return (out, people, false)
    }
    /// Rosto pela maior mancha de pele, quando nenhum foi achado.
    static func guessFace(_ img: PixelImage, space: CGColorSpace) -> FaceGeometry? {
        let k = min(1, 320 / Double(max(img.width, img.height))), w = max(1, Int(Double(img.width) * k)), h = max(1, Int(Double(img.height) * k))
        guard let c = img.cgImage(space: space), let s = PixelImage(c, space: space, width: w, height: h) else { return nil }
        let m: [UInt8] = (0..<(w * h)).map { PixelMath.skin(Float(s.data[$0 * 4]), Float(s.data[$0 * 4 + 1]), Float(s.data[$0 * 4 + 2])) > 0.5 ? 255 : 0 }
        var best: (Double, CGRect)?
        for q in Regions.components(m, w, h) where Double(q.pixels.count) >= Double(w * h) * 0.004 {
            let bw = Double(q.maxX - q.minX + 1), bh = Double(q.maxY - q.minY + 1)
            let sc = Double(q.pixels.count) * (bh / bw > 0.8 ? 1 : 0.5) * (Double(q.minY) < Double(h) * 0.6 ? 1 : 0.4)
            if sc > best?.0 ?? 0 { best = (sc, CGRect(x: Double(q.minX) / k, y: Double(q.minY) / k, width: bw / k, height: min(bh, bw * 1.35) / k)) }
        }
        return best.map { FaceGeometry(box: $0.1) }
    }
    /// Cabelo: silhueta da pessoa ao redor da cabeça, menos pele e o que não parece o cabelo do alto.
    static func hair(_ img: CGImage, pixels: PixelImage, faces: [FaceGeometry]) -> [UInt8]? {
        guard !faces.isEmpty, let person = people(img, instances: false).first ?? subjects(img, instances: false).first else { return nil }
        let W = pixels.width, H = pixels.height
        var out = [UInt8](repeating: 0, count: W * H)
        for f in faces {
            let b = f.box, area = CGRect(x: b.minX - b.width * 0.7, y: b.minY - b.height * 0.55, width: b.width * 2.4, height: b.height * 2.3).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard !area.isEmpty else { continue }
            // Amostra: faixa logo acima da testa.
            var s = SIMD3<Float>.zero, n: Float = 0
            let sy0 = Int(max(0, b.minY - b.height * 0.22)), sy1 = min(H, max(sy0, Int(b.minY + b.height * 0.06)))
            let sx0 = Int(max(0, b.minX + b.width * 0.25)), sx1 = min(W, max(sx0, Int(b.maxX - b.width * 0.25)))
            for y in sy0..<max(sy0, sy1) { for x in sx0..<max(sx0, sx1) {
                let p = y * W + x
                let c = (pixels.data[p * 4], pixels.data[p * 4 + 1], pixels.data[p * 4 + 2])
                if person[p] > 128, PixelMath.skin(Float(c.0), Float(c.1), Float(c.2)) < 0.6 { s += PixelMath.lab(c.0, c.1, c.2); n += 1 }
            } }
            guard n > 20 else { continue }
            s /= n
            for y in Int(area.minY)..<Int(area.maxY) { for x in Int(area.minX)..<Int(area.maxX) {
                let p = y * W + x
                if person[p] < 60 { continue }
                let e = pow((CGFloat(x) - b.midX) / (b.width * 0.42), 2) + pow((CGFloat(y) - (b.minY + b.height * 0.58)) / (b.height * 0.46), 2)
                if e < 1 { continue }
                let d = PixelMath.lab(pixels.data[p * 4], pixels.data[p * 4 + 1], pixels.data[p * 4 + 2]) - s, v = (d.x * d.x * 0.35 + d.y * d.y + d.z * d.z).squareRoot()
                let k = 1 - PixelMath.smooth(16, 30, v)
                if k > 0 { out[p] = max(out[p], UInt8(k * Float(person[p]))) }
            } }
        }
        out = Regions.dropIslands(out, W, H, 0.03)
        return Regions.area(out) > 64 ? out : nil
    }

    /// Tudo o que dá para tocar e remover.
    static func elements(_ img: CGImage, pixels: PixelImage) -> [Element] {
        let W = img.width, H = img.height
        var out: [Element] = []
        func add(_ k: Element.Kind, _ label: String, _ m: [UInt8]) {
            guard let b = Regions.bounds(m, W, H, 127) else { return }
            // O mesmo elemento achado por dois detectores entra uma vez só.
            for e in out where e.kind != .text { var i = 0, u = 0; for p in stride(from: 0, to: m.count, by: 7) { let a = m[p] > 127, c = e.mask[p] > 127; if a && c { i += 1 }; if a || c { u += 1 } }; if u > 0, Double(i) / Double(u) > 0.7 { return } }
            out.append(Element(kind: k, label: label, box: CGRect(x: b.minX / CGFloat(W), y: b.minY / CGFloat(H), width: b.width / CGFloat(W), height: b.height / CGFloat(H)), mask: m, w: W, h: H))
        }
        for m in people(img, instances: true) { add(.person, L("Pessoa"), m) }
        for m in subjects(img, instances: true) { add(.subject, L("Objeto"), m) }
        let t = VNRecognizeTextRequest(), a = VNRecognizeAnimalsRequest(), h = VNImageRequestHandler(cgImage: img)
        t.recognitionLevel = .fast
        try? h.perform([t]); try? h.perform([a])
        for o in (t.results ?? []).prefix(30) {
            let s = o.topCandidates(1).first?.string ?? ""
            let r = flip(o.boundingBox), px = CGRect(x: r.minX * CGFloat(W), y: r.minY * CGFloat(H), width: r.width * CGFloat(W), height: r.height * CGFloat(H)).insetBy(dx: -CGFloat(W) * 0.004, dy: -CGFloat(H) * 0.004)
            add(.text, s.isEmpty ? L("Texto") : "“\(s.prefix(24))”", rectMask(px, W, H))
        }
        if out.filter({ $0.kind != .text }).isEmpty {
            let k = 224 / Double(max(W, H)), w = max(8, Int(Double(W) * k)), hh = max(8, Int(Double(H) * k))
            if let s = PixelImage(img, space: img.colorSpace, width: w, height: hh) {
                for g in Regions.segments(s) where !g.background { add(.area, L("Área") + " " + L(Regions.colorName(g.lab)).lowercased(), Regions.refine(pixels, GrayOps.resize(g.mask, w, hh, W, H), space: img.colorSpace ?? PhotoRenderer.srgb)) }
            }
        }
        return out
    }
    static func rectMask(_ r: CGRect, _ W: Int, _ H: Int) -> [UInt8] {
        var m = [UInt8](repeating: 0, count: W * H)
        let q = r.integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard !q.isEmpty else { return m }
        for y in Int(q.minY)..<Int(q.maxY) { for x in Int(q.minX)..<Int(q.maxX) { m[y * W + x] = 255 } }
        return m
    }

    /// Inclinação do horizonte em graus a corrigir (sentido horário positivo). nil = nada a corrigir.
    static func horizon(_ img: CGImage) -> Double? {
        let r = VNDetectHorizonRequest()
        try? VNImageRequestHandler(cgImage: img).perform([r])
        if let a = r.results?.first?.angle { let d = -Double(a) * 180 / .pi; if abs(d) > 0.15, abs(d) < 30 { return d } }
        return tilt(img)
    }
    /// Inclinação dominante das linhas quase horizontais/verticais (gradientes).
    static func tilt(_ img: CGImage) -> Double? {
        let k = 500 / Double(max(img.width, img.height)), w = max(16, Int(Double(img.width) * k)), h = max(16, Int(Double(img.height) * k))
        guard let p = PixelImage(img, width: w, height: h) else { return nil }
        let l = GrayOps.box((0..<(w * h)).map { p.luma($0) }, w, h, 1)
        var bins = [Double](repeating: 0, count: 121)
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            let i = y * w + x, gx = Double(l[i + 1] - l[i - 1]), gy = Double(l[i + w] - l[i - w]), m = hypot(gx, gy)
            if m < 14 { continue }
            var a = atan2(gy, gx) * 180 / .pi
            a = (a + 360).truncatingRemainder(dividingBy: 90); if a > 45 { a -= 90 }
            if abs(a) <= 15 { let t = (a + 15) * 4, b = Int(t); bins[b] += m * (1 - (t - Double(b))); if b < 120 { bins[b + 1] += m * (t - Double(b)) } }
        } }
        guard let b = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[b] > bins.reduce(0.0, +) / 55 else { return nil }
        let lo = max(0, b - 2), hi = min(120, b + 2)
        var sum = 1e-9, at = 0.0
        for i in lo...hi { sum += bins[i]; at += bins[i] * Double(i) }
        let v: Double = at / sum / 4 - 15
        return abs(v) > 0.15 ? -v : nil
    }
}
