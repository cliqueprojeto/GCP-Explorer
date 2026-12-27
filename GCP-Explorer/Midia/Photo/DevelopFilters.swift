import Foundation

// Filtros e emulações de filme do desktop (films.js + adjust.js). Gerado dos mesmos parâmetros;
// os nomes de filmes pertencem aos fabricantes.

struct PhotoFilter: Identifiable {
    struct Split { let lo: UInt32, hi: UInt32, amount: Double; init(_ a: UInt32, _ b: UInt32, _ c: Double) { lo = a; hi = b; amount = c } }
    struct Leak { let color: [Double], right: Bool, amount: Double; init(_ c: [Double], right: Bool, _ a: Double) { color = c; self.right = right; amount = a } }
    let id: String, name: String, group: String
    var a: [AdjustKey: Double] = [:]
    var rgb: [Double]? = nil, r: [Double]? = nil, g: [Double]? = nil, b: [Double]? = nil
    var matrix: [Double]? = nil, bw: [Double]? = nil
    var split: Split? = nil
    var mono = false, sepia = false
    var invert: String? = nil
    var halation = 0.0
    var leak: Leak? = nil
    var fx: String? = nil
    var isFilm: Bool { rgb != nil || r != nil || g != nil || b != nil || matrix != nil || bw != nil || invert != nil }
}

enum PhotoFilters {
    /// Categorias na ordem do desktop: id, nome, explicação.
    static let groups: [(id: String, name: String, hint: String)] = [
        ("essential", "Essenciais", ""),
        ("cinema", "Cinema", ""),
        ("vintage", "Vintage", ""),
        ("mono", "Monocromático", ""),
        ("film_neg", "Negativo colorido", "Cores suaves, latitude larga e pele natural."),
        ("film_slide", "Diapositivo", "Saturação alta, contraste forte e sombras densas."),
        ("film_bw", "Filme P&B", "Sensibilidade espectral e grão de cada emulsão."),
        ("film_cine", "Filme de cinema", "Halo vermelho nas luzes, tons de cinema."),
        ("instant", "Instantâneo", "Cores lavadas e pretos levantados."),
        ("lomo", "Lomo", ""),
        ("negative", "Negativo", ""),
        ("comic", "HQ", ""),
    ]
    static let table: [PhotoFilter] = build()
    private static let index: [String: PhotoFilter] = Dictionary(table.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    static func filter(_ id: String?) -> PhotoFilter? { id.flatMap { $0 == "none" ? nil : index[$0] } }
    /// (id, nome, categoria) de todos os filtros, para outros módulos.
    static let all: [(id: String, name: String, group: String)] = table.map { ($0.id, $0.name, $0.group) }
    static let comic: [PhotoFilter] = table.filter { $0.group == "comic" }

    private static func f(_ id: String, _ name: String, _ group: String, a: [AdjustKey: Double] = [:],
                          rgb: [Double]? = nil, r: [Double]? = nil, g: [Double]? = nil, b: [Double]? = nil, matrix: [Double]? = nil, bw: [Double]? = nil,
                          split: PhotoFilter.Split? = nil, mono: Bool = false, sepia: Bool = false, invert: String? = nil,
                          halation: Double = 0, leak: PhotoFilter.Leak? = nil, fx: String? = nil) -> PhotoFilter {
        PhotoFilter(id: id, name: name, group: group, a: a, rgb: rgb, r: r, g: g, b: b, matrix: matrix, bw: bw, split: split, mono: mono, sepia: sepia, invert: invert, halation: halation, leak: leak, fx: fx)
    }
    private static func build() -> [PhotoFilter] {
        var t: [PhotoFilter] = []
        t.append(f("none", "Original", "essential"))
        t.append(f("vivid", "Vívido", "essential", a: [.saturation: 28, .vibrance: 22, .contrast: 14]))
        t.append(f("luminous", "Luminoso", "essential", a: [.exposure: 10, .shadows: 30, .highlights: -18, .vibrance: 14]))
        t.append(f("warm", "Quente", "essential", a: [.temperature: 32, .vibrance: 10, .contrast: 6]))
        t.append(f("cool", "Frio", "essential", a: [.temperature: -30, .tint: -4, .contrast: 8]))
        t.append(f("cinema", "Cinema", "cinema", a: [.contrast: 22, .saturation: -12, .fade: 10, .vignette: 26], split: .init(0x1e6f8a, 0xf2a65a, 0.22)))
        t.append(f("teal", "Azul e laranja", "cinema", a: [.contrast: 16, .saturation: 8], split: .init(0x008b8b, 0xff9e4a, 0.32)))
        t.append(f("golden", "Hora dourada", "cinema", a: [.temperature: 38, .highlights: -12, .shadows: 14, .vibrance: 18], split: .init(0x6b3e1f, 0xffd27a, 0.18)))
        t.append(f("pastel", "Pastel", "vintage", a: [.contrast: -22, .saturation: -18, .fade: 26, .exposure: 8]))
        t.append(f("retro", "Retrô", "vintage", a: [.contrast: -8, .fade: 22, .temperature: 18, .grain: 28, .vignette: 22], split: .init(0x3b2f6e, 0xf6c177, 0.25)))
        t.append(f("film", "Filme", "vintage", a: [.contrast: 10, .fade: 14, .grain: 20, .saturation: -8]))
        t.append(f("drama", "Drama", "cinema", a: [.contrast: 42, .clarity: 40, .highlights: -30, .shadows: -10, .vignette: 30, .saturation: -10]))
        t.append(f("fade", "Esmaecido", "essential", a: [.fade: 40, .contrast: -14, .saturation: -14]))
        t.append(f("arctic", "Ártico", "essential", a: [.temperature: -42, .exposure: 6, .saturation: -10, .highlights: 10]))
        t.append(f("rose", "Rosé", "essential", a: [.tint: 22, .temperature: 8, .fade: 10], split: .init(0x6d2e5b, 0xffc2d1, 0.2)))
        t.append(f("mono", "Mono", "mono", a: [.contrast: 12], mono: true))
        t.append(f("noir", "Noir", "mono", a: [.contrast: 48, .clarity: 30, .vignette: 34, .blacks: -18], mono: true))
        t.append(f("silver", "Prata", "mono", a: [.contrast: -6, .fade: 16, .highlights: 12], mono: true))
        t.append(f("sepia", "Sépia", "vintage", a: [.contrast: 6, .fade: 10], sepia: true))
        t.append(f("vintage", "Vintage", "vintage", a: [.contrast: -10, .fade: 24, .grain: 24, .vignette: 30], sepia: true))
        t.append(f("portra160", "Portra 160", "film_neg", a: [.contrast: -10, .saturation: -6, .fade: 6, .temperature: 6, .grain: 8, .highlights: -8], rgb: [0, 0.03, 0.25, 0.25, 0.5, 0.51, 0.75, 0.77, 1, 0.97], r: [0, 0, 0.5, 0.52, 1, 1], b: [0, 0.02, 0.5, 0.49, 1, 0.97]))
        t.append(f("portra400", "Portra 400", "film_neg", a: [.contrast: -6, .saturation: -4, .vibrance: 6, .fade: 8, .temperature: 8, .grain: 14, .highlights: -10], rgb: [0, 0.05, 0.2, 0.21, 0.5, 0.52, 0.8, 0.81, 1, 0.96], r: [0, 0.01, 0.5, 0.53, 1, 1], g: [0, 0, 0.5, 0.505, 1, 0.99], b: [0, 0.04, 0.5, 0.48, 1, 0.94], matrix: [1.02, 0, -0.02, 0.04, 0.94, 0.02, 0, 0.04, 0.96]))
        t.append(f("portra800", "Portra 800", "film_neg", a: [.contrast: 2, .saturation: 6, .fade: 6, .temperature: 12, .grain: 24, .highlights: -8], rgb: [0, 0.04, 0.5, 0.52, 1, 0.97], r: [0, 0.02, 0.5, 0.54, 1, 1], b: [0, 0.03, 0.5, 0.47, 1, 0.93]))
        t.append(f("ektar100", "Ektar 100", "film_neg", a: [.contrast: 14, .saturation: 22, .vibrance: 12, .clarity: 8, .temperature: -2, .grain: 4], rgb: [0, 0, 0.25, 0.21, 0.5, 0.5, 0.75, 0.798, 1, 1], r: [0, 0, 0.5, 0.53, 1, 1], b: [0, 0.02, 0.5, 0.51, 1, 1], matrix: [1.06, -0.04, -0.02, -0.02, 1.03, -0.01, -0.02, -0.03, 1.05]))
        t.append(f("gold200", "Gold 200", "film_neg", a: [.temperature: 18, .saturation: 8, .contrast: 6, .fade: 6, .grain: 14], r: [0, 0.02, 0.5, 0.54, 1, 1], g: [0, 0.01, 0.5, 0.52, 1, 0.99], b: [0, 0.03, 0.5, 0.44, 1, 0.9]))
        t.append(f("colorplus200", "ColorPlus 200", "film_neg", a: [.temperature: 14, .saturation: -4, .fade: 12, .contrast: -4, .grain: 18], g: [0, 0.02, 0.5, 0.52, 1, 0.98], b: [0, 0.04, 0.5, 0.45, 1, 0.88]))
        t.append(f("ultramax400", "UltraMax 400", "film_neg", a: [.temperature: 12, .saturation: 14, .contrast: 12, .grain: 18], rgb: [0, 0, 0.25, 0.22, 0.5, 0.5, 0.75, 0.798, 1, 1], r: [0, 0.01, 0.5, 0.54, 1, 1], b: [0, 0.02, 0.5, 0.47, 1, 0.95]))
        t.append(f("superia400", "Superia 400", "film_neg", a: [.temperature: -4, .tint: -8, .saturation: 10, .contrast: 8, .grain: 16], r: [0, 0, 0.5, 0.49, 1, 1], g: [0, 0.03, 0.5, 0.52, 1, 1], b: [0, 0.05, 0.5, 0.5, 1, 0.97]))
        t.append(f("pro400h", "Pro 400H", "film_neg", a: [.fade: 14, .contrast: -12, .saturation: -8, .temperature: -6, .highlights: -14, .grain: 12], r: [0, 0.02, 0.5, 0.49, 1, 0.97], g: [0, 0.02, 0.5, 0.52, 1, 1], b: [0, 0.04, 0.5, 0.52, 1, 1]))
        t.append(f("c200", "Fujicolor C200", "film_neg", a: [.tint: -6, .temperature: -6, .fade: 10, .saturation: -4, .grain: 14], g: [0, 0.03, 0.5, 0.52, 1, 1], b: [0, 0.04, 0.5, 0.5, 1, 0.97]))
        t.append(f("agfavista", "Vista 200", "film_neg", a: [.temperature: 8, .saturation: 18, .contrast: 10, .grain: 14], rgb: [0, 0, 0.25, 0.225, 0.5, 0.5, 0.75, 0.798, 1, 1], r: [0, 0.02, 0.5, 0.55, 1, 1]))
        t.append(f("lomo800", "Color 800", "film_neg", a: [.saturation: 20, .contrast: 14, .temperature: 10, .grain: 30, .vignette: 18], rgb: [0, 0, 0.25, 0.20500000000000002, 0.5, 0.5, 0.75, 0.798, 1, 1]))
        t.append(f("kodachrome64", "Kodachrome 64", "film_slide", a: [.contrast: 22, .saturation: 18, .temperature: 6, .blacks: -12, .vignette: 8, .grain: 6], rgb: [0, 0, 0.25, 0.2, 0.5, 0.5, 0.75, 0.798, 1, 1], r: [0, 0, 0.5, 0.53, 1, 1], g: [0, 0, 0.5, 0.49, 1, 0.98], b: [0, 0.03, 0.5, 0.47, 1, 0.95], matrix: [1.08, -0.05, -0.03, -0.02, 1.02, 0, -0.02, -0.04, 1.06]))
        t.append(f("kodachrome25", "Kodachrome 25", "film_slide", a: [.contrast: 18, .saturation: 14, .temperature: 4, .blacks: -10, .grain: 3], rgb: [0, 0, 0.25, 0.21, 0.5, 0.5, 0.75, 0.798, 1, 1], r: [0, 0, 0.5, 0.52, 1, 1], b: [0, 0.02, 0.5, 0.48, 1, 0.96], matrix: [1.06, -0.04, -0.02, -0.02, 1.02, 0, -0.02, -0.03, 1.05]))
        t.append(f("ektachrome", "Ektachrome E100", "film_slide", a: [.contrast: 14, .saturation: 12, .vibrance: 8, .temperature: -8, .grain: 4], rgb: [0, 0, 0.25, 0.215, 0.5, 0.5, 0.75, 0.798, 1, 1], b: [0, 0.02, 0.5, 0.52, 1, 1]))
        t.append(f("velvia50", "Velvia 50", "film_slide", a: [.contrast: 26, .saturation: 38, .vibrance: 10, .blacks: -16, .tint: 6, .grain: 3], rgb: [0, 0, 0.25, 0.19, 0.5, 0.5, 0.75, 0.798, 1, 1], matrix: [1.06, -0.04, -0.02, -0.05, 1.1, -0.05, -0.02, -0.06, 1.08]))
        t.append(f("velvia100", "Velvia 100", "film_slide", a: [.contrast: 20, .saturation: 28, .vibrance: 8, .blacks: -12, .tint: 4, .grain: 4], rgb: [0, 0, 0.25, 0.2, 0.5, 0.5, 0.75, 0.798, 1, 1]))
        t.append(f("provia100f", "Provia 100F", "film_slide", a: [.contrast: 12, .saturation: 10, .temperature: -2, .grain: 3], rgb: [0, 0, 0.25, 0.22, 0.5, 0.5, 0.75, 0.798, 1, 1]))
        t.append(f("astia100f", "Astia 100F", "film_slide", a: [.contrast: -2, .saturation: 2, .temperature: 4, .highlights: -10, .grain: 3]))
        t.append(f("agfact", "CT Precisa 100", "film_slide", a: [.temperature: -16, .saturation: 14, .contrast: 10, .grain: 6], g: [0, 0.01, 0.5, 0.51, 1, 1], b: [0, 0.04, 0.5, 0.54, 1, 1]))
        t.append(f("trix400", "Tri-X 400", "film_bw", a: [.contrast: 26, .clarity: 14, .grain: 34, .blacks: -10], rgb: [0, 0, 0.2, 0.13, 0.5, 0.5, 0.8, 0.88, 1, 1], bw: [0.27, 0.62, 0.11]))
        t.append(f("tmax100", "T-Max 100", "film_bw", a: [.contrast: 10, .grain: 6, .sharpness: 12], bw: [0.3, 0.59, 0.11]))
        t.append(f("tmax3200", "T-Max P3200", "film_bw", a: [.contrast: 20, .grain: 52, .fade: 6], bw: [0.3, 0.6, 0.1]))
        t.append(f("hp5", "HP5 Plus 400", "film_bw", a: [.contrast: 12, .grain: 28, .fade: 4], bw: [0.28, 0.6, 0.12]))
        t.append(f("fp4", "FP4 Plus 125", "film_bw", a: [.contrast: 14, .grain: 10], bw: [0.3, 0.6, 0.1]))
        t.append(f("delta3200", "Delta 3200", "film_bw", a: [.contrast: 8, .grain: 50, .fade: 10], bw: [0.3, 0.58, 0.12]))
        t.append(f("panf50", "Pan F Plus 50", "film_bw", a: [.contrast: 30, .blacks: -16, .grain: 4, .clarity: 10], bw: [0.32, 0.58, 0.1]))
        t.append(f("xp2", "XP2 Super", "film_bw", a: [.contrast: -10, .fade: 10, .grain: 8], bw: [0.3, 0.59, 0.11]))
        t.append(f("sfx200", "SFX 200", "film_bw", a: [.contrast: 22, .grain: 18], bw: [0.75, 0.3, -0.05]))
        t.append(f("acros100", "Acros 100", "film_bw", a: [.contrast: 16, .sharpness: 14, .grain: 6], bw: [0.36, 0.56, 0.08]))
        t.append(f("retro80s", "Retro 80S", "film_bw", a: [.contrast: 28, .grain: 14], bw: [0.62, 0.4, -0.02]))
        t.append(f("cyanotype", "Cianotipia", "film_bw", a: [.contrast: 8, .fade: 6], bw: [0.3, 0.59, 0.11], split: .init(0x0b2a5c, 0xd6e6ff, 0.62)))
        t.append(f("platinum", "Platina", "film_bw", a: [.contrast: -4, .fade: 8], bw: [0.3, 0.59, 0.11], split: .init(0x3b2a1e, 0xf3e6cf, 0.4)))
        t.append(f("cinestill800t", "CineStill 800T", "film_cine", a: [.temperature: -22, .tint: 4, .contrast: 6, .saturation: 4, .fade: 6, .grain: 22], g: [0, 0.03, 0.5, 0.5, 1, 0.98], b: [0, 0.07, 0.5, 0.53, 1, 1], halation: 0.6))
        t.append(f("cinestill50d", "CineStill 50D", "film_cine", a: [.temperature: -6, .contrast: 6, .saturation: 6, .grain: 6], halation: 0.3))
        t.append(f("vision500t", "Vision3 500T", "film_cine", a: [.temperature: -14, .contrast: -4, .saturation: -10, .fade: 8, .grain: 14], split: .init(0x0f5b66, 0xf2b880, 0.18)))
        t.append(f("vision250d", "Vision3 250D", "film_cine", a: [.contrast: -6, .saturation: -4, .fade: 6, .grain: 8, .highlights: -10], split: .init(0x1d5a63, 0xf5c99a, 0.12)))
        t.append(f("eterna", "Eterna", "film_cine", a: [.saturation: -22, .contrast: -6, .fade: 6, .grain: 8], split: .init(0x1f5f5a, 0xe6d3b3, 0.14)))
        t.append(f("technicolor", "Tecnicolor", "film_cine", a: [.contrast: 12, .saturation: 6], matrix: [1.25, -0.15, -0.1, -0.12, 1.2, -0.08, -0.08, -0.15, 1.23]))
        t.append(f("technicolor2", "Tecnicolor 2 tiras", "film_cine", a: [.contrast: 10, .saturation: 10], matrix: [1, 0, 0, 0, 0.5, 0.5, 0, 0.5, 0.5]))
        t.append(f("bleachbypass", "Sem branqueamento", "film_cine", a: [.saturation: -45, .contrast: 34, .clarity: 20, .blacks: -8, .highlights: 6]))
        t.append(f("polaroid600", "Polaroid 600", "instant", a: [.fade: 18, .contrast: -8, .saturation: -6, .temperature: 6, .vignette: 14, .highlights: -12], split: .init(0x2d6f8a, 0xffe8c2, 0.22)))
        t.append(f("sx70", "SX-70", "instant", a: [.temperature: 16, .fade: 22, .saturation: -14, .contrast: -10, .vignette: 20], split: .init(0x5a3d6b, 0xffd79a, 0.2)))
        t.append(f("instax", "Instax Mini", "instant", a: [.exposure: 8, .contrast: 8, .saturation: 8, .temperature: -4, .highlights: -6, .fade: 6]))
        t.append(f("polaroidbw", "Instantâneo P&B", "instant", a: [.fade: 14, .contrast: -6], bw: [0.3, 0.59, 0.11], split: .init(0x3a3a3a, 0xf2ead8, 0.15)))
        t.append(f("lomolca", "LC-A", "lomo", a: [.saturation: 28, .contrast: 22, .vignette: 55, .temperature: 6, .grain: 12]))
        t.append(f("xpro", "Processo cruzado", "lomo", a: [.contrast: 18, .saturation: 18, .grain: 10], r: [0, 0, 0.25, 0.18, 0.75, 0.85, 1, 1], g: [0, 0, 0.25, 0.22, 0.75, 0.82, 1, 1], b: [0, 0.18, 1, 0.78]))
        t.append(f("redscale", "Redscale", "lomo", a: [.contrast: 10, .grain: 20, .vignette: 20], matrix: [0.75, 0.25, 0.05, 0.42, 0.32, 0.04, 0.1, 0.1, 0.05]))
        t.append(f("lomopurple", "LomoChrome Purple", "lomo", a: [.contrast: 10, .saturation: 14, .grain: 14], matrix: [0.8, 0.3, -0.1, 0.05, 0.25, 0.7, 0, 0.65, 0.35]))
        t.append(f("lomometropolis", "LomoChrome Metropolis", "lomo", a: [.saturation: -40, .contrast: 24, .temperature: 8, .fade: 4, .grain: 14], b: [0, 0.02, 0.5, 0.47, 1, 0.92]))
        t.append(f("lomoturquoise", "LomoChrome Turquoise", "lomo", a: [.contrast: 8, .saturation: 6, .grain: 14], matrix: [-0.09, 0.6, 0.49, 0.71, -0.35, 0.64, 0.45, 0.45, 0.1]))
        t.append(f("aerochrome", "Aerochrome", "lomo", a: [.contrast: 12, .saturation: 16], matrix: [0.1, 0.95, -0.05, 0.85, 0.1, 0.05, 0, 0.15, 0.85]))
        t.append(f("diana", "Diana F+", "lomo", a: [.vignette: 60, .saturation: 10, .contrast: 12, .fade: 10, .temperature: 10, .blur: 4, .grain: 10]))
        t.append(f("holga", "Holga 120", "lomo", a: [.vignette: 70, .contrast: 20, .saturation: 14, .fade: 6, .grain: 16]))
        t.append(f("lightleak", "Vazamento de luz", "lomo", a: [.saturation: 8, .temperature: 8, .fade: 6, .grain: 8], leak: .init([255, 120, 40], right: false, 0.75)))
        t.append(f("lightleakrose", "Vazamento rosado", "lomo", a: [.saturation: 6, .fade: 8, .grain: 8], leak: .init([255, 70, 140], right: true, 0.7)))
        t.append(f("negcolor", "Negativo colorido", "negative", invert: "color"))
        t.append(f("negbw", "Negativo P&B", "negative", invert: "bw"))
        t.append(f("solarize", "Solarização", "negative", a: [.contrast: 10], rgb: [0, 0, 0.45, 0.78, 0.7, 0.62, 1, 0.12]))
        t.append(f("comic", "Quadrinhos", "comic", a: [.saturation: 22, .contrast: 10], fx: "comic"))
        t.append(f("popart", "Pop art", "comic", a: [.saturation: 40, .contrast: 16], fx: "popart"))
        t.append(f("manga", "Mangá", "comic", a: [.contrast: 14], fx: "manga"))
        t.append(f("halftone", "Retícula", "comic", a: [.saturation: 10], fx: "halftone"))
        t.append(f("ink", "Nanquim", "comic", fx: "ink"))
        t.append(f("noirred", "Noir vermelho", "comic", a: [.contrast: 30, .clarity: 18], fx: "noirred"))
        t.append(f("cel", "Animação", "comic", a: [.saturation: 18, .clarity: 10], fx: "cel"))
        t.append(f("sketch", "Lápis", "comic", fx: "sketch"))
        t.append(f("comicretro", "HQ antiga", "comic", a: [.contrast: 8], fx: "retro"))
        t.append(f("risograph", "Risografia", "comic", fx: "risograph"))
        t.append(f("watercolor", "Aquarela", "comic", a: [.saturation: 12], fx: "watercolor"))
        t.append(f("woodcut", "Gravura", "comic", a: [.contrast: 12], fx: "woodcut"))
        t.append(f("neon", "Neon", "comic", a: [.saturation: 30], fx: "neon"))
        return t
    }
}
