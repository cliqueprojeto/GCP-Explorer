import CoreGraphics
import Foundation

/// Animação de uma camada: o mesmo conjunto (e as mesmas curvas) do desktop.
struct LayerAnimation: Codable, Equatable {
    var type: LayerAnimKind = .pulse
    var speed = 1.0
    /// Fração do ciclo (0…1).
    var delay = 0.0
    var period: Double { type.seconds / max(0.25, speed) }
}

/// Transformação da camada num instante do ciclo; deslocamentos em frações do tamanho dela.
struct LayerAnimState {
    var scale = 1.0, sx = 1.0, sy = 1.0
    var angle = 0.0            // radianos
    var dx = 0.0, dy = 0.0
    var alpha = 1.0
    var pivot = 0.0
    var reveal: Double?
    var hue: Double?           // graus
    var glow = false
}

enum LayerAnimKind: String, Codable, CaseIterable, Identifiable {
    case pulse, heartbeat, bounce, wiggle, swing, shake, spin, float, jelly, blink, fade, pop, zoom, slide, rise, typewriter, draw, rainbow, neon
    var id: Self { self }
    var title: String {
        switch self {
        case .pulse: "Pulsar"
        case .heartbeat: "Coração"
        case .bounce: "Quicar"
        case .wiggle: "Balançar"
        case .swing: "Pêndulo"
        case .shake: "Tremer"
        case .spin: "Girar"
        case .float: "Flutuar"
        case .jelly: "Gelatina"
        case .blink: "Piscar"
        case .fade: "Esmaecer"
        case .pop: "Surgir"
        case .zoom: "Aproximar"
        case .slide: "Deslizar"
        case .rise: "Subir"
        case .typewriter: "Máquina de escrever"
        case .draw: "Desenhar"
        case .rainbow: "Arco-íris"
        case .neon: "Neon"
        }
    }
    var seconds: Double {
        switch self {
        case .pulse, .blink: 1.2
        case .heartbeat: 1.1
        case .bounce, .jelly: 1
        case .wiggle: 0.8
        case .swing: 1.4
        case .shake: 0.6
        case .spin, .zoom, .neon: 1.6
        case .float, .fade, .pop: 2
        case .slide, .rise, .draw, .rainbow: 2.4
        case .typewriter: 3
        }
    }
    /// Sugestões primeiro, conforme o tipo da camada.
    static func ordered(for kind: PhotoLayer.Kind) -> [LayerAnimKind] {
        let first: [LayerAnimKind]
        switch kind {
        case .text, .balloon: first = [.typewriter, .pop, .slide, .rise, .neon, .rainbow, .pulse, .bounce, .wiggle, .fade]
        case .arrow, .pen, .highlighter: first = [.draw, .pulse, .shake, .float, .blink, .fade]
        case .line: first = [.draw, .pulse, .blink, .fade]
        default: first = []
        }
        return first + allCases.filter { !first.contains($0) }
    }

    func state(_ p: Double) -> LayerAnimState {
        let tau = Double.pi * 2
        func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
        func ease(_ v: Double) -> Double { 0.5 - 0.5 * cos(clamp(v) * .pi) }
        func bump(_ c: Double, _ w: Double) -> Double { max(0, 1 - abs(p - c) / w) }
        let wave = 0.5 - 0.5 * cos(p * tau)
        let inHoldOut = p < 0.3 ? p / 0.3 : p > 0.88 ? (1 - p) / 0.12 : 1
        let tailFade = p > 0.9 ? (1 - p) / 0.1 : 1
        var s = LayerAnimState()
        switch self {
        case .pulse: s.scale = 1 + 0.08 * ease(wave)
        case .heartbeat: s.scale = 1 + 0.14 * max(bump(0.12, 0.1), bump(0.34, 0.1) * 0.8)
        case .bounce:
            let q = p < 0.08 || p > 0.92 ? 0.07 : 0
            s.dy = -0.28 * abs(sin(p * .pi)); s.sx = 1 + q; s.sy = 1 - q
        case .wiggle: s.angle = 0.14 * sin(p * tau * 2)
        case .swing: s.angle = 0.22 * sin(p * tau); s.pivot = -0.5
        case .shake: s.dx = 0.05 * sin(p * tau * 4); s.dy = 0.025 * sin(p * tau * 3 + 1)
        case .spin: s.angle = p * tau
        case .float: s.dy = 0.1 * sin(p * tau); s.angle = 0.04 * sin(p * tau + 1)
        case .jelly:
            let v = sin(p * tau) * exp(-((p * 3).truncatingRemainder(dividingBy: 1)) * 0.5)
            s.sx = 1 + 0.12 * v; s.sy = 1 - 0.12 * v
        case .blink: s.alpha = p.truncatingRemainder(dividingBy: 0.5) < 0.36 ? 1 : 0.1
        case .fade: s.alpha = 0.08 + 0.92 * ease(wave)
        case .pop:
            let x = clamp(p / 0.22) - 1, back = 1 + 2.7 * x * x * x + 1.7 * x * x
            s.scale = max(0.001, p < 0.22 ? back : 1)
            s.alpha = p > 0.9 ? (1 - p) / 0.1 : clamp(p / 0.08)
        case .zoom: s.scale = p < 0.4 ? 0.3 + 0.7 * ease(p / 0.4) : 1; s.alpha = min(1, p / 0.15)
        case .slide: s.dx = -(1 - ease(p / 0.3)) * 1.2; s.alpha = inHoldOut
        case .rise: s.dy = (1 - ease(p / 0.3)) * 0.9; s.alpha = inHoldOut
        case .typewriter: s.reveal = clamp(p / 0.6); s.alpha = tailFade
        case .draw: s.reveal = ease(p / 0.5); s.alpha = tailFade
        case .rainbow: s.hue = (p * 360).rounded()
        case .neon: s.alpha = (p > 0.1 && p < 0.13) || (p > 0.5 && p < 0.52) ? 0.25 : 1; s.glow = true
        }
        return s
    }
}

enum LayerAnimator {
    static let maxSeconds = 10.0
    /// Duração do loop: o ciclo mais longo; os demais cabem nele um número inteiro de vezes.
    static func loopSeconds(_ layers: [PhotoLayer]) -> Double {
        min(maxSeconds, layers.filter(\.animated).compactMap { $0.anim?.period }.max() ?? 0)
    }
    static func state(_ layer: PhotoLayer, time: Double, loop: Double) -> LayerAnimState? {
        guard layer.animated, let a = layer.anim else { return nil }
        let period = a.period
        guard period > 0 else { return nil }
        let per = loop > 0 ? loop / max(1, (loop / period).rounded()) : period
        var p = (time / per + a.delay).truncatingRemainder(dividingBy: 1)
        if p < 0 { p += 1 }
        return a.type.state(p)
    }
}
