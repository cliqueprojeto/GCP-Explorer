import SwiftUI
import UIKit

extension Color {
    init(audioHex h: String) {
        let v = UInt32(h.dropFirst(), radix: 16) ?? 0xffb020
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Forma de onda: régua em cima (arrastar = ouvir como fita), onda no meio (arrastar = selecionar),
/// dois dedos rolam, pinça dá zoom. Embaixo, os trechos como blocos e o mapa geral.
struct AudioWaveView: View {
    @ObservedObject var s: AudioStudioSession
    @ObservedObject var player: AudioStudioPlayer
    @Environment(\.palette) private var palette
    @State private var moving: (index: Int, dx: CGFloat)?
    static let ruler: CGFloat = 26

    var body: some View {
        VStack(spacing: 6) {
            Canvas { g, size in draw(&g, size) }
                .background(palette.deep)
                .overlay { AudioWaveGestures(s: s, ruler: Self.ruler) }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .background { GeometryReader { geo in Color.clear.onAppear { resize(geo.size.width) }.onChange(of: geo.size.width) { _, w in resize(w) } } }
                .accessibilityElement()
                .accessibilityLabel(Text("Forma de onda"))
                .accessibilityValue(Text(AudioTime.precise(player.position, s.rate)))
                .accessibilityAdjustableAction { s.jump($0 == .increment ? 5 : -5) }
            clips
            overview
        }
        .onChange(of: player.position) { _, p in if player.playing { s.follow(p) } }
    }
    private func resize(_ w: CGFloat) {
        guard w > 10 else { return }
        let fitted = s.perPoint >= s.fitted * 0.999
        s.width = Double(w)
        if fitted { s.fit() } else { s.scroll(to: s.start) }
    }
    private func x(_ p: Int) -> CGFloat { CGFloat((Double(p) - s.start) / s.perPoint) }

    private func draw(_ g: inout GraphicsContext, _ size: CGSize) {
        let top = Self.ruler, h = size.height - top, doc = s.doc, n = max(1, doc.channels), lane = h / CGFloat(n)
        // Régua
        let steps: [Double] = [0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let secPerPoint = s.perPoint / doc.sampleRate, step = steps.first { $0 / secPerPoint >= 70 } ?? 3600
        var t = (s.start / doc.sampleRate / step).rounded(.down) * step
        let last = min(s.start + size.width * s.perPoint, Double(doc.frames)) / doc.sampleRate
        while t <= last {
            let px = CGFloat((t * doc.sampleRate - s.start) / s.perPoint)
            g.fill(Path(CGRect(x: px, y: top - 7, width: 1, height: 7)), with: .color(palette.dim))
            g.draw(Text(step < 1 ? AudioTime.precise(Int(t * doc.sampleRate), doc.sampleRate) : AudioTime.clock(t, cents: false)).font(.system(size: 10).monospacedDigit()).foregroundStyle(palette.dim), at: CGPoint(x: px + 3, y: 9), anchor: .leading)
            t += step
        }
        for r in doc.regions {
            let a = x(r.start), z = x(r.end), c = Color(audioHex: r.color)
            guard z > 0, a < size.width else { continue }
            g.fill(Path(CGRect(x: a, y: top, width: z - a, height: h)), with: .color(c.opacity(0.13)))
            g.fill(Path(CGRect(x: a, y: top, width: z - a, height: 4)), with: .color(c))
            g.draw(Text(r.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(c), at: CGPoint(x: max(2, a + 4), y: top + 12), anchor: .leading)
        }
        if let sel = s.selection { g.fill(Path(CGRect(x: x(sel.lowerBound), y: top, width: x(sel.upperBound) - x(sel.lowerBound), height: h)), with: .color(palette.accent.opacity(0.22))) }
        // Onda
        var paths = [Path](repeating: Path(), count: n)
        var p0 = 0
        for c in doc.clips {
            let from = p0
            p0 += c.frames
            let a = max(0, Int(x(from))), z = min(Int(size.width) + 1, Int(x(from + c.frames).rounded(.up)))
            guard z > a, let name = c.source, let map = s.peaks[name] else { continue }
            for px in a..<z {
                let f0 = Int(s.start + Double(px) * s.perPoint) - from, f1 = Int(s.start + Double(px + 1) * s.perPoint) - from
                let lo = max(0, f0), hi = min(c.frames, max(lo + 1, f1))
                guard hi > lo else { continue }
                let level = Float(c.level(at: min(c.frames - 1, (lo + hi) / 2)))
                for ch in 0..<n {
                    let (mn, mx) = map.range(ch, c.offset + lo, c.offset + hi)
                    let mid = top + lane * (CGFloat(ch) + 0.5), half = lane * 0.46
                    let y1 = mid - CGFloat(min(1, mx * level)) * half, y2 = mid - CGFloat(max(-1, mn * level)) * half
                    paths[ch].addRect(CGRect(x: CGFloat(px), y: y1, width: 1, height: max(1, y2 - y1)))
                }
            }
        }
        for ch in 0..<n {
            g.fill(Path(CGRect(x: 0, y: top + lane * (CGFloat(ch) + 0.5), width: size.width, height: 0.5)), with: .color(palette.dim.opacity(0.4)))
            g.fill(paths[ch], with: .color(palette.accent))
        }
        for j in doc.joints { let q = x(j); if q >= 0, q <= size.width { g.stroke(Path { $0.move(to: CGPoint(x: q, y: top)); $0.addLine(to: CGPoint(x: q, y: size.height)) }, with: .color(palette.text.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) } }
        for m in doc.markers {
            let q = x(m.at)
            guard q > -80, q < size.width else { continue }
            g.fill(Path(CGRect(x: q, y: top - 4, width: 1.5, height: h + 4)), with: .color(.orange))
            g.draw(Text(m.name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange), at: CGPoint(x: q + 4, y: size.height - 9), anchor: .leading)
        }
        if let sel = s.selection {
            for q in [x(sel.lowerBound), x(sel.upperBound)] {
                g.fill(Path(CGRect(x: q - 1, y: top, width: 2, height: h)), with: .color(palette.bright))
                g.fill(Path(roundedRect: CGRect(x: q - 5, y: top + h / 2 - 16, width: 10, height: 32), cornerRadius: 5), with: .color(palette.bright))
            }
        }
        let q = x(player.position)
        g.fill(Path(CGRect(x: q - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(palette.text))
        g.fill(Path { $0.move(to: CGPoint(x: q - 7, y: 0)); $0.addLine(to: CGPoint(x: q + 7, y: 0)); $0.addLine(to: CGPoint(x: q, y: 10)); $0.closeSubpath() }, with: .color(palette.text))
    }

    /// Blocos: tocar seleciona; arrastar o bloco selecionado muda a ordem.
    @ViewBuilder private var clips: some View {
        if s.doc.clips.count > 1 {
            let starts = s.doc.starts
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Array(s.doc.clips.enumerated()), id: \.element.id) { i, c in
                    let a = x(starts[i]), z = x(starts[i] + c.frames)
                    if z > 0, a < CGFloat(s.width) { block(i, c, a, z) }
                }
            }
            .frame(height: 40).clipped()
        }
    }
    private func block(_ i: Int, _ c: AudioClipItem, _ a: CGFloat, _ z: CGFloat) -> some View {
        let left = max(-4, a), right = min(CGFloat(s.width) + 4, z), on = s.selection == s.doc.range(i)
        let drag: CGFloat = moving?.index == i ? moving?.dx ?? 0 : 0
        return Text(c.name.isEmpty ? (c.source == nil ? L("Silêncio") : "\(L("Trecho")) \(i + 1)") : c.name)
            .font(.caption2).lineLimit(1).padding(.horizontal, 4)
            .frame(width: max(3, right - left - 2), height: 40)
            .foregroundStyle(on ? palette.background : palette.text)
            .background(on ? palette.accent : palette.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.text.opacity(0.2)))
            .offset(x: left + 1 + drag).zIndex(drag == 0 ? 0 : 1)
            .onTapGesture { s.selectClip(i) }
            .gesture(DragGesture(minimumDistance: 10).onChanged { moving = (i, $0.translation.width) }.onEnded { v in
                moving = nil
                let center = s.start + Double((a + z) / 2 + v.translation.width) * s.perPoint, starts = s.doc.starts
                var to = 0
                for (k, o) in s.doc.clips.enumerated() where k != i && Double(starts[k]) + Double(o.frames) / 2 < center { to += 1 }
                if to != i { s.moveClip(i, to: to) }
            })
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: Text("Mover para trás")) { if i > 0 { s.moveClip(i, to: i - 1) } }
            .accessibilityAction(named: Text("Mover para a frente")) { if i < s.doc.clips.count - 1 { s.moveClip(i, to: i + 1) } }
    }

    private var overview: some View {
        GeometryReader { geo in
            let w = geo.size.width, total = Double(max(1, s.doc.frames)), doc = s.doc, peaks = s.peaks
            let a = CGFloat(s.start / total) * w, v = min(w, CGFloat(s.width * s.perPoint / total) * w)
            ZStack(alignment: .topLeading) {
                Canvas { g, size in
                    var path = Path(), from = 0
                    let k = total / Double(size.width)
                    for c in doc.clips {
                        let z = from + c.frames
                        defer { from = z }
                        guard let n = c.source, let map = peaks[n] else { continue }
                        for px in stride(from: Int(Double(from) / k), to: Int(Double(z) / k), by: 2) {
                            let f = max(0, Int(Double(px) * k) - from)
                            let (lo, hi) = map.range(0, c.offset + f, c.offset + min(c.frames, f + Int(k * 2)))
                            let e = CGFloat(min(1, max(abs(lo), abs(hi)))) * size.height * 0.9
                            path.addRect(CGRect(x: CGFloat(px), y: (size.height - e) / 2, width: 1.5, height: max(1, e)))
                        }
                    }
                    g.fill(path, with: .color(palette.dim))
                }
                .drawingGroup()
                RoundedRectangle(cornerRadius: 4).fill(palette.accent.opacity(0.18)).overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.accent))
                    .frame(width: max(8, v)).offset(x: min(a, w - 8))
                Rectangle().fill(palette.text).frame(width: 1.5).offset(x: CGFloat(Double(player.position) / total) * w)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let at = Double(d.location.x / w) * total
                if v >= w - 1 { s.seek(Int(at)) } else { s.scroll(to: at - s.width * s.perPoint / 2) }
            })
        }
        .frame(height: 40).background(palette.deep, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

private struct AudioWaveGestures: UIViewRepresentable {
    let s: AudioStudioSession
    let ruler: CGFloat
    func makeCoordinator() -> Coordinator { Coordinator(s, ruler) }
    func updateUIView(_: UIView, context: Context) {}
    func makeUIView(context: Context) -> UIView {
        let v = UIView(), c = context.coordinator
        v.backgroundColor = .clear; v.isMultipleTouchEnabled = true
        let one = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.drag)); one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.scroll)); two.minimumNumberOfTouches = 2; two.allowedScrollTypesMask = .all
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch))
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap))
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.double)); double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        for g in [one, two, pinch, tap, double] { g.delegate = c; v.addGestureRecognizer(g) }
        return v
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let s: AudioStudioSession, ruler: CGFloat
        private enum Mode { case scrub, select(Int) }
        private var mode = Mode.scrub, last = 0.0
        init(_ s: AudioStudioSession, _ r: CGFloat) { self.s = s; ruler = r }
        private func at(_ x: CGFloat) -> Int { Int(s.start + Double(x) * s.perPoint) }

        @objc func drag(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: g.view)
            switch g.state {
            case .began:
                let o = CGPoint(x: p.x - g.translation(in: g.view).x, y: p.y - g.translation(in: g.view).y)
                if o.y < ruler { mode = .scrub } else {
                    // Perto de uma borda: ajusta a seleção; senão começa outra.
                    mode = .select(at(o.x))
                    if let r = s.selection {
                        let a = CGFloat((Double(r.lowerBound) - s.start) / s.perPoint), z = CGFloat((Double(r.upperBound) - s.start) / s.perPoint)
                        if abs(o.x - z) < 22, abs(o.x - z) <= abs(o.x - a) { mode = .select(r.lowerBound) } else if abs(o.x - a) < 22 { mode = .select(r.upperBound) }
                    }
                    if case .select(let k) = mode, k != s.selection?.lowerBound, k != s.selection?.upperBound { mode = .select(s.snap(k)) }
                }
            case .changed:
                // Rola quando o dedo encosta na borda.
                if let w = g.view?.bounds.width { if p.x > w - 14 { s.scroll(to: s.start + 12 * s.perPoint) } else if p.x < 14 { s.scroll(to: s.start - 12 * s.perPoint) } }
                switch mode {
                case .scrub: s.player.scrub(s.renderer, to: max(0, min(s.doc.frames, at(p.x))))
                case .select(let k):
                    let q = max(0, min(s.doc.frames, at(p.x)))
                    s.selection = q == k ? nil : min(k, q)..<max(k, q)
                }
            default:
                switch mode {
                case .scrub: s.player.endScrub()
                case .select(let k):
                    let q = s.snap(at(p.x))
                    s.selection = q == k ? nil : min(k, q)..<max(k, q)
                    if !s.player.playing { s.player.position = min(k, q) }
                }
            }
        }
        @objc func scroll(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            if g.state == .began { last = 0 }
            let d = abs(t.x) >= abs(t.y) || g.numberOfTouches > 0 ? Double(t.x) : Double(t.y)
            s.scroll(to: s.start - (d - last) * s.perPoint); last = d
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard g.state == .changed || g.state == .began else { return }
            s.zoom(Double(g.scale), anchor: Double(g.location(in: g.view).x)); g.scale = 1
        }
        @objc func tap(_ g: UITapGestureRecognizer) { s.selection = nil; s.seek(at(g.location(in: g.view).x)) }
        @objc func double(_: UITapGestureRecognizer) { s.selectAll() }
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { a.view === b.view && (a is UIPinchGestureRecognizer || b is UIPinchGestureRecognizer) }
    }
}
