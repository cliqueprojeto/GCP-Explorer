import SwiftUI
import UIKit

/// Alças, seleção e desenho por cima da foto; `rect` é onde a foto aparece na tela. `drawing` = painel Desenhar ativo.
struct LayersOverlay: View {
    @ObservedObject var doc: PhotoDocument
    let rect: CGRect
    var drawing: Bool
    @ObservedObject private var tools = CreateTools.shared
    @StateObject private var touch = LayerTouch()
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .topLeading) {
            LayerTouchArea(touch: touch).accessibilityHidden(true)
            Canvas { ctx, _ in paint(ctx) }.allowsHitTesting(false).accessibilityHidden(true)
            if let l = doc.selection, !l.hidden, touch.mode == nil { toolbar(l) }
        }
        .onAppear { sync() }
        .onChange(of: rect) { sync() }
        .onChange(of: drawing) { sync(); if !drawing { tools.tool = .select } }
        .onChange(of: tools.tool) { if tools.tool != .select { doc.selectedLayer = nil } }
        .sheet(isPresented: Binding(get: { tools.editing != nil }, set: { if !$0 { tools.editing = nil } })) {
            LayerTextEditor(doc: doc, id: tools.editing).themed()
        }
        .sheet(isPresented: Binding(get: { tools.badge != nil }, set: { if !$0 { tools.badge = nil } })) {
            BadgeEditor(doc: doc, id: tools.badge).themed()
        }
    }
    private func sync() { touch.doc = doc; touch.rect = rect; touch.drawing = drawing }

    private func toolbar(_ l: PhotoLayer) -> some View {
        let b = touch.outline(l).reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let width: CGFloat = 4 * 44 + 12, above = b.minY - 92
        let y = above > rect.minY + 4 ? above : min(b.maxY + 30, rect.maxY - 50)
        let x = min(max(rect.minX + 4, b.midX - width / 2), max(rect.minX + 4, rect.maxX - width - 4))
        return HStack(spacing: 0) {
            if l.kind == .text || l.kind == .balloon || l.kind == .counter { tool("Editar texto", "character.cursor.ibeam") { tools.editing = l.id } }
            else if case .badge = l.sticker { tool("Personalizar o selo", "character.cursor.ibeam") { tools.badge = l.id } }
            else { tool("Espelhar", "arrow.left.and.right.righttriangle.left.righttriangle.right") { doc.updateLayer(l.id) { $0.flipH.toggle() } } }
            tool("Duplicar", "plus.square.on.square") { doc.duplicateLayer(l.id) }.keyboardShortcut("d", modifiers: .command)
            tool("Trazer para frente", "square.3.layers.3d.top.filled") { doc.moveLayer(l.id, by: doc.state.layers.count) }
            tool("Excluir", "trash") { doc.deleteLayer(l.id) }.keyboardShortcut(.delete, modifiers: [])
        }
        .padding(.horizontal, 6).background(palette.surface, in: Capsule()).overlay(Capsule().stroke(palette.text.opacity(0.15)))
        .shadow(radius: 4, y: 2).offset(x: x, y: y)
    }
    private func tool(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 44, height: 42).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(Text(L(title)))
    }

    private func paint(_ ctx: GraphicsContext) {
        if var l = touch.draft {
            if l.kind.isEffect {
                var r = Path(l.box(in: rect.size))
                if l.round { r = Path(ellipseIn: l.box(in: rect.size)) }
                r = r.offsetBy(dx: rect.minX, dy: rect.minY)
                ctx.fill(r, with: .color(.black.opacity(0.25)))
                ctx.stroke(r, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            } else {
                l.style.shadow = false
                ctx.withCGContext { cg in
                    cg.saveGState(); cg.clip(to: rect); cg.translateBy(x: rect.minX, y: rect.minY)
                    LayerRenderer.draw([l], in: cg, size: rect.size); cg.restoreGState()
                }
            }
        }
        for g in touch.guides {
            var p = Path()
            if let x = g.x { p.move(to: CGPoint(x: rect.minX + x * rect.width, y: rect.minY)); p.addLine(to: CGPoint(x: rect.minX + x * rect.width, y: rect.maxY)) }
            if let y = g.y { p.move(to: CGPoint(x: rect.minX, y: rect.minY + y * rect.height)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + y * rect.height)) }
            ctx.stroke(p, with: .color(palette.accent), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        if let e = touch.eraser {
            let r = tools.d.eraserSize * min(rect.width, rect.height) / 2000
            let c = Path(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r))
            ctx.stroke(c, with: .color(.black), lineWidth: 3); ctx.stroke(c, with: .color(.white), lineWidth: 1.5)
        }
        guard let l = doc.selection, !l.hidden else { return }
        if !l.kind.isLine {
            let o = touch.outline(l)
            var p = Path(); p.addLines(o); p.closeSubpath()
            ctx.stroke(p, with: .color(.black.opacity(0.45)), lineWidth: 3)
            ctx.stroke(p, with: .color(palette.accent), style: StrokeStyle(lineWidth: 1.5, dash: l.locked ? [4, 4] : []))
        }
        if l.locked { return }
        let hs = touch.handles(l)
        if let r = hs.first(where: { $0.kind == .rotate }), let top = hs.first(where: { $0.kind == .topAnchor }) {
            var p = Path(); p.move(to: top.p); p.addLine(to: r.p); ctx.stroke(p, with: .color(palette.accent), lineWidth: 1.5)
        }
        for h in hs where h.kind != .topAnchor {
            let big = h.kind == .rotate || h.kind == .tail, s: CGFloat = big ? 18 : 14
            let r = CGRect(x: h.p.x - s / 2, y: h.p.y - s / 2, width: s, height: s)
            let shape = Path(ellipseIn: r)
            ctx.fill(shape, with: .color(h.kind == .tail ? .yellow : .white)); ctx.stroke(shape, with: .color(palette.accent), lineWidth: 2)
            if h.kind == .rotate { ctx.draw(Text(Image(systemName: "arrow.clockwise")).font(.system(size: 10, weight: .bold)).foregroundStyle(.black), at: h.p) }
        }
    }
}

// MARK: - Toques

@MainActor
final class LayerTouch: ObservableObject {
    enum HandleKind: Equatable { case corner(Int), edge(Int), rotate, topAnchor, end(Int), tail }
    struct Handle { let kind: HandleKind, p: CGPoint }
    struct Guide: Equatable { var x: Double?, y: Double? }
    enum Mode: Equatable { case move, handle(HandleKind), pinch, freehand, shape, erase, tap }

    weak var doc: PhotoDocument?
    var rect: CGRect = .zero
    var drawing = false
    @Published private(set) var mode: Mode?
    @Published var draft: PhotoLayer?
    @Published private(set) var guides: [Guide] = []
    @Published private(set) var eraser: CGPoint?
    private var tools: CreateTools { .shared }
    private var start = CGPoint.zero, original = PhotoLayer(), moved = false
    private var stroke: [(CGPoint, Double)] = []
    private var pinch: (d: CGFloat, a: CGFloat, c: CGPoint) = (1, 0, .zero)
    private var lastTap: (Date, UUID?)?
    private var draftTimer: Task<Void, Never>?

    // MARK: Geometria na tela

    func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: rect.minX + p.x, y: rect.minY + p.y) }
    /// Tela → fração da foto.
    func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - rect.minX) / max(1, rect.width), y: (p.y - rect.minY) / max(1, rect.height)) }
    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - rect.minX, y: p.y - rect.minY) }
    func outline(_ l: PhotoLayer) -> [CGPoint] {
        let b = l.box(in: rect.size), c = CGPoint(x: b.midX, y: b.midY)
        return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)]
            .map { screen($0.rotated(around: c, degrees: l.rotation)) }
    }
    func handles(_ l: PhotoLayer) -> [Handle] {
        if l.kind.isLine {
            return l.absolutePoints(in: rect.size).enumerated().map { Handle(kind: .end($0), p: screen(CGPoint(x: $1.x * rect.width, y: $1.y * rect.height))) }
        }
        let o = outline(l)
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var out = o.enumerated().map { Handle(kind: .corner($0), p: $1) }
        if !l.keepsAspect, !l.kind.isStroke, o[0].distance(o[1]) > 60, o[1].distance(o[2]) > 60 {
            for i in 0..<4 { out.append(Handle(kind: .edge(i), p: mid(o[i], o[(i + 1) % 4]))) }
        }
        if l.kind != .counter {
            let top = mid(o[0], o[1]), a = l.rotation * .pi / 180
            out.append(Handle(kind: .topAnchor, p: top))
            out.append(Handle(kind: .rotate, p: CGPoint(x: top.x + sin(a) * 30, y: top.y - cos(a) * 30)))
        }
        if l.kind == .balloon, l.balloon.tail {
            let b = l.box(in: rect.size), c = CGPoint(x: b.midX, y: b.midY)
            let t = CGPoint(x: c.x + l.balloon.tailX * b.width, y: c.y + l.balloon.tailY * b.height).rotated(around: c, degrees: l.rotation)
            out.append(Handle(kind: .tail, p: screen(t)))
        }
        return out
    }
    private func handle(at p: CGPoint) -> HandleKind? {
        guard let l = doc?.selection, !l.locked, !l.hidden else { return nil }
        let hs = handles(l).filter { $0.kind != .topAnchor }.map { ($0.kind, $0.p.distance(p)) }.filter { $0.1 < 24 }
        guard let best = hs.min(by: { $0.1 < $1.1 }) else { return nil }
        // Em camadas pequenas, o miolo continua servindo para mover.
        let b = l.box(in: rect.size)
        if min(b.width, b.height) < 50, best.1 > 14, l.hit(local(p), in: rect.size, tolerance: 0) { return nil }
        return best.0
    }
    private func layer(at p: CGPoint) -> PhotoLayer? {
        guard let doc else { return nil }
        if let s = doc.selection, s.hit(local(p), in: rect.size, tolerance: 6) { return s }
        return doc.state.layers.last { $0.hit(local(p), in: rect.size, tolerance: 12) }
    }
    /// Toques que não são da camada passam para o zoom/arraste da foto.
    func wants(_ p: CGPoint) -> Bool {
        guard let doc, rect.width > 1 else { return false }
        if drawing, tools.tool != .select { return rect.insetBy(dx: -30, dy: -30).contains(p) }
        if doc.selection != nil { return true }
        return layer(at: p) != nil
    }
    /// Enquanto se desenha, a pinça continua disponível para o zoom do editor.
    var sharesTouches: Bool { drawing && tools.tool != .select }
    func ignores(_ t: UITouch) -> Bool { drawing && tools.d.pencilOnly && tools.tool.isFreehand && t.type != .pencil }

    // MARK: Ciclo do gesto

    func began(_ p: CGPoint, pressure: Double) {
        guard let doc else { return }
        start = p; moved = false; draftTimer?.cancel(); draft = nil
        if drawing, tools.tool != .select {
            switch tools.tool {
            case .eraser: mode = .erase; doc.beginGesture(); erase(p)
            case .pen, .highlighter:
                mode = .freehand; stroke = [(unit(p), pressure)]; updateStroke()
            case .text, .counter: mode = .tap
            default: mode = .shape
            }
            return
        }
        if let h = handle(at: p), let l = doc.selection { original = l; mode = .handle(h); doc.beginGesture(); return }
        if let l = layer(at: p) {
            doc.selectedLayer = l.id; original = l; mode = .move; doc.beginGesture()
        } else { mode = .tap }
    }
    func changed(_ pts: [(CGPoint, Double)], shift: Bool) {
        guard let doc, let p = pts.last?.0 else { return }
        if !moved, p.distance(start) < 5, mode != .freehand, mode != .erase { return }
        moved = true
        switch mode {
        case .freehand:
            for (q, k) in pts {
                let n = unit(q)
                if let last = stroke.last, CGPoint(x: (last.0.x - n.x) * rect.width, y: (last.0.y - n.y) * rect.height).distance(.zero) < 1.2 { continue }
                stroke.append((n, k))
            }
            updateStroke()
        case .erase: for (q, _) in pts { erase(q) }
        case .shape: updateShape(p, constrain: shift)
        case .move:
            let dx = (p.x - start.x) / rect.width, dy = (p.y - start.y) / rect.height
            let (x, y, g) = snap(original.x + dx, original.y + dy)
            if g != guides { if !g.isEmpty { UISelectionFeedbackGenerator().selectionChanged() }; guides = g }
            doc.liveLayer(original.id) { $0.x = x; $0.y = y }
        case .handle(let h): drag(h, to: p, free: shift)
        case .pinch, .tap, nil: break
        }
    }
    /// Segundo dedo: vira escala e giro da camada escolhida.
    func pinchBegan(_ a: CGPoint, _ b: CGPoint) {
        guard let doc else { return }
        if drawing, tools.tool != .select { cancel(); return }
        guard let l = doc.selection, !l.locked else { return }
        doc.beginGesture(); original = l; mode = .pinch; guides = []
        pinch = (max(10, a.distance(b)), atan2(b.y - a.y, b.x - a.x), CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
    }
    func pinchChanged(_ a: CGPoint, _ b: CGPoint) {
        guard mode == .pinch, let doc else { return }
        let k = max(0.05, a.distance(b) / pinch.d), c = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let turn = Double(atan2(b.y - a.y, b.x - a.x) - pinch.a) * 180 / .pi
        doc.liveLayer(original.id) { l in
            l = original.scaled(k)
            l.x = original.x + (c.x - pinch.c.x) / rect.width; l.y = original.y + (c.y - pinch.c.y) / rect.height
            l.rotation = Self.snapAngle(original.rotation + turn)
        }
    }
    func ended(_ p: CGPoint) {
        guard let doc else { return }
        defer { mode = nil; guides = []; eraser = nil; doc.endGesture() }
        switch mode {
        case .freehand:
            guard let kind = tools.tool.kind, !stroke.isEmpty else { return }
            var l = tools.layer(kind); l.id = draft?.id ?? l.id; l.setAbsolute(Self.simplified(stroke, in: rect.size))
            doc.commit { $0.layers.append(l) }
            keepDraft()
        case .shape:
            if let l = draft, moved { doc.commit { $0.layers.append(l) }; if !l.kind.isEffect { keepDraft() } else { draft = nil }; doc.selectedLayer = nil }
        case .tap:
            if drawing, tools.tool == .text { addText(unit(p)) }
            else if drawing, tools.tool == .counter { addCounter(unit(p)) }
            else { doc.selectedLayer = nil }
        case .move where !moved:
            if let t = lastTap, t.1 == original.id, Date().timeIntervalSince(t.0) < 0.4 { edit(original); lastTap = nil } else { lastTap = (Date(), original.id) }
        default: break
        }
    }
    func cancel() {
        if mode == .move || mode == .pinch || { if case .handle = mode { return true }; return false }() { doc?.liveLayer(original.id) { $0 = original } }
        mode = nil; draft = nil; guides = []; eraser = nil; doc?.endGesture()
    }
    private func edit(_ l: PhotoLayer) {
        switch l.kind {
        case .text, .balloon, .counter: tools.editing = l.id
        case .sticker: if case .badge = l.sticker { tools.badge = l.id }
        default: break
        }
    }
    /// O rascunho fica até a foto ser redesenhada com a camada nova.
    private func keepDraft() {
        draftTimer = Task { try? await Task.sleep(for: .milliseconds(450)); if !Task.isCancelled { draft = nil } }
    }

    // MARK: Ações

    private func updateStroke() {
        guard let kind = tools.tool.kind else { return }
        var l = tools.layer(kind); l.id = draft?.id ?? l.id
        l.setAbsolute(stroke); draft = l
    }
    private func updateShape(_ p: CGPoint, constrain: Bool) {
        guard let kind = tools.tool.kind else { return }
        var l = tools.layer(kind); l.id = draft?.id ?? l.id
        var a = start, b = p
        if kind.isLine {
            // Ângulos múltiplos de 45° grudam.
            let d = b.distance(a), t = atan2(b.y - a.y, b.x - a.x), s = (t / (.pi / 4)).rounded() * (.pi / 4)
            if constrain || abs(t - s) < 0.05 { b = CGPoint(x: a.x + cos(s) * d, y: a.y + sin(s) * d) }
            l.setAbsolute([(unit(a), 1), (unit(b), 1)])
        } else {
            if constrain { let m = max(abs(b.x - a.x), abs(b.y - a.y)); b = CGPoint(x: a.x + (b.x < a.x ? -m : m), y: a.y + (b.y < a.y ? -m : m)) }
            if a.x > b.x { swap(&a.x, &b.x) }; if a.y > b.y { swap(&a.y, &b.y) }
            let u0 = unit(a), u1 = unit(b)
            l.x = (u0.x + u1.x) / 2; l.y = (u0.y + u1.y) / 2; l.w = max(0.005, u1.x - u0.x); l.h = max(0.005, u1.y - u0.y)
        }
        draft = l
    }
    private func erase(_ p: CGPoint) {
        guard let doc else { return }
        eraser = p
        let r = tools.d.eraserSize * min(rect.width, rect.height) / 2000
        let next = StrokeEraser.erase(doc.state.layers, at: local(p), radius: r, canvas: rect.size)
        if next != doc.state.layers { doc.state.layers = next }
    }
    private func addText(_ p: CGPoint) {
        var l = tools.layer(.text)
        l.x = min(0.95, max(0.05, p.x)); l.y = min(0.95, max(0.05, p.y)); l.text.string = L("Texto")
        doc?.addLayer(l); tools.editing = l.id
    }
    private func addCounter(_ p: CGPoint) {
        guard let doc else { return }
        var l = tools.layer(.counter); l.x = p.x; l.y = p.y
        let side = max(28, tools.d.shapeWidth * 7) / 1000 * min(rect.width, rect.height)
        l.w = side / rect.width; l.h = side / rect.height
        doc.commit { $0.layers.append(l) }
        tools.d.counter += 1
    }

    private func drag(_ h: HandleKind, to p: CGPoint, free: Bool) {
        guard let doc else { return }
        let o = original, b = o.box(in: rect.size), c = CGPoint(x: b.midX, y: b.midY), q = local(p)
        switch h {
        case .rotate:
            let a = Double(atan2(q.y - c.y, q.x - c.x)) * 180 / .pi + 90
            doc.liveLayer(o.id) { $0.rotation = Self.snapAngle(a) }
        case .end(let i):
            var pts = o.absolutePoints(in: rect.size)
            guard pts.indices.contains(i) else { return }
            pts[i] = unit(p)
            if pts.count == 2 {
                let f = pts[1 - i], dx = (pts[i].x - f.x) * rect.width, dy = (pts[i].y - f.y) * rect.height, d = hypot(dx, dy), t = atan2(dy, dx), s = (t / (.pi / 4)).rounded() * (.pi / 4)
                if abs(t - s) < 0.04 { pts[i] = CGPoint(x: f.x + cos(s) * d / rect.width, y: f.y + sin(s) * d / rect.height) }
            }
            doc.liveLayer(o.id) { $0.setAbsolute(pts.map { ($0, 1) }) }
        case .tail:
            let t = q.rotated(around: c, degrees: -o.rotation)
            doc.liveLayer(o.id) { $0.balloon.tailX = (t.x - c.x) / max(1, b.width); $0.balloon.tailY = (t.y - c.y) / max(1, b.height) }
        case .corner(let i):
            let v = q.rotated(around: c, degrees: -o.rotation), s = local(start).rotated(around: c, degrees: -o.rotation)
            if o.keepsAspect || free {
                // Escala em torno do centro: simples de prever com o dedo.
                doc.liveLayer(o.id) { $0 = o.scaled(max(0.03, v.distance(c) / max(4, s.distance(c)))) }
            } else {
                let left = i == 0 || i == 3, top = i < 2
                resize(o, b, dx: v.x - s.x, dy: v.y - s.y, left: left, right: !left, top: top, bottom: !top)
            }
        case .edge(let i):
            let v = q.rotated(around: c, degrees: -o.rotation), s = local(start).rotated(around: c, degrees: -o.rotation)
            resize(o, b, dx: v.x - s.x, dy: v.y - s.y, left: i == 3, right: i == 1, top: i == 0, bottom: i == 2)
        case .topAnchor: break
        }
    }
    /// O lado oposto fica parado, mesmo com a camada girada.
    private func resize(_ o: PhotoLayer, _ b: CGRect, dx: CGFloat, dy: CGFloat, left: Bool, right: Bool, top: Bool, bottom: Bool) {
        var x0 = b.minX, x1 = b.maxX, y0 = b.minY, y1 = b.maxY
        if left { x0 = min(x1 - 8, x0 + dx) }; if right { x1 = max(x0 + 8, x1 + dx) }
        if top { y0 = min(y1 - 8, y0 + dy) }; if bottom { y1 = max(y0 + 8, y1 + dy) }
        let c = CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2).rotated(around: CGPoint(x: b.midX, y: b.midY), degrees: o.rotation)
        doc?.liveLayer(o.id) { $0.x = c.x / rect.width; $0.y = c.y / rect.height; $0.w = (x1 - x0) / rect.width; $0.h = (y1 - y0) / rect.height }
    }
    static func snapAngle(_ a: Double) -> Double {
        var v = a.truncatingRemainder(dividingBy: 360)
        if v > 180 { v -= 360 } else if v <= -180 { v += 360 }
        let s = (v / 45).rounded() * 45
        return abs(v - s) < 3 ? s : (v * 10).rounded() / 10
    }
    private func snap(_ x: Double, _ y: Double) -> (Double, Double, [Guide]) {
        guard let doc else { return (x, y, []) }
        let b = original.box(in: rect.size), hw = b.width / rect.width / 2, hh = b.height / rect.height / 2, tx = 6 / rect.width, ty = 6 / rect.height
        var X = x, Y = y, g: [Guide] = []
        let others = doc.state.layers.filter { $0.id != original.id && !$0.hidden && !$0.kind.isStroke }.suffix(40)
        for t in [0.5] + others.map(\.x) where abs(x - t) < tx { X = t; g.append(Guide(x: t)); break }
        for t in [0.5] + others.map(\.y) where abs(y - t) < ty { Y = t; g.append(Guide(y: t)); break }
        if original.rotation == 0 {
            if X == x { if abs(x - hw) < tx { X = hw; g.append(Guide(x: 0.001)) } else if abs(x + hw - 1) < tx { X = 1 - hw; g.append(Guide(x: 0.999)) } }
            if Y == y { if abs(y - hh) < ty { Y = hh; g.append(Guide(y: 0.001)) } else if abs(y + hh - 1) < ty { Y = 1 - hh; g.append(Guide(y: 0.999)) } }
        }
        return (X, Y, g)
    }
    /// Menos pontos sem mudar o desenho (Ramer-Douglas-Peucker, 0,35 pt).
    static func simplified(_ s: [(CGPoint, Double)], in size: CGSize) -> [(CGPoint, Double)] {
        guard s.count > 3 else { return s }
        let p = s.map { CGPoint(x: $0.0.x * size.width, y: $0.0.y * size.height) }
        var keep = [Bool](repeating: false, count: p.count); keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            if b - a <= 1 { continue }
            var best: CGFloat = 0, at = a
            for i in (a + 1)..<b {
                let press = abs(s[i].1 - (s[a].1 + (s[b].1 - s[a].1) * Double(i - a) / Double(b - a))) * 6
                let d = p[i].distance(toSegment: p[a], p[b]) + press
                if d > best { best = d; at = i }
            }
            if best > 0.35 { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return zip(s, keep).filter(\.1).map(\.0)
    }
}

extension PhotoLayer {
    /// Escala uniforme em torno do centro, com letra e espessuras acompanhando.
    func scaled(_ k: Double) -> PhotoLayer {
        var l = self
        l.w = max(0.004, w * k); l.h = max(0.004, h * k)
        switch kind {
        case .text: l.text.size = max(6, min(900, text.size * k))
        case .balloon: l.text.size = max(4, text.size * k); l.balloon.strokeWidth = balloon.strokeWidth * k
        case .pen, .highlighter: l.lineWidth = max(0.5, lineWidth * k)
        default: break
        }
        return l
    }
}

private struct LayerTouchArea: UIViewRepresentable {
    let touch: LayerTouch
    func makeUIView(context: Context) -> LayerTouchView { LayerTouchView(touch) }
    func updateUIView(_: LayerTouchView, context: Context) {}
}

final class LayerTouchView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    private let touch: LayerTouch
    init(_ t: LayerTouch) {
        touch = t
        super.init(frame: .zero)
        backgroundColor = .clear; isMultipleTouchEnabled = true
        let g = LayerGesture(touch: t); g.delegate = self; addGestureRecognizer(g)
        let p = UIPencilInteraction(); p.delegate = self; addInteraction(p)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func point(inside p: CGPoint, with event: UIEvent?) -> Bool { touch.wants(p) }
    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { touch.sharesTouches }
    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive t: UITouch) -> Bool { !touch.ignores(t) }
    /// Dois toques no Apple Pencil alternam a borracha.
    func pencilInteractionDidTap(_: UIPencilInteraction) {
        guard touch.drawing else { return }
        let tools = CreateTools.shared
        if tools.tool == .eraser { tools.tool = .pen } else { tools.tool = .eraser }
    }
}

/// Reconhece já no primeiro toque: a camada responde na hora e o arraste da foto não disputa o gesto.
final class LayerGesture: UIGestureRecognizer {
    private let handler: LayerTouch
    private var active: [UITouch] = []
    private var pinching = false
    init(touch: LayerTouch) { handler = touch; super.init(target: nil, action: nil); cancelsTouchesInView = true }

    private func pressure(_ t: UITouch) -> Double {
        t.type == .pencil && t.maximumPossibleForce > 0 ? max(0.05, min(1, Double(t.force / t.maximumPossibleForce) * 1.6)) : 1
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches where active.count < 2 && !active.contains(t) {
            active.append(t)
            if active.count == 1 { state = .began; handler.began(t.location(in: view), pressure: pressure(t)) }
            else if !pinching { pinching = true; handler.pinchBegan(active[0].location(in: view), active[1].location(in: view)) }
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let first = active.first else { return }
        state = .changed
        if pinching {
            if active.count == 2 { handler.pinchChanged(active[0].location(in: view), active[1].location(in: view)) }
            return
        }
        guard touches.contains(first) else { return }
        let all = event.coalescedTouches(for: first) ?? [first]
        handler.changed(all.map { ($0.preciseLocation(in: view), pressure($0)) }, shift: event.modifierFlags.contains(.shift))
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        let last = active.first?.location(in: view) ?? .zero
        active.removeAll { touches.contains($0) }
        if active.isEmpty { handler.ended(last); state = .ended }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { handler.cancel(); active = []; state = .cancelled }
    override func reset() { active = []; pinching = false }
}
