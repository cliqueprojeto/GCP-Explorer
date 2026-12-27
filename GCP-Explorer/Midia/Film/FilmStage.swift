import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Prévia do filme: o próprio player pinta os quadros; por cima ficam a seleção, as guias e o desenho.
struct FilmStage: UIViewRepresentable {
    @ObservedObject var editor: FilmEditor
    let accent: Color
    var openInspector: () -> Void
    func makeUIView(context: Context) -> FilmStageView { FilmStageView(editor) }
    func updateUIView(_ v: FilmStageView, context: Context) {
        v.accent = UIColor(accent); v.openInspector = openInspector
        v.refresh()
    }
}

final class FilmStageView: UIView, UIGestureRecognizerDelegate {
    private let editor: FilmEditor
    private let screen = AVPlayerLayer(), marks = CAShapeLayer(), guides = CAShapeLayer(), ink = CAShapeLayer(), knob = CAShapeLayer(), route = CAShapeLayer(), stops = CAShapeLayer()
    private var watchers: Set<AnyCancellable> = []
    var accent = UIColor.systemBlue { didSet { marks.strokeColor = accent.cgColor; knob.fillColor = accent.cgColor; route.strokeColor = accent.cgColor; stops.strokeColor = accent.cgColor } }
    var openInspector: () -> Void = {}
    private let pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer(), turn = UIRotationGestureRecognizer()
    private enum Grab { case move(FilmOverlay, FilmKeyframe), knob(FilmOverlay, FilmKeyframe, CGFloat, CGFloat), frame(FilmClip), draw }
    private var grab: Grab?, base: (FilmOverlay, FilmKeyframe)?, baseClip: FilmClip?, points: [CGPoint] = [], fingers = 0, keys = 0

    init(_ e: FilmEditor) {
        editor = e
        super.init(frame: .zero)
        backgroundColor = .black; clipsToBounds = true
        screen.player = e.player; screen.videoGravity = .resize
        for l in [screen, ink, guides, route, stops, marks, knob] as [CALayer] { layer.addSublayer(l) }
        route.lineWidth = 2; stops.lineWidth = 1.5; stops.fillColor = UIColor.white.cgColor
        for l in [marks, guides, ink, route] { l.fillColor = nil }
        marks.lineWidth = 1.5; marks.lineDashPattern = [6, 4]
        guides.lineWidth = 1; guides.strokeColor = UIColor.systemYellow.cgColor
        ink.lineCap = .round; ink.lineJoin = .round
        knob.strokeColor = UIColor.white.cgColor; knob.lineWidth = 2
        pan.addTarget(self, action: #selector(panned)); pinch.addTarget(self, action: #selector(pinched)); turn.addTarget(self, action: #selector(turned))
        for g in [pan, pinch, turn] as [UIGestureRecognizer] { g.delegate = self; addGestureRecognizer(g) }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        e.clock.$time.receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &watchers)
        isAccessibilityElement = true; accessibilityLabel = L("Prévia do filme"); accessibilityTraits = .image
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [screen, marks, guides, ink, route, stops] as [CALayer] { l.frame = bounds }
        CATransaction.commit(); refresh()
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { g.view === self && other.view === self }

    private var now: Double { editor.clock.time }
    private func box(_ o: FilmOverlay) -> FilmBox? {
        guard now >= o.start, now <= o.end else { return nil }
        return FilmOverlayDraw.box(o, local: now - o.start, size: bounds.size)
    }
    func refresh() {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        route.path = nil; stops.path = nil
        guard let o = editor.overlay, let b = box(o), !editor.clock.playing, editor.tool == .select, bounds.width > 10 else { marks.path = nil; knob.path = nil; return }
        if b.full { marks.path = UIBezierPath(rect: bounds.insetBy(dx: 2, dy: 2)).cgPath; knob.path = nil; return }
        let c = b.corners, p = UIBezierPath()
        p.move(to: c[0]); c.dropFirst().forEach { p.addLine(to: $0) }; p.close()
        marks.path = p.cgPath
        if o.kf.count > 1 {
            // caminho da animação: um ponto por quadro-chave
            let v = o.values(at: now - o.start), W = bounds.width, H = bounds.height
            let dx = b.center.x - v.x * W, dy = b.center.y - v.y * H, line = UIBezierPath(), dots = UIBezierPath()
            for (i, k) in o.kf.enumerated() {
                let q = CGPoint(x: k.x * W + dx, y: k.y * H + dy)
                if i == 0 { line.move(to: q) } else { line.addLine(to: q) }
                dots.append(UIBezierPath(arcCenter: q, radius: 4, startAngle: 0, endAngle: .pi * 2, clockwise: true))
            }
            route.path = line.cgPath; stops.path = dots.cgPath
        }
        knob.path = o.kind == .progress ? nil : UIBezierPath(arcCenter: inside(c[2]), radius: 9, startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
    }
    private func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: min(bounds.width - 12, max(12, p.x)), y: min(bounds.height - 12, max(12, p.y))) }
    private func overlay(at p: CGPoint) -> FilmOverlay? { editor.project.overlays.reversed().first { box($0).map { !$0.full && $0.contains(p, slop: 6) } ?? false } }
    private var clipHere: FilmClip? {
        let slots = editor.slots
        return FilmProject.clipIndex(at: now, slots).map { slots[$0].clip }
    }
    /// Muda posição, tamanho ou giro; com animação ligada (ou já existente) grava no quadro-chave atual.
    private func change(_ o: FilmOverlay, _ f: @escaping (inout FilmKeyframe) -> Void) {
        let local = now - o.start, auto = editor.autoKey
        editor.edit(overlay: o.id, live: true) { $0.transform(at: local, auto: auto, f) }
        refresh()
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard editor.tool != .draw else { return }
        if editor.tool == .select, let o = overlay(at: g.location(in: self)) {
            if editor.selection == [o.id] { openInspector() } else { editor.select(o.id) }
        } else if editor.overlay != nil { editor.selection = [] } else if let c = clipHere { editor.select(c.id) }
        refresh()
    }
    private func begin() { if fingers == 0 { editor.pause(); keys = editor.overlay?.kf.count ?? 0 }; fingers += 1 }
    private func finish(_ ok: Bool) {
        fingers = max(0, fingers - 1)
        guard fingers == 0 else { return }
        base = nil; baseClip = nil; guides.path = nil
        ok ? editor.endLive() : editor.cancelLive()
        if ok, let o = editor.overlay, o.kf.count > keys { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        refresh()
    }
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self), d = g.translation(in: self), W = max(1, bounds.width), H = max(1, bounds.height)
        switch g.state {
        case .began:
            let from = CGPoint(x: p.x - d.x, y: p.y - d.y)
            grab = nil
            if editor.tool == .draw { grab = .draw; points = [from, p] }
            else if editor.tool == .frame { if let c = clipHere { grab = .frame(c) } }
            else if let o = editor.overlay, let b = box(o), !b.full, o.kind != .progress, hypot(inside(b.corners[2]).x - from.x, inside(b.corners[2]).y - from.y) < 26 {
                grab = .knob(o, o.values(at: now - o.start), hypot(from.x - b.center.x, from.y - b.center.y), atan2(from.y - b.center.y, from.x - b.center.x))
            } else if let o = editor.overlay.flatMap({ o in box(o).map { !$0.full && $0.contains(from, slop: 14) } == true ? o : nil }) ?? overlay(at: from) {
                if editor.selection != [o.id] { editor.selection = [o.id] }
                grab = .move(o, o.values(at: now - o.start))
            }
            if grab != nil { begin() }
        case .changed:
            switch grab {
            case .draw: points.append(p); drawInk()
            case .frame(let c) where pinch.state != .changed: editor.edit(clip: c.id, live: true) { $0.panX = c.panX + d.x / W; $0.panY = c.panY + d.y / H; $0.follow = false }
            case .frame(let c): editor.edit(clip: c.id, live: true) { $0.panX = c.panX + d.x / W; $0.panY = c.panY + d.y / H }
            case .move(let o, let k):
                var x = k.x + d.x / W, y = k.y + d.y / H
                let path = UIBezierPath()
                if abs(x - 0.5) < 0.012 { x = 0.5; path.move(to: CGPoint(x: W / 2, y: 0)); path.addLine(to: CGPoint(x: W / 2, y: H)) }
                if abs(y - 0.5) < 0.012 { y = 0.5; path.move(to: CGPoint(x: 0, y: H / 2)); path.addLine(to: CGPoint(x: W, y: H / 2)) }
                guides.path = path.cgPath
                change(o) { $0.x = x; $0.y = y }
            case .knob(let o, let k, let r, let a):
                guard let b = box(o) else { break }
                let s = max(0.05, min(20, k.scale * Double(hypot(p.x - b.center.x, p.y - b.center.y) / max(4, r))))
                var rot = k.rot + Double((atan2(p.y - b.center.y, p.x - b.center.x) - a) * 180 / .pi)
                rot = remainder(rot, 360)
                for q in stride(from: -180.0, through: 180, by: 45) where abs(rot - q) < 3 { rot = q }
                change(o) { $0.scale = s; $0.rot = rot }
            case nil: break
            }
        case .ended, .cancelled, .failed:
            guard let mine = grab else { return }
            grab = nil
            if case .draw = mine { finishDrawing(g.state == .ended) }
            finish(g.state == .ended)
        default: break
        }
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard editor.tool != .draw else { return }
        switch g.state {
        case .began:
            if editor.tool == .frame { baseClip = clipHere } else if let o = editor.overlay ?? overlay(at: g.location(in: self)) { editor.selection = [o.id]; base = base ?? (o, o.values(at: now - o.start)) }
            begin()
        case .changed:
            if let c = baseClip { editor.edit(clip: c.id, live: true) { $0.zoom = min(4, max(0.2, c.zoom * g.scale)) } }
            else if let (o, k) = base { change(o) { $0.scale = min(20, max(0.05, k.scale * g.scale)) } }
        case .ended, .cancelled, .failed: finish(g.state == .ended)
        default: break
        }
    }
    @objc private func turned(_ g: UIRotationGestureRecognizer) {
        guard editor.tool == .select else { return }
        switch g.state {
        case .began: if let o = editor.overlay { base = base ?? (o, o.values(at: now - o.start)) }; begin()
        case .changed: if let (o, k) = base { change(o) { $0.rot = k.rot + Double(g.rotation) * 180 / Double.pi } }
        case .ended, .cancelled, .failed: finish(g.state == .ended)
        default: break
        }
    }
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === turn { return editor.tool == .select && editor.overlay != nil }
        return true
    }

    private func drawInk() {
        let b = editor.brush, p = UIBezierPath()
        p.move(to: points[0]); points.dropFirst().forEach { p.addLine(to: $0) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ink.strokeColor = UIColor(Color(css: b.color)).withAlphaComponent(b.marker ? 0.4 : 1).cgColor
        ink.lineWidth = b.width * min(bounds.width, bounds.height) * (b.marker ? 3.2 : 1); ink.lineCap = b.marker ? .butt : .round
        ink.path = p.cgPath
        CATransaction.commit()
    }
    private func finishDrawing(_ ok: Bool) {
        ink.path = nil
        // tira pontos quase repetidos
        var kept: [CGPoint] = []
        for p in points { if let l = kept.last, hypot(p.x - l.x, p.y - l.y) < 2.5 { continue }; kept.append(p) }
        points = []
        guard ok, kept.count > 1 else { return }
        let W = bounds.width, H = bounds.height, b = editor.brush
        var o = FilmCatalog.make(.draw)
        o.points = kept.flatMap { [(Double($0.x / W) * 1e4).rounded() / 1e4, (Double($0.y / H) * 1e4).rounded() / 1e4] }
        o.color = b.color; o.width = b.width; o.marker = b.marker
        o.start = now; o.len = max(1, min(4, editor.total - now))
        editor.commit { $0.overlays.append(o) }
    }
}
