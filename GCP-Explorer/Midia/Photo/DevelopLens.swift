import CoreGraphics
import Foundation
import ImageIO

// Correções de lente (porta de lens.js): banco do projeto lensfun (CC BY-SA 3.0) e perfis .xml/.lcp importados.

struct LensRow: Codable, Equatable { var f: Double; var model: String; var k: [Double] }

struct LensProfile: Codable, Equatable {
    var maker: String, model: String
    var mounts: [String] = []
    var crop = 1.0, aspect = 1.5, fmin = 0.0, fmax = 0.0
    var dist: [LensRow] = [], tca: [LensRow] = []
    /// focal, abertura, distância, k1, k2, k3 (e escala focal dos .lcp)
    var vig: [[Double]] = []
    var custom = false
}
struct LensCamera: Codable, Equatable { var maker: String, model: String, mount: String, crop: Double }

struct LensSettings: Codable, Equatable {
    var camera: LensCamera? = nil
    var profile: LensProfile? = nil
    var focal = 0.0, aperture = 0.0, camCrop = 0.0
    var profDist = 100.0, profVig = 100.0, profCA = 100.0
    var distortion = 0.0, vignette = 0.0, vigMid = 50.0, caRed = 0.0, caBlue = 0.0
    var fringePurple = 0.0, fringeGreen = 0.0, autoScale = true, scale = 100.0
    var active: Bool {
        profile != nil || distortion != 0 || vignette != 0 || caRed != 0 || caBlue != 0 || fringePurple != 0 || fringeGreen != 0 || scale != 100
    }
}

// MARK: Modelo numérico (o mesmo no Metal, ver lensK em DevelopShaders)

/// r é relativo à meia diagonal; vale para qualquer resolução da mesma foto.
struct LensModel {
    var kind = 0
    var a = 0.0, b = 0.0, c = 0.0
    var sH = 1.0, sV = 1.0, sL = 1.0
    var manual = 0.0
    var tcaKind = 0
    var red = [1.0, 0, 0, 0], blue = [1.0, 0, 0, 0]
    var sT = 1.0
    var vig = [0.0, 0, 0]
    var manualVig = 0.0, manualVigPow = 3.0
    var zoom = 1.0
    let aspect: CGSize

    init(_ L: LensSettings, size: CGSize) {
        let W = Double(size.width), H = Double(size.height), diag = hypot(W, H)
        aspect = CGSize(width: W / (diag / 2), height: H / (diag / 2))
        if let P = L.profile {
            let f = L.focal > 0 ? L.focal : (P.fmin + P.fmax) / 2
            let kD = P.crop / (L.camCrop > 0 ? L.camCrop : (P.crop > 0 ? P.crop : 1))
            sH = (1 + P.aspect * P.aspect).squareRoot() * kD
            sV = kD
            let pd = L.profDist / 100, pv = L.profVig / 100, pc = L.profCA / 100
            let longSide = max(W, H)
            if let d = Self.byFocal(P.dist, f), pd != 0 {
                let k = d.k + [0, 0, 0, 0]
                switch d.model {
                case "p": kind = 1; a = k[0] * pd; b = k[1] * pd; c = k[2] * pd
                case "3": kind = 2; a = k[0] * pd
                case "5": kind = 3; a = k[0] * pd; b = k[1] * pd
                case "lcp": kind = 4; a = k[0] * pd; b = k[1] * pd; c = k[2] * pd; sL = diag / 2 / (max(1e-6, k[3]) * longSide)
                default: break
                }
            }
            if let t = Self.byFocal(P.tca, f), pc != 0 {
                let k = t.k + [Double](repeating: 0, count: 8)
                switch t.model {
                case "l": tcaKind = 1; red = [1 + (k[0] - 1) * pc, 0, 0, 0]; blue = [1 + (k[1] - 1) * pc, 0, 0, 0]; sT = sH
                case "3": tcaKind = 1; red = [1 + (k[0] - 1) * pc, k[2] * pc, k[4] * pc, 0]; blue = [1 + (k[1] - 1) * pc, k[3] * pc, k[5] * pc, 0]; sT = sH
                case "lcp":
                    tcaKind = 2
                    red = [1 + (k[0] - 1) * pc, k[1] * pc, k[2] * pc, k[3] * pc]; blue = [1 + (k[4] - 1) * pc, k[5] * pc, k[6] * pc, k[7] * pc]
                    let dk: [Double] = Self.byFocal(P.dist, f)?.k ?? []
                    let fx: Double = dk.count > 3 ? dk[3] : 1
                    sT = diag / 2 / (max(1e-6, fx) * longSide)
                default: break
                }
            }
            if let v = Self.vigAt(P.vig, f, L.aperture), pv != 0 {
                vig = [v[3] * pv, v[4] * pv, v[5] * pv]
                if v.count > 6, v[6] > 0 { sV = diag / 2 / (v[6] * longSide) }
            }
        }
        manual = -L.distortion / 100 * 0.2
        manualVig = L.vignette / 100
        manualVigPow = 1.5 + 3 * (1 - L.vigMid / 100)
        let mr = 1 + L.caRed / 100 * 0.004, mb = 1 + L.caBlue / 100 * 0.004
        if mr != 1 || mb != 1 {
            if tcaKind == 0 { tcaKind = 1; sT = sH }
            red = red.map { $0 * mr }; blue = blue.map { $0 * mb }
        }
        let geo = kind != 0 || manual != 0
        zoom = (L.autoScale && geo ? autoZoom() : 1) * (100 / max(1, L.scale))
    }

    func k(_ rn: Double) -> Double {
        var k = 1 + manual * rn * rn
        switch kind {
        case 1: let r = rn * sH; k *= a * r * r * r + b * r * r + c * r + 1 - a - b - c
        case 2: let r = rn * sH; k *= 1 - a + a * r * r
        case 3: let r = rn * sH, r2 = r * r; k *= 1 + a * r2 + b * r2 * r2
        case 4: let r2 = rn * rn * sL * sL; k *= 1 + a * r2 + b * r2 * r2 + c * r2 * r2 * r2
        default: break
        }
        return k
    }
    /// Ponto corrigido (0–1) → ponto na foto original (0–1).
    func map(_ p: CGPoint, zoomed: Bool = true) -> CGPoint {
        let z = zoomed ? zoom : 1
        let x = (Double(p.x) - 0.5) * z, y = (Double(p.y) - 0.5) * z
        let s = k(hypot(x * Double(aspect.width), y * Double(aspect.height)))
        return CGPoint(x: 0.5 + x * s, y: 0.5 + y * s)
    }
    /// Inversa por ponto fixo.
    func unmap(_ q: CGPoint) -> CGPoint {
        var p = q
        for _ in 0..<16 { let e = map(p); p.x += q.x - e.x; p.y += q.y - e.y }
        return p
    }
    private func autoZoom() -> Double {
        var pts: [CGPoint] = []
        for i in 0...8 { let t = CGFloat(i) / 8; pts += [CGPoint(x: t, y: 0), CGPoint(x: t, y: 1), CGPoint(x: 0, y: t), CGPoint(x: 1, y: t)] }
        func ok(_ z: Double) -> Bool {
            pts.allSatisfy { let s = map(CGPoint(x: 0.5 + ($0.x - 0.5) * z, y: 0.5 + ($0.y - 0.5) * z), zoomed: false); return s.x >= -0.0003 && s.y >= -0.0003 && s.x <= 1.0003 && s.y <= 1.0003 }
        }
        if ok(1) { return 1 }
        var lo = 0.5, hi = 1.0
        for _ in 0..<18 { let m = (lo + hi) / 2; if ok(m) { lo = m } else { hi = m } }
        return lo
    }

    static func byFocal(_ rows: [LensRow], _ f: Double) -> LensRow? {
        let s = rows.sorted { $0.f < $1.f }
        guard let first = s.first, let last = s.last else { return nil }
        if f <= first.f { return first }
        if f >= last.f { return last }
        for i in 1..<s.count where f <= s[i].f {
            let a = s[i - 1], b = s[i]
            if a.model != b.model || a.k.count != b.k.count { return f - a.f < b.f - f ? a : b }
            let t = b.f > a.f ? (f - a.f) / (b.f - a.f) : 0
            return LensRow(f: f, model: a.model, k: zip(a.k, b.k).map { $0 + ($1 - $0) * t })
        }
        return last
    }
    static func vigAt(_ rows: [[Double]], _ f: Double, _ ap: Double) -> [Double]? {
        let ok = rows.filter { $0.count >= 6 }
        guard let far = ok.map({ $0[2] }).max() else { return nil }
        let rs = ok.filter { $0[2] == far }
        guard let focal = rs.map({ $0[0] }).min(by: { abs($0 - f) < abs($1 - f) }) else { return nil }
        let ff = rs.filter { $0[0] == focal }
        let target = ap > 0 ? ap : (ff.map { $0[1] }.min() ?? 4)
        return ff.min { abs(1 / max(0.1, $0[1]) - 1 / target) < abs(1 / max(0.1, $1[1]) - 1 / target) }
    }
}

// MARK: Dados da foto

struct PhotoCameraInfo: Equatable {
    var make = "", model = "", lens = ""
    var focal = 0.0, aperture = 0.0
    var summary: String {
        var p: [String] = []
        let brand = make.split(separator: " ").first.map { $0.lowercased() } ?? ""
        if !model.isEmpty { p.append(brand.isEmpty || model.lowercased().contains(brand) ? model : make + " " + model) }
        if !lens.isEmpty { p.append(lens) }
        if focal > 0 { p.append("\(Int(focal.rounded())) mm") }
        if aperture > 0 { p.append(String(format: "f/%.1f", aperture)) }
        return p.joined(separator: " · ")
    }
    static func read(_ url: URL) -> PhotoCameraInfo {
        var o = PhotoCameraInfo()
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return o }
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        func t(_ v: Any?) -> String { ((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)) }
        o.make = t(tiff[kCGImagePropertyTIFFMake]); o.model = t(tiff[kCGImagePropertyTIFFModel])
        o.lens = t(exif[kCGImagePropertyExifLensModel]); if o.lens.isEmpty { o.lens = t(aux[kCGImagePropertyExifAuxLensModel]) }
        o.focal = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue ?? 0
        o.aperture = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue ?? 0
        return o
    }
}

// MARK: Banco

final class LensDatabase: @unchecked Sendable {
    let cameras: [LensCamera], lenses: [LensProfile], mounts: [String: [String]]
    private init(cameras: [LensCamera], lenses: [LensProfile], mounts: [String: [String]]) { self.cameras = cameras; self.lenses = lenses; self.mounts = mounts }

    private static let lock = NSLock()
    private static var cached: LensDatabase?
    /// Lê o banco embutido (1,8 MB): chamar fora da MainActor.
    static func shared() throws -> LensDatabase {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        guard let url = Bundle.main.url(forResource: "lensfun", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
        let db = try load(url)
        cached = db
        return db
    }
    static func load(_ url: URL) throws -> LensDatabase {
        guard let j = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        func n(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let cams: [LensCamera] = (j["cams"] as? [[Any]] ?? []).compactMap { r in
            guard r.count >= 4, let a = r[0] as? String, let b = r[1] as? String else { return nil }
            return LensCamera(maker: a, model: b, mount: r[2] as? String ?? "", crop: n(r[3]) ?? 1)
        }
        func rows(_ v: Any) -> [LensRow] {
            (v as? [[Any]] ?? []).compactMap { r in
                guard r.count > 2, let f = n(r[0]), let m = r[1] as? String else { return nil }
                return LensRow(f: f, model: m, k: r.dropFirst(2).map { v in n(v) ?? 0 })
            }
        }
        let lenses: [LensProfile] = (j["lenses"] as? [[Any]] ?? []).compactMap { r in
            guard r.count >= 10, let a = r[0] as? String, let b = r[1] as? String else { return nil }
            var p = LensProfile(maker: a, model: b)
            p.mounts = r[2] as? [String] ?? []; p.crop = n(r[3]) ?? 1; p.aspect = n(r[4]) ?? 1.5
            p.dist = rows(r[7]); p.tca = rows(r[8]); p.vig = (r[9] as? [[Any]] ?? []).map { row in row.map { v in n(v) ?? 0 } }
            p.fillRange(n(r[5]), n(r[6]))
            return p
        }
        return LensDatabase(cameras: cams, lenses: lenses, mounts: j["mounts"] as? [String: [String]] ?? [:])
    }

    static func norm(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "corporation|camera ag|co\\.?,? ?ltd\\.?|imaging|optical|digital camera|\\(.*?\\)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9.]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    static func squash(_ s: String) -> String { norm(s).replacingOccurrences(of: "[\\s.]", with: "", options: .regularExpression) }

    func camera(make: String, model: String) -> LensCamera? {
        let m = Self.squash(model)
        guard !m.isEmpty else { return nil }
        let mk = String(Self.squash(make).prefix(5))
        var best: LensCamera?, score = 0
        for c in cameras {
            let cm = Self.squash(c.model)
            guard !cm.isEmpty else { continue }
            var s = 0
            if cm == m { s = 100 } else if cm.hasSuffix(m) || m.hasSuffix(cm) { s = 80 } else if cm.contains(m) || m.contains(cm) { s = 50 }
            if s > 0, !mk.isEmpty, Self.squash(c.maker).hasPrefix(mk) { s += 10 }
            if s > score { score = s; best = c }
        }
        return score >= 50 ? best : nil
    }
    func compatible(_ mount: String) -> Set<String> { Set([mount] + (mounts[mount] ?? [])) }

    private static func numbers(_ s: String) -> (f: [Double], a: Double) {
        // norm() tira o hífen: "24 70mm" ou "50mm"; a abertura vem depois de f.
        let t = norm(s) as NSString
        var f: [Double] = [], a = 0.0
        if let re = try? NSRegularExpression(pattern: "(?:(\\d+(?:\\.\\d+)?) )?(\\d+(?:\\.\\d+)?) ?mm"), let m = re.firstMatch(in: t as String, range: NSRange(location: 0, length: t.length)) {
            for i in 1...2 where m.range(at: i).location != NSNotFound { if let v = Double(t.substring(with: m.range(at: i))) { f.append(v) } }
            if f.count == 2, f[0] >= f[1] { f.removeFirst() }
        }
        if let re = try? NSRegularExpression(pattern: "\\bf ?(\\d+(?:\\.\\d+)?)"), let m = re.firstMatch(in: t as String, range: NSRange(location: 0, length: t.length)) { a = Double(t.substring(with: m.range(at: 1))) ?? 0 }
        return (f, a)
    }
    func lens(_ name: String, camera: LensCamera?, focal: Double) -> LensProfile? {
        guard !name.isEmpty else { return nil }
        let want = Self.numbers(name)
        let words: Set<String> = Set(Self.norm(name).components(separatedBy: " ").filter { $0.count > 1 })
        let ok = camera.map { compatible($0.mount) }
        var best: LensProfile?, score = 0.0
        for l in lenses {
            if let ok, !l.mounts.contains(where: ok.contains) { continue }
            let have = Self.numbers(l.model)
            if let wf = want.f.first, let hf = have.f.first, wf != hf || (want.f.last != have.f.last) { continue }
            if want.a > 0, have.a > 0, abs(want.a - have.a) > 0.15 { continue }
            var s = 20.0
            for w in Self.norm(l.model).components(separatedBy: " ") where words.contains(w) { s += 5 }
            if focal > 0, focal < l.fmin - 0.5 || focal > l.fmax + 0.5 { s -= 30 }
            if let camera { s -= abs(l.crop - camera.crop) * 4 }
            if s > score { score = s; best = l }
        }
        return score >= 25 ? best : nil
    }
    /// Entre calibrações repetidas da mesma lente, a de fator de corte mais próximo.
    func calibration(_ lens: LensProfile, camera: LensCamera?) -> LensProfile {
        guard let camera, !lens.custom else { return lens }
        return lenses.filter { $0.maker == lens.maker && $0.model == lens.model }.min { abs($0.crop - camera.crop) < abs($1.crop - camera.crop) } ?? lens
    }
    /// Todas as palavras precisam aparecer; números batem por inteiro ("50" não acha "500").
    static func search<T>(_ list: [T], _ query: String, max: Int = 30, name: (T) -> String) -> [T] {
        let toks = norm(query).split(separator: " ").map(String.init)
        guard !toks.isEmpty else { return [] }
        var out: [(T, Double)] = []
        for it in list {
            let raw = name(it), hay = " " + norm(raw) + " ", sq = squash(raw)
            var score = 0.0, ok = true
            for tk in toks {
                if Double(tk) != nil {
                    if hay.range(of: "(^|[^\\d.])" + tk.replacingOccurrences(of: ".", with: "\\.") + "([^\\d]|$)", options: .regularExpression) != nil { score += 2 } else { ok = false; break }
                } else if hay.contains(" " + tk) { score += 2 } else if sq.contains(tk) { score += 1 } else { ok = false; break }
            }
            if ok { out.append((it, score - Double(hay.count) / 400)) }
        }
        return out.sorted { $0.1 > $1.1 }.prefix(max).map(\.0)
    }

    /// Correção automática pelos dados da foto. nil = perfil não encontrado (a câmera pode vir preenchida em `camera`).
    func detect(_ info: PhotoCameraInfo) -> (settings: LensSettings, found: Bool) {
        var s = LensSettings()
        let cam = camera(make: info.make, model: info.model)
        s.camera = cam; s.camCrop = cam?.crop ?? 0
        guard let l0 = lens(info.lens, camera: cam, focal: info.focal) else { return (s, false) }
        let l = calibration(l0, camera: cam)
        s.profile = l; s.focal = info.focal; s.aperture = info.aperture
        if s.camCrop == 0 { s.camCrop = l.crop }
        return (s, true)
    }

    // MARK: Importação .xml / .lcp

    static func importProfiles(_ data: Data, isLCP: Bool) -> [LensProfile] {
        let root = LensXML.parse(data)
        let text = String(decoding: data.prefix(4000), as: UTF8.self)
        return isLCP || text.contains("stCamera:") ? lcp(root) : lensfun(root)
    }
    private static func lensfun(_ root: LensXML?) -> [LensProfile] {
        guard let root else { return [] }
        return root.all("lens").compactMap { l in
            func t(_ n: String) -> String { l.children.first { $0.name == n && $0.attr["lang"] == nil }?.text ?? l.first(n)?.text ?? "" }
            var p = LensProfile(maker: t("maker").isEmpty ? "—" : t("maker"), model: t("model").isEmpty ? "Lens" : t("model"))
            p.crop = Double(t("cropfactor")) ?? 1; p.custom = true
            let ar = t("aspect-ratio").split(separator: ":").compactMap { Double($0) }
            p.aspect = ar.count == 2 && ar[1] > 0 ? ar[0] / ar[1] : (ar.first ?? 1.5)
            p.mounts = l.all("mount").map(\.text)
            for c in l.all("calibration") {
                for e in c.children {
                    func n(_ k: String, _ d: Double = 0) -> Double { e.attr[k].flatMap(Double.init) ?? d }
                    let f = n("focal")
                    switch (e.name, e.attr["model"] ?? "") {
                    case ("distortion", "ptlens"): p.dist.append(LensRow(f: f, model: "p", k: [n("a"), n("b"), n("c")]))
                    case ("distortion", "poly3"): p.dist.append(LensRow(f: f, model: "3", k: [n("k1"), 0, 0]))
                    case ("distortion", "poly5"): p.dist.append(LensRow(f: f, model: "5", k: [n("k1"), n("k2"), 0]))
                    case ("tca", "linear"): p.tca.append(LensRow(f: f, model: "l", k: [n("kr", 1), n("kb", 1)]))
                    case ("tca", "poly3"): p.tca.append(LensRow(f: f, model: "3", k: [n("vr", 1), n("vb", 1), n("cr"), n("cb"), n("br"), n("bb")]))
                    case ("vignetting", "pa"): p.vig.append([f, n("aperture"), n("distance", 1000), n("k1"), n("k2"), n("k3")])
                    default: break
                    }
                }
            }
            guard !(p.dist.isEmpty && p.tca.isEmpty && p.vig.isEmpty) else { return nil }
            p.fillRange(nil, nil)
            return p
        }
    }
    private static func lcp(_ root: LensXML?) -> [LensProfile] {
        guard let root else { return [] }
        var p = LensProfile(maker: "", model: "")
        p.custom = true
        for e in root.everything where (e.name == "Description" || e.name == "li") && e.value("FocalLength") != nil {
            guard let fo = e.value("FocalLength").flatMap(Double.init) else { continue }
            let ap = e.value("ApertureValue").flatMap(Double.init) ?? 0, fd = e.value("FocusDistance").flatMap(Double.init) ?? 1000
            if p.maker.isEmpty { p.maker = e.value("Make") ?? e.value("LensPrettyName")?.split(separator: " ").first.map(String.init) ?? "" }
            if p.model.isEmpty { p.model = e.value("LensPrettyName") ?? e.value("Lens") ?? e.value("ProfileName") ?? "" }
            guard let pm = e.first("PerspectiveModel") else { continue }
            func n(_ m: LensXML, _ k: String, _ d: Double = 0) -> Double { (m.value(k) ?? m.first("Description")?.value(k)).flatMap(Double.init) ?? d }
            var fx = n(pm, "FocalLengthX"); if fx <= 0 { fx = 1 }
            p.dist.append(LensRow(f: fo, model: "lcp", k: [n(pm, "RadialDistortParam1"), n(pm, "RadialDistortParam2"), n(pm, "RadialDistortParam3"), fx]))
            if let v = pm.first("VignetteModel") {
                p.vig.append([fo, ap > 0 ? pow(2, ap / 2) : 8, fd, n(v, "VignetteModelParam1"), n(v, "VignetteModelParam2"), n(v, "VignetteModelParam3"), fx])
            }
            let r = pm.first("ChromaticRedGreenModel"), b = pm.first("ChromaticBlueGreenModel")
            if r != nil || b != nil {
                func q(_ m: LensXML?) -> [Double] { m.map { [n($0, "ScaleFactor", 1), n($0, "RadialDistortParam1"), n($0, "RadialDistortParam2"), n($0, "RadialDistortParam3")] } ?? [1, 0, 0, 0] }
                p.tca.append(LensRow(f: fo, model: "lcp", k: q(r) + q(b)))
            }
        }
        guard !(p.dist.isEmpty && p.vig.isEmpty && p.tca.isEmpty) else { return [] }
        if p.maker.isEmpty { p.maker = "—" }
        if p.model.isEmpty { p.model = "Lens profile" }
        p.fillRange(nil, nil)
        return [p]
    }
}
extension LensProfile {
    fileprivate mutating func fillRange(_ a: Double?, _ b: Double?) {
        let fs = (dist.map(\.f) + tca.map(\.f) + vig.compactMap(\.first)).filter { $0 > 0 }
        fmin = a ?? fs.min() ?? 0; fmax = b ?? fs.max() ?? 0
    }
}

/// Árvore XML mínima (nomes sem prefixo).
final class LensXML: NSObject, XMLParserDelegate {
    let name: String
    var attr: [String: String]
    var text = ""
    var children: [LensXML] = []
    private var stack: [LensXML] = []
    init(_ name: String, _ attr: [String: String]) { self.name = name; self.attr = attr }

    static func parse(_ data: Data) -> LensXML? {
        let root = LensXML("", [:])
        root.stack = [root]
        let p = XMLParser(data: data)
        p.delegate = root
        guard p.parse() else { return nil }
        root.stack = []
        return root
    }
    var everything: [LensXML] { children.flatMap { [$0] + $0.everything } }
    func all(_ n: String) -> [LensXML] { everything.filter { $0.name == n } }
    func first(_ n: String) -> LensXML? { for c in children { if c.name == n { return c }; if let f = c.first(n) { return f } }; return nil }
    func value(_ n: String) -> String? { attr[n] ?? children.first { $0.name == n }?.text }

    private static func bare(_ s: String) -> String { s.split(separator: ":").last.map(String.init) ?? s }
    func parser(_: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        var a: [String: String] = [:]
        for (k, v) in attributes { a[Self.bare(k)] = v }
        let n = LensXML(Self.bare(e), a)
        stack.last?.children.append(n)
        stack.append(n)
    }
    func parser(_: XMLParser, foundCharacters s: String) { stack.last?.text += s }
    func parser(_: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?) {
        if let n = stack.last { n.text = n.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if stack.count > 1 { stack.removeLast() }
    }
}
