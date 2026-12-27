import CoreGraphics
import CoreImage
import Foundation
import Metal

// Motor da revelação: encadeia os núcleos de DevelopShaders. Uma instância para o app; seguro entre threads.

final class DevelopSource: @unchecked Sendable {
    /// RGB com gama, alfa pré-multiplicado.
    let texture: MTLTexture
    /// Tamanho da foto inteira (já na orientação certa).
    let full: CGSize
    let space: CGColorSpace
    fileprivate var air: Double?
    init(texture: MTLTexture, full: CGSize, space: CGColorSpace) { self.texture = texture; self.full = full; self.space = space }
}

final class DevelopEngine: @unchecked Sendable {
    static let shared: Result<DevelopEngine, Error> = Result { try DevelopEngine() }
    static func get() throws -> DevelopEngine { try shared.get() }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let ci: CIContext
    private var pipes: [String: MTLComputePipelineState] = [:]
    private let library: MTLLibrary
    private let lock = NSLock()
    private let blank: MTLTexture
    private let blankArray: MTLTexture

    private init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw MediaFailure.unsupported("Metal") }
        device = d; queue = q
        library = try d.makeLibrary(source: DevelopShaders.source, options: nil)
        ci = CIContext(mtlCommandQueue: q, options: [.cacheIntermediates: false])
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        t.usage = [.shaderRead, .shaderWrite]
        guard let b = d.makeTexture(descriptor: t) else { throw MediaFailure.unsupported("Metal") }
        blank = b
        let a = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        a.textureType = .type2DArray; a.arrayLength = 1; a.usage = .shaderRead
        guard let ba = d.makeTexture(descriptor: a) else { throw MediaFailure.unsupported("Metal") }
        blankArray = ba
    }
    private func pipe(_ n: String) throws -> MTLComputePipelineState {
        lock.lock(); defer { lock.unlock() }
        if let p = pipes[n] { return p }
        guard let f = library.makeFunction(name: n) else { throw MediaFailure.unsupported("Metal") }
        let p = try device.makeComputePipelineState(function: f)
        pipes[n] = p
        return p
    }

    /// Uma sequência de passadas num mesmo command buffer.
    final class Pass {
        let e: DevelopEngine
        var cb: MTLCommandBuffer
        let big: Bool
        init(_ e: DevelopEngine, pixels: Int) throws {
            self.e = e
            guard let c = e.queue.makeCommandBuffer() else { throw MediaFailure.noImage }
            cb = c; big = pixels > 20_000_000
        }
        var colorFormat: MTLPixelFormat { big ? .rgba8Unorm : .rgba16Float }
        func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat, shared: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = shared ? DevelopEngine.cpuStorage(e.device) : .private
            guard let t = e.device.makeTexture(descriptor: d) else { throw MediaFailure.noImage }
            return t
        }
        func color(like t: MTLTexture) throws -> MTLTexture { try texture(t.width, t.height, colorFormat) }
        func mono(like t: MTLTexture) throws -> MTLTexture { try texture(t.width, t.height, .r16Float) }

        func run(_ name: String, _ tex: [MTLTexture?], _ buffers: [[Float]] = [], raw: [Int: Data] = [:], size: MTLTexture) throws {
            let p = try e.pipe(name)
            guard let enc = cb.makeComputeCommandEncoder() else { throw MediaFailure.noImage }
            enc.setComputePipelineState(p)
            for (i, t) in tex.enumerated() { enc.setTexture(t ?? e.blank, index: i) }
            for (i, b) in buffers.enumerated() where !b.isEmpty { try bind(b.withUnsafeBytes { Data($0) }, i, enc) }
            for (i, d) in raw { try bind(d, i, enc) }
            let w = p.threadExecutionWidth, h = max(1, p.maxTotalThreadsPerThreadgroup / w)
            enc.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: min(h, 16), depth: 1))
            enc.endEncoding()
        }
        private func bind(_ d: Data, _ i: Int, _ enc: MTLComputeCommandEncoder) throws {
            try d.withUnsafeBytes { p in
                guard let base = p.baseAddress else { return }
                if p.count <= 4096 { enc.setBytes(base, length: p.count, index: i) } else {
                    guard let b = e.device.makeBuffer(bytes: base, length: p.count) else { throw MediaFailure.noImage }
                    enc.setBuffer(b, offset: 0, index: i)
                }
            }
        }
        /// Desfoque de caixa repetido; raio em pixels, pode ser fracionário.
        func box(_ t: MTLTexture, _ r: Double, _ passes: Int) throws -> MTLTexture {
            if r < 0.05 { return t }
            var cur = t
            let a = try texture(t.width, t.height, t.pixelFormat), b = try texture(t.width, t.height, t.pixelFormat)
            for _ in 0..<passes {
                try run("box", [cur, a], [[1, 0, Float(r)]], size: t)
                try run("box", [a, b], [[0, 1, Float(r)]], size: t)
                cur = b
            }
            return cur
        }
        func luma(_ t: MTLTexture) throws -> MTLTexture { let l = try mono(like: t); try run("lumaPass", [t, l], size: t); return l }
        /// Entrega o trabalho; nas fotos grandes espera, para as texturas intermediárias serem liberadas.
        func flush(wait: Bool? = nil) throws {
            cb.commit()
            if wait ?? big { cb.waitUntilCompleted(); if let err = cb.error { throw err } }
            guard let c = e.queue.makeCommandBuffer() else { throw MediaFailure.noImage }
            cb = c
        }
    }

    static func cpuStorage(_ d: MTLDevice) -> MTLStorageMode {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return d.hasUnifiedMemory ? .shared : .managed
        #else
        return .shared
        #endif
    }

    // MARK: Texturas

    /// Imagem do Core Graphics → textura (8 bits).
    func texture(_ image: CGImage, space: CGColorSpace) throws -> MTLTexture {
        let w = image.width, h = image.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = Self.cpuStorage(device)
        guard let t = device.makeTexture(descriptor: d), let px = PixelImage(image, space: space) else { throw MediaFailure.noImage }
        px.data.withUnsafeBytes { p in if let b = p.baseAddress { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: b, bytesPerRow: w * 4) } }
        return t
    }
    /// CIImage (origem em 0,0) → textura de 16 bits, com gama.
    func texture(_ image: CIImage, width: Int, height: Int, space: CGColorSpace) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = Self.cpuStorage(device)
        guard let t = device.makeTexture(descriptor: d) else { throw MediaFailure.noImage }
        let row = width * 8
        var buf = [UInt8](repeating: 0, count: row * height)
        buf.withUnsafeMutableBytes { p in
            guard let b = p.baseAddress else { return }
            ci.render(image, toBitmap: b, rowBytes: row, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAh, colorSpace: space)
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: b, bytesPerRow: row)
        }
        return t
    }
    private func read(_ t: MTLTexture, bpp: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: t.width * t.height * bpp)
        out.withUnsafeMutableBytes { p in if let b = p.baseAddress { t.getBytes(b, bytesPerRow: t.width * bpp, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) } }
        return out
    }
    private func finishCPU(_ p: Pass, _ t: MTLTexture) throws {
        #if targetEnvironment(macCatalyst) || os(macOS)
        if t.storageMode == .managed, let b = p.cb.makeBlitCommandEncoder() { b.synchronize(resource: t); b.endEncoding() }
        #endif
        try p.flush(wait: true)
    }

    // MARK: Uniformes

    private func values(_ names: [String], _ d: [String: Double]) -> [Float] {
        for k in d.keys { assert(names.contains(k), k) }
        return names.map { Float(d[$0] ?? 0) }
    }
    func warpUniforms(_ s: DevelopSettings, _ full: CGSize, geometry: PhotoGeometry? = nil) -> [Float] {
        let m = (geometry ?? s.geometry).matrix(full)
        var u: [String: Double] = ["sw": Double(full.width), "sh": Double(full.height)]
        for i in 0..<9 { u["m\(i)"] = m[i] }
        if let L = s.lens, L.active {
            let q = LensModel(L, size: full)
            u["lensOn"] = 1; u["lkind"] = Double(q.kind); u["la"] = q.a; u["lb"] = q.b; u["lc"] = q.c
            u["sH"] = q.sH; u["sV"] = q.sV; u["sL"] = q.sL; u["man"] = q.manual
            u["tkind"] = Double(q.tcaKind); u["sT"] = q.sT; u["v1"] = q.vig[0]; u["v2"] = q.vig[1]; u["v3"] = q.vig[2]
            u["mv"] = q.manualVig; u["mvp"] = q.manualVigPow; u["zoom"] = q.zoom
            u["ax"] = Double(q.aspect.width); u["ay"] = Double(q.aspect.height)
            for i in 0..<4 { u["tr\(i)"] = q.red[i]; u["tb\(i)"] = q.blue[i] }
        }
        return values(DevelopShaders.warpNames, u)
    }

    /// Partes das máscaras: (máscaras, partes, contornos).
    private func maskBuffers(_ masks: [LocalMask], _ size: CGSize) -> (Data, Data, MTLTexture) {
        var mu: [Float] = [], pu: [Float] = [], rasters: [[UInt8]] = [], count = 0
        // Contornos em até 1024 px no lado maior.
        let k = min(1, 1024 / max(size.width, size.height, 1))
        let rw = max(1, Int(size.width * k)), rh = max(1, Int(size.height * k))
        for m in masks {
            mu += [Float(m.amount / 100), Float(count), Float(m.parts.count), 0]
            mu += LocalKey.allCases.map { Float(m[$0] / 100) } + [0]
            for p in m.parts {
                count += 1
                let kind: Float
                var slice: Float = -1
                switch p.kind {
                case .linear: kind = 0
                case .radial: kind = 1
                case .luminance: kind = 3
                case .color: kind = 4
                default:
                    kind = 2
                    if let r = PhotoRasters.mask(p, width: rw, height: rh) { slice = Float(rasters.count); rasters.append(r) }
                }
                let mode: Float = p.mode == .subtract ? 1 : p.mode == .intersect ? 2 : 0
                let c = p.color ?? [0, 0, 0]
                let inv: Float = p.invert ? 1 : 0
                pu += [kind, mode, inv, slice]
                let nums: [Double] = [p.x0, p.y0, p.x1, p.y1, p.rot, p.feather / 100, p.lo / 100, p.hi / 100]
                pu += nums.map { Float($0) }
                for i in 0..<3 { pu.append(i < c.count ? Float(c[i]) : 0) }
                pu.append(Float(p.tol / 100))
            }
        }
        var array = blankArray
        if !rasters.isEmpty {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: rw, height: rh, mipmapped: false)
            d.textureType = .type2DArray; d.arrayLength = rasters.count; d.usage = .shaderRead; d.storageMode = Self.cpuStorage(device)
            if let t = device.makeTexture(descriptor: d) {
                for (i, r) in rasters.enumerated() { r.withUnsafeBytes { p in if let b = p.baseAddress { t.replace(region: MTLRegionMake2D(0, 0, rw, rh), mipmapLevel: 0, slice: i, withBytes: b, bytesPerRow: rw, bytesPerImage: rw * rh) } } }
                array = t
            }
        }
        if mu.isEmpty { mu = [Float](repeating: 0, count: 16) }
        if pu.isEmpty { pu = [Float](repeating: 0, count: 16) }
        return (mu.withUnsafeBytes { Data($0) }, pu.withUnsafeBytes { Data($0) }, array)
    }

    // MARK: Curvas

    static func curveLUT(_ points: [CurvePoint]) -> [Float] {
        let P = points.sorted { $0.x < $1.x }, n = P.count
        if n < 2 { return (0..<256).map { Float($0) / 255 } }
        var dx = [Double](repeating: 0, count: n - 1), sl = dx, m = [Double](repeating: 0, count: n)
        for i in 0..<(n - 1) { dx[i] = max(1e-6, P[i + 1].x - P[i].x); sl[i] = (P[i + 1].y - P[i].y) / dx[i] }
        m[0] = sl[0]; m[n - 1] = sl[n - 2]
        if n > 2 { for i in 1..<(n - 1) { m[i] = sl[i - 1] * sl[i] <= 0 ? 0 : (sl[i - 1] + sl[i]) / 2 } }
        for i in 0..<(n - 1) {
            if sl[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / sl[i], b = m[i + 1] / sl[i], h = a * a + b * b
            if h > 9 { let t = 3 / h.squareRoot(); m[i] = t * a * sl[i]; m[i + 1] = t * b * sl[i] }
        }
        var k = 0
        return (0..<256).map { (i: Int) -> Float in
            let x = Double(i) / 255
            if x <= P[0].x { return Float(P[0].y) }
            if x >= P[n - 1].x { return Float(P[n - 1].y) }
            while k < n - 2 && x > P[k + 1].x { k += 1 }
            let t = (x - P[k].x) / dx[k], t2 = t * t, t3 = t2 * t
            let h0: Double = 2 * t3 - 3 * t2 + 1, h1: Double = t3 - 2 * t2 + t, h2: Double = 3 * t2 - 2 * t3, h3: Double = t3 - t2
            let a: Double = h0 * P[k].y + h1 * dx[k] * m[k]
            let b: Double = h2 * P[k + 1].y + h3 * dx[k] * m[k + 1]
            return Float(a + b)
        }
    }
    static func parametricLUT(_ pc: ParametricCurve) -> [Float] {
        let s1 = pc.s1 / 100, s2 = pc.s2 / 100, s3 = pc.s3 / 100
        let regions: [(Double, Double, Double)] = [(0, s1, pc.shadows), (s1 * 0.5, s2, pc.darks), (s2, s3 + (1 - s3) * 0.5, pc.lights), (s3, 1, pc.highlights)]
        var prev = 0.0
        return (0..<256).map { (i: Int) -> Float in
            let x = Double(i) / 255
            var y = x
            for (a, b, v) in regions where v != 0 {
                let c = (a + b) / 2, half = max(0.05, (b - a) / 2 + 0.12)
                let t = 1 - min(1, abs(x - c) / half)
                y += (v / 100) * 0.22 * t * t * (3 - 2 * t) * sin(.pi * min(1, x * 0.98 + 0.01))
            }
            y = max(prev, min(1, max(0, y)))
            prev = y
            return Float(y)
        }
    }
    private static let identity: [Float] = (0..<256).map { Float($0) / 255 }

    static func tint(_ deg: Double) -> [Double] {
        let h = (deg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let c: [Double]
        switch Int(h) { case 0: c = [1, x, 0]; case 1: c = [x, 1, 0]; case 2: c = [0, 1, x]; case 3: c = [0, x, 1]; case 4: c = [x, 0, 1]; default: c = [1, 0, x] }
        let l = 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]
        return c.map { $0 - l }
    }
    static func rgb(_ v: UInt32) -> [Double] { [Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255] }
    static func rgb(_ hex: String) -> [Double] { rgb(UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0) }

    // MARK: Render

    /// Renderiza em `target` pixels. `geometry` substitui o recorte (tela Cortar mostra a foto inteira).
    func render(_ s: DevelopSettings, source: DevelopSource, target: CGSize, geometry: PhotoGeometry? = nil) throws -> CGImage {
        let W = max(1, Int(target.width.rounded())), H = max(1, Int(target.height.rounded()))
        guard W <= 16384, H <= 16384 else { throw MediaFailure.unsupported("Metal") }
        let g = geometry ?? s.geometry
        let f = PhotoFilters.filter(s.filterID), fk = f == nil ? 0 : s.filterStrength / 100
        // Raios medidos na foto original.
        let frame = g.frame(source.full)
        let natural = max(1, Double(frame.width * g.crop.width) * Double(frame.height * g.crop.height))
        let scale = (Double(W) * Double(H) / natural).squareRoot()
        func p(_ k: AdjustKey) -> Double { (s[k] + (f?.a[k] ?? 0) * fk) / 100 }

        let pass = try Pass(self, pixels: W * H)
        let G = warpUniforms(s, source.full, geometry: g)
        var cur = try pass.texture(W, H, pass.colorFormat)
        try pass.run("warp", [source.texture, cur], [G], size: cur)
        if let L = s.lens, L.fringePurple > 0 || L.fringeGreen > 0 {
            let o = try pass.color(like: cur)
            try pass.run("defringe", [cur, o], [[Float(L.fringePurple / 100), Float(L.fringeGreen / 100)]], size: cur)
            cur = o
        }
        if s.dehaze != 0 {
            let A = try atmosphere(source)
            let dark = try pass.mono(like: cur)
            try pass.run("darkPass", [cur, dark], size: cur)
            let db = try pass.box(dark, 18 * scale, 2), o = try pass.color(like: cur)
            try pass.run("dehaze", [cur, db, o], [[Float(s.dehaze / 100), Float(A)]], size: cur)
            cur = o
            try pass.flush()
        }
        cur = try toneStage(s, f, fk, cur, pass, G, source.full, scale, p)
        try pass.flush()
        try Task.checkCancellation()

        // Ruído e nitidez
        if s.nrLum > 0 || s.nrColor > 0 {
            let a = s.nrLum / 100, b = s.nrColor / 100
            let bl = a > 0 ? try pass.box(pass.luma(cur), (1 + a * 3) * scale, 2) : nil
            let bc = b > 0 ? try pass.box(cur, (2 + b * 6) * scale, 2) : nil
            let o = try pass.color(like: cur)
            try pass.run("denoise", [cur, o, bl, bc], [[Float(a), Float(b)]], size: cur)
            cur = o
            try pass.flush()
        }
        let sharp = p(.sharpness)
        if sharp > 0 {
            let r = s.sharpRadius / 10 * scale
            let bl = try pass.box(pass.luma(cur), r, r < 1.5 ? 1 : 2), o = try pass.color(like: cur)
            try pass.run("sharpen", [cur, o, bl], [[Float(sharp), Float(s.sharpDetail / 100), Float(s.sharpMask / 100)]], size: cur)
            cur = o
            try pass.flush()
        }
        // Vinheta e grão
        let vig = min(1, max(-1, p(.vignette))), grain = max(0, p(.grain))
        if vig != 0 || grain > 0 {
            let V = s.vig ?? VignetteConfig()
            var far: MTLTexture?, near: MTLTexture?
            if V.style == .blur, vig != 0 {
                let r = abs(vig) * 18 * scale
                far = try pass.box(cur, r / 2, 3); near = try pass.box(cur, r * 0.2, 3)
            }
            let o = try pass.color(like: cur)
            var F = Self.vignette(V, vig, Double(W), Double(H))
            F["grain"] = grain; F["cell"] = max(0.6, (1 + s.grainSize / 100 * 3.5) * scale); F["rough"] = s.grainRough / 100; F["scale"] = scale
            try pass.run("finish", [cur, o, far, near], [values(DevelopShaders.finishNames, F)], size: cur)
            cur = o
            try pass.flush()
        }
        let D = Double(max(W, H))
        if let f, fk > 0, f.halation > 0 || f.leak != nil {
            var hot: MTLTexture?
            if f.halation > 0 { let h = try pass.mono(like: cur); try pass.run("hotPass", [cur, h], size: cur); hot = try pass.box(h, D / 110, 2) }
            let c = (f.leak?.color ?? [0, 0, 0]).map { Float($0 / 255) }
            let o = try pass.color(like: cur)
            try pass.run("glow", [cur, o, hot], [[Float(f.halation * fk), Float((f.leak?.amount ?? 0) * fk), c[0], c[1], c[2], f.leak?.right == true ? 1 : 0]], size: cur)
            cur = o
            try pass.flush()
        }
        if let fx = f?.fx, fk > 0 { cur = try comic(fx, fk, s, cur, pass, D); try pass.flush() }
        let blur = p(.blur)
        if blur > 0 { cur = try pass.box(cur, blur * 12 * scale, 3) }

        let out = try pass.texture(W, H, .rgba8Unorm, shared: true)
        try pass.run("premul", [cur, out], size: cur)
        try finishCPU(pass, out)
        guard let img = PixelImage(width: W, height: H, data: try read(out, bpp: 4)).cgImage(space: source.space) else { throw MediaFailure.noImage }
        return img
    }

    static func vignette(_ V: VignetteConfig, _ amount: Double, _ w: Double, _ h: Double) -> [String: Double] {
        let round = V.round / 100, m = min(w, h) / 2 * (max(w, h) / min(w, h)).squareRoot()
        let pw = V.shape == .rect ? 4 + max(0, -round) * 10 : round < 0 ? 2 - round * 6 : 2
        let tc = V.shape == .oval && round > 0 ? round : 0
        let black = V.color.lowercased() == "#000000"
        let col: [Double] = V.style == .paint && !black ? rgb(V.color) : amount > 0 ? [0, 0, 0] : [1, 1, 1]
        var F: [String: Double] = [:]
        F["vig"] = amount; F["start"] = 0.12 + V.mid / 100 * 0.8; F["span"] = 0.08 + V.feather / 100 * 0.95
        F["pw"] = pw; F["high"] = V.high / 100; F["invert"] = V.invert ? 1 : 0
        F["style"] = Double(VignetteConfig.Style.allCases.firstIndex(of: V.style) ?? 0)
        F["shape"] = Double(VignetteConfig.Shape.allCases.firstIndex(of: V.shape) ?? 0)
        F["axx"] = 1 + (w > h ? (h / w - 1) * tc : 0); F["ayy"] = 1 + (h > w ? (w / h - 1) * tc : 0)
        F["cx"] = w / 2 * (1 + V.cx / 100); F["cy"] = h / 2 * (1 + V.cy / 100)
        F["sx"] = V.shape == .circle ? m : w / 2; F["sy"] = V.shape == .circle ? m : h / 2
        F["ca"] = cos(V.angle * .pi / 180); F["sa"] = sin(V.angle * .pi / 180); F["norm"] = pow(2, 1 / pw)
        F["cr"] = col[0]; F["cg"] = col[1]; F["cb"] = col[2]
        return F
    }

    private func toneStage(_ s: DevelopSettings, _ f: PhotoFilter?, _ fk: Double, _ cur: MTLTexture, _ pass: Pass, _ G: [Float], _ full: CGSize, _ scale: Double, _ p: (AdjustKey) -> Double) throws -> MTLTexture {
        let masks = s.masks.filter(\.active)
        let localClar = masks.contains { $0[.clarity] != 0 }
        var big: MTLTexture?, tex: MTLTexture?
        if p(.clarity) != 0 || localClar || s.texture != 0 {
            let L = try pass.luma(cur)
            if p(.clarity) != 0 || localClar { big = try pass.box(L, 14 * scale, 2) }
            if s.texture != 0 { tex = try pass.box(L, 3 * scale, 2) }
        }
        let hue = p(.hue) * 100 * .pi / 180, ct = p(.contrast)
        let hsl = s.hslHue != DevelopSettings.zeros || s.hslSat != DevelopSettings.zeros || s.hslLum != DevelopSettings.zeros
        let id = DevelopSettings.ident
        let cv = s.curveRGB != id || s.curveR != id || s.curveG != id || s.curveB != id
        var T: [String: Double] = [:]
        let slope: Double = ct >= 0 ? 1.6 : 0.85
        T["ex"] = pow(2, p(.exposure) * 2); T["br"] = min(1, max(-1, p(.brightness))); T["ct"] = max(0, 1 + ct * slope)
        T["wh"] = p(.whites); T["bl"] = p(.blacks); T["fade"] = min(1, max(0, p(.fade)))
        T["clar"] = p(.clarity); T["tex"] = s.texture / 100; T["hl"] = p(.highlights); T["shd"] = p(.shadows); T["temp"] = p(.temperature); T["tint"] = p(.tint)
        T["hueC"] = cos(hue); T["hueS"] = sin(hue); T["hueOn"] = hue != 0 ? 1 : 0; T["sat"] = p(.saturation); T["vib"] = p(.vibrance)
        T["nmask"] = Double(masks.count); T["localClar"] = localClar ? 1 : 0
        T["hslOn"] = hsl ? 1 : 0; T["bwOn"] = s.bwOn ? 1 : 0; T["pcOn"] = s.pc.active ? 1 : 0; T["cvOn"] = cv ? 1 : 0
        T["gradeOn"] = s.grade.active ? 1 : 0; T["blend"] = s.grade.blend / 100; T["pivot"] = 0.5 - s.grade.balance / 250
        var L: [Float] = s.pc.active ? Self.parametricLUT(s.pc) : Self.identity
        for c in CurveChannel.allCases { L += s.curve(c) == id ? Self.identity : Self.curveLUT(s.curve(c)) }
        var H = (s.hslHue + s.hslSat + s.hslLum + s.bwMix).map { Float($0 / 100) }
        for r in [s.grade.shadows, s.grade.mids, s.grade.highs, s.grade.global] {
            for v in Self.tint(r.h) { H.append(Float(v)) }
            H.append(Float(r.s / 100)); H.append(Float(r.l / 100))
        }
        if let f, fk > 0 {
            T["filmK"] = f.isFilm ? min(1, fk) : 0
            T["matOn"] = f.matrix != nil ? 1 : 0; T["fbwOn"] = f.bw != nil ? 1 : 0; T["inv"] = f.invert == "bw" ? 2 : f.invert == nil ? 0 : 1
            let curves = [f.rgb, f.r, f.g, f.b]
            T["fcOn"] = curves.contains { $0 != nil } ? 1 : 0
            for c in curves { L += c.map { v in Self.curveLUT(stride(from: 0, to: v.count - 1, by: 2).map { CurvePoint(v[$0], v[$0 + 1]) }) } ?? Self.identity }
            let mat: [Double] = f.matrix ?? [1, 0, 0, 0, 1, 0, 0, 0, 1], mono: [Double] = f.bw ?? [0, 0, 0]
            for v in mat { H.append(Float(v)) }
            for v in mono { H.append(Float(v)) }
            if let sp = f.split {
                let a = Self.rgb(sp.lo), b = Self.rgb(sp.hi)
                T["splitA"] = sp.amount * fk; T["s0r"] = a[0]; T["s0g"] = a[1]; T["s0b"] = a[2]; T["s1r"] = b[0]; T["s1g"] = b[1]; T["s1b"] = b[2]
            }
            T["mono"] = f.mono ? fk : 0; T["sepia"] = f.sepia ? fk : 0
        } else {
            for _ in 0..<4 { L += Self.identity }
            H += [Float](repeating: 0, count: 12)
        }
        let (mu, pu, rasters) = maskBuffers(masks, full)
        let o = try pass.color(like: cur)
        try pass.run("tone", [cur, o, big, tex, rasters], [G, [], [], values(DevelopShaders.toneNames, T), L, H], raw: [1: mu, 2: pu], size: cur)
        return o
    }

    private func comic(_ fx: String, _ k: Double, _ s: DevelopSettings, _ cur: MTLTexture, _ pass: Pass, _ D: Double) throws -> MTLTexture {
        let all = ["comic", "popart", "manga", "halftone", "ink", "noirred", "cel", "sketch", "retro", "risograph", "watercolor", "woodcut", "neon"]
        let thr: [Double] = [0.3, 0.22, 0.26, 0, 0.2, 0.3, 0.26, 0, 0.3, 0, 0.34, 0.24, 0.18]
        guard let i = all.firstIndex(of: fx) else { return cur }
        let lq = s.comicLines / 100, dq = s.comicDots / 100
        let L = try pass.luma(cur)
        var ink: MTLTexture?, soft: MTLTexture?
        if thr[i] > 0 {
            let e = try pass.mono(like: cur)
            // Gradiente medido como numa foto de 1400 px: mesmo traço na prévia e na exportação.
            try pass.run("inkEdge", [try pass.box(L, max(0.5, D / 700), 2), e], [[Float(thr[i] * (1.7 - lq * 1.4)), Float(D / 1400)]], size: cur)
            let t = Float(D / 1100 * (0.4 + lq * 1.6)), a = try pass.mono(like: cur), b = try pass.mono(like: cur)
            try pass.run("dilate", [e, a], [[1, 0, t]], size: cur)
            try pass.run("dilate", [a, b], [[0, 1, t]], size: cur)
            ink = b
        }
        switch fx {
        case "sketch": soft = try pass.box(L, max(1, D / 160 * (0.5 + lq)), 1)
        case "watercolor": soft = try pass.box(cur, max(0.5, D / 320 * (0.6 + dq)), 1)
        case "neon": soft = try pass.box(ink ?? L, max(1, D / 300), 1)
        default: break
        }
        let o = try pass.color(like: cur)
        let cell = max(3, D / 150 * (0.5 + dq * 1.5))
        try pass.run("comicFX", [cur, o, ink, soft], [[Float(i), Float(k), Float(D), Float(cell), Float(lq)]], size: cur)
        return o
    }

    /// Luz atmosférica da foto (para remover névoa), medida sempre na mesma amostra pequena.
    private func atmosphere(_ s: DevelopSource) throws -> Double {
        lock.lock(); let hit = s.air; lock.unlock()
        if let hit { return hit }
        let img = try render(DevelopSettings(), source: s, target: PhotoSize.fit(s.full, 512))
        guard let px = PixelImage(img, space: s.space) else { return 1 }
        var hist = [Int](repeating: 0, count: 256)
        for i in 0..<(px.width * px.height) { hist[Int(px.luma(i).rounded())] += 1 }
        var acc = 0, A = 1.0
        for v in stride(from: 255, through: 0, by: -1) { acc += hist[v]; if Double(acc) >= Double(px.width * px.height) * 0.005 { A = max(0.6, Double(v) / 255); break } }
        lock.lock(); s.air = A; lock.unlock()
        return A
    }

    /// Pesos (0–255) de uma máscara sobre o resultado, para mostrar no palco.
    func maskOverlay(_ mask: LocalMask, settings s: DevelopSettings, source: DevelopSource, target: CGSize) throws -> [UInt8] {
        let W = max(1, Int(target.width)), H = max(1, Int(target.height))
        let pass = try Pass(self, pixels: W * H)
        let G = warpUniforms(s, source.full)
        let c = try pass.texture(W, H, pass.colorFormat), o = try pass.texture(W, H, .r8Unorm, shared: true)
        try pass.run("warp", [source.texture, c], [G], size: c)
        let (mu, pu, r) = maskBuffers([mask], source.full)
        try pass.run("maskView", [c, o, r], [G], raw: [1: mu, 2: pu], size: c)
        try finishCPU(pass, o)
        return try read(o, bpp: 1)
    }
}

enum PhotoSize {
    static func fit(_ s: CGSize, _ maxPixel: CGFloat?) -> CGSize {
        guard let m = maxPixel, max(s.width, s.height) > m else { return s }
        let k = m / max(s.width, s.height)
        return CGSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
    }
}

/// Pixels RGBA de 8 bits (alfa pré-multiplicado) para as operações na CPU.
struct PixelImage {
    let width: Int, height: Int
    var data: [UInt8]
    init(width: Int, height: Int, data: [UInt8]? = nil) { self.width = width; self.height = height; self.data = data ?? [UInt8](repeating: 0, count: width * height * 4) }
    init?(_ image: CGImage, space: CGColorSpace? = nil, width w: Int? = nil, height h: Int? = nil) {
        let W = w ?? image.width, H = h ?? image.height
        guard W > 0, H > 0 else { return nil }
        self.init(width: W, height: H)
        let sp = space ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ok: Bool = data.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: sp, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
            return true
        }
        if !ok { return nil }
    }
    @inline(__always) func luma(_ i: Int) -> Float { 0.299 * Float(data[i * 4]) + 0.587 * Float(data[i * 4 + 1]) + 0.114 * Float(data[i * 4 + 2]) }
    func cgImage(space: CGColorSpace) -> CGImage? {
        guard let p = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
