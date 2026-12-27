import SwiftUI
import UIKit

/// Palco: pinça e dois dedos movem a vista; um dedo faz o que a ferramenta pede.
struct EditorCanvas: View {
    @ObservedObject var session: EditorSession
    @Environment(\.palette) private var palette
    @State private var stroke: [CGPoint] = []
    @State private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            let rect = imageRect(geo.size)
            ZStack(alignment: .topLeading) {
                palette.deep
                Checkerboard().frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY).opacity(session.s.edits.contains { $0.on && $0.kind == .alpha } ? 1 : 0)
                if let i = session.comparing ? session.original : session.image { picture(i, rect) }
                if session.split, !session.comparing, let o = session.original {
                    picture(o, rect).mask(alignment: .topLeading) { Rectangle().frame(width: max(0, rect.minX + rect.width * session.splitAt), height: geo.size.height) }
                }
                if let v = session.overlay, !session.comparing { picture(v, rect).allowsHitTesting(false) }
                strokePreview(rect)
                CanvasTouch(session: session, rect: rect, stroke: $stroke)
                if !session.comparing { tools(rect, geo.size) }
                if session.split { splitter(rect, geo.size) }
                if session.image == nil { state.frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .clipped()
            .contentShape(Rectangle())
            .coordinateSpace(name: "palco")
            .simultaneousGesture(session.tool?.creates == true ? MagnifyGesture()
                .onChanged { v in session.zoom = max(1, min(16, session.zoom * v.magnification / pinch)); pinch = v.magnification }
                .onEnded { _ in pinch = 1; if session.zoom <= 1.01 { session.pan = .zero }; session.refresh() } : nil)
            .onChange(of: geo.size, initial: true) { _, v in session.fitted = v; session.refresh() }
        }
        .accessibilityElement(children: .contain)
    }
    private func imageRect(_ size: CGSize) -> CGRect {
        let s = session.stageSize, pad: CGFloat = 12
        let k = max(0.0001, min((size.width - 2 * pad) / max(1, s.width), (size.height - 2 * pad) / max(1, s.height))) * session.zoom
        let w = max(1, s.width * k), h = max(1, s.height * k)
        return CGRect(x: (size.width - w) / 2 + session.pan.width, y: (size.height - h) / 2 + session.pan.height, width: w, height: h)
    }
    private func picture(_ i: CGImage, _ r: CGRect) -> some View {
        Image(decorative: i, scale: 1).resizable().interpolation(session.zoom > 4 ? .none : .high).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
    }
    @ViewBuilder private var state: some View {
        if let f = session.failure {
            ContentUnavailableView { Label("Não foi possível abrir a foto", systemImage: "exclamationmark.triangle") } description: { Text(f) } actions: { Button("Tentar de novo") { session.refresh() }.buttonStyle(.gcp) }
        } else { ProgressView() }
    }
    @ViewBuilder private func strokePreview(_ r: CGRect) -> some View {
        if !stroke.isEmpty {
            if session.mode == .select, session.selectTool == .box, let a = stroke.first, let b = stroke.last {
                Path { $0.addRect(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))) }.stroke(palette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            } else {
                Path { p in p.addLines(stroke.count == 1 ? [stroke[0], stroke[0]] : stroke) }
                    .stroke(session.erasing ? Color.white.opacity(0.45) : palette.accent.opacity(0.45), style: StrokeStyle(lineWidth: max(2, session.brushSize * r.width), lineCap: .round, lineJoin: .round))
            }
        }
    }
    @ViewBuilder private func tools(_ r: CGRect, _ size: CGSize) -> some View {
        switch session.tool {
        case .crop: CropOverlay(session: session, rect: r)
        case .draw, .stickers, .layers: LayersOverlay(doc: session.doc, rect: r, drawing: session.tool == .draw)
        case .comic: LayersOverlay(doc: session.doc, rect: r, drawing: false)
        case .vignette: VignetteHandle(session: session, rect: r)
        case .adjust:
            if case .view = session.mode, let m = session.s.masks.first(where: { $0.id == session.maskID }) {
                ForEach(m.parts.filter { $0.kind == .linear || $0.kind == .radial }) { MaskHandles(session: session, mask: m.id, part: $0, rect: r) }
            }
        default: EmptyView()
        }
    }
    private func splitter(_ r: CGRect, _ size: CGSize) -> some View {
        let x = r.minX + r.width * session.splitAt
        return ZStack {
            Rectangle().fill(.white).frame(width: 2, height: max(1, min(r.height, size.height)))
            Image(systemName: "arrow.left.and.right.circle.fill").font(.title).foregroundStyle(.white, palette.accent)
        }
        .frame(width: 44, height: max(1, min(r.height, size.height)))
        .contentShape(Rectangle())
        .position(x: x, y: min(max(r.midY, 0), size.height))
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("palco")).onChanged { session.splitAt = min(1, max(0, ($0.location.x - r.minX) / r.width)) })
        .accessibilityLabel(Text("Antes e depois"))
        .accessibilityValue(Text(verbatim: "\(Int(session.splitAt * 100))%"))
        .accessibilityAdjustableAction { session.splitAt = min(1, max(0, session.splitAt + ($0 == .increment ? 0.1 : -0.1))) }
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { c, s in
            c.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white))
            let n: CGFloat = 10
            var p = Path()
            for y in 0..<Int(min(400, s.height / n) + 1) { for x in 0..<Int(min(400, s.width / n) + 1) where (x + y) % 2 == 0 { p.addRect(CGRect(x: CGFloat(x) * n, y: CGFloat(y) * n, width: n, height: n)) } }
            c.fill(p, with: .color(Color(white: 0.82)))
        }.accessibilityHidden(true)
    }
}

/// Gestos em UIKit: separa um dedo (ferramenta) de dois (vista).
private struct CanvasTouch: UIViewRepresentable {
    @ObservedObject var session: EditorSession
    let rect: CGRect
    @Binding var stroke: [CGPoint]
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let v = UIView(), c = context.coordinator
        v.backgroundColor = .clear; v.isMultipleTouchEnabled = true
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch)), two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.two)), one = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.one))
        two.minimumNumberOfTouches = 2; two.maximumNumberOfTouches = 2; two.allowedScrollTypesMask = .all
        one.maximumNumberOfTouches = 1
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap)), single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.single)), hold = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.hold))
        double.numberOfTapsRequired = 2; hold.minimumPressDuration = 0.25
        single.delegate = c; double.delegate = c
        c.double = double
        for g in [pinch, two, one, double, single, hold] { g.delegate = c; v.addGestureRecognizer(g) }
        v.isAccessibilityElement = true
        v.accessibilityTraits = .image
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.host = self; v.accessibilityLabel = session.doc.name }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var host: CanvasTouch
        weak var double: UIGestureRecognizer?
        private var last = CGPoint.zero
        init(_ h: CanvasTouch) { host = h }
        private var s: EditorSession { host.session }
        private func norm(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - host.rect.minX) / host.rect.width, y: (p.y - host.rect.minY) / host.rect.height) }
        private var painting: Bool {
            switch s.mode {
            case .maskBrush, .retouch: true
            case .select: s.selectTool == .brush || s.selectTool == .box
            default: false
            }
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool {
            (g is UIPinchGestureRecognizer && o is UIPanGestureRecognizer) || (g is UIPanGestureRecognizer && o is UIPinchGestureRecognizer)
        }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g is UILongPressGestureRecognizer || g === double { return s.mode == .view }
            return true
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            if g.state == .began { host.stroke = [] }
            if g.state == .changed, let v = g.view {
                let z = max(0.5, min(24, s.zoom * g.scale)), k = z / s.zoom, c = g.location(in: v), mid = CGPoint(x: v.bounds.midX + s.pan.width, y: v.bounds.midY + s.pan.height)
                s.pan.width += (c.x - mid.x) * (1 - k); s.pan.height += (c.y - mid.y) * (1 - k)
                s.zoom = z; g.scale = 1
            }
            if g.state == .ended || g.state == .cancelled { settle() }
        }
        @objc func two(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view); g.setTranslation(.zero, in: g.view)
            if g.state == .changed { s.pan.width += t.x; s.pan.height += t.y }
            if g.state == .ended { settle() }
        }
        private func settle() {
            withAnimation(.snappy(duration: 0.2)) { if s.zoom <= 1.02 { s.zoom = 1; s.pan = .zero } }
            s.refresh()
        }
        @objc func one(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: g.view)
            guard painting else {
                let t = g.translation(in: g.view); g.setTranslation(.zero, in: g.view)
                if g.state == .changed, s.zoom > 1 { s.pan.width += t.x; s.pan.height += t.y }
                return
            }
            switch g.state {
            case .began: let t = g.translation(in: g.view); host.stroke = [CGPoint(x: p.x - t.x, y: p.y - t.y), p]
            case .changed: if !host.stroke.isEmpty { host.stroke.append(p) }
            case .ended: let v = host.stroke.map(norm); host.stroke = []; if !v.isEmpty { s.stroke(v) }
            default: host.stroke = []
            }
        }
        @objc func single(_ g: UITapGestureRecognizer) {
            let p = norm(g.location(in: g.view))
            if (0...1).contains(p.x), (0...1).contains(p.y) { s.tap(p) }
        }
        /// Alterna entre a foto inteira e 100%.
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view else { return }
            let p = g.location(in: v)
            withAnimation(.snappy(duration: 0.25)) {
                if s.zoom > 1.02 { s.zoom = 1; s.pan = .zero } else {
                    let z = max(2, min(24, s.stageSize.width / UIScreen.main.scale / max(1, host.rect.width)))
                    s.pan = CGSize(width: (p.x - v.bounds.midX) * (1 - z), height: (p.y - v.bounds.midY) * (1 - z)); s.zoom = z
                }
            }
            s.refresh()
        }
        @objc func hold(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { s.comparing = true }
            if [.ended, .cancelled, .failed].contains(g.state) { s.comparing = false }
        }
    }
}

// MARK: Alças

private struct Knob: View {
    var size: CGFloat = 22
    @Environment(\.palette) private var palette
    var body: some View { Circle().fill(.white).overlay(Circle().stroke(palette.accent, lineWidth: 3)).frame(width: size, height: size).shadow(radius: 2).frame(width: 44, height: 44).contentShape(Rectangle()) }
}

struct VignetteHandle: View {
    @ObservedObject var session: EditorSession
    let rect: CGRect
    var body: some View {
        if session.s[.vignette] != 0 {
            let v = session.s.vig ?? VignetteConfig()
            Knob().position(x: rect.midX + rect.width * v.cx / 200, y: rect.midY + rect.height * v.cy / 200)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("palco"))
                    .onChanged { g in
                        session.gesture(true)
                        var c = session.s.vig ?? VignetteConfig()
                        let x = Double((g.location.x - rect.midX) / rect.width), y = Double((g.location.y - rect.midY) / rect.height)
                        c.cx = max(-100, min(100, x * 200)); c.cy = max(-100, min(100, y * 200))
                        session.doc.state.develop.vig = c
                    }.onEnded { _ in session.gesture(false) })
                .onTapGesture(count: 2) { session.edit { var c = $0.vig ?? VignetteConfig(); c.cx = 0; c.cy = 0; $0.vig = c } }
                .accessibilityLabel(Text("Centro"))
        }
    }
}

struct MaskHandles: View {
    @ObservedObject var session: EditorSession
    let mask: UUID
    let part: MaskPart
    let rect: CGRect
    @State private var start: MaskPart?
    private func screen(_ x: Double, _ y: Double) -> CGPoint { let p = session.fromPhoto(CGPoint(x: x, y: y)); return CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + p.y * rect.height) }
    private func photo(_ p: CGPoint) -> CGPoint { session.toPhoto(CGPoint(x: (p.x - rect.minX) / rect.width, y: (p.y - rect.minY) / rect.height)) }
    private func drag(_ f: @escaping (inout MaskPart, MaskPart, CGPoint) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("palco"))
            .onChanged { g in
                if start == nil { start = part; session.gesture(true) }
                guard let s = start else { return }
                let q = photo(g.location)
                session.livePart(mask, part.id) { f(&$0, s, q) }
            }
            .onEnded { _ in start = nil; session.gesture(false); session.updateOverlay() }
    }
    private var aspect: Double { session.info.map { Double($0.size.height / $0.size.width) } ?? 1 }
    private func arm(_ s: MaskPart, _ q: CGPoint) -> (x: Double, y: Double) { (Double(q.x) - s.x0, (Double(q.y) - s.y0) * aspect) }
    /// Ponto da elipse (fração do raio) já girado, em coordenadas da foto.
    private func rim(_ u: Double, _ v: Double) -> CGPoint {
        let a = part.rot, x = u * part.x1, y = v * part.y1 * aspect
        return screen(part.x0 + x * cos(a) - y * sin(a), part.y0 + (x * sin(a) + y * cos(a)) / aspect)
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            if part.kind == .linear {
                let a = screen(part.x0, part.y0), b = screen(part.x1, part.y1)
                Path { $0.move(to: a); $0.addLine(to: b) }.stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).shadow(radius: 1).allowsHitTesting(false)
                Knob().position(a).gesture(drag { m, _, q in m.x0 = q.x; m.y0 = q.y }).accessibilityLabel(Text("Início do gradiente"))
                Knob().position(b).gesture(drag { m, _, q in m.x1 = q.x; m.y1 = q.y }).accessibilityLabel(Text("Fim do gradiente"))
                Knob(size: 14).position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    .gesture(drag { m, s, q in let dx = q.x - (s.x0 + s.x1) / 2, dy = q.y - (s.y0 + s.y1) / 2; m.x0 = s.x0 + dx; m.x1 = s.x1 + dx; m.y0 = s.y0 + dy; m.y1 = s.y1 + dy }).accessibilityLabel(Text("Mover"))
            } else {
                Path { p in for i in 0...64 { let t = Double(i) / 64 * 2 * .pi, q = rim(cos(t), sin(t)); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } } }
                    .stroke(.white, lineWidth: 1.5).shadow(radius: 1).allowsHitTesting(false)
                Knob().position(screen(part.x0, part.y0)).gesture(drag { m, _, q in m.x0 = q.x; m.y0 = q.y }).accessibilityLabel(Text("Mover"))
                Knob(size: 16).position(rim(1, 0)).gesture(drag { m, s, q in let d = arm(s, q); m.x1 = max(0.01, hypot(d.x, d.y)); m.rot = atan2(d.y, d.x) }).accessibilityLabel(Text("Largura e giro"))
                Knob(size: 16).position(rim(0, 1)).gesture(drag { m, s, q in let d = arm(s, q); m.y1 = max(0.01, hypot(d.x, d.y) / aspect) }).accessibilityLabel(Text("Altura"))
            }
        }
    }
}

struct CropOverlay: View {
    @ObservedObject var session: EditorSession
    let rect: CGRect
    @State private var start: CGRect?
    @Environment(\.palette) private var palette
    private var crop: CGRect { session.s.geometry.crop }
    private var box: CGRect { CGRect(x: rect.minX + crop.minX * rect.width, y: rect.minY + crop.minY * rect.height, width: crop.width * rect.width, height: crop.height * rect.height) }
    var body: some View {
        let b = box
        ZStack(alignment: .topLeading) {
            Path { p in p.addRect(rect); p.addRect(b) }.fill(.black.opacity(0.55), style: FillStyle(eoFill: true)).allowsHitTesting(false)
            Path { p in
                for i in 1...2 { let t = CGFloat(i) / 3
                    p.move(to: CGPoint(x: b.minX + b.width * t, y: b.minY)); p.addLine(to: CGPoint(x: b.minX + b.width * t, y: b.maxY))
                    p.move(to: CGPoint(x: b.minX, y: b.minY + b.height * t)); p.addLine(to: CGPoint(x: b.maxX, y: b.minY + b.height * t)) }
            }.stroke(.white.opacity(0.5), lineWidth: 1).allowsHitTesting(false)
            Rectangle().stroke(.white, lineWidth: 2).frame(width: max(1, b.width), height: max(1, b.height))
                .contentShape(Rectangle()).position(x: b.midX, y: b.midY).gesture(drag(0, 0)).accessibilityLabel(Text("Mover recorte"))
            ForEach(Array([(-1, -1), (1, -1), (-1, 1), (1, 1), (0, -1), (0, 1), (-1, 0), (1, 0)].enumerated()), id: \.offset) { _, h in
                Knob(size: h.0 != 0 && h.1 != 0 ? 20 : 13).position(x: b.midX + b.width / 2 * CGFloat(h.0), y: b.midY + b.height / 2 * CGFloat(h.1)).gesture(drag(h.0, h.1)).accessibilityHidden(true)
            }
        }
    }
    private func drag(_ hx: Int, _ hy: Int) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("palco"))
            .onChanged { g in
                if start == nil { start = crop; session.doc.beginGesture() }
                guard let s = start, let info = session.info else { return }
                let c = CropMath.move(s, hx, hy, dx: g.translation.width / rect.width, dy: g.translation.height / rect.height, ratio: CropMath.ratio(session.s.geometry, info.size))
                var geo = session.s.geometry
                geo.crop = c
                // Só aceita recorte sem canto vazio (foto girada ou em perspectiva).
                if geo.inside(info.size) { geo.resizeW = nil; geo.resizeH = nil; session.doc.state.develop.geometry = geo }
            }
            .onEnded { _ in start = nil; session.doc.endGesture() }
    }
}

enum CropMath {
    static let aspects: [(id: String, name: String, value: Double)] = [
        ("free", "Livre", 0), ("original", "Original", -1), ("1:1", "1:1", 1), ("4:5", "4:5", 0.8), ("5:4", "5:4", 1.25), ("4:3", "4:3", 4.0 / 3), ("3:4", "3:4", 0.75), ("3:2", "3:2", 1.5), ("2:3", "2:3", 2.0 / 3),
        ("16:9", "16:9", 16.0 / 9), ("9:16", "9:16", 9.0 / 16), ("21:9", "21:9", 21.0 / 9), ("A4", "A4", 210.0 / 297), ("A4L", "A4 deitado", 297.0 / 210), ("3x4", "Foto 3×4", 0.75), ("10x15", "Foto 10×15", 10.0 / 15), ("story", "Story", 9.0 / 16), ("cover", "Capa", 820.0 / 312),
    ]
    /// Proporção travada em unidades normalizadas (largura/altura do recorte 0–1); nil = livre.
    static func ratio(_ g: PhotoGeometry, _ s: CGSize) -> CGFloat? {
        guard let a = aspects.first(where: { $0.id == g.aspect }), a.value != 0 else { return nil }
        let f = g.frame(s)
        return CGFloat(a.value < 0 ? Double(f.width / f.height) : a.value) * f.height / f.width
    }
    static func move(_ s: CGRect, _ hx: Int, _ hy: Int, dx: CGFloat, dy: CGFloat, ratio: CGFloat?) -> CGRect {
        let least: CGFloat = 0.03
        if hx == 0, hy == 0 { return CGRect(x: min(1 - s.width, max(0, s.minX + dx)), y: min(1 - s.height, max(0, s.minY + dy)), width: s.width, height: s.height) }
        var x0 = s.minX, x1 = s.maxX, y0 = s.minY, y1 = s.maxY
        if hx < 0 { x0 = min(x1 - least, max(0, x0 + dx)) }; if hx > 0 { x1 = max(x0 + least, min(1, x1 + dx)) }
        if hy < 0 { y0 = min(y1 - least, max(0, y0 + dy)) }; if hy > 0 { y1 = max(y0 + least, min(1, y1 + dy)) }
        guard let ratio else { return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) }
        // Âncora no lado oposto; lados do meio crescem a partir do centro.
        let ax = hx < 0 ? s.maxX : hx > 0 ? s.minX : s.midX, ay = hy < 0 ? s.maxY : hy > 0 ? s.minY : s.midY
        let roomX = hx < 0 ? ax : hx > 0 ? 1 - ax : 2 * min(ax, 1 - ax), roomY = hy < 0 ? ay : hy > 0 ? 1 - ay : 2 * min(ay, 1 - ay)
        var w = hx == 0 ? (y1 - y0) * ratio : hy == 0 ? x1 - x0 : max(x1 - x0, (y1 - y0) * ratio)
        w = max(least, min(w, roomX, roomY * ratio))
        let h = w / ratio
        return CGRect(x: hx < 0 ? ax - w : hx > 0 ? ax : ax - w / 2, y: hy < 0 ? ay - h : hy > 0 ? ay : ay - h / 2, width: w, height: h)
    }
    /// Maior recorte com a proporção, centrado no atual.
    static func fit(_ g: PhotoGeometry, _ s: CGSize) -> CGRect {
        guard let r = ratio(g, s) else { return g.crop }
        let w = min(1, r), h = w / r
        return CGRect(x: min(1 - w, max(0, g.crop.midX - w / 2)), y: min(1 - h, max(0, g.crop.midY - h / 2)), width: w, height: h)
    }
}
