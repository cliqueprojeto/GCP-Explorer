import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Arquivos auxiliares das edições (contornos e remendos), por nome, em Application Support/PhotoEdits.
enum PhotoRasters {
    static let folder: URL = {
        let u = URL.applicationSupportDirectory.appendingPathComponent("PhotoEdits", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static func save(_ image: CGImage) throws -> String {
        let name = UUID().uuidString + ".png"
        guard let d = CGImageDestinationCreateWithURL(url(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw MediaFailure.noExport }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw MediaFailure.noExport }
        return name
    }
    static func save(gray: [UInt8], width: Int, height: Int) throws -> String {
        guard let i = grayImage(gray, width, height) else { throw MediaFailure.noExport }
        return try save(i)
    }
    static func grayImage(_ g: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard g.count == w * h, let p = CGDataProvider(data: Data(g) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    static func image(_ name: String) -> CGImage? {
        guard !name.contains("/"), let s = CGImageSourceCreateWithURL(url(name) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }
    static func gray(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = out.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? out : nil
    }

    // MARK: Máscaras (contorno + pinceladas)

    private final class Box { let v: [UInt8]; init(_ v: [UInt8]) { self.v = v } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.totalCostLimit = 48 << 20; return c }()

    static func mask(_ p: MaskPart, width w: Int, height h: Int) -> [UInt8]? {
        var hasher = Hasher()
        for s in p.strokes { hasher.combine(s.size); hasher.combine(s.feather); hasher.combine(s.flow); hasher.combine(s.erase); for q in s.points { hasher.combine(q.x); hasher.combine(q.y) } }
        let key = "\(p.raster ?? "-")|\(w)x\(h)|\(p.strokes.count)|\(hasher.finalize())" as NSString
        if let b = cache.object(forKey: key) { return b.v }
        var out = p.raster.flatMap(image).flatMap { gray($0, w, h) } ?? [UInt8](repeating: 0, count: w * h)
        for s in p.strokes { stroke(s, into: &out, w, h) }
        cache.setObject(Box(out), forKey: key, cost: out.count)
        return out
    }
    /// Pincelada com borda macia (curvas pelos pontos médios).
    static func stroke(_ s: BrushStroke, into out: inout [UInt8], _ w: Int, _ h: Int) {
        guard let a = s.points.first else { return }
        let r = max(1, s.size * Double(w) / 2), fe = s.feather / 100
        var t = [UInt8](repeating: 0, count: w * h)
        t.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return }
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
            c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(gray: 1, alpha: 1); c.setLineWidth(r * 2 * (1 - fe * 0.35))
            func q(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * CGFloat(w), y: p.y * CGFloat(h)) }
            c.move(to: q(a))
            let P = s.points
            if P.count == 1 { c.addLine(to: CGPoint(x: q(a).x + 0.01, y: q(a).y)) } else {
                if P.count > 2 { for i in 1..<(P.count - 1) { c.addQuadCurve(to: CGPoint(x: (q(P[i]).x + q(P[i + 1]).x) / 2, y: (q(P[i]).y + q(P[i + 1]).y) / 2), control: q(P[i])) } }
                c.addLine(to: q(P[P.count - 1]))
            }
            c.strokePath()
        }
        if fe > 0.02 { t = GrayOps.blur(t, w, h, r * fe * 0.5) }
        let flow = Float(s.flow)
        for i in 0..<out.count where t[i] > 0 {
            let v = Float(t[i]) / 255 * flow, o = Float(out[i])
            out[i] = UInt8(max(0, min(255, s.erase ? o * (1 - v) : o + (255 - o) * v)))
        }
    }

    /// Apaga os arquivos que nenhuma edição guardada usa mais.
    static func collect(keeping: Set<String>) {
        let limit = Date.now.addingTimeInterval(-3600)
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] where !keeping.contains(f.lastPathComponent) {
            let made = (try? f.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
            if made < limit { try? FileManager.default.removeItem(at: f) }
        }
    }
}
extension DevelopSettings {
    /// Arquivos auxiliares usados por estes ajustes.
    var files: Set<String> {
        var o = Set(edits.compactMap(\.file) + edits.compactMap(\.image))
        for m in masks { for p in m.parts { if let r = p.raster { o.insert(r) } } }
        return o
    }
}

/// Operações em máscaras de 8 bits.
enum GrayOps {
    static func blur(_ a: [UInt8], _ w: Int, _ h: Int, _ sigma: Double) -> [UInt8] {
        let r = Int((sigma * 0.95).rounded())
        guard r > 0 else { return a }
        var f = a.map(Float.init)
        for _ in 0..<3 { f = box(f, w, h, r) }
        return f.map { UInt8(max(0, min(255, $0 + 0.5))) }
    }
    static func box(_ src: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        guard r > 0, w > 0, h > 0 else { return src }
        var tmp = [Float](repeating: 0, count: w * h), out = tmp
        let inv = 1 / Float(2 * r + 1), strips = 16
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t0 in
                let t = Unsafe(t0)
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let o = y * w
                    var acc: Float = 0
                    for x in -r...r { acc += s[o + min(w - 1, max(0, x))] }
                    for x in 0..<w { t.p[o + x] = acc * inv; acc += s[o + min(w - 1, x + r + 1)] - s[o + max(0, x - r)] }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o0 in
                let o = Unsafe(o0)
                DispatchQueue.concurrentPerform(iterations: strips) { k in
                    let a = w * k / strips, b = w * (k + 1) / strips
                    guard b > a else { return }
                    var acc = [Float](repeating: 0, count: b - a)
                    for y in -r...r { let q = min(h - 1, max(0, y)) * w; for x in a..<b { acc[x - a] += t[q + x] } }
                    for y in 0..<h {
                        let p = min(h - 1, y + r + 1) * w, m = max(0, y - r) * w, q = y * w
                        for x in a..<b { o.p[q + x] = acc[x - a] * inv; acc[x - a] += t[p + x] - t[m + x] }
                    }
                }
            }
        }
        return out
    }
    struct Unsafe<T>: @unchecked Sendable { let p: UnsafeMutableBufferPointer<T>; init(_ p: UnsafeMutableBufferPointer<T>) { self.p = p } }

    /// Aumenta (r > 0) ou encolhe (r < 0) a máscara em r pixels.
    static func grow(_ a: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] {
        guard r != 0 else { return a }
        let n = abs(r), up = r > 0
        func pass(_ s: [UInt8], _ count: Int, _ len: Int, _ step: Int, _ jump: Int) -> [UInt8] {
            var o = s
            s.withUnsafeBufferPointer { s in o.withUnsafeMutableBufferPointer { o0 in
                let o = Unsafe(o0)
                DispatchQueue.concurrentPerform(iterations: count) { k in
                    // Janela deslizante com fila monótona.
                    var q = [Int](), head = 0
                    for i in 0..<(len + n) {
                        if i < len {
                            let v = s[k * jump + i * step]
                            while q.count > head, let l = q.last, up ? s[k * jump + l * step] <= v : s[k * jump + l * step] >= v { q.removeLast() }
                            q.append(i)
                        }
                        if i >= n {
                            while q[head] < i - 2 * n { head += 1 }
                            o.p[k * jump + (i - n) * step] = s[k * jump + q[head] * step]
                        }
                    }
                }
            } }
            return o
        }
        return pass(pass(a, h, w, 1, w), w, h, w, 1)
    }
    static func resize(_ a: [UInt8], _ w: Int, _ h: Int, _ W: Int, _ H: Int) -> [UInt8] {
        if w == W, h == H { return a }
        return PhotoRasters.grayImage(a, w, h).flatMap { PhotoRasters.gray($0, W, H) } ?? [UInt8](repeating: 0, count: W * H)
    }
}

enum PhotoRawState: Equatable { case notRaw, decoded, previewOnly }

struct PhotoSourceInfo: Equatable {
    var size: CGSize
    var raw: PhotoRawState
}

enum PhotoRenderer {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? srgb

    // MARK: Leitura

    static func isRaw(_ url: URL) -> Bool {
        MediaKind.rawExt.contains(url.pathExtension.lowercased()) || (UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) ?? false)
    }
    private static let infoLock = NSLock()
    private static var infos: [String: PhotoSourceInfo] = [:]
    static func info(_ url: URL) throws -> PhotoSourceInfo {
        infoLock.lock(); let hit = infos[url.path]; infoLock.unlock()
        if let hit { return hit }
        var out: PhotoSourceInfo?
        if isRaw(url) {
            if let f = CIRAWFilter(imageURL: url), let i = f.outputImage, i.extent.width > 1 { out = PhotoSourceInfo(size: i.extent.size, raw: .decoded) }
            else if let i = embeddedPreview(url, nil) { out = PhotoSourceInfo(size: CGSize(width: i.width, height: i.height), raw: .previewOnly) }
        } else if let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
                  let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue {
            let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            out = PhotoSourceInfo(size: o > 4 ? CGSize(width: h, height: w) : CGSize(width: w, height: h), raw: .notRaw)
        }
        guard let out else { throw MediaFailure.noImage }
        infoLock.lock(); infos[url.path] = out; infoLock.unlock()
        return out
    }

    /// A prévia que a câmera grava dentro do arquivo cru: a maior que abrir.
    static func embeddedPreview(_ url: URL, _ maxPixel: CGFloat?) -> CGImage? {
        var best: CGImage?
        func consider(_ s: CGImageSource) {
            for i in 0..<min(8, CGImageSourceGetCount(s)) {
                var o: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceShouldCacheImmediately: true]
                o[kCGImageSourceThumbnailMaxPixelSize] = maxPixel ?? 20000
                if let t = CGImageSourceCreateThumbnailAtIndex(s, i, o as CFDictionary), t.width > best?.width ?? 0 { best = t }
            }
        }
        if let s = CGImageSourceCreateWithURL(url as CFURL, nil) { consider(s) }
        if (best?.width ?? 0) < 1000, let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            // Procura JPEGs dentro do arquivo.
            let soi = Data([0xFF, 0xD8, 0xFF])
            var from = data.startIndex, found = 0
            while found < 12, let r = data.range(of: soi, in: from..<data.endIndex) {
                found += 1
                if let s = CGImageSourceCreateWithData(data.subdata(in: r.lowerBound..<data.endIndex) as CFData, nil) { consider(s) }
                from = r.upperBound
            }
        }
        return best
    }

    /// Imagem base decodificada, com no máximo `maxPixel` no lado maior.
    private static func decode(_ url: URL, _ raw: RawSettings?, _ info: PhotoSourceInfo, _ maxPixel: CGFloat?) throws -> CIImageOrCG {
        if info.raw == .decoded, let f = CIRAWFilter(imageURL: url) {
            if let m = maxPixel { f.scaleFactor = Float(min(1, m / max(info.size.width, info.size.height))) }
            if let r = raw {
                f.exposure = Float(r.exposure); f.boostAmount = Float(r.boost); f.shadowBias = Float(r.shadowBoost)
                if let v = r.noiseLuma, f.isLuminanceNoiseReductionSupported { f.luminanceNoiseReductionAmount = Float(v) }
                if let v = r.noiseColor, f.isColorNoiseReductionSupported { f.colorNoiseReductionAmount = Float(v) }
                if let v = r.sharpness, f.isSharpnessSupported { f.sharpnessAmount = Float(v) }
                if let v = r.contrast, f.isContrastSupported { f.contrastAmount = Float(v) }
                if let v = r.detail, f.isDetailSupported { f.detailAmount = Float(v) }
                if let v = r.temperature { f.neutralTemperature = Float(v) }
                if let v = r.tint { f.neutralTint = Float(v) }
                if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = r.lensCorrection }
            }
            guard let i = f.outputImage else { throw MediaFailure.noImage }
            return .ci(i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)), Int(i.extent.width), Int(i.extent.height), p3)
        }
        if info.raw == .previewOnly { guard let i = embeddedPreview(url, maxPixel) else { throw MediaFailure.noImage }; return .cg(i, space(i)) }
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw MediaFailure.noImage }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                                  kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? max(info.size.width, info.size.height)]
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) ?? CGImageSourceCreateImageAtIndex(s, 0, nil) else { throw MediaFailure.noImage }
        let sp = space(i)
        if i.bitsPerComponent > 8 { return .ci(CIImage(cgImage: i), i.width, i.height, sp) }
        return .cg(i, sp)
    }
    private enum CIImageOrCG {
        case cg(CGImage, CGColorSpace), ci(CIImage, Int, Int, CGColorSpace)
        var parts: (CIImage, Int, Int, CGColorSpace) { switch self { case let .cg(i, s): (CIImage(cgImage: i), i.width, i.height, s); case let .ci(i, w, h, s): (i, w, h, s) } }
    }
    static func space(_ i: CGImage) -> CGColorSpace { i.colorSpace?.isWideGamutRGB == true ? p3 : srgb }

    private static let cacheLock = NSLock()
    private static var cache: [(key: String, source: DevelopSource)] = []

    /// Foto com as edições de pixels aplicadas, antes de lente e recorte.
    static func source(_ url: URL, _ s: DevelopSettings, maxPixel: CGFloat?) throws -> DevelopSource {
        let info = try info(url)
        let long = max(info.size.width, info.size.height)
        let side: CGFloat? = maxPixel.flatMap { $0 >= long ? nil : max(16, $0.rounded(.up)) }
        let edits = s.edits.filter { $0.on && $0.amount > 0 }
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        let sig = (try? enc.encode(edits)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let rawSig = (try? enc.encode(s.raw)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let key = "\(url.path)|\(mod?.timeIntervalSince1970 ?? 0)|\(side ?? 0)|\(rawSig)|\(sig)"
        cacheLock.lock()
        if let i = cache.firstIndex(where: { $0.key == key }) { let e = cache.remove(at: i); cache.append(e); cacheLock.unlock(); return e.source }
        cacheLock.unlock()
        let engine = try DevelopEngine.get()
        let base = try decode(url, s.raw, info, side)
        let tex: Any
        var sp = srgb
        if edits.isEmpty, case let .cg(i, space) = base { sp = space; tex = try engine.texture(i, space: space) } else {
            let (img, w, h, space) = base.parts
            sp = space
            tex = try engine.texture(composite(edits, img, CGSize(width: w, height: h)), width: w, height: h, space: space)
        }
        guard let t = tex as? MTLTexture else { throw MediaFailure.noImage }
        let out = DevelopSource(texture: t, full: info.size, space: sp)
        // Só as versões reduzidas ficam na memória (e uma grande).
        cacheLock.lock()
        cache.append((key, out))
        let big = { (s: DevelopSource) in s.texture.width * s.texture.height > 9_000_000 }
        while cache.filter({ big($0.source) }).count > 1, let i = cache.firstIndex(where: { big($0.source) }) { cache.remove(at: i) }
        while cache.count > 5 { cache.removeFirst() }
        cacheLock.unlock()
        return out
    }
    static func purge() { cacheLock.lock(); cache = []; cacheLock.unlock() }

    private static func composite(_ edits: [PixelEdit], _ base: CIImage, _ size: CGSize) -> CIImage {
        let full = CGRect(origin: .zero, size: size)
        var img = base
        func place(_ i: CIImage, _ r: CGRect) -> CIImage {
            // Retângulo normalizado com origem no alto.
            let t = CGRect(x: r.minX * size.width, y: (1 - r.maxY) * size.height, width: r.width * size.width, height: r.height * size.height)
            return i.clampedToExtent().transformed(by: CGAffineTransform(a: t.width / i.extent.width, b: 0, c: 0, d: t.height / i.extent.height, tx: t.minX, ty: t.minY)).cropped(to: t)
        }
        for e in edits {
            guard let f = e.file, let cg = PhotoRasters.image(f) else { continue }
            switch e.kind {
            case .patch:
                var p = place(CIImage(cgImage: cg), e.rect)
                if e.amount < 1 {
                    let k = e.amount
                    p = p.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: k)])
                }
                img = p.composited(over: img).cropped(to: full)
            case .alpha:
                let m = place(CIImage(cgImage: cg, options: [.colorSpace: NSNull()]), CGRect(x: 0, y: 0, width: 1, height: 1))
                let back: CIImage
                switch e.backdrop {
                case .transparent: back = CIImage(color: .clear).cropped(to: full)
                case .color: back = CIImage(color: ciColor(e.color)).cropped(to: full)
                case .blur: back = img.clampedToExtent().applyingGaussianBlur(sigma: Double(max(size.width, size.height)) * 0.02).cropped(to: full)
                case .gradient:
                    let g = CIFilter.linearGradient()
                    g.point0 = CGPoint(x: 0, y: size.height); g.point1 = .zero; g.color0 = ciColor(e.color); g.color1 = ciColor(e.color, dark: 0.35)
                    back = (g.outputImage ?? CIImage(color: .black)).cropped(to: full)
                case .image:
                    if let n = e.image, let b = PhotoRasters.image(n) {
                        let c = CIImage(cgImage: b), k = max(size.width / c.extent.width, size.height / c.extent.height)
                        back = c.transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: (size.width - c.extent.width * k) / 2, ty: (size.height - c.extent.height * k) / 2)).cropped(to: full)
                    } else { back = CIImage(color: .clear).cropped(to: full) }
                }
                let b = CIFilter.blendWithMask()
                b.inputImage = img; b.backgroundImage = back; b.maskImage = m
                img = (b.outputImage ?? img).cropped(to: full)
            }
        }
        return img
    }
    static func ciColor(_ hex: String, dark: Double = 1) -> CIColor {
        let c = DevelopEngine.rgb(hex)
        return CIColor(red: c[0] * dark, green: c[1] * dark, blue: c[2] * dark, colorSpace: srgb) ?? .white
    }

    // MARK: Render

    /// Só a revelação (sem camadas).
    static func develop(_ s: DevelopSettings, url: URL, maxPixel: CGFloat?, geometry: PhotoGeometry? = nil) throws -> CGImage {
        let info = try info(url), g = geometry ?? s.geometry
        let target = PhotoSize.fit(g.output(info.size), maxPixel)
        // Decodifica só o que a saída precisa.
        let frame = g.frame(info.size)
        let need = max(target.width / max(1, frame.width * g.crop.width), target.height / max(1, frame.height * g.crop.height))
        let src = try source(url, s, maxPixel: need >= 1 ? nil : max(info.size.width, info.size.height) * need)
        return try DevelopEngine.get().render(s, source: src, target: target, geometry: geometry)
    }

    /// Prévia e exportação usam o mesmo caminho; `maxPixel` nil = tamanho final cheio.
    static func render(_ state: PhotoState, source: URL, maxPixel: CGFloat?, time: Double? = nil) async throws -> CGImage {
        try await work {
            let base = try develop(state.develop, url: source, maxPixel: maxPixel)
            try Task.checkCancellation()
            return try layered(state.layers, over: base, time: time)
        }
    }
    static func layered(_ layers: [PhotoLayer], over base: CGImage, time: Double? = nil) throws -> CGImage {
        guard !layers.isEmpty else { return base }
        let c = CIImage(cgImage: base), out = LayerRenderer.composite(layers, over: c, time: time)
        guard let r = try DevelopEngine.get().ci.createCGImage(out, from: c.extent, format: .RGBA8, colorSpace: base.colorSpace ?? srgb) else { throw MediaFailure.noImage }
        return r
    }
    /// Aplica uma revelação a um arquivo, para outros módulos (lote, vídeo, assistente).
    static func apply(develop: DevelopSettings, to url: URL, maxPixel: CGFloat? = nil) async throws -> CGImage {
        try await work { try self.develop(develop, url: url, maxPixel: maxPixel) }
    }
    /// Pixels da foto antes de lente e recorte: entrada dos retoques e da detecção.
    static func pixels(_ url: URL, _ s: DevelopSettings, maxPixel: CGFloat) async throws -> (image: CGImage, space: CGColorSpace) {
        try await work {
            let info = try info(url), src = try source(url, s, maxPixel: maxPixel)
            return (try DevelopEngine.get().render(DevelopSettings(), source: src, target: PhotoSize.fit(info.size, maxPixel)), src.space)
        }
    }
    /// Trabalho pesado fora da MainActor, cancelável.
    static func work<T>(_ body: @escaping () throws -> T) async throws -> T {
        let t = Task.detached(priority: .userInitiated) { try Task.checkCancellation(); return try autoreleasepool { try body() } }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }
}

extension DevelopSettings {
    /// "Aprimorar": estima exposição, contraste e balanço de branco pelo histograma.
    static func autoEnhance(for url: URL) async -> DevelopSettings {
        var o = DevelopSettings()
        guard let (img, space) = try? await PhotoRenderer.pixels(url, DevelopSettings(), maxPixel: 512), let px = PixelImage(img, space: space) else { return o }
        for (k, v) in autoValues(px) { o[k] = v }
        return o
    }
    static func autoValues(_ px: PixelImage) -> [AdjustKey: Double] {
        var hist = [Int](repeating: 0, count: 256), rs = 0.0, gs = 0.0, bs = 0.0, n = 0.0, sat = 0.0
        for i in 0..<(px.width * px.height) where px.data[i * 4 + 3] >= 16 {
            let r = Double(px.data[i * 4]), g = Double(px.data[i * 4 + 1]), b = Double(px.data[i * 4 + 2])
            hist[Int(px.luma(i).rounded())] += 1
            rs += r; gs += g; bs += b; n += 1; sat += (max(r, g, b) - min(r, g, b)) / 255
        }
        guard n > 0 else { return [:] }
        func pct(_ q: Double) -> Double { var a = 0.0; for i in 0..<256 { a += Double(hist[i]); if a >= q * n { return Double(i) } }; return 255 }
        func c(_ v: Double, _ a: Double, _ b: Double) -> Double { max(a, min(b, v)).rounded() }
        let lo = pct(0.01), hi = pct(0.99), mid = pct(0.5), avg = (rs + gs + bs) / 3 / n
        let warm = (rs - bs) / n / max(1, avg)
        return [.contrast: c((200 - max(1, hi - lo)) / 4, -10, 35), .exposure: c((118 - mid) / 2.2, -40, 40), .blacks: c(-lo / 2.5, -25, 10), .whites: c((255 - hi) / 3, -10, 25),
                .shadows: mid < 90 ? 22 : 8, .highlights: hi > 245 ? -18 : -6, .temperature: c(-warm * 60, -25, 25), .vibrance: c((0.32 - sat / n) * 90, 0, 35), .sharpness: 18]
    }
    /// Conta-gotas: temperatura e matiz que neutralizam a cor (0–1).
    static func neutral(_ c: [Double]) -> (temperature: Double, tint: Double) {
        guard c.count > 2 else { return (0, 0) }
        let t = (c[2] - c[0]) / 0.24, r = c[0] + 0.12 * t, b = c[2] - 0.12 * t, g = c[1] + 0.02 * t
        let u = (g - (r + b) / 2) / 0.14
        func k(_ v: Double) -> Double { max(-100, min(100, v * 100)).rounded() }
        return (k(t), k(u))
    }
}
