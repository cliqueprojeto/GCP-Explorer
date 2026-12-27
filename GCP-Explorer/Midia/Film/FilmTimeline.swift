import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Miniaturas e ondas da linha do tempo, sob demanda e com limite de memória.
@MainActor
final class FilmStrips {
    static let shared = FilmStrips()
    private let images = NSCache<NSString, UIImage>()
    private var waves: [URL: [Float]] = [:], durations: [URL: Double] = [:], pending: Set<String> = [], failed: Set<String> = []
    private var queue: [(key: String, url: URL, time: Double?)] = [], active = 0
    var onChange: (() -> Void)?
    private init() { images.countLimit = 700 }

    func thumb(_ url: URL, _ time: Double?) -> UIImage? {
        // vídeos: um quadro a cada meio segundo basta
        let q = time.map { ($0 * 2).rounded(.down) / 2 }, key = "\(url.path)#\(q ?? -1)"
        if let i = images.object(forKey: key as NSString) { return i }
        guard !pending.contains(key), !failed.contains(key) else { return nil }
        pending.insert(key); queue.append((key, url, q))
        // rolagem rápida: descarta pedidos antigos
        while queue.count > 80 { pending.remove(queue.removeFirst().key) }
        pump()
        return nil
    }
    /// Miniatura para listas (cartões de mídia e projetos).
    func load(_ url: URL, video: Bool) async -> UIImage? {
        let key = "\(url.path)#\(video ? 0.5 : -1.0)" as NSString
        if let i = images.object(forKey: key) { return i }
        guard let i = await Self.make(url, video ? 0.5 : nil) else { return nil }
        images.setObject(i, forKey: key)
        return i
    }
    private func pump() {
        while active < 3, let job = queue.popLast() {
            active += 1
            Task {
                let img = await Self.make(job.url, job.time)
                active -= 1; pending.remove(job.key)
                if let img { images.setObject(img, forKey: job.key as NSString) } else { failed.insert(job.key) }
                onChange?(); pump()
            }
        }
    }
    nonisolated private static func make(_ url: URL, _ time: Double?) async -> UIImage? {
        guard let time else { return await Task.detached { FilmPhotos.load(url, side: 200).map { UIImage(cgImage: $0) } }.value }
        guard let playable = try? await MediaCompat.playableURL(for: url) else { return nil }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: playable))
        g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: 200, height: 200)
        g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2); g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let at = CMTime(seconds: time, preferredTimescale: 600)
        if let i = try? await g.image(at: at).image { return UIImage(cgImage: i) }
        // o decodificador pode falhar na primeira chamada: tenta de novo aceitando qualquer quadro próximo
        try? await Task.sleep(for: .milliseconds(300))
        g.requestedTimeToleranceBefore = .positiveInfinity; g.requestedTimeToleranceAfter = .positiveInfinity
        return try? await UIImage(cgImage: g.image(at: at).image)
    }
    /// Onda normalizada do arquivo e a duração dela.
    func wave(_ key: URL, _ resolve: @escaping @MainActor () async throws -> URL) -> ([Float], Double)? {
        if let w = waves[key], let d = durations[key] { return (w, d) }
        let id = "wave#" + key.absoluteString
        guard !pending.contains(id), !failed.contains(id) else { return nil }
        pending.insert(id)
        Task {
            if let an = try? await FilmAnalyzer.shared.audio(resolve()) { waves[key] = an.wave; durations[key] = an.duration } else { failed.insert(id) }
            pending.remove(id); onChange?()
        }
        return nil
    }
}

struct FilmTimeline: UIViewRepresentable {
    @ObservedObject var editor: FilmEditor
    let palette: Palette
    @Binding var zoom: CGFloat
    var openTransition: () -> Void
    var openInspector: () -> Void
    func makeUIView(context: Context) -> FilmTimelineView {
        let v = FilmTimelineView(editor: editor)
        v.onZoom = { z in Task { @MainActor in zoom = z } }
        return v
    }
    func updateUIView(_ v: FilmTimelineView, context: Context) {
        v.palette = palette; v.openTransition = openTransition; v.openInspector = openInspector
        v.setZoom(zoom); v.reload()
    }
}

final class FilmTimelineView: UIScrollView, UIGestureRecognizerDelegate, UIScrollViewDelegate {
    private let editor: FilmEditor
    private let canvas = FilmTimelineCanvas()
    private let head = CAShapeLayer()
    private var watchers: Set<AnyCancellable> = []
    fileprivate var palette = AppTheme.all[0].dark
    var openTransition: () -> Void = {}, openInspector: () -> Void = {}, onZoom: (CGFloat) -> Void = { _ in }
    fileprivate var pps: CGFloat = 60
    private var asked: CGFloat = 60

    // medidas
    static let lead: CGFloat = 20, ruler: CGFloat = 30, laneH: CGFloat = 26, clipH: CGFloat = 58, audioH: CGFloat = 34, gap: CGFloat = 4
    private(set) var rows: [UUID: Int] = [:]
    private var overlayRows = 0, audioRows = 0
    fileprivate var slots: [FilmProject.Slot] = []
    private var videoY: CGFloat { Self.ruler + CGFloat(overlayRows) * (Self.laneH + Self.gap) + Self.gap }
    private var audioY: CGFloat { videoY + Self.clipH + Self.gap * 2 }

    private enum Drag {
        case head
        case trim(clip: FilmClip, start: Bool, x: CGFloat)
        case audioTrim(FilmAudio, start: Bool, x: CGFloat), audioMove(FilmAudio, x: CGFloat)
        case overlayTrim(FilmOverlay, start: Bool, x: CGFloat), overlayMove(FilmOverlay, x: CGFloat), key(FilmOverlay, Int, x: CGFloat)
        case marker(FilmMarker)
        case reorder(UUID)
    }
    private var drag: Drag?
    private var ghost: (id: UUID, x: CGFloat, index: Int)?
    private var auto: CADisplayLink?, autoSpeed: CGFloat = 0, last = CGPoint.zero
    private let pan = UIPanGestureRecognizer(), hold = UILongPressGestureRecognizer()
    private let tick = UISelectionFeedbackGenerator()

    init(editor: FilmEditor) {
        self.editor = editor
        super.init(frame: .zero)
        delegate = self
        showsHorizontalScrollIndicator = true; alwaysBounceHorizontal = true; clipsToBounds = true; contentInsetAdjustmentBehavior = .never
        canvas.host = self; canvas.isOpaque = false; canvas.contentMode = .redraw; canvas.backgroundColor = .clear
        addSubview(canvas)
        head.fillColor = UIColor.white.cgColor; head.strokeColor = UIColor.black.withAlphaComponent(0.5).cgColor; head.lineWidth = 0.5
        head.shadowOpacity = 0.4; head.shadowRadius = 2; head.shadowOffset = .zero; head.zPosition = 10
        layer.addSublayer(head)
        pan.addTarget(self, action: #selector(panned)); pan.delegate = self; pan.maximumNumberOfTouches = 1
        hold.addTarget(self, action: #selector(held)); hold.minimumPressDuration = 0.35; hold.delegate = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped)), twice = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        twice.numberOfTapsRequired = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for g in [pan, hold, tap, twice, pinch] as [UIGestureRecognizer] { addGestureRecognizer(g) }
        panGestureRecognizer.require(toFail: pan)
        editor.clock.$time.receive(on: RunLoop.main).sink { [weak self] _ in self?.moveHead(follow: true) }.store(in: &watchers)
        FilmStrips.shared.onChange = { [weak self] in self?.canvas.setNeedsDisplay() }
        accessibilityLabel = L("Linha do tempo")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }
    override func willMove(toWindow w: UIWindow?) { super.willMove(toWindow: w); if w == nil { auto?.invalidate(); auto = nil } }

    fileprivate func x(_ t: Double) -> CGFloat { Self.lead + CGFloat(t) * pps }
    private func time(_ x: CGFloat) -> Double { max(0, Double((x - Self.lead) / pps)) }
    private var total: Double { slots.last?.end ?? 0 }

    func setZoom(_ z: CGFloat) {
        guard abs(z - asked) > 0.01 else { return }
        asked = z
        if z <= 0 { fit() } else { zoom(to: z, around: x(editor.clock.time) - contentOffset.x) }
    }
    private func fit() {
        guard total > 0, bounds.width > 60 else { return }
        zoom(to: (bounds.width - Self.lead * 2 - 10) / CGFloat(total), around: 0)
        onZoom(pps)
    }
    private func zoom(to z: CGFloat, around px: CGFloat) {
        let at = time(contentOffset.x + px)
        pps = min(500, max(2, z)); asked = pps
        reload()
        contentOffset.x = min(max(0, x(at) - px), max(0, contentSize.width - bounds.width))
        moveHead(follow: false)
    }

    func reload() {
        let p = editor.project
        slots = p.layout()
        rows = [:]
        func pack(_ list: [(UUID, Double, Double)]) -> Int {
            var ends: [Double] = []
            for (id, a, b) in list.sorted(by: { $0.1 < $1.1 }) {
                if let r = ends.firstIndex(where: { $0 <= a + 1e-6 }) { rows[id] = r; ends[r] = b } else { rows[id] = ends.count; ends.append(b) }
            }
            return ends.count
        }
        overlayRows = pack(p.overlays.map { ($0.id, $0.start, $0.end) })
        audioRows = pack(p.audio.map { ($0.id, $0.start, $0.end) })
        let end = max(total, p.audio.map(\.end).max() ?? 0, p.overlays.map(\.end).max() ?? 0)
        let size = CGSize(width: max(bounds.width, x(end) + bounds.width * 0.4), height: audioY + CGFloat(max(1, audioRows)) * (Self.audioH + Self.gap) + 8)
        if contentSize != size { contentSize = size }
        canvas.setNeedsDisplay(); moveHead(follow: false); buildAccessibility()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let f = CGRect(origin: contentOffset, size: bounds.size)
        if canvas.frame != f { canvas.frame = f; canvas.setNeedsDisplay(); moveHead(follow: false) }
        bringSubviewToFront(canvas); head.zPosition = 10
    }
    private func moveHead(follow: Bool) {
        let px = x(editor.clock.time), top = contentOffset.y, h = max(bounds.height, 40)
        let path = UIBezierPath(roundedRect: CGRect(x: -7, y: 4, width: 14, height: 18), cornerRadius: 4)
        path.append(UIBezierPath(rect: CGRect(x: -1, y: 20, width: 2, height: h - 20)))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        head.path = path.cgPath; head.position = CGPoint(x: px, y: top)
        CATransaction.commit()
        guard follow, drag == nil, !isDragging, !isDecelerating, editor.clock.playing || px < contentOffset.x || px > contentOffset.x + bounds.width else { return }
        let v = px - contentOffset.x
        if v > bounds.width * 0.8 || v < 0 { setContentOffset(CGPoint(x: max(0, min(px - bounds.width * 0.2, contentSize.width - bounds.width)), y: contentOffset.y), animated: false) }
    }

    // MARK: Onde fica cada item

    fileprivate func frame(_ s: FilmProject.Slot) -> CGRect { CGRect(x: x(s.visibleStart), y: videoY, width: max(3, CGFloat(s.visibleEnd - s.visibleStart) * pps), height: Self.clipH) }
    fileprivate func frame(_ a: FilmAudio) -> CGRect { CGRect(x: x(a.start), y: audioY + CGFloat(rows[a.id] ?? 0) * (Self.audioH + Self.gap), width: max(6, CGFloat(a.length) * pps), height: Self.audioH) }
    fileprivate func frame(_ o: FilmOverlay) -> CGRect { CGRect(x: x(o.start), y: Self.ruler + Self.gap + CGFloat(rows[o.id] ?? 0) * (Self.laneH + Self.gap), width: max(6, CGFloat(o.len) * pps), height: Self.laneH) }
    private func junction(_ i: Int) -> CGRect? {
        guard i + 1 < slots.count else { return nil }
        return CGRect(x: x(slots[i].visibleEnd) - 11, y: videoY + Self.clipH / 2 - 11, width: 22, height: 22)
    }
    private enum Hit { case clip(FilmProject.Slot), audio(FilmAudio), overlay(FilmOverlay), junction(Int), marker(FilmMarker), ruler, none
        var id: UUID? { switch self { case .clip(let s): s.clip.id; case .audio(let a): a.id; case .overlay(let o): o.id; default: nil } }
    }
    private func hit(_ p: CGPoint) -> Hit {
        if p.y - contentOffset.y < Self.ruler {
            if let m = editor.project.markers.min(by: { abs(x($0.t) - p.x) < abs(x($1.t) - p.x) }), abs(x(m.t) - p.x) < 10 { return .marker(m) }
            return .ruler
        }
        for s in slots where frame(s).width > 34 { if let j = junction(s.index), j.insetBy(dx: -7, dy: -7).contains(p) { return .junction(s.index) } }
        if let s = slots.first(where: { frame($0).contains(p) }) { return .clip(s) }
        if let a = editor.project.audio.first(where: { frame($0).insetBy(dx: -2, dy: -2).contains(p) }) { return .audio(a) }
        if let o = editor.project.overlays.first(where: { frame($0).insetBy(dx: -2, dy: -2).contains(p) }) { return .overlay(o) }
        return .none
    }
    /// Quadro-chave sob o dedo.
    private func key(_ o: FilmOverlay, _ px: CGFloat) -> Int? {
        o.kf.indices.filter { abs(x(o.start + o.kf[$0].t) - px) < 12 }.min { abs(x(o.start + o.kf[$0].t) - px) < abs(x(o.start + o.kf[$1].t) - px) }
    }
    /// Alça de aparar do item selecionado sob o dedo.
    private func handle(_ p: CGPoint) -> Drag? {
        func edge(_ r: CGRect) -> Bool? {
            guard p.y > r.minY - 6, p.y < r.maxY + 6 else { return nil }
            let inside = min(18, r.width / 3)
            if p.x > r.minX - 18, p.x < r.minX + inside { return true }
            if p.x < r.maxX + 18, p.x > r.maxX - inside { return false }
            return nil
        }
        let sel = editor.selection
        for s in slots where sel.contains(s.clip.id) { if let e = edge(frame(s)) { return .trim(clip: s.clip, start: e, x: p.x) } }
        for a in editor.project.audio where sel.contains(a.id) { let r = frame(a); if let e = edge(r) { return .audioTrim(a, start: e, x: p.x) }; if r.contains(p) { return .audioMove(a, x: p.x) } }
        for o in editor.project.overlays where sel.contains(o.id) { let r = frame(o); if r.insetBy(dx: 0, dy: -6).contains(p), let k = key(o, p.x), x(o.start + o.kf[k].t) > r.minX + 14, x(o.start + o.kf[k].t) < r.maxX - 14 { return .key(o, k, x: p.x) }; if let e = edge(r) { return .overlayTrim(o, start: e, x: p.x) }; if r.contains(p) { return .overlayMove(o, x: p.x) } }
        return nil
    }

    // MARK: Gestos

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan else { return g === hold ? hit(hold.location(in: self)).id != nil : true }
        let v = pan.velocity(in: self), t = pan.translation(in: self), at = pan.location(in: self), p = CGPoint(x: at.x - t.x, y: at.y - t.y)
        guard abs(v.x) >= abs(v.y) else { return false }
        if p.y - contentOffset.y < Self.ruler {
            if case .marker(let m) = hit(p), abs(x(editor.clock.time) - p.x) > 14 { drag = .marker(m) } else { drag = .head }
            return true
        }
        drag = handle(p)
        if drag == nil, abs(p.x - x(editor.clock.time)) < 9 { drag = .head }
        return drag != nil
    }
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began: editor.pause(); tick.prepare(); last = g.location(in: self); startAuto(); move(last)
        case .changed: last = g.location(in: self); edgeScroll(last); move(last)
        case .ended: stopAuto(); drag = nil; editor.endLive(); reload()
        default: stopAuto(); drag = nil; editor.cancelLive(); reload()
        }
    }
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            editor.pause()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            switch hit(p) {
            case .clip(let s): editor.selection = [s.clip.id]; drag = .reorder(s.clip.id); ghost = (s.clip.id, p.x, s.index)
            case .audio(let a): editor.selection = [a.id]; drag = .audioMove(a, x: p.x)
            case .overlay(let o): editor.selection = [o.id]; drag = .overlayMove(o, x: p.x)
            default: return
            }
            last = p; startAuto(); reload()
        case .changed: last = p; edgeScroll(p); move(p)
        case .ended:
            stopAuto()
            if case .reorder(let id) = drag, let to = ghost?.index {
                editor.commit { pr in
                    guard let from = pr.clips.firstIndex(where: { $0.id == id }) else { return }
                    let c = pr.clips.remove(at: from)
                    pr.clips.insert(c, at: min(to, pr.clips.count))
                }
            }
            drag = nil; ghost = nil; editor.endLive(); reload()
        default: stopAuto(); drag = nil; ghost = nil; editor.cancelLive(); reload()
        }
    }
    /// Encaixe em cortes, marcadores, batidas e agulha.
    private func snap(_ t: Double, _ other: Double? = nil, ignoreHead: Bool = false) -> Double {
        var marks: [Double] = [0] + slots.flatMap { [$0.visibleStart, $0.visibleEnd] } + editor.project.markers.map(\.t)
        if !ignoreHead { marks.append(editor.clock.time) }
        let tol = Double(8 / pps)
        var best = t, d = tol
        for m in marks {
            if abs(m - t) < d { d = abs(m - t); best = m }
            if let other, abs(m - other) < d { d = abs(m - other); best = t + m - other }
        }
        return best
    }
    private func move(_ p: CGPoint) {
        guard let drag else { return }
        func dt(_ from: CGFloat) -> Double { Double((p.x - from) / pps) }
        switch drag {
        case .head: editor.seek(min(total, snap(time(p.x), ignoreHead: true)))
        case .marker(let m): let t = max(0, min(total, snap(time(p.x)))); editor.live { pr in if let i = pr.markers.firstIndex(where: { $0.id == m.id }) { pr.markers[i].t = t } }
        case .trim(let c, let start, let from):
            editor.edit(clip: c.id, live: true) { $0 = FilmProject.trimmed(c, start: start, by: dt(from)) }
        case .audioMove(let a, let from): let t = max(0, snap(a.start + dt(from), a.end + dt(from))); editor.edit(audio: a.id, live: true) { $0.start = t }
        case .audioTrim(let a, let start, let from):
            if start {
                let t = min(max(a.start - (a.duration > 0 ? a.offset : a.start), snap(a.start + dt(from)), 0), a.end - 0.2)
                editor.edit(audio: a.id, live: true) { $0.start = t; $0.offset = max(0, a.offset + t - a.start); $0.length = a.end - t }
            } else {
                let most = a.duration > 0 ? a.duration - a.offset : 36000, e = snap(a.end + dt(from))
                editor.edit(audio: a.id, live: true) { $0.length = min(most, max(0.2, e - a.start)) }
            }
        case .overlayMove(let o, let from): let t = max(0, snap(o.start + dt(from), o.end + dt(from))); editor.edit(overlay: o.id, live: true) { $0.start = t }
        case .overlayTrim(let o, let start, let from):
            if start {
                let t = min(max(0, snap(o.start + dt(from))), o.end - 0.3)
                editor.edit(overlay: o.id, live: true) { $0 = o.startingAt(t) }
            } else { let e = snap(o.end + dt(from)); editor.edit(overlay: o.id, live: true) { $0.len = max(0.3, e - o.start); $0.whole = false } }
        case .key(let o, let i, let from): let t = snap(o.start + o.kf[i].t + dt(from)) - o.start; editor.edit(overlay: o.id, live: true) { $0.moveKeyframe(i, to: t) }
        case .reorder(let id):
            let others = slots.filter { $0.clip.id != id }
            let i = others.firstIndex { p.x < frame($0).midX } ?? others.count
            if ghost?.index != i { tick.selectionChanged() }
            ghost = (id, p.x, i)
        }
        reload()
    }
    private func startAuto() {
        auto?.invalidate()
        let l = CADisplayLink(target: self, selector: #selector(autoScroll))
        l.add(to: .main, forMode: .common); auto = l
    }
    private func stopAuto() { auto?.invalidate(); auto = nil; autoSpeed = 0 }
    private func edgeScroll(_ p: CGPoint) {
        let v = p.x - contentOffset.x
        autoSpeed = v < 36 ? -(36 - v) / 4 : v > bounds.width - 36 ? (v - bounds.width + 36) / 4 : 0
    }
    @objc private func autoScroll() {
        guard autoSpeed != 0 else { return }
        let to = min(max(0, contentOffset.x + autoSpeed), max(0, contentSize.width - bounds.width)), d = to - contentOffset.x
        guard d != 0 else { return }
        contentOffset.x = to; last.x += d
        move(last)
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self), h = hit(p)
        switch h {
        case .junction(let i): editor.selection = [slots[i].clip.id]; openTransition()
        case .marker(let m): editor.seek(m.t)
        case .ruler: editor.seek(min(total, time(p.x)))
        case .none: editor.selection = []; editor.seek(min(total, time(p.x)))
        default:
            guard let id = h.id else { return }
            if case .overlay(let o) = h, !editor.multiple, let k = key(o, p.x) { editor.selection = [id]; editor.seek(o.start + o.kf[k].t); break }
            let again = editor.selection == [id] && !editor.multiple
            if again { editor.seek(min(total, time(p.x))) } else { editor.select(id, add: editor.multiple || g.modifierFlags.contains(.command) || g.modifierFlags.contains(.shift)) }
        }
        reload()
    }
    @objc private func doubleTapped(_ g: UITapGestureRecognizer) { if let id = hit(g.location(in: self)).id { editor.selection = [id]; openInspector(); reload() } }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { onZoom(pps); return }
        zoom(to: pps * g.scale, around: g.location(in: self).x - contentOffset.x); g.scale = 1
    }

    // MARK: Desenho

    fileprivate func draw(_ cg: CGContext, _ visible: CGRect) {
        cg.translateBy(x: -visible.minX, y: -visible.minY)
        let sel = editor.selection, accent = UIColor(palette.accent), text = UIColor(palette.text)
        UIColor(palette.deep).setFill(); cg.fill(visible)
        let area = visible.insetBy(dx: -20, dy: 0)
        for o in editor.project.overlays { let r = frame(o); if r.intersects(area) { overlay(cg, o, r, sel.contains(o.id), accent, visible) } }
        for s in slots where s.clip.id != ghost?.id { let r = frame(s); if r.intersects(area) { clip(cg, s, r, sel.contains(s.clip.id), accent, visible) } }
        for s in slots { if frame(s).width > 34, let j = junction(s.index), j.intersects(area) { junction(cg, s, j, accent) } }
        for a in editor.project.audio { let r = frame(a); if r.intersects(area) { audio(cg, a, r, sel.contains(a.id), accent, visible) } }
        if let g = ghost, let s = slots.first(where: { $0.clip.id == g.id }) {
            let others = slots.filter { $0.clip.id != g.id }, at = g.index < others.count ? frame(others[g.index]).minX : (others.last.map { frame($0).maxX } ?? Self.lead)
            accent.setFill(); cg.fill(CGRect(x: at - 2, y: videoY - 4, width: 4, height: Self.clipH + 8))
            cg.saveGState(); cg.setAlpha(0.85)
            clip(cg, s, CGRect(x: g.x - 45, y: videoY - 8, width: 90, height: Self.clipH), true, accent, visible); cg.restoreGState()
        }
        // régua fixa em cima
        let top = visible.minY
        UIColor(palette.panel).setFill(); cg.fill(CGRect(x: visible.minX, y: top, width: visible.width, height: Self.ruler))
        let steps: [Double] = [1.0 / 30, 1.0 / 6, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800], step = steps.first { CGFloat($0) * pps >= 56 } ?? 3600
        var t = (time(visible.minX) / step).rounded(.down) * step
        let attr: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: UIColor(palette.dim)]
        UIColor(palette.dim).withAlphaComponent(0.6).setFill()
        while x(t) < visible.maxX {
            cg.fill(CGRect(x: x(t), y: top + Self.ruler - 8, width: 1, height: 8))
            for k in 1..<4 { cg.fill(CGRect(x: x(t + step * Double(k) / 4), y: top + Self.ruler - 4, width: 0.5, height: 4)) }
            let label = step < 0.5 ? FilmMath.timecode(t).suffix(5).description : FilmMath.time(t, decimals: step < 1 ? 1 : 0)
            (label as NSString).draw(at: CGPoint(x: x(t) + 3, y: top + 3), withAttributes: attr)
            t += step
        }
        for m in editor.project.markers where x(m.t) > visible.minX - 10 && x(m.t) < visible.maxX + 10 {
            let c = UIColor(Color(css: m.color)), px = x(m.t)
            c.setFill()
            let p = UIBezierPath(); p.move(to: CGPoint(x: px - 6, y: top + 15)); p.addLine(to: CGPoint(x: px + 6, y: top + 15)); p.addLine(to: CGPoint(x: px + 6, y: top + 23)); p.addLine(to: CGPoint(x: px, y: top + Self.ruler)); p.addLine(to: CGPoint(x: px - 6, y: top + 23)); p.close(); p.fill()
            c.withAlphaComponent(0.35).setFill(); cg.fill(CGRect(x: px - 0.5, y: top + Self.ruler, width: 1, height: visible.height))
        }
        _ = text
    }
    private func box(_ r: CGRect, _ radius: CGFloat = 6) -> UIBezierPath { UIBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0), cornerRadius: min(radius, r.width / 2)) }
    private func outline(_ cg: CGContext, _ r: CGRect, _ accent: UIColor) {
        let p = box(r); p.lineWidth = 2.5; accent.setStroke(); p.stroke()
        guard r.width > 24 else { return }
        for left in [true, false] {
            let h = CGRect(x: left ? r.minX : r.maxX - 11, y: r.minY, width: 11, height: r.height)
            accent.setFill(); UIBezierPath(roundedRect: h, byRoundingCorners: left ? [.topLeft, .bottomLeft] : [.topRight, .bottomRight], cornerRadii: CGSize(width: 6, height: 6)).fill()
            UIColor.white.setFill(); cg.fill(CGRect(x: h.midX - 1, y: h.midY - 7, width: 2, height: 14))
        }
    }
    private func label(_ s: String, _ r: CGRect, _ visible: CGRect, _ color: UIColor = .white, size: CGFloat = 11, y: CGFloat? = nil, shade: Bool = false) {
        let left = max(r.minX, visible.minX) + 14, w = r.maxX - 14 - left
        guard w > 14 else { return }
        let st = NSMutableParagraphStyle(); st.lineBreakMode = .byTruncatingTail
        let font = UIFont.systemFont(ofSize: size, weight: .semibold), at = CGRect(x: left, y: y ?? r.midY - size * 0.62, width: w, height: size * 1.4)
        let shadow = NSShadow(); shadow.shadowColor = UIColor.black.withAlphaComponent(shade ? 0.9 : 0); shadow.shadowBlurRadius = 3
        (s as NSString).draw(in: at, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: st, .shadow: shadow])
    }
    private func clip(_ cg: CGContext, _ s: FilmProject.Slot, _ r: CGRect, _ on: Bool, _ accent: UIColor, _ visible: CGRect) {
        let c = s.clip
        cg.saveGState()
        box(r).addClip()
        if c.kind == .title {
            let cols = (FilmOverlayDraw.backgrounds[c.background] ?? ["#0f1029", "#7597de"]).map { UIColor(Color(css: $0)).cgColor }
            if let g = CGGradient(colorsSpace: nil, colors: cols as CFArray, locations: nil) { cg.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY), options: []) }
            label(c.text?.text ?? "", r, visible, c.background == "white" ? .black : .white, size: 12)
        } else {
            UIColor(palette.surface).setFill(); cg.fill(r)
            if let url = editor.library.file(for: c.mediaID) {
                let w = Self.clipH * 1.3
                var px = r.minX + max(0, ((visible.minX - r.minX) / w).rounded(.down)) * w
                while px < min(r.maxX, visible.maxX) {
                    let local = Double((px - r.minX) / pps) + s.visibleStart - s.start
                    if let img = FilmStrips.shared.thumb(url, c.kind == .video ? c.sourceTime(local) : nil) {
                        let k = max(w / img.size.width, r.height / img.size.height), sz = CGSize(width: img.size.width * k, height: img.size.height * k)
                        cg.saveGState(); cg.clip(to: CGRect(x: px, y: r.minY, width: w, height: r.height))
                        img.draw(in: CGRect(x: px + (w - sz.width) / 2, y: r.midY - sz.height / 2, width: sz.width, height: sz.height)); cg.restoreGState()
                    }
                    px += w
                }
                if c.kind == .video, !c.muted {
                    UIColor.black.withAlphaComponent(0.45).setFill(); cg.fill(CGRect(x: r.minX, y: r.maxY - 16, width: r.width, height: 16))
                    let ed = editor, project = editor.project
                    if let (w, d) = FilmStrips.shared.wave(url, { try await project.clipURL(c, ed.library) }) {
                        wave(cg, w, d, CGRect(x: r.minX, y: r.maxY - 16, width: r.width, height: 15), visible, .white.withAlphaComponent(0.8), gain: min(1.4, c.volume / 100)) { c.sourceTime(Double(($0 - r.minX) / self.pps) + s.visibleStart - s.start) }
                    }
                }
            } else { UIColor.systemRed.withAlphaComponent(0.4).setFill(); cg.fill(r) }
            var tags: [String] = []
            if c.speed != 1 { tags.append(c.speed.formatted(.number.precision(.fractionLength(0...2))) + "×") }
            if c.kind == .video, c.muted { tags.append("🔇") }
            if c.follow { tags.append("◎") }
            label((tags + [c.name]).joined(separator: " "), r, visible, y: r.minY + 3, shade: true)
        }
        // rampas de entrada e saída
        UIColor.black.withAlphaComponent(0.55).setFill()
        if c.fadeIn > 0 { let p = UIBezierPath(); p.move(to: r.origin); p.addLine(to: CGPoint(x: r.minX + CGFloat(c.fadeIn) * pps, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.close(); p.fill() }
        if c.fadeOut > 0 { let p = UIBezierPath(); p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX - CGFloat(c.fadeOut) * pps, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.close(); p.fill() }
        cg.restoreGState()
        if on { outline(cg, r, accent) }
    }
    private func junction(_ cg: CGContext, _ s: FilmProject.Slot, _ j: CGRect, _ accent: UIColor) {
        let on = s.clip.transition.type != "none"
        (on ? accent : UIColor(palette.panel)).setFill(); UIBezierPath(ovalIn: j).fill()
        UIColor.white.withAlphaComponent(on ? 1 : 0.7).setStroke(); let b = UIBezierPath(ovalIn: j); b.lineWidth = 1; b.stroke()
        let sym = UIImage(systemName: on ? "rectangle.on.rectangle" : "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))?.withTintColor(.white, renderingMode: .alwaysOriginal)
        if let sym { sym.draw(at: CGPoint(x: j.midX - sym.size.width / 2, y: j.midY - sym.size.height / 2)) }
    }
    private func wave(_ cg: CGContext, _ w: [Float], _ duration: Double, _ r: CGRect, _ visible: CGRect, _ color: UIColor, gain: Double, _ source: (CGFloat) -> Double) {
        guard duration > 0, !w.isEmpty else { return }
        color.setFill()
        var px = max(r.minX, visible.minX).rounded(.down), rects: [CGRect] = []
        let end = min(r.maxX, visible.maxX)
        while px < end {
            let i = Int(source(px) / duration * Double(w.count)), j = max(i + 1, Int(source(px + 2) / duration * Double(w.count)))
            var m: Float = 0
            for k in max(0, i)..<max(1, min(w.count, j)) where k < w.count { m = max(m, w[k]) }
            let h = max(1, min(1, CGFloat(m) * CGFloat(gain)) * r.height)
            rects.append(CGRect(x: px, y: r.midY - h / 2, width: 1.4, height: h)); px += 2
        }
        cg.fill(rects)
    }
    private func audio(_ cg: CGContext, _ a: FilmAudio, _ r: CGRect, _ on: Bool, _ accent: UIColor, _ visible: CGRect) {
        let c: UIColor = a.kind == .music ? .systemTeal : a.kind == .voice ? .systemOrange : .systemPurple
        cg.saveGState(); box(r).addClip()
        c.withAlphaComponent(0.35).setFill(); cg.fill(r)
        let key = a.mediaID.flatMap { editor.library.file(for: $0) } ?? a.sound.flatMap { URL(string: "sound://" + $0.replacingOccurrences(of: ":", with: "-")) }
        if let key {
            let ed = editor, project = editor.project
            if let (w, d) = FilmStrips.shared.wave(key, { try await project.audioURL(a, ed.library) }) {
                wave(cg, w, d, r.insetBy(dx: 0, dy: 3), visible, c.withAlphaComponent(0.9), gain: min(1.4, a.volume / 100)) { a.offset + Double(($0 - r.minX) / self.pps) }
            }
        } else { UIColor.systemRed.withAlphaComponent(0.4).setFill(); cg.fill(r) }
        label(a.name, r, visible, y: r.minY + 2, shade: true)
        cg.restoreGState()
        if on { outline(cg, r, accent) }
    }
    private func overlay(_ cg: CGContext, _ o: FilmOverlay, _ r: CGRect, _ on: Bool, _ accent: UIColor, _ visible: CGRect) {
        let c: UIColor = o.kind == .text ? .systemIndigo : o.kind == .frame ? .systemBrown : o.kind == .draw ? .systemRed : .systemPink
        c.withAlphaComponent(0.75).setFill(); box(r).fill()
        label(FilmLabels.name(o), r, visible)
        if on { outline(cg, r, accent) }
        let side: CGFloat = on ? 7 : 5
        for k in o.kf {
            let c = CGPoint(x: x(o.start + k.t), y: r.midY), p = UIBezierPath()
            guard c.x < r.maxX + 1 else { continue }
            p.move(to: CGPoint(x: c.x, y: c.y - side)); p.addLine(to: CGPoint(x: c.x + side, y: c.y)); p.addLine(to: CGPoint(x: c.x, y: c.y + side)); p.addLine(to: CGPoint(x: c.x - side, y: c.y)); p.close()
            UIColor.systemYellow.setFill(); p.fill(); UIColor.black.withAlphaComponent(0.6).setStroke(); p.lineWidth = 1; p.stroke()
        }
    }

    // MARK: VoiceOver

    private final class Element: UIAccessibilityElement {
        var act: () -> Void = {}
        override func accessibilityActivate() -> Bool { act(); return true }
    }
    private func buildAccessibility() {
        guard UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning else { accessibilityElements = nil; return }
        func make(_ name: String, _ r: CGRect, _ id: UUID, _ t: Double) -> Element {
            let e = Element(accessibilityContainer: self)
            e.accessibilityLabel = name; e.accessibilityFrameInContainerSpace = r; e.accessibilityTraits = editor.selection.contains(id) ? [.button, .selected] : .button
            e.act = { [weak self] in self?.editor.selection = [id]; self?.editor.seek(t); self?.reload() }
            return e
        }
        var list: [Element] = []
        for s in slots { list.append(make("\(L("Clipe")) \(s.index + 1), \(s.clip.kind == .title ? s.clip.text?.text ?? "" : s.clip.name), \(FilmMath.time(s.length))", frame(s), s.clip.id, s.visibleStart)) }
        for o in editor.project.overlays { list.append(make("\(FilmLabels.name(o)), \(FilmMath.time(o.start))", frame(o), o.id, o.start)) }
        for a in editor.project.audio { list.append(make("\(L("Áudio")), \(a.name), \(FilmMath.time(a.start))", frame(a), a.id, a.start)) }
        accessibilityElements = list
    }
}

private final class FilmTimelineCanvas: UIView {
    weak var host: FilmTimelineView?
    override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:)") }
    override func draw(_ rect: CGRect) { if let cg = UIGraphicsGetCurrentContext(), let host { host.draw(cg, CGRect(origin: frame.origin, size: bounds.size)) } }
}

enum FilmLabels {
    static func name(_ o: FilmOverlay) -> String {
        switch o.kind {
        case .text: o.text.isEmpty ? L("Texto") : o.text.replacingOccurrences(of: "\n", with: " ")
        case .emoji: o.emoji
        case .icon: L("Ícone")
        case .social: L(FilmCatalog.social.first { $0.id == o.social }?.name ?? "Botão de rede social")
        case .shape: FilmNames.label(o.shape, in: FilmNames.shapes)
        case .keys: o.keys
        case .draw: L("Desenho")
        case .frame: FilmNames.label(o.frame, in: FilmNames.frames)
        case .progress: L("Barra de progresso")
        case .cursor: L("Cursor")
        }
    }
}
