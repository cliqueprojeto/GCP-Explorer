import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit

// MARK: - Modelo

/// Árvore de cortes: vertical (x) ou horizontal, na razão r, inclinado por k.
indirect enum CollageNode: Codable, Equatable {
    case leaf(Int)
    case cut(x: Bool, r: Double, k: Double, a: CollageNode, b: CollageNode)

    func numbered() -> CollageNode { var i = 0; return number(&i) }
    private func number(_ i: inout Int) -> CollageNode {
        switch self {
        case .leaf: i += 1; return .leaf(i - 1)
        case .cut(let x, let r, let k, let a, let b): let a = a.number(&i), b = b.number(&i); return .cut(x: x, r: r, k: k, a: a, b: b)
        }
    }
    /// Muda a razão do n-ésimo corte (pré-ordem).
    func setting(_ n: Int, ratio: Double) -> CollageNode { var i = 0; return set(&i, n, ratio) }
    private func set(_ i: inout Int, _ n: Int, _ v: Double) -> CollageNode {
        guard case .cut(let x, let r, let k, let a, let b) = self else { return self }
        let mine = i == n; i += 1
        let a2 = a.set(&i, n, v), b2 = b.set(&i, n, v)
        return .cut(x: x, r: mine ? min(0.92, max(0.08, v)) : r, k: k, a: a2, b: b2)
    }
}
struct CollageSlot: Codable, Equatable {
    enum Shape: String, Codable { case rect, ellipse, hex }
    struct Pin: Codable, Equatable { var x: Double, y: Double, line: Int }
    var x: Double, y: Double, w: Double, h: Double
    var rot = 0.0, shape: Shape = .rect, square = false, uniform = false
    var pin: Pin?
}
struct CollageLayout: Codable, Equatable {
    var family: CollageFamily, n: Int, variant: Int
    var tree: CollageNode?, free: [CollageSlot]?
}
struct CollageBackground: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case solid, gradient, radial, paper, halftone, rays, stripes, grid, cork, brick, wood
        var title: String { ["Cor sólida", "Degradê", "Degradê radial", "Papel", "Retícula pop", "Raios de HQ", "Listras", "Quadriculado", "Cortiça", "Parede de tijolos", "Madeira"][Self.allCases.firstIndex(of: self) ?? 0] }
        var second: Bool { self != .solid && self != .paper }
    }
    var kind: Kind = .solid, c1 = "#ffffff", c2 = "#d9d9d9", angle = 135.0
}
struct CollageStyle: Codable, Equatable {
    enum Frame: String, Codable, CaseIterable {
        case none, ink, polaroid, tape, film, neon, pin
        var title: String { switch self { case .none: "Nenhuma"; case .ink: "Traço de nanquim"; case .polaroid: "Instantânea"; case .tape: "Fita adesiva"; case .film: "Película"; case .neon: "Brilho neon"; case .pin: "Tachinha" } }
    }
    enum Captions: String, Codable, CaseIterable {
        case auto, plain, off
        var title: String { switch self { case .auto: "Faixa sobre a foto (no cartão, escrita)"; case .plain: "Só o texto"; case .off: "Ocultar" } }
    }
    var bg = CollageBackground()
    var gap = 10.0, margin = 10.0, radius = 0.0, border = 0.0, borderColor = "#ffffff", shadow = 0.0
    var frame: Frame = .none, look: PhotoLook = .none
    var captions: Captions = .auto, captionFont: String?, captionSize = 100.0, captionColor: String?
}
struct CollageCell: Codable, Equatable {
    /// Id da biblioteca.
    var item: UUID?
    var zoom = 1.0, ox = 0.0, oy = 0.0, rot = 0, flip = false
    var look: PhotoLook?
    var contain = false
    /// nil = a própria foto desfocada; "none" = fundo da página; ou uma cor.
    var matte: String?
    var caption = ""
}
struct CollagePage: Codable, Equatable, Identifiable {
    var id = UUID()
    var pageID = "p45", w = 2400.0, h = 3000.0
    var layout = CollageLayout(family: .grid, n: 1, variant: 0, tree: .leaf(0))
    var style = CollageStyle()
    var cells = [CollageCell()]
    var layers: [PhotoLayer] = []
    var size: CGSize { CGSize(width: w, height: h) }
    var unit: Double { min(w, h) / 1000 }

    static let sizes: [(id: String, title: String, w: Double, h: Double)] = [
        ("p45", "Retrato 4:5", 2400, 3000), ("sq", "Quadrado", 3000, 3000), ("p34", "Retrato 3:4", 2400, 3200), ("p23", "Retrato 2:3", 2400, 3600),
        ("story", "Stories 9:16", 1800, 3200), ("wide", "Paisagem 16:9", 3200, 1800), ("l43", "Paisagem 4:3", 3200, 2400), ("l32", "Paisagem 3:2", 3300, 2200),
        ("a4p", "A4 retrato", 2480, 3508), ("a4l", "A4 paisagem", 3508, 2480), ("comic", "Revista em quadrinhos", 1988, 3075), ("gibi", "Formatinho", 1594, 2244)]
    init() {}
    init(n: Int, page: String = "p45", design: CollageDesign = CollageDesign.all[0], family: CollageFamily? = nil) {
        let s = Self.sizes.first { $0.id == page } ?? Self.sizes[0]
        pageID = s.id; w = s.w; h = s.h
        cells = (0..<max(1, n)).map { _ in CollageCell() }
        let f = family ?? design.family ?? .grid, ok = f.minimum <= n
        layout = .make(ok ? f : .grid, max(1, n), ok && family == nil ? design.variant : 0)
        style = design.style
    }
    mutating func setSize(_ id: String) { if let s = Self.sizes.first(where: { $0.id == id }) { pageID = id; w = s.w; h = s.h } }
    /// Muda a quantidade de quadros preservando as fotos.
    mutating func setLayout(_ f: CollageFamily, _ n: Int, _ v: Int) {
        let n = max(f.minimum, min(60, n))
        layout = .make(f, n, v)
        while cells.count < n { cells.append(CollageCell()) }
        // Fotos dos quadros que somem ocupam os vazios.
        if cells.count > n {
            let extra = cells[n...].filter { $0.item != nil }; cells = Array(cells[..<n])
            for e in extra { if let i = cells.firstIndex(where: { $0.item == nil }) { cells[i] = e } }
        }
    }
    mutating func apply(_ d: CollageDesign) {
        style = d.style
        if let f = d.family, f.minimum <= cells.count { layout = .make(f, cells.count, d.variant) }
    }
}
struct CollageDesign: Identifiable {
    let id: String, title: String
    var family: CollageFamily?, variant = 0
    let style: CollageStyle
    private static func s(_ k: CollageBackground.Kind, _ c1: String, _ c2: String = "#d9d9d9", angle: Double = 135, _ gap: Double, _ margin: Double, _ radius: Double, _ border: Double, _ bc: String, _ shadow: Double, _ frame: CollageStyle.Frame = .none, _ look: PhotoLook = .none) -> CollageStyle {
        var s = CollageStyle()
        s.bg = CollageBackground(kind: k, c1: c1, c2: c2, angle: angle); s.gap = gap; s.margin = margin; s.radius = radius; s.border = border; s.borderColor = bc; s.shadow = shadow; s.frame = frame; s.look = look
        return s
    }
    static let all: [CollageDesign] = [
        .init(id: "minimal", title: "Minimalista", style: s(.solid, "#ffffff", "#d9d9d9", 10, 10, 0, 0, "#ffffff", 0)),
        .init(id: "gallery", title: "Galeria", style: s(.solid, "#f6f5f2", "#d9d9d9", 34, 60, 0, 3, "#ffffff", 10)),
        .init(id: "rounded", title: "Suave", style: s(.gradient, "#f3efe9", "#e6edf3", 22, 34, 30, 0, "#ffffff", 16)),
        .init(id: "noir", title: "Noir", style: s(.solid, "#0c0c0e", "#d9d9d9", 8, 8, 0, 0, "#ffffff", 0, .none, .noir)),
        .init(id: "polaroid", title: "Instantâneas", family: .scatter, style: s(.paper, "#e8e2d6", "#d9d9d9", 0, 40, 4, 0, "#ffffff", 24, .polaroid, .instant)),
        .init(id: "scrapbook", title: "Álbum de recortes", family: .scatter, style: s(.paper, "#d8c29d", "#d9d9d9", 0, 50, 0, 16, "#fffdf7", 16, .tape, .film)),
        .init(id: "magazine", title: "Revista", family: .magazine, style: s(.solid, "#ffffff", "#d9d9d9", 12, 40, 0, 0, "#111111", 0)),
        .init(id: "comic", title: "HQ clássica", family: .comic, style: s(.solid, "#ffffff", "#d9d9d9", 26, 46, 0, 9, "#111111", 0, .ink, .comic)),
        .init(id: "comiccover", title: "Capa de HQ", family: .hero, style: s(.rays, "#ffd60a", "#ff9f0a", 24, 46, 0, 10, "#111111", 0, .ink, .comic)),
        .init(id: "popart", title: "Pop art", family: .grid, style: s(.halftone, "#ffd60a", "#ff375f", 30, 40, 0, 12, "#111111", 0, .ink, .popart)),
        .init(id: "manga", title: "Mangá", family: .comic, style: s(.solid, "#ffffff", "#d9d9d9", 20, 40, 0, 7, "#000000", 0, .ink, .manga)),
        .init(id: "vintage", title: "Vintage", style: s(.paper, "#efe5cf", "#d9d9d9", 26, 46, 0, 14, "#fffaf0", 10, .none, .vintage)),
        .init(id: "film", title: "Filme", family: .columns, style: s(.solid, "#111111", "#d9d9d9", 16, 90, 6, 0, "#111111", 0, .film, .golden)),
        .init(id: "neon", title: "Neon", style: s(.radial, "#1a1033", "#07070d", 26, 46, 20, 5, "#00e5ff", 0, .neon, .cool)),
        .init(id: "pastel", title: "Pastel", style: s(.gradient, "#fde2e4", "#cde7f0", angle: 160, 24, 40, 24, 10, "#ffffff", 10, .none, .pastel)),
        .init(id: "mural", title: "Mural (mosaico)", family: .wall, style: s(.solid, "#ffffff", "#d9d9d9", 6, 6, 0, 0, "#ffffff", 0)),
        .init(id: "varal", title: "Varal de fotos", family: .clothesline, style: s(.brick, "#ece6dc", "#d9d1c4", 0, 50, 2, 0, "#ffffff", 18, .polaroid)),
        .init(id: "corkboard", title: "Mural de cortiça", family: .scatter, variant: 3, style: s(.cork, "#c4925c", "#9c6b3c", 0, 60, 0, 14, "#ffffff", 14, .pin)),
        .init(id: "heart", title: "Coração de fotos", family: .heart, style: s(.gradient, "#ffe3ea", "#ffd1dc", angle: 160, 0, 70, 6, 4, "#ffffff", 6)),
        .init(id: "kraft", title: "Caderno", style: s(.grid, "#f7f4ec", "#cfd8e3", 26, 46, 2, 12, "#ffffff", 14, .tape)),
    ]
    static func named(_ id: String) -> CollageDesign { all.first { $0.id == id } ?? all[0] }
}

// MARK: - Disposições

enum CollageFamily: String, Codable, CaseIterable, Identifiable {
    case grid, hero, columns, mosaic, magazine, comic, diagonal, scatter, circles, honeycomb, wall, clothesline, heart
    var id: Self { self }
    var title: String { ["Grade", "Destaque", "Faixas", "Mosaico", "Revista", "Página de HQ", "Diagonal", "Espalhadas", "Círculos", "Colmeia", "Parede de fotos", "Varal", "Coração"][Self.allCases.firstIndex(of: self) ?? 0] }
    var variants: Int { [2, 4, 2, 4, 3, 4, 2, 4, 2, 1, 3, 3, 2][Self.allCases.firstIndex(of: self) ?? 0] }
    var minimum: Int { [1, 2, 2, 3, 3, 2, 2, 1, 1, 2, 4, 1, 9][Self.allCases.firstIndex(of: self) ?? 0] }
}
extension CollageLayout {
    static func make(_ f: CollageFamily, _ n: Int, _ variant: Int) -> CollageLayout {
        let v = ((variant % f.variants) + f.variants) % f.variants
        var l = CollageLayout(family: f, n: n, variant: v)
        switch f {
        case .scatter: l.free = scatter(n, v)
        case .circles: l.free = circles(n, v)
        case .honeycomb: l.free = honeycomb(n)
        case .clothesline: l.free = clothesline(n, v)
        case .heart: l.free = heart(n, v)
        case .grid:
            let cols = v == 1 ? max(1, Int(Double(n).squareRoot())) : Int(Double(n).squareRoot().rounded(.up))
            l.tree = stack(rows(n, cols), 0, 0)
        case .hero: l.tree = hero(n, v)
        case .columns: l.tree = seq(n, v == 0)
        case .mosaic: l.tree = mosaic(n, v)
        case .magazine: l.tree = magazine(n, v)
        case .comic: l.tree = comic(n, v)
        case .diagonal: l.tree = seq(n, v == 0, slant: 0.22)
        case .wall: l.tree = wall(n, v)
        }
        l.tree = l.tree?.numbered()
        return l
    }
    private static let one = CollageNode.leaf(0)
    private static func seq(_ n: Int, _ x: Bool, weights: [Double]? = nil, slant: Double = 0) -> CollageNode {
        let w = weights ?? Array(repeating: 1, count: max(1, n))
        func build(_ i: Int) -> CollageNode {
            if i >= n - 1 { return one }
            let rest = w[i...].reduce(0, +)
            return .cut(x: x, r: w[i] / rest, k: i % 2 == 1 ? -slant : slant, a: one, b: build(i + 1))
        }
        return build(0)
    }
    private static func rows(_ n: Int, _ cols: Int) -> [Int] {
        let r = (n + cols - 1) / max(1, cols)
        return (0..<max(1, r)).map { n / max(1, r) + ($0 < n % max(1, r) ? 1 : 0) }
    }
    private static func stack(_ rows: [Int], _ slantRow: Double, _ slantCell: Double) -> CollageNode {
        func build(_ i: Int) -> CollageNode {
            let row = seq(rows[i], true, slant: slantCell)
            return i == rows.count - 1 ? row : .cut(x: false, r: 1 / Double(rows.count - i), k: i % 2 == 1 ? -slantRow : slantRow, a: row, b: build(i + 1))
        }
        return build(0)
    }
    private static func strip(_ n: Int, _ x: Bool) -> CollageNode {
        let lines = (n + 2) / 3, per = rows(n, (n + lines - 1) / lines)
        func build(_ i: Int) -> CollageNode {
            let row = seq(per[i], x)
            return i == per.count - 1 ? row : .cut(x: !x, r: 1 / Double(per.count - i), k: 0, a: row, b: build(i + 1))
        }
        return build(0)
    }
    private static func hero(_ n: Int, _ v: Int) -> CollageNode {
        let rest = max(1, n - 1), x = v == 0 || v == 2, sub = rest <= 3 ? seq(rest, !x) : strip(rest, !x), r = rest <= 2 ? 0.6 : 0.64
        return v < 2 ? .cut(x: x, r: r, k: 0, a: one, b: sub) : .cut(x: x, r: 1 - r, k: 0, a: sub, b: one)
    }
    private static func mosaic(_ n: Int, _ v: Int) -> CollageNode {
        var rnd = SeededRandom(UInt32(9173 + v * 131 + n * 7))
        func build(_ m: Int, _ depth: Int) -> CollageNode {
            if m <= 1 { return one }
            let a = v % 2 == 1 ? (m + 1) / 2 : max(1, m / 2)
            let r = min(0.75, max(0.25, Double(a) / Double(m) + (rnd.next() - 0.5) * 0.16))
            let l = build(a, depth + 1)
            return .cut(x: (depth + v) % 2 == 0, r: r, k: 0, a: l, b: build(m - a, depth + 1))
        }
        return build(n, 0)
    }
    private static func magazine(_ n: Int, _ v: Int) -> CollageNode {
        let rest = max(1, n - 1), bottom = rest <= 4 ? seq(rest, true) : stack(rows(rest, (rest + 1) / 2), 0, 0)
        if v == 0 { return .cut(x: false, r: 0.62, k: 0, a: one, b: bottom) }
        if v == 1 { return .cut(x: false, r: 0.38, k: 0, a: bottom, b: one) }
        return .cut(x: true, r: 0.66, k: 0, a: one, b: rest <= 4 ? seq(rest, false) : strip(rest, false))
    }
    private static func comic(_ n: Int, _ v: Int) -> CollageNode {
        var rnd = SeededRandom(UInt32(4421 + v * 97 + n * 13))
        let pattern = [[1, 2, 3], [2, 1, 2], [3, 2, 1], [2, 2, 1]][v % 4]
        var rows: [Int] = [], left = n
        while left > 0 { let c = min(left, pattern[rows.count % 3]); rows.append(c); left -= c }
        func build(_ i: Int) -> CollageNode {
            let c = rows[i], w = (0..<c).map { _ in 0.8 + rnd.next() * 0.6 }
            let row = seq(c, true, weights: w, slant: c > 1 ? 0.06 + rnd.next() * 0.05 : 0)
            if i == rows.count - 1 { return row }
            let h = 1 / Double(rows.count - i) * (c == 1 ? 1.15 : 0.95), below = build(i + 1)
            return .cut(x: false, r: min(0.7, h), k: (rnd.next() - 0.5) * 0.06, a: row, b: below)
        }
        return build(0)
    }
    private static func wall(_ n: Int, _ v: Int) -> CollageNode {
        var rnd = SeededRandom(UInt32(2207 + v * 59 + n * 3))
        let lo = v == 1 ? 2 : 3, hi = v == 1 ? 3 : 5
        var lines: [Int] = [], left = n
        while left > 0 {
            var c = lo + Int(rnd.next() * Double(hi - lo + 1))
            if left - c > 0, left - c < lo { c = left - lo >= lo ? c : left }
            c = min(c, left); lines.append(c); left -= c
        }
        let along = v != 2
        func build(_ i: Int) -> CollageNode {
            let line = seq(lines[i], along, weights: (0..<lines[i]).map { _ in 0.6 + rnd.next() * 0.9 })
            if i == lines.count - 1 { return line }
            let r = min(0.8, 1 / Double(lines.count - i) * (0.85 + rnd.next() * 0.3))
            return .cut(x: !along, r: r, k: 0, a: line, b: build(i + 1))
        }
        return build(0)
    }
    private static func scatter(_ n: Int, _ v: Int) -> [CollageSlot] {
        var rnd = SeededRandom(UInt32(733 + v * 211 + n * 17))
        let cols = max(1, Int((Double(n) * (v == 2 ? 1.6 : 1)).squareRoot().rounded())), rows = (n + cols - 1) / cols
        let cw = 1 / Double(cols), ch = 1 / Double(rows), tidy = v == 3
        let size = tidy ? min(cw * 0.86, ch * 0.86 * 0.84) : min(cw * 1.08, ch * 1.08 * 0.84), jit = tidy ? 0.06 : 1
        return (0..<n).map { i in
            let c = i % cols, r = i / cols, inRow = r == rows - 1 ? n - r * cols : cols, off = Double(cols - inRow) * cw / 2, h = size / 0.84
            let cx = off + (Double(c) + 0.5) * cw + (rnd.next() - 0.5) * cw * 0.18 * jit, cy = (Double(r) + 0.5) * ch + (rnd.next() - 0.5) * ch * 0.16 * jit
            let spin = (rnd.next() - 0.5) * (v == 1 ? 0.12 : tidy ? 0.1 : 0.26)
            return CollageSlot(x: cx - size / 2, y: cy - h / 2, w: size, h: min(h, ch * (tidy ? 0.9 : 1.12)), rot: spin)
        }
    }
    private static func circles(_ n: Int, _ v: Int) -> [CollageSlot] {
        let cols = max(1, Int(Double(n).squareRoot().rounded(.up))), rows = (n + cols - 1) / cols, cw = 1 / Double(cols), ch = 1 / Double(rows)
        return (0..<n).map { i in
            let c = i % cols, r = i / cols, inRow = r == rows - 1 ? n - r * cols : cols
            let d = min(cw, ch) * (v == 1 ? 0.98 - Double(i % 3) * 0.12 : 0.94), off = Double(cols - inRow) * cw / 2
            let x = off + (Double(c) + 0.5) * cw - d / 2, y = (Double(r) + 0.5) * ch - d / 2
            return CollageSlot(x: x, y: y, w: d, h: d, shape: .ellipse, square: true)
        }
    }
    private static func honeycomb(_ n: Int) -> [CollageSlot] {
        let cols = max(1, Int((Double(n) * 1.2).squareRoot().rounded(.up))), rows = (n + cols - 1) / cols
        let cw = 1 / (Double(cols) + 0.5), ch = 1 / (Double(rows) * 0.78 + 0.22)
        return (0..<n).map { i in
            let c = i % cols, r = i / cols, x = Double(c) * cw + (r % 2 == 1 ? cw / 2 : 0), y = Double(r) * ch * 0.78
            return CollageSlot(x: x + cw * 0.03, y: y + ch * 0.03, w: cw * 0.94, h: ch * 0.94, shape: .hex)
        }
    }
    private static func clothesline(_ n: Int, _ v: Int) -> [CollageSlot] {
        var rnd = SeededRandom(UInt32(5311 + v * 71 + n * 11))
        let lines = n <= 2 ? 1 : n <= 6 ? 2 : n <= 12 ? 3 : 4, band = 1 / Double(lines)
        var out: [CollageSlot] = []
        for j in 0..<lines {
            let cnt = n / lines + (j < n % lines ? 1 : 0)
            if cnt == 0 { continue }
            let cw = 1 / Double(cnt), w = min(cw * 0.78, band * 0.82 * (v == 2 ? 1 : 0.84)), h = v == 2 ? w : w / 0.84
            for k in 0..<cnt {
                let cx = (Double(k) + 0.5) * cw + (rnd.next() - 0.5) * cw * 0.12
                let sag = sin((Double(k) + 0.5) / Double(cnt) * Double.pi) * band * 0.06
                let rot = (rnd.next() - 0.5) * (v == 1 ? 0.06 : 0.18), top = Double(j) * band + band * 0.13 + sag
                out.append(CollageSlot(x: cx - w / 2, y: top, w: w, h: min(h, band * 0.86), rot: rot, pin: .init(x: cx, y: top, line: j)))
            }
        }
        return out
    }
    /// Curva do coração, normalizada em [0,1] mantendo a proporção.
    private static let heartCurve: (pts: [CGPoint], len: [Double]) = {
        var raw: [CGPoint] = []
        for k in 0..<720 {
            let t = Double(k) / 720 * 2 * Double.pi, s = sin(t)
            let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
            raw.append(CGPoint(x: 16 * s * s * s, y: -y))
        }
        let xs = raw.map(\.x), ys = raw.map(\.y)
        let x0 = xs.min() ?? 0, x1 = xs.max() ?? 1, y0 = ys.min() ?? 0, y1 = ys.max() ?? 1, span = max(x1 - x0, y1 - y0)
        let pts = raw.map { CGPoint(x: ($0.x - (x0 + x1) / 2) / span + 0.5, y: ($0.y - (y0 + y1) / 2) / span + 0.5) }
        var len = [0.0]
        for k in 1...720 { len.append(len[k - 1] + pts[k - 1].distance(pts[k % 720])) }
        return (pts, len)
    }()
    private static func heartAt(_ d: Double) -> CGPoint {
        let (pts, len) = heartCurve
        var lo = 0, hi = 720
        while hi - lo > 1 { let m = (lo + hi) / 2; if len[m] <= d { lo = m } else { hi = m } }
        let a = pts[lo], b = pts[(lo + 1) % 720], f = (d - len[lo]) / max(1e-9, len[lo + 1] - len[lo])
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }
    private static func heart(_ n: Int, _ v: Int) -> [CollageSlot] {
        var rnd = SeededRandom(UInt32(6007 + n * 13 + v)), out: [CollageSlot] = []
        func place(_ cx: Double, _ cy: Double, _ s: Double) {
            out.append(CollageSlot(x: cx - s / 2, y: cy - s / 2, w: s, h: s, rot: v == 1 ? (rnd.next() - 0.5) * 0.22 : 0, square: true, uniform: true))
        }
        func cheb(_ a: CGPoint, _ b: CGPoint) -> Double { max(abs(a.x - b.x), abs(a.y - b.y)) }
        let total = heartCurve.len[720]
        if n <= 18 {
            // Fotos no contorno, uma na ponta e lados espelhados; escolhe a folga que deixa as fotos maiores.
            let ring = max(3, n % 2 == 1 ? n : n - 1), step = total / Double(ring)
            var best: (d: Double, ps: [CGPoint]) = (-1, [])
            for q in 1...24 {
                let g = step * Double(q) / 24
                let ps = (0..<ring).map { heartAt(g + Double($0) * (total - 2 * g) / Double(ring - 1)) }
                var d = Double.infinity
                for j in 0..<ring { for i in (j + 1)..<max(j + 1, ring) { d = min(d, cheb(ps[j], ps[i])) } }
                if d > best.d { best = (d, ps) }
            }
            let su = best.d * (v == 1 ? 1.12 : 0.97), k = 1 / (1 + su), pad = su * k / 2
            for p in best.ps { place(pad + p.x * k, pad + p.y * k, su * k) }
            if ring < n {
                let a = heartCurve.pts[0], b = heartCurve.pts[360], c = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let room = best.ps.map { 2 * cheb(c, $0) - su }.min() ?? su
                place(pad + c.x * k, pad + c.y * k, max(su, min(su * 2.4, room * 0.92)) * k)
            }
            return out
        }
        for cols in 5..<60 {
            let cw = 1 / Double(cols)
            var cand: [CGPoint] = []
            for r in 0..<cols { for c in 0..<cols { let p = CGPoint(x: (Double(c) + 0.5) * cw, y: (Double(r) + 0.5) * cw); if CollageGeometry.inside(heartCurve.pts, p) { cand.append(p) } } }
            if cand.count < n { continue }
            let mid = CGPoint(x: 0.5, y: 0.45)
            cand.sort { let a = $0.distance(mid), b = $1.distance(mid); return abs(a - b) > 1e-9 ? a > b : $0.x < $1.x }
            for p in cand.prefix(n) { place(p.x, p.y, cw * 0.94) }
            return out
        }
        return circles(n, 0)
    }
}

// MARK: - Geometria

struct CollageGeometry {
    struct Cell { let i: Int, poly: [CGPoint], free: Bool, rot: Double, c: CGPoint, w: Double, h: Double, box: CGRect, pin: CGPoint?, line: Int }
    struct Divider { let index: Int, x: Bool, p1: CGPoint, p2: CGPoint, box: CGRect }
    var cells: [Cell] = [], dividers: [Divider] = []

    init(_ page: CollagePage) {
        let u = page.unit, m = page.style.margin * u, gap = page.style.gap * u, cw = page.w - 2 * m, ch = page.h - 2 * m
        if let free = page.layout.free {
            let side = min(cw, ch)
            for (i, f) in free.enumerated() {
                var w = f.w * cw, h = f.h * ch, c = CGPoint(x: m + (f.x + f.w / 2) * cw, y: m + (f.y + f.h / 2) * ch)
                if f.square { w = min(w, h); h = w }
                if f.uniform { w = f.w * side; h = f.h * side; c = CGPoint(x: m + (cw - side) / 2 + (f.x + f.w / 2) * side, y: m + (ch - side) / 2 + (f.y + f.h / 2) * side) }
                var pin: CGPoint?
                if let p = f.pin {
                    // O varal pendura pelo prendedor: a foto gira em torno dele.
                    let q = CGPoint(x: m + p.x * cw, y: m + p.y * ch); pin = q
                    c = CGPoint(x: q.x - sin(f.rot) * h / 2, y: q.y + cos(f.rot) * h / 2)
                }
                let poly = Self.shape(f.shape, c, w, h, f.rot)
                cells.append(Cell(i: i, poly: poly, free: true, rot: f.rot, c: c, w: w, h: h, box: Self.bounds(poly), pin: pin, line: f.pin?.line ?? 0))
            }
            return
        }
        guard let tree = page.layout.tree else { return }
        var index = 0
        func walk(_ node: CollageNode, _ poly: [CGPoint]) {
            switch node {
            case .leaf(let i):
                let local = Self.clean(poly.map { CGPoint(x: $0.x - m, y: $0.y - m) })
                let ins = Self.inset(local, gap / 2, cw, ch).map { CGPoint(x: $0.x + m, y: $0.y + m) }, b = Self.bounds(ins)
                cells.append(Cell(i: i, poly: ins, free: false, rot: 0, c: CGPoint(x: b.midX, y: b.midY), w: b.width, h: b.height, box: b, pin: nil, line: 0))
            case .cut(let x, let r, let k, let a, let bNode):
                let b = Self.bounds(poly), p1, p2: CGPoint
                if x { p1 = CGPoint(x: b.minX + b.width * (r + k / 2), y: b.minY - 1); p2 = CGPoint(x: b.minX + b.width * (r - k / 2), y: b.maxY + 1) }
                else { p1 = CGPoint(x: b.minX - 1, y: b.minY + b.height * (r - k / 2)); p2 = CGPoint(x: b.maxX + 1, y: b.minY + b.height * (r + k / 2)) }
                dividers.append(Divider(index: index, x: x, p1: p1, p2: p2, box: b)); index += 1
                walk(a, Self.half(poly, p1, p2, x)); walk(bNode, Self.half(poly, p1, p2, !x))
            }
        }
        walk(tree, [CGPoint(x: m, y: m), CGPoint(x: m + cw, y: m), CGPoint(x: m + cw, y: m + ch), CGPoint(x: m, y: m + ch)])
    }
    static func bounds(_ p: [CGPoint]) -> CGRect {
        guard let f = p.first else { return .zero }
        var r = CGRect(origin: f, size: .zero); for q in p { r = r.union(CGRect(origin: q, size: .zero)) }
        return r
    }
    static func inside(_ poly: [CGPoint], _ p: CGPoint) -> Bool {
        var hit = false, j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
            j = i
        }
        return hit
    }
    private static func half(_ poly: [CGPoint], _ p1: CGPoint, _ p2: CGPoint, _ positive: Bool) -> [CGPoint] {
        func side(_ p: CGPoint) -> CGFloat { ((p2.x - p1.x) * (p.y - p1.y) - (p2.y - p1.y) * (p.x - p1.x)) * (positive ? 1 : -1) }
        var out: [CGPoint] = []
        for i in poly.indices {
            let a = poly[i], b = poly[(i + 1) % poly.count], sa = side(a), sb = side(b)
            if sa >= 0 { out.append(a) }
            if (sa >= 0) != (sb >= 0) { let t = sa / (sa - sb); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
        }
        return out
    }
    private static func clean(_ poly: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for p in poly where out.last.map({ $0.distance(p) > 0.5 }) ?? true { out.append(p) }
        if out.count > 1, out[0].distance(out[out.count - 1]) < 0.5 { out.removeLast() }
        return out.indices.filter { i in
            let p = out[i], a = out[(i - 1 + out.count) % out.count], b = out[(i + 1) % out.count]
            return abs((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) > 0.5 * a.distance(b)
        }.map { out[$0] }
    }
    /// Recua cada lado do polígono convexo; os lados na borda da página ficam.
    private static func inset(_ poly: [CGPoint], _ d: CGFloat, _ W: CGFloat, _ H: CGFloat) -> [CGPoint] {
        let n = poly.count
        if d <= 0 || n < 3 { return poly }
        var c = CGPoint.zero
        for p in poly { c.x += p.x / CGFloat(n); c.y += p.y / CGFloat(n) }
        func border(_ a: CGPoint, _ b: CGPoint) -> Bool {
            func near(_ u: CGFloat, _ v: CGFloat, _ k: CGFloat) -> Bool { abs(u - k) < 1 && abs(v - k) < 1 }
            return near(a.x, b.x, 0) || near(a.x, b.x, W) || near(a.y, b.y, 0) || near(a.y, b.y, H)
        }
        let lines: [(CGPoint, CGPoint)] = (0..<n).map { i in
            let a = poly[i], b = poly[(i + 1) % n], len = max(1e-6, a.distance(b))
            var nx: CGFloat = (b.y - a.y) / len, ny: CGFloat = (a.x - b.x) / len
            let mx: CGFloat = c.x - (a.x + b.x) / 2, my: CGFloat = c.y - (a.y + b.y) / 2, facing: CGFloat = mx * nx + my * ny
            if facing < 0 { nx = -nx; ny = -ny }
            let o: CGFloat = border(a, b) ? 0 : d
            return (CGPoint(x: a.x + nx * o, y: a.y + ny * o), CGPoint(x: b.x + nx * o, y: b.y + ny * o))
        }
        func cross(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.y - a.y * b.x }
        var out: [CGPoint] = []
        for i in 0..<n {
            let (p1, p2) = lines[(i - 1 + n) % n], (p3, p4) = lines[i]
            let d1 = CGPoint(x: p2.x - p1.x, y: p2.y - p1.y), d2 = CGPoint(x: p4.x - p3.x, y: p4.y - p3.y), den = cross(d1, d2)
            if abs(den) < 1e-9 { out.append(p3); continue }
            let t: CGFloat = cross(CGPoint(x: p3.x - p1.x, y: p3.y - p1.y), d2) / den
            out.append(CGPoint(x: p1.x + t * d1.x, y: p1.y + t * d1.y))
        }
        return out
    }
    static func shape(_ s: CollageSlot.Shape, _ c: CGPoint, _ w: Double, _ h: Double, _ rot: Double) -> [CGPoint] {
        var pts: [CGPoint]
        switch s {
        case .hex: pts = (0..<6).map { let a = Double.pi / 6 + Double($0) * Double.pi / 3; return CGPoint(x: cos(a) * w / 2, y: sin(a) * h / 2 * 1.15) }
        case .ellipse: pts = (0..<64).map { let a = Double($0) / 64 * 2 * Double.pi; return CGPoint(x: cos(a) * w / 2, y: sin(a) * h / 2) }
        case .rect: pts = [CGPoint(x: -w / 2, y: -h / 2), CGPoint(x: w / 2, y: -h / 2), CGPoint(x: w / 2, y: h / 2), CGPoint(x: -w / 2, y: h / 2)]
        }
        let k = cos(rot), z = sin(rot)
        for i in pts.indices { let p = pts[i]; pts[i] = CGPoint(x: c.x + p.x * k - p.y * z, y: c.y + p.x * z + p.y * k) }
        return pts
    }
    static func path(_ poly: [CGPoint], _ r: Double) -> CGPath {
        let p = CGMutablePath(), n = poly.count
        guard n > 2 else { return p }
        if r <= 0 || n > 12 { p.addLines(between: poly); p.closeSubpath(); return p }
        p.move(to: CGPoint(x: (poly[n - 1].x + poly[0].x) / 2, y: (poly[n - 1].y + poly[0].y) / 2))
        for i in 0..<n {
            let a = poly[i], q = poly[(i + 1) % n], o = poly[(i - 1 + n) % n]
            p.addArc(tangent1End: a, tangent2End: q, radius: min(r, q.distance(a) / 2, o.distance(a) / 2))
        }
        p.closeSubpath(); return p
    }
}

// MARK: - Efeitos nas fotos

/// Efeitos rápidos das colagens, só com CoreImage.
enum PhotoLook: String, Codable, CaseIterable, Identifiable {
    case none, vivid, warm, cool, teal, golden, pastel, fade, film, instant, vintage, sepia, mono, noir, silver, cyanotype, technicolor, xpro, solarize, negcolor, comic, popart, manga, halftone, ink, sketch, neon
    var id: Self { self }
    var title: String {
        switch self {
        case .none: "Original"
        case .vivid: "Vívido"
        case .warm: "Quente"
        case .cool: "Frio"
        case .teal: "Azul e laranja"
        case .golden: "Hora dourada"
        case .pastel: "Pastel"
        case .fade: "Esmaecido"
        case .film: "Filme"
        case .instant: "Instantânea"
        case .vintage: "Vintage"
        case .sepia: "Sépia"
        case .mono: "Mono"
        case .noir: "Noir"
        case .silver: "Prata"
        case .cyanotype: "Cianotipia"
        case .technicolor: "Tecnicolor"
        case .xpro: "Processo cruzado"
        case .solarize: "Solarização"
        case .negcolor: "Negativo colorido"
        case .comic: "Quadrinhos"
        case .popart: "Pop art"
        case .manga: "Mangá"
        case .halftone: "Retícula"
        case .ink: "Nanquim"
        case .sketch: "Lápis"
        case .neon: "Neon"
        }
    }
    func apply(_ im: CGImage) -> CGImage {
        if self == .none { return im }
        let src = CIImage(cgImage: im), e = src.extent, u = min(e.width, e.height) / 1000
        func tone(_ i: CIImage, _ sat: Float, _ con: Float, _ bri: Float = 0) -> CIImage { let f = CIFilter.colorControls(); f.inputImage = i; f.saturation = sat; f.contrast = con; f.brightness = bri; return f.outputImage ?? i }
        func gain(_ i: CIImage, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ lift: (CGFloat, CGFloat, CGFloat) = (0, 0, 0)) -> CIImage {
            let f = CIFilter.colorMatrix(); f.inputImage = i
            f.rVector = CIVector(x: r, y: 0, z: 0, w: 0); f.gVector = CIVector(x: 0, y: g, z: 0, w: 0); f.bVector = CIVector(x: 0, y: 0, z: b, w: 0); f.biasVector = CIVector(x: lift.0, y: lift.1, z: lift.2, w: 0)
            return f.outputImage ?? i
        }
        func named(_ i: CIImage, _ n: String) -> CIImage { i.applyingFilter(n) }
        func duo(_ i: CIImage, _ a: CIColor, _ b: CIColor) -> CIImage { let f = CIFilter.falseColor(); f.inputImage = tone(i, 0, 1); f.color0 = a; f.color1 = b; return f.outputImage ?? i }
        /// Traços escuros nas bordas, multiplicados sobre a cor.
        func lines(_ i: CIImage, over base: CIImage, _ strength: Double) -> CIImage {
            let g = tone(i, 0, 1).applyingGaussianBlur(sigma: max(0.6, 1.2 * u))
            let edge = g.applyingFilter("CIEdges", parameters: ["inputIntensity": strength]).applyingFilter("CIColorInvert")
            return edge.applyingFilter("CIMultiplyCompositing", parameters: ["inputBackgroundImage": base])
        }
        func dots(_ i: CIImage, _ w: CGFloat) -> CIImage { let f = CIFilter.dotScreen(); f.inputImage = i; f.width = Float(max(3, w * u)); f.angle = 0.6; f.sharpness = 0.7; f.center = CGPoint(x: e.midX, y: e.midY); return f.outputImage ?? i }
        func flat(_ i: CIImage, _ levels: Float) -> CIImage { let f = CIFilter.colorPosterize(); f.inputImage = i.applyingFilter("CIMedianFilter").applyingFilter("CINoiseReduction"); f.levels = levels; return f.outputImage ?? i }
        let out: CIImage
        switch self {
        case .none: out = src
        case .vivid: out = tone(src, 1.4, 1.1)
        case .warm: out = gain(tone(src, 1.08, 1.02), 1.08, 1, 0.88)
        case .cool: out = gain(tone(src, 1.02, 1.05), 0.9, 1, 1.1)
        case .teal: out = gain(tone(src, 1.15, 1.12), 1.1, 0.99, 0.9, (-0.03, 0.01, 0.05))
        case .golden: out = gain(tone(src, 1.15, 1.03), 1.12, 1.02, 0.78)
        case .pastel: out = gain(tone(src, 0.75, 0.82, 0.06), 1, 1, 1, (0.04, 0.03, 0.05))
        case .fade: out = named(src, "CIPhotoEffectFade")
        case .film: out = gain(tone(src, 0.95, 0.98), 1.04, 1, 0.94, (0.015, 0.015, 0.02))
        case .instant: out = named(src, "CIPhotoEffectInstant")
        case .vintage: out = gain(tone(src, 0.7, 0.92), 1.08, 1, 0.8, (0.05, 0.03, 0.02)).applyingFilter("CIVignette", parameters: ["inputIntensity": 0.6, "inputRadius": 1.6])
        case .sepia: out = src.applyingFilter("CISepiaTone", parameters: ["inputIntensity": 0.95])
        case .mono: out = named(src, "CIPhotoEffectMono")
        case .noir: out = named(src, "CIPhotoEffectNoir")
        case .silver: out = tone(src, 0, 1.12, 0.02)
        case .cyanotype: out = duo(src, CIColor(red: 0.03, green: 0.13, blue: 0.28), CIColor(red: 0.95, green: 0.98, blue: 1))
        case .technicolor: out = named(tone(src, 1.35, 1.12), "CIPhotoEffectChrome")
        case .xpro: out = named(tone(src, 1.2, 1.1), "CIPhotoEffectProcess")
        case .solarize: out = src.applyingFilter("CIToneCurve", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.6), "inputPoint2": CIVector(x: 0.5, y: 0.95), "inputPoint3": CIVector(x: 0.75, y: 0.5), "inputPoint4": CIVector(x: 1, y: 0.05)])
        case .negcolor: out = named(src, "CIColorInvert")
        case .comic: out = lines(src, over: flat(tone(src, 1.5, 1.15, 0.03), 7), 5)
        case .popart: out = lines(src, over: flat(gain(tone(src, 2.2, 1.35), 1.1, 0.98, 1.05), 4), 6)
        case .manga: out = lines(src, over: dots(tone(src, 0, 1.25, 0.12), 7).applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": tone(src, 0, 1.5, 0.05)]), 7)
        case .halftone:
            let f = CIFilter.cmykHalftone(); f.inputImage = src; f.width = Float(max(3, 8 * u)); f.center = CGPoint(x: e.midX, y: e.midY)
            out = f.outputImage ?? src
        case .ink: out = lines(src, over: tone(src, 0, 2.4, 0.15).applyingFilter("CIColorPosterize", parameters: ["inputLevels": 3]), 8)
        case .sketch: out = lines(src, over: tone(src, 0, 0.35, 0.36), 7)
        case .neon: out = tone(src.applyingGaussianBlur(sigma: u), 1.8, 1.2).applyingFilter("CIEdges", parameters: ["inputIntensity": 9]).applyingFilter("CIBloom", parameters: ["inputRadius": 10 * u, "inputIntensity": 0.8])
        }
        return LayerRenderer.ci.createCGImage(out, from: e, format: .RGBA8, colorSpace: LayerColor.space) ?? im
    }
}

// MARK: - Desenho da página

enum CollageRenderer {
    /// `photo(id, look, lado)` devolve a foto já com o efeito, com cerca de `lado` pixels.
    static func render(_ page: CollagePage, width: CGFloat? = nil, empty: Bool = true, layers: Bool = true, photo: (UUID, PhotoLook, CGFloat) -> CGImage?) -> CGImage? {
        let k = (width ?? page.w) / page.w, W = Int((page.w * k).rounded()), H = Int((page.h * k).rounded())
        guard let x = CreateImageIO.canvas(W, H, opaque: true) else { return nil }
        x.saveGState(); x.scaleBy(x: CGFloat(W) / page.w, y: CGFloat(H) / page.h)
        background(page, x)
        let g = CollageGeometry(page), s = page.style, u = page.unit
        if s.frame == .film { filmStrip(page, x) }
        strings(g, page, x)
        for c in g.cells where c.poly.count > 2 && page.cells.indices.contains(c.i) {
            if Task.isCancelled { return nil }
            let st = page.cells[c.i]
            let img = st.item.flatMap { photo($0, st.look ?? s.look, max(c.w, c.h) * k * st.zoom * (st.contain ? 1 : 1.35)) }
            cell(c, st, img, s, u, empty, x)
        }
        x.restoreGState()
        if layers, !page.layers.isEmpty { LayerRenderer.draw(page.layers, in: x, size: CGSize(width: W, height: H)) }
        return x.makeImage()
    }
    private static func cell(_ c: CollageGeometry.Cell, _ st: CollageCell, _ img: CGImage?, _ s: CollageStyle, _ u: Double, _ empty: Bool, _ x: CGContext) {
        var poly = c.poly
        let radius = s.radius * u, border = s.border * u
        x.saveGState(); defer { x.restoreGState() }
        if s.frame == .polaroid || s.shadow > 0 {
            x.saveGState()
            if s.shadow > 0 { x.canvasShadow(dx: 0, dy: s.shadow * u * 0.33, blur: s.shadow * u, color: CGColor(gray: 0, alpha: 0.35)) }
            x.setFillColor(LayerColor.cg(s.frame == .polaroid ? "#fbfaf6" : s.borderColor)); x.addPath(CollageGeometry.path(poly, radius)); x.fillPath(); x.restoreGState()
        }
        if s.frame == .polaroid {
            let p = max(8, min(c.w, c.h) * 0.06), up = p * 1.2
            poly = CollageGeometry.shape(.rect, CGPoint(x: c.c.x + up * sin(c.rot), y: c.c.y - up * cos(c.rot)), c.w - p * 2, c.h - p * 4.4, c.rot)
        }
        let path = CollageGeometry.path(poly, radius)
        x.saveGState(); x.addPath(path); x.clip()
        if let img { photo(img, c, st, x) }
        else if empty { x.setFillColor(CGColor(gray: 0.5, alpha: 0.25)); x.fill(CollageGeometry.bounds(poly)) }
        if border > 0, s.frame != .polaroid { x.setLineJoin(.round); x.setStrokeColor(LayerColor.cg(s.borderColor)); x.setLineWidth(border * 2); x.addPath(path); x.strokePath() }
        x.restoreGState()
        switch s.frame {
        case .neon:
            x.saveGState(); x.canvasShadow(dx: 0, dy: 0, blur: 26 * u, color: LayerColor.cg(s.borderColor))
            x.setStrokeColor(LayerColor.cg(s.borderColor)); x.setLineWidth(max(2, border)); x.addPath(path); x.strokePath(); x.restoreGState()
        case .tape: tape(c, u, x)
        case .pin: pin(c, u, x)
        default: break
        }
        if let p = c.pin { clip(p, c.rot, u, x) }
        let cap = st.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cap.isEmpty, s.captions != .off { caption(cap, c, poly, s, u, x) }
    }
    /// Escala da foto no quadro: cobre ou cabe inteira.
    static func scale(_ iw: Double, _ ih: Double, _ c: CollageGeometry.Cell, _ st: CollageCell) -> Double {
        (st.contain ? min(c.w / iw, c.h / ih) : max(c.w / iw, c.h / ih)) * max(1, st.zoom)
    }
    private static func photo(_ img: CGImage, _ c: CollageGeometry.Cell, _ st: CollageCell, _ x: CGContext) {
        let turned = st.rot % 180 != 0, iw = Double(turned ? img.height : img.width), ih = Double(turned ? img.width : img.height)
        let k = scale(iw, ih, c, st), dw = iw * k, dh = ih * k
        func put(_ im: CGImage, _ w: Double, _ h: Double) {
            x.rotate(by: Double(st.rot) * .pi / 180)
            if st.flip { x.scaleBy(x: -1, y: 1) }
            let a = turned ? h : w, b = turned ? w : h
            x.interpolationQuality = .high; x.drawUpright(im, in: CGRect(x: -a / 2, y: -b / 2, width: a, height: b))
        }
        x.saveGState(); defer { x.restoreGState() }
        x.translateBy(x: c.c.x, y: c.c.y); x.rotate(by: c.rot)
        if st.contain, st.matte != "none", dw < c.w - 0.5 || dh < c.h - 0.5 {
            x.saveGState()
            if let m = st.matte { x.setFillColor(LayerColor.cg(m)); x.fill(CGRect(x: -c.w / 2 - 2, y: -c.h / 2 - 2, width: c.w + 4, height: c.h + 4)) }
            else {
                let small = CreateImageIO.scaled(img, max: 200), e = CGRect(x: 0, y: 0, width: small.width, height: small.height)
                let f = CIImage(cgImage: small).clampedToExtent().applyingGaussianBlur(sigma: 7).applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.1, "inputBrightness": -0.08])
                let q = max(c.w / iw, c.h / ih) * 1.08
                if let blur = LayerRenderer.ci.createCGImage(f, from: e) { put(blur, iw * q, ih * q) }
            }
            x.restoreGState()
        }
        x.translateBy(x: st.ox * (dw - c.w) / 2, y: st.oy * (dh - c.h) / 2)
        put(img, dw, dh)
    }
    private static func strings(_ g: CollageGeometry, _ page: CollagePage, _ x: CGContext) {
        let lines = Dictionary(grouping: g.cells.filter { $0.pin != nil }, by: \.line), u = page.unit
        if lines.isEmpty { return }
        x.saveGState(); x.setStrokeColor(LayerColor.cg("#463728d9")); x.setLineWidth(max(2, 4 * u)); x.setLineCap(.round)
        x.canvasShadow(dx: 0, dy: 3 * u, blur: 4 * u, color: CGColor(gray: 0, alpha: 0.25))
        for l in lines.values {
            let pins = l.compactMap(\.pin).sorted { $0.x < $1.x }
            guard let a = pins.first, let z = pins.last else { continue }
            let pts = [CGPoint(x: 0, y: a.y - 30 * u)] + pins + [CGPoint(x: page.w, y: z.y - 30 * u)]
            x.move(to: pts[0])
            for i in 1..<pts.count { let p = pts[i - 1], q = pts[i]; x.addQuadCurve(to: q, control: CGPoint(x: (p.x + q.x) / 2, y: max(p.y, q.y) + min(60 * u, abs(q.x - p.x) * 0.06))) }
            x.strokePath()
        }
        x.restoreGState()
    }
    private static func clip(_ p: CGPoint, _ rot: Double, _ u: Double, _ x: CGContext) {
        let w = 16 * u, h = 52 * u
        x.saveGState(); x.translateBy(x: p.x, y: p.y); x.rotate(by: rot)
        x.saveGState(); x.canvasShadow(dx: 0, dy: 2 * u, blur: 5 * u, color: CGColor(gray: 0, alpha: 0.3))
        x.setFillColor(LayerColor.cg("#c89b6a")); x.addPath(LayerShapes.rounded(CGRect(x: -w / 2, y: -h * 0.45, width: w, height: h), 3 * u)); x.fillPath(); x.restoreGState()
        x.setFillColor(LayerColor.cg("#5a3c1e8c")); x.fill(CGRect(x: -w / 2, y: -h * 0.05, width: w, height: 3 * u))
        x.setFillColor(LayerColor.cg("#ffffff40")); x.fill(CGRect(x: -w / 2 + 2 * u, y: -h * 0.42, width: 3 * u, height: h * 0.9)); x.restoreGState()
    }
    private static func pin(_ c: CollageGeometry.Cell, _ u: Double, _ x: CGContext) {
        let color = ["#e63946", "#2a9d8f", "#f4a261", "#457b9d", "#9b5de5", "#ffbe0b"][c.i % 6], r = 16 * u
        let p = CGPoint(x: c.c.x + sin(c.rot) * c.h * 0.44, y: c.c.y - cos(c.rot) * c.h * 0.44), dot = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        x.saveGState(); x.canvasShadow(dx: 4 * u, dy: 5 * u, blur: 6 * u, color: CGColor(gray: 0, alpha: 0.4)); x.setFillColor(LayerColor.cg(color)); x.fillEllipse(in: dot); x.restoreGState()
        x.saveGState(); x.addEllipse(in: dot); x.clip()
        if let g = CGGradient(colorsSpace: LayerColor.space, colors: [LayerColor.cg("#ffffff"), LayerColor.cg(color), LayerColor.cg(color)] as CFArray, locations: [0, 0.35, 1]) {
            x.drawRadialGradient(g, startCenter: CGPoint(x: p.x - r * 0.35, y: p.y - r * 0.35), startRadius: r * 0.1, endCenter: p, endRadius: r, options: [])
        }
        x.restoreGState()
    }
    private static func tape(_ c: CollageGeometry.Cell, _ u: Double, _ x: CGContext) {
        var rnd = SeededRandom(UInt32(91 + c.i * 7))
        let tw = max(40, c.w * 0.28), th = max(14, 34 * u)
        for side in [-1.0, 1.0] {
            if rnd.next() < 0.25, side == 1 { continue }
            let a = c.rot + side * (0.6 + rnd.next() * 0.2)
            let px = c.c.x + cos(c.rot) * side * c.w * 0.42 + sin(c.rot) * c.h * 0.46, py = c.c.y + sin(c.rot) * side * c.w * 0.42 - cos(c.rot) * c.h * 0.46
            x.saveGState(); x.translateBy(x: px, y: py); x.rotate(by: a)
            x.setFillColor(LayerColor.cg("#f4ecc8c7")); x.fill(CGRect(x: -tw / 2, y: -th / 2, width: tw, height: th))
            x.setFillColor(LayerColor.cg("#ffffff40")); x.fill(CGRect(x: -tw / 2, y: -th / 2, width: tw, height: th * 0.3)); x.restoreGState()
        }
    }
    private static func filmStrip(_ page: CollagePage, _ x: CGContext) {
        let u = page.unit, vertical = page.h >= page.w, hole = 26 * u, gap = 22 * u, edge = 30 * u, long = vertical ? page.h : page.w, short = vertical ? page.w : page.h
        x.setFillColor(LayerColor.cg("#f2efe6"))
        for p in stride(from: gap, to: long - hole, by: hole + gap) { for e in [edge, short - edge - hole * 0.7] {
            x.addPath(LayerShapes.rounded(vertical ? CGRect(x: e, y: p, width: hole * 0.7, height: hole) : CGRect(x: p, y: e, width: hole, height: hole * 0.7), 4 * u))
        } }
        x.fillPath()
    }
    private static func caption(_ text: String, _ c: CollageGeometry.Cell, _ poly: [CGPoint], _ s: CollageStyle, _ u: Double, _ x: CGContext) {
        let card = s.frame == .polaroid, name = s.captionFont ?? (card ? "hand" : "sans"), k = s.captionSize / 100
        func font(_ f: Double) -> CTFont { LayerFont.make(name, size: f, bold: true, italic: false) }
        func fit(_ maxW: Double, _ start: Double, _ maxH: Double) -> ([String], Double) {
            if LayerFont.width(LayerFont.line(text, font: font(start))) <= maxW { return ([text], start) }
            // Duas linhas, quebradas no espaço que melhor equilibra; depois a letra diminui.
            let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
            var lines = [text], best = Double.infinity
            for i in 1..<max(1, words.count) {
                let a = words[..<i].joined(separator: " "), b = words[i...].joined(separator: " ")
                let w = max(LayerFont.width(LayerFont.line(a, font: font(start))), LayerFont.width(LayerFont.line(b, font: font(start))))
                if w < best { best = w; lines = [a, b] }
            }
            var f = start
            while f > 6 { if lines.allSatisfy({ LayerFont.width(LayerFont.line($0, font: font(f))) <= maxW }), f * 1.1 * Double(lines.count) <= maxH { break }; f *= 0.92 }
            return (lines, f)
        }
        x.saveGState(); defer { x.restoreGState() }
        x.translateBy(x: c.c.x, y: c.c.y); x.rotate(by: c.rot)
        if card {
            let p = max(8, min(c.w, c.h) * 0.06), band = p * 3.4, (lines, f) = fit(c.w - p * 2, band * 0.5 * k, band * 0.92)
            for (i, l) in lines.enumerated() { LayerFont.drawText(l, font: font(f), in: x, x: 0, mid: c.h / 2 - band / 2 - p * 0.2 + (Double(i) - Double(lines.count - 1) / 2) * f * 1.08, color: LayerColor.cg(s.captionColor ?? "#2b2b2b")) }
            return
        }
        let w = min(c.w, CollageGeometry.bounds(poly).width), base = max(12, min(c.w, c.h) * 0.075) * k, (lines, f) = fit(w * 0.9, base, base * 2.4)
        let bh = f * (1 + Double(lines.count) * 1.1), y = c.h / 2 - bh / 2 - s.radius * u * 0.3
        if s.captions == .auto {
            x.saveGState()
            // Só dentro do quadro (cantos arredondados e formas livres).
            x.rotate(by: -c.rot); x.translateBy(x: -c.c.x, y: -c.c.y); x.addPath(CollageGeometry.path(poly, s.radius * u)); x.clip(); x.translateBy(x: c.c.x, y: c.c.y); x.rotate(by: c.rot)
            x.clip(to: CGRect(x: -c.w / 2, y: y - bh / 2, width: c.w, height: c.h))
            LayerShapes.gradient([CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.6)].compactMap { $0.converted(to: LayerColor.space, intent: .defaultIntent, options: nil) }, from: CGPoint(x: 0, y: y - bh / 2), to: CGPoint(x: 0, y: y + bh / 2), in: x)
            x.restoreGState()
        }
        x.canvasShadow(dx: 0, dy: 0, blur: f * 0.2, color: CGColor(gray: 0, alpha: 0.5))
        for (i, l) in lines.enumerated() { LayerFont.drawText(l, font: font(f), in: x, x: 0, mid: y + f * 0.1 + (Double(i) - Double(lines.count - 1) / 2) * f * 1.1, color: LayerColor.cg(s.captionColor ?? "#ffffff")) }
    }

    // MARK: Fundos

    static func background(_ page: CollagePage, _ x: CGContext) {
        let b = page.style.bg, W = page.w, H = page.h, all = CGRect(x: 0, y: 0, width: W, height: H), m = min(W, H), c1 = LayerColor.cg(b.c1), c2 = LayerColor.cg(b.c2)
        x.saveGState(); defer { x.restoreGState() }
        x.setFillColor(c1); x.fill(all); x.clip(to: all)
        switch b.kind {
        case .solid: break
        case .gradient:
            let a = b.angle * .pi / 180, l = abs(W * cos(a)) / 2 + abs(H * sin(a)) / 2
            LayerShapes.gradient([c1, c2], from: CGPoint(x: W / 2 - cos(a) * l, y: H / 2 - sin(a) * l), to: CGPoint(x: W / 2 + cos(a) * l, y: H / 2 + sin(a) * l), in: x)
        case .radial:
            if let g = CGGradient(colorsSpace: LayerColor.space, colors: [c1, c2] as CFArray, locations: nil) { x.drawRadialGradient(g, startCenter: CGPoint(x: W / 2, y: H * 0.4), startRadius: 0, endCenter: CGPoint(x: W / 2, y: H / 2), endRadius: hypot(W, H) / 1.6, options: .drawsAfterEndLocation) }
        case .paper: if let t = paper(b.c1) { x.saveGState(); x.interpolationQuality = .none; for ty in stride(from: 0, to: H, by: 512) { for tx in stride(from: 0, to: W, by: 512) { x.drawUpright(t, in: CGRect(x: tx, y: ty, width: 512, height: 512)) } }; x.restoreGState() }
        case .halftone:
            let cell = max(10, (m / 60).rounded()); x.setFillColor(c2)
            for (row, y) in stride(from: 0, to: H + cell, by: cell * 0.866).enumerated() { for px in stride(from: row % 2 == 1 ? cell / 2 : 0, to: W + cell, by: cell) {
                let d = hypot(px - W * 0.2, y - H * 0.15) / hypot(W, H), r = cell * 0.42 * max(0.15, 1 - d * 1.2)
                x.addEllipse(in: CGRect(x: px - r, y: y - r, width: 2 * r, height: 2 * r))
            } }
            x.fillPath()
        case .rays:
            x.setFillColor(c2); let c = CGPoint(x: W / 2, y: H * 0.42), R = hypot(W, H)
            for k in stride(from: 0, to: 36, by: 2) {
                let a = Double(k) / 36 * 2 * .pi, z = Double(k + 1) / 36 * 2 * .pi
                x.move(to: c); x.addLine(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R)); x.addLine(to: CGPoint(x: c.x + cos(z) * R, y: c.y + sin(z) * R)); x.closePath()
            }
            x.fillPath()
        case .stripes:
            let w = max(12, (m / 40).rounded()), R = hypot(W, H); x.setFillColor(c2); x.translateBy(x: W / 2, y: H / 2); x.rotate(by: -.pi / 4)
            for p in stride(from: -R, to: R, by: w * 2) { x.fill(CGRect(x: p, y: -R, width: w, height: R * 2)) }
        case .grid:
            let g = max(16, (m / 36).rounded()); x.setStrokeColor(c2); x.setLineWidth(max(1, m / 900))
            for p in stride(from: 0, through: W, by: g) { x.move(to: CGPoint(x: p, y: 0)); x.addLine(to: CGPoint(x: p, y: H)) }
            for p in stride(from: 0, through: H, by: g) { x.move(to: CGPoint(x: 0, y: p)); x.addLine(to: CGPoint(x: W, y: p)) }
            x.strokePath()
        case .cork:
            var r = SeededRandom(77)
            let light = LayerColor.cg("#fff0d259"), dark = LayerColor.cg("#3c1e0a40")
            for _ in 0..<Int(W * H / 900) {
                let p = CGPoint(x: r.next() * W, y: r.next() * H), s = 1 + r.next() * m / 500
                x.setFillColor(r.next() < 0.5 ? c2 : r.next() < 0.5 ? light : dark)
                let t = s * (0.5 + r.next()); x.fillEllipse(in: CGRect(x: p.x - s, y: p.y - t, width: 2 * s, height: 2 * t))
            }
        case .brick:
            x.setFillColor(c2); x.fill(all); x.setFillColor(c1)
            var r = SeededRandom(31)
            let bh = max(20, (m / 28).rounded()), bw = bh * 2.6, mort = max(2, bh * 0.09)
            for (row, y) in stride(from: 0, to: H, by: bh).enumerated() { for p in stride(from: row % 2 == 1 ? -bw / 2 : 0, to: W, by: bw) { x.setAlpha(0.86 + r.next() * 0.14); x.fill(CGRect(x: p + mort / 2, y: y + mort / 2, width: bw - mort, height: bh - mort)) } }
        case .wood:
            var r = SeededRandom(53); let pw = max(60, (W / 7).rounded())
            for p in stride(from: 0, to: W, by: pw) {
                x.setFillColor(CGColor(gray: 0, alpha: 0.04 + r.next() * 0.08)); x.fill(CGRect(x: p, y: 0, width: pw, height: H))
                x.saveGState(); x.setAlpha(0.35); x.setStrokeColor(c2); x.setLineWidth(max(1, pw / 90))
                for k in 0..<7 {
                    let gx = p + r.next() * pw; x.move(to: CGPoint(x: gx, y: 0))
                    for y in stride(from: 0, through: H, by: H / 24) { x.addLine(to: CGPoint(x: gx + sin(y / (H / 5) + Double(k)) * pw * 0.05, y: y)) }
                    x.strokePath()
                }
                x.restoreGState(); x.setFillColor(CGColor(gray: 0, alpha: 0.25)); x.fill(CGRect(x: p, y: 0, width: max(2, pw / 70), height: H))
            }
        }
    }
    private static let papers: NSCache<NSString, CGImage> = NSCache()
    private static func paper(_ c1: String) -> CGImage? {
        if let hit = papers.object(forKey: c1 as NSString) { return hit }
        guard let c = CreateImageIO.canvas(256, 256, opaque: true), let d = c.data else { return nil }
        c.setFillColor(LayerColor.cg(c1)); c.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        var r = SeededRandom(77)
        let p = d.assumingMemoryBound(to: UInt8.self)
        for y in 0..<256 { for x in 0..<256 {
            let i = y * c.bytesPerRow + x * 4, n = (r.next() - 0.5) * 18
            p[i] = UInt8(clamping: Int(Double(p[i]) + n)); p[i + 1] = UInt8(clamping: Int(Double(p[i + 1]) + n)); p[i + 2] = UInt8(clamping: Int(Double(p[i + 2]) + n * 0.9))
        } }
        c.setStrokeColor(LayerColor.cg("#6b5a3e14")); c.setLineWidth(1)
        for _ in 0..<40 {
            let a = r.next() * 256, b = r.next() * 256
            func near(_ k: Double) -> CGPoint { CGPoint(x: a + (r.next() - 0.5) * k, y: b + (r.next() - 0.5) * k) }
            c.move(to: CGPoint(x: a, y: b)); let q = near(40); c.addQuadCurve(to: near(60), control: q); c.strokePath()
        }
        guard let im = c.makeImage() else { return nil }
        papers.setObject(im, forKey: c1 as NSString); return im
    }
}

/// ZIP sem compressão (.cbz, .wastickers).
enum StoredZip {
    static func make(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), dir = Data()
        func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        for f in files {
            let name = Data(f.name.utf8), crc = Int(crc32(f.data)), at = out.count
            // Versão 2.0, nomes UTF-8, sem compressão, data fixa 1980-01-01.
            var head = le(20, 2)
            for (v, n) in [(0x0800, 2), (0, 2), (0, 2), (0x21, 2), (crc, 4), (f.data.count, 4), (f.data.count, 4), (name.count, 2), (0, 2)] { head.append(le(v, n)) }
            out.append(le(0x04034b50, 4)); out.append(head); out.append(name); out.append(f.data)
            dir.append(le(0x02014b50, 4)); dir.append(le(20, 2)); dir.append(head)
            for (v, n) in [(0, 2), (0, 2), (0, 2), (0, 4), (at, 4)] { dir.append(le(v, n)) }
            dir.append(name)
        }
        let at = out.count
        out.append(dir)
        for (v, n) in [(0x06054b50, 4), (0, 4), (files.count, 2), (files.count, 2), (dir.count, 4), (at, 4), (0, 2)] { out.append(le(v, n)) }
        return out
    }
    private static let table: [UInt32] = (0..<256).map { (i: Int) -> UInt32 in var c = UInt32(i); for _ in 0..<8 { c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1 }; return c }
    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xffffffff
        for b in d { c = table[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) }
        return ~c
    }
}
