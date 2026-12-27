import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

/// Quatro cantos da página, de 0 a 1, com origem no alto à esquerda da foto.
struct ScanQuad: Codable, Hashable, Sendable {
    var tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint
    static let full = ScanQuad(tl: .zero, tr: CGPoint(x: 1, y: 0), br: CGPoint(x: 1, y: 1), bl: CGPoint(x: 0, y: 1))
    var points: [CGPoint] { get { [tl, tr, br, bl] } set { tl = newValue[0]; tr = newValue[1]; br = newValue[2]; bl = newValue[3] } }
    var area: CGFloat { let p = points; return abs((0..<4).reduce(0) { $0 + p[$1].x * p[($1 + 1) % 4].y - p[($1 + 1) % 4].x * p[$1].y }) / 2 }
    /// Cantos cruzados ou côncavos não formam uma página.
    var convex: Bool {
        let p = points
        let s = (0..<4).map { i -> CGFloat in let a = p[i], b = p[(i + 1) % 4], c = p[(i + 2) % 4]; return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) }
        return s.allSatisfy { $0 > 0.0005 }
    }
    func distance(_ o: ScanQuad) -> CGFloat { zip(points, o.points).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 1 }
    func mixed(_ o: ScanQuad, _ k: CGFloat) -> ScanQuad { var r = self; r.points = zip(points, o.points).map { CGPoint(x: $0.x + ($1.x - $0.x) * k, y: $0.y + ($1.y - $0.y) * k) }; return r }
}

enum ScanFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, original, shadows, vivid, gray, bw, ink
    var id: Self { self }
    var name: String { switch self { case .auto: "Automático"; case .original: "Original"; case .shadows: "Sem sombras"; case .vivid: "Cor viva"; case .gray: "Cinza"; case .bw: "Preto e branco"; case .ink: "Economia de tinta" } }
}

struct ScanPage: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var file: String
    var quad = ScanQuad.full
    var filter = ScanFilter.auto
    /// Quartos de volta no sentido horário.
    var turns = 0
    var light = 0.0
    var contrast = 0.0
    var key: String { "\(file)|\(quad.hashValue)|\(filter.rawValue)|\(turns)|\(light)|\(contrast)" }
}

enum ScanEngine {
    /// Contas em sRGB: dividir pelo fundo e ajustar tons fica igual ao que o olho vê.
    private static let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any, .cacheIntermediates: false])

    // MARK: Página na foto

    static func detect(_ h: VNImageRequestHandler) -> ScanQuad? {
        let doc = VNDetectDocumentSegmentationRequest()
        if (try? h.perform([doc])) != nil, let o = doc.results?.first, o.confidence > 0.6, let q = quad(o) { return q }
        let r = VNDetectRectanglesRequest(); r.minimumConfidence = 0.5; r.minimumSize = 0.25; r.minimumAspectRatio = 0.25; r.maximumAspectRatio = 1; r.quadratureTolerance = 30; r.maximumObservations = 4
        try? h.perform([r])
        return (r.results ?? []).compactMap(quad).max { $0.area < $1.area }
    }
    static func detect(_ cg: CGImage) -> ScanQuad? {
        if let q = detect(VNImageRequestHandler(cgImage: cg)) { return q }
        // Reserva sem rede neural, para aparelhos em que o Vision falha.
        let im = CIImage(cgImage: cg), d = CIDetector(ofType: CIDetectorTypeRectangle, context: ctx, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        guard let f = d?.features(in: im).compactMap({ $0 as? CIRectangleFeature }).max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return nil }
        let w = im.extent.width, h = im.extent.height
        func n(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / w, y: 1 - p.y / h) }
        return check(ScanQuad(tl: n(f.topLeft), tr: n(f.topRight), br: n(f.bottomRight), bl: n(f.bottomLeft)))
    }
    private static func quad(_ o: VNRectangleObservation) -> ScanQuad? {
        func n(_ p: CGPoint) -> CGPoint { CGPoint(x: min(1, max(0, p.x)), y: min(1, max(0, 1 - p.y))) }
        return check(ScanQuad(tl: n(o.topLeft), tr: n(o.topRight), br: n(o.bottomRight), bl: n(o.bottomLeft)))
    }
    private static func check(_ q: ScanQuad) -> ScanQuad? { q.convex && q.area > 0.08 ? q : nil }

    // MARK: Imagem final

    static func load(_ u: URL, _ side: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }
    static func render(_ p: ScanPage, in dir: URL, side: Int) -> UIImage? { load(dir.appendingPathComponent(p.file), side).flatMap { render(p, $0) } }
    static func render(_ p: ScanPage, _ cg: CGImage) -> UIImage? {
        var im = CIImage(cgImage: cg); let w = im.extent.width, h = im.extent.height
        if p.quad != .full, p.quad.convex {
            func at(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * w, y: (1 - q.y) * h) }
            let f = CIFilter.perspectiveCorrection(); f.inputImage = im; f.topLeft = at(p.quad.tl); f.topRight = at(p.quad.tr); f.bottomRight = at(p.quad.br); f.bottomLeft = at(p.quad.bl)
            if let o = f.outputImage, o.extent.width > 8, o.extent.height > 8 {
                // Um fio de borda sai junto: é onde sobra o fundo da mesa.
                let m = max(2, max(o.extent.width, o.extent.height) * 0.004); im = o.cropped(to: o.extent.insetBy(dx: m, dy: m))
            }
        }
        im = im.transformed(by: CGAffineTransform(translationX: -im.extent.minX, y: -im.extent.minY))
        let r = im.extent.integral; im = apply(p, im).cropped(to: r)
        let turns = ((p.turns % 4) + 4) % 4
        if turns > 0 { im = im.oriented([.up, .right, .down, .left][turns]) }
        return ctx.createCGImage(im, from: im.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)).map { UIImage(cgImage: $0) }
    }
    private static func apply(_ p: ScanPage, _ im: CIImage) -> CIImage {
        var o: CIImage
        switch p.filter {
        case .original: o = im
        case .shadows: o = flat(im)
        case .auto: o = sharp(color(curve(flat(im), 0.10, 0.90), saturation: 1.12))
        case .vivid: let v = CIFilter.vibrance(); v.inputImage = color(im, saturation: 1.25, contrast: 1.12, light: 0.03); v.amount = 0.3; o = sharp(v.outputImage ?? im)
        case .gray: o = sharp(color(curve(flat(im), 0.12, 0.90), saturation: 0))
        case .bw: o = curve(sharp(color(flat(im), saturation: 0)), 0.52, 0.76)
        // Clareia áreas cheias e mantém o texto legível.
        case .ink: o = color(curve(color(flat(im), saturation: 0), 0.20, 0.80), saturation: 0, contrast: 0.8, light: 0.12)
        }
        if p.light != 0 || p.contrast != 0 { o = color(o, contrast: 1 + p.contrast * 0.6, light: p.light * 0.35) }
        return o
    }
    /// Estima a luz do papel e divide a imagem por ela: sombras e amarelado somem, tinta e fotos ficam.
    private static func flat(_ im: CIImage) -> CIImage {
        let big = max(im.extent.width, im.extent.height), k = min(1, 420 / big)
        let small = im.transformed(by: CGAffineTransform(scaleX: k, y: k)), m = CIFilter.morphologyMaximum(); m.inputImage = small.clampedToExtent(); m.radius = 9
        let b = CIFilter.gaussianBlur(); b.inputImage = m.outputImage; b.radius = 11
        guard let light = b.outputImage?.cropped(to: small.extent) else { return im }
        let up = light.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 1 / k, y: 1 / k)).cropped(to: im.extent)
        // Piso: regiões muito escuras não são papel e não devem ser clareadas até o branco.
        let floor = CIFilter.colorClamp(); floor.inputImage = up; floor.minComponents = CIVector(x: 0.35, y: 0.35, z: 0.35, w: 1); floor.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        let d = CIFilter.divideBlendMode(); d.inputImage = floor.outputImage ?? up; d.backgroundImage = im
        return (d.outputImage ?? im).cropped(to: im.extent)
    }
    /// Leva `a` ao preto e `b` ao branco.
    private static func curve(_ im: CIImage, _ a: CGFloat, _ b: CGFloat) -> CIImage {
        let k = 1 / (b - a), m = CIFilter.colorMatrix(); m.inputImage = im
        m.rVector = CIVector(x: k, y: 0, z: 0, w: 0); m.gVector = CIVector(x: 0, y: k, z: 0, w: 0); m.bVector = CIVector(x: 0, y: 0, z: k, w: 0); m.biasVector = CIVector(x: -a * k, y: -a * k, z: -a * k, w: 0)
        let c = CIFilter.colorClamp(); c.inputImage = m.outputImage; return c.outputImage ?? im
    }
    private static func color(_ im: CIImage, saturation: Double = 1, contrast: Double = 1, light: Double = 0) -> CIImage {
        let c = CIFilter.colorControls(); c.inputImage = im; c.saturation = Float(saturation); c.contrast = Float(contrast); c.brightness = Float(light); return c.outputImage ?? im
    }
    private static func sharp(_ im: CIImage) -> CIImage { let s = CIFilter.unsharpMask(); s.inputImage = im.clampedToExtent(); s.radius = 1.6; s.intensity = 0.45; return s.outputImage?.cropped(to: im.extent) ?? im }

    // MARK: Saída

    enum Layout: String, CaseIterable, Identifiable { case auto, a4, pair; var id: Self { self }; var name: String { switch self { case .auto: "Do documento"; case .a4: "A4"; case .pair: "Frente e verso em A4" } } }
    static func pdf(_ pages: [ScanPage], in dir: URL, to: URL, layout: Layout, quality: Int, ocr: Bool, progress: ProgressReport, read: (CGImage) throws -> [PDFEngine.Line] = PDFEngine.recognize) throws {
        let side = [1700, 2400, 3400][quality], q = [0.5, 0.72, 0.88][quality], step = layout == .pair ? 2 : 1; var bad = false
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).writePDF(to: to) { c in
            for n in stride(from: 0, to: pages.count, by: step) where !Task.isCancelled && !bad {
                var started = false
                for k in 0..<step where n + k < pages.count {
                    autoreleasepool {
                        guard let im = render(pages[n + k], in: dir, side: side), let j = im.jpegData(compressionQuality: q), let small = UIImage(data: j) else { bad = true; return }
                        let z = im.size, wide = z.width > z.height, page: CGRect, box: CGRect
                        switch layout {
                        case .auto: let w: CGFloat = wide ? 842 : 595; page = CGRect(x: 0, y: 0, width: w, height: w * z.height / z.width); box = page
                        case .a4: page = CGRect(x: 0, y: 0, width: wide ? 842 : 595, height: wide ? 595 : 842); box = fit(z, page)
                        case .pair: page = CGRect(x: 0, y: 0, width: 595, height: 842); box = fit(z, CGRect(x: 90, y: k == 0 ? 60 : 451, width: 415, height: 331))
                        }
                        if !started { c.beginPage(withBounds: page, pageInfo: [:]); started = true }
                        small.draw(in: box)
                        // Sem OCR no aparelho, a digitalização ainda é salva.
                        if ocr, let cg = im.cgImage, let l = try? read(cg) { c.cgContext.saveGState(); c.cgContext.translateBy(x: box.minX, y: box.minY); for x in l { PDFEngine.ghost(x, CGRect(origin: .zero, size: box.size), c.cgContext) }; c.cgContext.restoreGState() }
                    }
                    progress(Double(n + k + 1) / Double(pages.count))
                }
            }
        }
        try Task.checkCancellation()
        if bad { throw PDFEngine.Failure(L("Não foi possível preparar uma das páginas.")) }
    }
    private static func fit(_ z: CGSize, _ r: CGRect) -> CGRect { let k = min(r.width / z.width, r.height / z.height), w = z.width * k, h = z.height * k; return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h) }
    static func text(_ pages: [ScanPage], in dir: URL, progress: ProgressReport) throws -> String {
        var out: [String] = []
        for (n, p) in pages.enumerated() { try Task.checkCancellation(); if let cg = render(p, in: dir, side: 3000)?.cgImage { out.append(try PDFEngine.recognize(cg).map(\.text).joined(separator: "\n")) }; progress(Double(n + 1) / Double(pages.count)) }
        return out.joined(separator: "\n\n")
    }
}

/// Páginas em andamento. Ficam no disco: fechar o app no meio não perde a digitalização.
@MainActor
final class ScanSession: ObservableObject {
    static let shared = ScanSession()
    @Published var pages: [ScanPage] = [] { didSet { save() } }
    @Published var current: UUID?
    @Published var retaking: UUID?
    @Published private(set) var working = 0
    let dir: URL
    private var index: URL { dir.appendingPathComponent("paginas.json") }
    init(dir: URL = URL.applicationSupportDirectory.appendingPathComponent("Digitalizacao", isDirectory: true)) {
        self.dir = dir; try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pages = ((try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([ScanPage].self, from: $0) } ?? []).filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.file).path) }
        current = pages.first?.id
    }
    private func save() { try? JSONEncoder().encode(pages).write(to: index, options: .atomic) }
    var page: ScanPage? { pages.first { $0.id == current } }
    func update(_ id: UUID, _ f: (inout ScanPage) -> Void) { if let i = pages.firstIndex(where: { $0.id == id }) { f(&pages[i]) } }

    func add(_ data: Data, filter: ScanFilter) async throws {
        working += 1; defer { working -= 1 }
        let name = UUID().uuidString + ".jpg", u = dir.appendingPathComponent(name)
        let q = try await Task.detached(priority: .userInitiated) { () throws -> ScanQuad in
            try data.write(to: u)
            guard let cg = ScanEngine.load(u, 1400) else { try? FileManager.default.removeItem(at: u); throw PDFEngine.Failure(L("Não foi possível ler a imagem.")) }
            return ScanEngine.detect(cg) ?? .full
        }.value
        if let r = retaking, let i = pages.firstIndex(where: { $0.id == r }) {
            let old = pages[i].file; pages[i] = ScanPage(id: r, file: name, quad: q, filter: pages[i].filter); retaking = nil; current = r
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(old))
        } else { let p = ScanPage(file: name, quad: q, filter: filter); pages.append(p); current = p.id }
    }
    func remove(_ id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let f = pages.remove(at: i).file; try? FileManager.default.removeItem(at: dir.appendingPathComponent(f)); current = pages.isEmpty ? nil : pages[min(i, pages.count - 1)].id
    }
    func move(_ id: UUID, by n: Int) { guard let i = pages.firstIndex(where: { $0.id == id }), pages.indices.contains(i + n) else { return }; pages.swapAt(i, i + n) }
    func move(_ id: UUID, before other: UUID) { guard id != other, let i = pages.firstIndex(where: { $0.id == id }), let j = pages.firstIndex(where: { $0.id == other }) else { return }; let p = pages.remove(at: i); pages.insert(p, at: j) }
    func clear() { let f = pages.map(\.file); pages = []; current = nil; retaking = nil; f.forEach { try? FileManager.default.removeItem(at: dir.appendingPathComponent($0)) } }
}

final class ScanImages: @unchecked Sendable {
    static let shared = ScanImages()
    private let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 60; c.totalCostLimit = 160 << 20; return c }()
    func get(_ p: ScanPage, _ dir: URL, _ side: Int) async -> UIImage? {
        let k = "\(p.key)|\(side)" as NSString; if let i = cache.object(forKey: k) { return i }
        return await Task.detached(priority: .userInitiated) { [cache] in
            guard let i = ScanEngine.render(p, in: dir, side: side) else { return nil }
            cache.setObject(i, forKey: k, cost: Int(i.size.width * i.size.height * 4)); return i
        }.value
    }
}
