import PDFKit
import PhotosUI
import SwiftUI

/// Edição do conteúdo original: mostra os textos e imagens da página e abre cada um no lugar onde está.
@MainActor
final class PageEditor: NSObject, ObservableObject {
    typealias Content = PDFPageContent
    enum Picked { case text(Content.Block?), image(Content.Picture) }
    static let key = NSAttributedString.Key("gcp.look")
    static let sources: [(String, String?)] = [("Sistema", "Sistema"), ("Arial", "Arial"), ("Helvetica", "Helvetica Neue"), ("Times New Roman", "Times New Roman"), ("Georgia", "Georgia"), ("Palatino", "Palatino"), ("Verdana", "Verdana"), ("Trebuchet", "Trebuchet MS"), ("Avenir", "Avenir Next"), ("Courier New", "Courier New"), ("Menlo", "Menlo"), ("Escrita à mão", "Noteworthy")]

    unowned let session: PDFSession
    @Published private(set) var picked: Picked?
    @Published private(set) var look = Content.Look(base: nil, size: 14, rgb: 0)
    @Published private(set) var align = Content.Align.left
    @Published private(set) var busy = false
    @Published var problem: String?
    /// O próximo toque cria um texto.
    @Published var adding = false { didSet { if adding { finish() } } }
    private(set) var on = false
    private var pages: [Int: Content] = [:], loading: Set<Int> = [], raw: PDFRaw?, version = 0
    private var outlines: [Int: CAShapeLayer] = [:]
    private var box: UIView?, page: PDFPage?, content: Content?, place = CGRect.zero, first = NSAttributedString(), firstAlign = Content.Align.left, baseline = CGPoint.zero
    private var watch: [NSKeyValueObservation] = [], moved = false

    init(_ s: PDFSession) { session = s; super.init(); NotificationCenter.default.addObserver(self, selector: #selector(keyboard), name: UIResponder.keyboardDidShowNotification, object: nil) }
    private var view: PDFView { session.view }
    var text: UITextView? { box as? UITextView }
    var fontName: String { guard case .text(let b)? = picked else { return "" }; if let f = look.family { return Self.sources.first { $0.1 == f }?.0 ?? f }; guard let b, let c = content else { return L("Sistema") }; return look.base.map { c.fonts[c.styles[$0].font].title } ?? c.fonts[c.styles[b.runs[0].1].font].title }

    // MARK: Ligar e desligar

    func start() {
        guard !on else { return }; on = true; hook(); load()
    }
    func stop() { guard on else { return }; finish(); on = false; adding = false; watch = []; outlines.values.forEach { $0.removeFromSuperlayer() }; outlines = [:] }
    /// O documento mudou: tudo é relido na próxima vez.
    func reset() { version += 1; pages = [:]; loading = []; raw = nil; outlines.values.forEach { $0.removeFromSuperlayer() }; outlines = [:]; if on { hook(); load() } }
    private var scroll: UIScrollView? { func f(_ v: UIView) -> UIScrollView? { for s in v.subviews { if let s = s as? UIScrollView { return s }; if let s = f(s) { return s } }; return nil }; return f(view) }
    private func hook() {
        watch = []; guard let s = scroll else { return }
        watch = [s.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.layout() } }, s.observe(\.zoomScale) { [weak self] _, _ in MainActor.assumeIsolated { self?.layout() } }, s.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.layout() } }, view.observe(\.bounds) { [weak self] _, _ in MainActor.assumeIsolated { self?.layout() } }]
    }
    private func load() {
        guard on, let d = session.document else { return }
        let want = view.visiblePages.map { d.index(for: $0) }.filter { pages[$0] == nil && !loading.contains($0) }; guard !want.isEmpty else { return }
        loading.formUnion(want); let v = version, info = want.compactMap { i in d.page(at: i).map { (i, $0.bounds(for: .cropBox), $0.rotation) } }
        let bytes: Data
        if raw == nil { do { bytes = try session.data() } catch { problem = error.localizedDescription; return } } else { bytes = Data() }
        let known = raw; busy = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> (PDFRaw?, [Int: Content], Error?) in
                do { let raw = try known ?? PDFRaw(bytes); var o: [Int: Content] = [:]; var bad: Error?; for (i, b, t) in info { do { o[i] = try Content(raw, i, box: b, rotation: t) } catch { bad = error } }; return (raw, o, bad) } catch { return (nil, [:], error) }
            }.value
            guard v == version else { return }
            busy = false; raw = r.0; pages.merge(r.1) { $1 }
            if let e = r.2 { problem = e as? PDFRaw.Failure == .encrypted ? L("Este PDF tem senha. Remova a senha em Ferramentas de PDF para editar o texto.") : e.localizedDescription }
            else if let c = r.1[session.page], c.blocks.isEmpty { Busy.shared.say(c.pictures.isEmpty ? L("Esta página não tem texto. Toque em Novo texto para escrever.") : L("Esta página é uma imagem digitalizada. Use Reconhecer texto para copiar o conteúdo dela.")) }
            layout()
        }
    }
    /// Retângulo da página, como ela aparece, na tela.
    private func screen(_ r: CGRect, _ c: Content, _ p: PDFPage) -> CGRect { view.convert(r.applying(c.layers[0].base.inverted()), from: p) }
    private func inside(_ r: CGRect, _ c: Content, _ p: PDFPage) -> CGRect { view.convert(r, to: p).applying(c.layers[0].base) }
    private func scale(_ c: Content, _ p: PDFPage) -> CGFloat { screen(CGRect(x: 0, y: 0, width: 100, height: 100), c, p).width / 100 }

    /// Contornos do que pode ser editado, sempre alinhados com a rolagem e o zoom.
    func layout() {
        guard on, let d = session.document else { return }
        load(); let seen = Set(view.visiblePages.map { d.index(for: $0) })
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        for (i, l) in outlines where !seen.contains(i) { l.removeFromSuperlayer(); outlines[i] = nil }
        for i in seen {
            guard let c = pages[i], let p = d.page(at: i) else { continue }
            let l = outlines[i] ?? { let l = CAShapeLayer(); l.fillColor = UIColor.systemBlue.withAlphaComponent(0.05).cgColor; l.strokeColor = UIColor.systemBlue.withAlphaComponent(0.55).cgColor; l.lineWidth = 1; view.layer.addSublayer(l); outlines[i] = l; return l }()
            let path = UIBezierPath()
            for b in c.blocks { if case .text(let k?)? = picked, k.id == b.id, content === c { continue }; path.append(UIBezierPath(roundedRect: screen(b.rect, c, p).insetBy(dx: -3, dy: -2), cornerRadius: 3)) }
            for m in c.pictures where !Self.back(m, c) { if case .image(let k)? = picked, k.id == m.id, content === c { continue }; path.append(UIBezierPath(rect: screen(m.rect, c, p))) }
            l.path = path.cgPath
        }
        if let box, let c = content, let p = page { view.bringSubviewToFront(box); if !(box is PictureBox && (box as! PictureBox).live) { arrange(box, c, p) } }
    }
    /// Imagem que cobre a página inteira é fundo, não um elemento.
    private static func back(_ m: Content.Picture, _ c: Content) -> Bool { m.rect.width * m.rect.height > c.size.width * c.size.height * 0.85 }
    private var laid: CGFloat = 0
    private func arrange(_ b: UIView, _ c: Content, _ p: PDFPage) {
        guard let t = b as? UITextView else { b.frame = screen(place, c, p).insetBy(dx: -PictureBox.pad, dy: -PictureBox.pad); return }
        let k = scale(c, p); if abs(k - laid) > 0.001 { let r = t.selectedRange; t.attributedText = dressed(t.attributedText, k); t.selectedRange = r; type(k); laid = k }
        let s = screen(place, c, p), h = t.sizeThatFits(CGSize(width: s.width + 8, height: .greatestFiniteMagnitude)).height
        t.frame = CGRect(x: s.minX - 4, y: s.minY - 4, width: s.width + 8, height: max(h, s.height + 8))
    }

    // MARK: Escolher

    func tap(_ at: CGPoint) {
        if let box, box.frame.insetBy(dx: -8, dy: -8).contains(at) { return }
        let had = picked != nil; finish(); guard problem == nil else { return }
        guard let d = session.document, let p = view.page(for: at, nearest: false), let c = pages[d.index(for: p)] else { return }
        let q = inside(CGRect(origin: at, size: .zero), c, p).origin
        if adding { adding = false; open(nil, c, p, q); return }
        if let b = c.blocks.filter({ $0.rect.insetBy(dx: -5, dy: -5).contains(q) }).min(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) { open(b, c, p, q) }
        else if let m = c.pictures.last(where: { $0.rect.contains(q) && !Self.back($0, c) }) { open(m, c, p) }
        else if had { layout() }
    }
    private func open(_ b: Content.Block?, _ c: Content, _ p: PDFPage, _ q: CGPoint) {
        content = c; page = p; let k = scale(c, p), s = NSMutableAttributedString()
        if let b {
            let em = b.lines[0].size, room = c.room(b), one = b.lines.count == 1
            for (t, st) in b.runs { let style = c.styles[st], f = c.fonts[style.font]; s.append(NSAttributedString(string: t, attributes: [Self.key: Content.Look(base: st, size: style.size, rgb: style.rgb, family: nil, bold: f.bold, italic: f.italic)])) }
            var r = b.rect
            // Texto de uma linha pode crescer para o espaço vazio em volta.
            if one { let more = CGFloat(room) - r.width; switch b.align { case .center: let e = max(0, min(more, r.minX - 12)); r = r.insetBy(dx: -e, dy: 0); case .right: let e = max(0, r.minX - 24); r.origin.x -= e; r.size.width += e; default: r.size.width += max(0, more) } } else { r.size.width += CGFloat(em) * 0.05 }
            place = r; align = b.align; baseline = CGPoint(x: r.minX, y: b.lines[0].y)
        } else {
            let size = c.blocks.min { hypot($0.rect.midX - q.x, $0.rect.midY - q.y) < hypot($1.rect.midX - q.x, $1.rect.midY - q.y) }?.lines[0].size ?? 14
            look = Content.Look(base: nil, size: size, rgb: 0, family: "Sistema"); align = .left
            place = CGRect(x: q.x, y: q.y - CGFloat(size) * 0.6, width: max(120, c.size.width - q.x - 30), height: CGFloat(size) * 1.2); baseline = CGPoint(x: q.x, y: place.maxY - CGFloat(size) * 0.92)
        }
        firstAlign = align
        let t = UITextView(); t.textContainerInset = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4); t.textContainer.lineFragmentPadding = 0; t.isScrollEnabled = false; t.delegate = self; t.allowsEditingTextAttributes = false
        t.smartQuotesType = .no; t.smartDashesType = .no; t.overrideUserInterfaceStyle = .light; t.accessibilityLabel = L("Texto da página")
        t.backgroundColor = b == nil ? .white.withAlphaComponent(0.92) : paper(p, c, b!.rect); t.layer.borderColor = UIColor.systemBlue.cgColor; t.layer.borderWidth = 1.5; t.layer.cornerRadius = 4
        box = t; laid = k; if let l = s.length > 0 ? s.attribute(Self.key, at: 0, effectiveRange: nil) as? Content.Look : nil { look = l }
        t.attributedText = dressed(s, k); first = NSAttributedString(attributedString: t.attributedText); type(k)
        picked = .text(b); view.addSubview(t); layout(); t.becomeFirstResponder()
    }
    /// Cor do papel em volta do texto, para o original não aparecer por baixo.
    private func paper(_ p: PDFPage, _ c: Content, _ r: CGRect) -> UIColor {
        let u = r.applying(c.layers[0].base.inverted()).insetBy(dx: -3, dy: -3); var px = [UInt8](repeating: 255, count: 48 * 48 * 4)
        px.withUnsafeMutableBytes { m in
            guard let x = CGContext(data: m.baseAddress, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 192, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let g = p.pageRef else { return }
            x.setFillColor(UIColor.white.cgColor); x.fill(CGRect(x: 0, y: 0, width: 48, height: 48)); x.scaleBy(x: 48 / u.width, y: 48 / u.height); x.translateBy(x: -u.minX, y: -u.minY); x.drawPDFPage(g)
        }
        var n: [UInt32: Int] = [:]; for i in 0..<(48 * 48) { n[UInt32(px[i * 4]) << 16 | UInt32(px[i * 4 + 1]) << 8 | UInt32(px[i * 4 + 2]), default: 0] += 1 }
        return UIColor(Color(hex: n.max { $0.value < $1.value }?.key ?? 0xffffff))
    }
    private func style(_ l: Content.Look, _ k: CGFloat) -> [NSAttributedString.Key: Any] {
        let par = NSMutableParagraphStyle(); par.alignment = switch align { case .left: .left; case .center: .center; case .right: .right; case .justify: .justified }
        if case .text(let b?)? = picked ?? nil { par.minimumLineHeight = CGFloat(b.leading / b.lines[0].size * l.size) * k; par.maximumLineHeight = par.minimumLineHeight; par.firstLineHeadIndent = CGFloat(max(0, b.indent)) * k }
        return [Self.key: l, .font: Content.font(l, l.base.flatMap { i in content.map { $0.fonts[$0.styles[i].font] } }, CGFloat(l.size) * k), .foregroundColor: UIColor(Color(hex: l.rgb)), .paragraphStyle: par]
    }
    private func dressed(_ s: NSAttributedString, _ k: CGFloat) -> NSAttributedString {
        let o = NSMutableAttributedString(string: s.string)
        s.enumerateAttribute(Self.key, in: NSRange(location: 0, length: s.length)) { v, r, _ in o.setAttributes(style(v as? Content.Look ?? look, k), range: r) }
        return o
    }
    private func type(_ k: CGFloat) { text?.typingAttributes = style(look, k) }

    // MARK: Aparência

    /// Muda o trecho selecionado ou, sem seleção, o texto todo.
    func change(_ f: (inout Content.Look) -> Void) {
        guard let t = text, let c = content, let p = page else { return }
        let k = scale(c, p), sel = t.selectedRange, r = sel.length > 0 ? sel : NSRange(location: 0, length: t.textStorage.length), s = NSMutableAttributedString(attributedString: t.attributedText)
        s.enumerateAttribute(Self.key, in: r) { v, q, _ in var l = v as? Content.Look ?? look; f(&l); s.addAttribute(Self.key, value: l, range: q) }
        f(&look); t.attributedText = dressed(s, k); t.selectedRange = sel; type(k); layout()
    }
    func resize(_ d: Double) { change { $0.size = min(300, max(3, ($0.size + d).rounded())) } }
    func bold() { let on = !look.bold; change { $0.bold = on; $0.refont = true } }
    func italic() { let on = !look.italic; change { $0.italic = on; $0.refont = true } }
    func font(_ f: String?) { change { if f == nil, $0.base != nil { $0.family = nil; $0.refont = false } else { $0.family = f; $0.refont = true } } }
    func paint(_ c: UInt32) { change { $0.rgb = c; $0.recolor = true } }
    func set(_ a: Content.Align) { align = a; change { _ in } }

    // MARK: Gravar

    private func close() { let b = box; box = nil; b?.resignFirstResponder(); b?.removeFromSuperview(); picked = nil; content = nil; page = nil; moved = false; if on { layout() } }
    func cancel() { close() }
    /// Aplica o que está aberto. Nada muda no arquivo até salvar.
    func finish() {
        guard let picked, let c = content else { return }
        do {
            switch picked {
            case .text(let b):
                guard let t = text else { break }; t.unmarkText(); let s = t.attributedText ?? NSAttributedString()
                let empty = s.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if b == nil, empty || s.length == 0 { break }
                if b != nil, s.isEqual(to: first) && align == firstAlign { break }
                if let b, empty { apply(try c.delete(b)); break }
                var runs: [(String, Content.Look)] = []
                s.enumerateAttribute(Self.key, in: NSRange(location: 0, length: s.length)) { v, r, _ in runs.append(((s.string as NSString).substring(with: r), v as? Content.Look ?? look)) }
                apply(try c.write(b, runs, align: align, origin: baseline, width: Double(place.width)))
            case .image(let m): if moved { apply(try c.write(m, rect: place)) }
            }
            close()
        } catch { problem = error.localizedDescription; close() }
    }
    func delete() {
        guard let picked, let c = content else { return }
        do { switch picked { case .text(let b): if let b { apply(try c.delete(b)) }; case .image(let m): apply(try c.write(m, rect: nil)) } } catch { problem = error.localizedDescription }
        close()
    }
    private func apply(_ r: Content.Result) {
        guard session.swap(r.data) else { problem = L("Não foi possível gravar o PDF."); return }
        if let f = r.swapped { Busy.shared.say(L("A fonte {0} não tem todos os caracteres. Usei a mais parecida.", f)) }
    }

    // MARK: Imagens

    private func open(_ m: Content.Picture, _ c: Content, _ p: PDFPage) {
        content = c; page = p; place = m.rect; moved = false
        let b = PictureBox(); b.change = { [weak self, weak b] in guard let self, let b, let c = self.content, let p = self.page else { return }; self.place = self.inside(b.frame.insetBy(dx: PictureBox.pad, dy: PictureBox.pad), c, p).standardized; self.moved = true }
        if let img = snapshot(p, c, m.rect) { b.picture = img }
        box = b; picked = .image(m); view.addSubview(b); layout()
    }
    private func snapshot(_ p: PDFPage, _ c: Content, _ r: CGRect) -> UIImage? {
        guard let g = p.pageRef else { return nil }; let k = min(2, 1400 / max(r.width, r.height)), f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: r.width * k, height: r.height * k), format: f).image { x in x.cgContext.translateBy(x: 0, y: r.height * k); x.cgContext.scaleBy(x: k, y: -k); x.cgContext.translateBy(x: -r.minX, y: -r.minY); x.cgContext.concatenate(c.layers[0].base); x.cgContext.drawPDFPage(g) }
    }
    /// Troca a imagem escolhida ou, sem escolha, põe uma nova no meio da página à vista.
    func use(_ im: UIImage) {
        do {
            if case .image(let m)? = picked, let c = content { apply(try c.write(m, rect: place, image: im)); close(); return }
            finish(); let i = session.page; guard let c = pages[i] else { return }
            let k = min(c.size.width * 0.5 / im.size.width, c.size.height * 0.4 / im.size.height), w = im.size.width * k, h = im.size.height * k
            apply(try c.insert(im, CGRect(x: (c.size.width - w) / 2, y: (c.size.height - h) / 2, width: w, height: h))); Busy.shared.say(L("Imagem inserida. Toque nela para mover ou mudar o tamanho."))
        } catch { problem = error.localizedDescription }
    }
    /// Com o teclado aberto, traz o texto para a parte visível.
    @objc private func keyboard() { guard let t = text, let s = scroll else { return }; let r = view.convert(t.frame, to: s); s.scrollRectToVisible(CGRect(x: r.minX, y: r.minY - 40, width: min(r.width, s.bounds.width), height: min(r.height + 190, s.bounds.height)), animated: true) }
}
extension PageEditor: UITextViewDelegate {
    func textViewDidChange(_ t: UITextView) { layout() }
    func textViewDidChangeSelection(_ t: UITextView) {
        guard t.textStorage.length > 0 else { return }
        let r = t.selectedRange, i = r.length > 0 ? r.location : max(0, r.location - 1)
        if i < t.textStorage.length, let l = t.textStorage.attribute(Self.key, at: i, effectiveRange: nil) as? Content.Look, l != look { Task { self.look = l } }
    }
    func textView(_ t: UITextView, shouldChangeTextIn r: NSRange, replacementText s: String) -> Bool {
        // O texto novo herda a aparência de onde entrou, mesmo colado ou ditado.
        if let c = content, let p = page { type(scale(c, p)) }; return true
    }
}

/// Moldura da imagem: arrastar move, os cantos mudam o tamanho.
final class PictureBox: UIView, UIGestureRecognizerDelegate {
    static let pad: CGFloat = 14
    var change: (() -> Void)?; private(set) var live = false
    var picture: UIImage? { didSet { image.image = picture } }
    private let image = UIImageView(); private var corner = -1, from = CGRect.zero, dots: [CALayer] = []
    override init(frame: CGRect) {
        super.init(frame: frame); addSubview(image); image.alpha = 0.92; image.layer.borderColor = UIColor.systemBlue.cgColor; image.layer.borderWidth = 2
        for _ in 0..<4 { let d = CALayer(); d.backgroundColor = UIColor.white.cgColor; d.borderColor = UIColor.systemBlue.cgColor; d.borderWidth = 3; d.cornerRadius = 9; d.frame.size = CGSize(width: 18, height: 18); layer.addSublayer(d); dots.append(d) }
        let g = UIPanGestureRecognizer(target: self, action: #selector(drag)); g.maximumNumberOfTouches = 1; g.delegate = self; addGestureRecognizer(g); isAccessibilityElement = true; accessibilityLabel = L("Imagem da página")
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        image.frame = bounds.insetBy(dx: Self.pad, dy: Self.pad); let f = image.frame
        CATransaction.begin(); CATransaction.setDisableActions(true); for (d, p) in zip(dots, [CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX, y: f.minY), CGPoint(x: f.minX, y: f.maxY), CGPoint(x: f.maxX, y: f.maxY)]) { d.position = p }; CATransaction.commit()
    }
    func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy o: UIGestureRecognizer) -> Bool { o is UIPanGestureRecognizer }
    @objc private func drag(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: superview)
        switch g.state {
        case .began:
            live = true; from = frame.insetBy(dx: Self.pad, dy: Self.pad); let a = g.location(in: self), s = CGPoint(x: a.x - t.x, y: a.y - t.y)
            let near = dots.enumerated().min { hypot($0.1.position.x - s.x, $0.1.position.y - s.y) < hypot($1.1.position.x - s.x, $1.1.position.y - s.y) }!
            corner = hypot(near.1.position.x - s.x, near.1.position.y - s.y) < 34 ? near.0 : -1
        case .changed:
            var r = from
            if corner < 0 { r = r.offsetBy(dx: t.x, dy: t.y) } else {
                // Mantém a proporção da imagem.
                let left = corner % 2 == 0, up = corner < 2, k = max(20 / min(from.width, from.height), 1 + ((left ? -t.x : t.x) / from.width + (up ? -t.y : t.y) / from.height) / 2), w = from.width * k, h = from.height * k
                r = CGRect(x: left ? from.maxX - w : from.minX, y: up ? from.maxY - h : from.minY, width: w, height: h)
            }
            frame = r.insetBy(dx: -Self.pad, dy: -Self.pad); change?()
        default: live = false
        }
    }
}

/// Barra de aparência do texto ou da imagem escolhida.
struct PageEditBar: View {
    @ObservedObject var e: PageEditor
    @State private var photo: PhotosPickerItem?
    @State private var replacing = false
    @State private var find = ""
    @State private var new = ""
    @Environment(\.palette) private var p
    private static let colors: [UInt32] = [0x000000, 0x5f6673, 0xd92d20, 0xe8780c, 0x1f9d55, 0x1a56db, 0x7c3aed, 0xffffff]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                switch e.picked {
                case .text: text
                case .image:
                    Text("Arraste para mover e puxe os cantos").font(.footnote).foregroundStyle(p.dim).padding(.horizontal, 8)
                    pick("Trocar imagem", "photo.badge.arrow.down"); icon("trash", "Excluir") { e.delete() }; done
                case nil:
                    if e.busy { ProgressView().frame(width: 40, height: 40) }
                    Text(e.adding ? "Toque onde o texto deve começar" : "Toque em um texto ou imagem para editar").font(.footnote).foregroundStyle(p.dim).padding(.horizontal, 8)
                    Button { e.adding.toggle() } label: { Label("Novo texto", systemImage: "character.textbox") }.buttonStyle(.gcp)
                    pick("Inserir imagem", "photo.badge.plus")
                    Button { replacing = true } label: { Label("Substituir", systemImage: "arrow.left.arrow.right") }.buttonStyle(.gcp)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
            .alert("Substituir em todo o PDF", isPresented: $replacing) {
                TextField("Procurar por", text: $find); TextField("Trocar por", text: $new)
                Button("Substituir") { let f = find, n = new; guard !f.isEmpty else { return }; Busy.shared.run("Substituindo…") { let k = try await e.session.replace(f, n); Busy.shared.say(k > 0 ? L("{0} trocas feitas", k) : L("Texto não encontrado neste PDF.")) } }; Button("Cancelar", role: .cancel) {}
            }
            .onChange(of: photo) { guard let photo else { return }; Task { if let d = try? await photo.loadTransferable(type: Data.self), let im = UIImage(data: d) { e.use(im) } else { e.problem = L("Não foi possível abrir esta imagem.") }; self.photo = nil } }
    }
    @ViewBuilder private var text: some View {
        Menu {
            Button("Fonte original") { e.font(nil) }; Divider()
            ForEach(PageEditor.sources, id: \.0) { f in Button(L(f.0)) { e.font(f.1) } }
            Menu("Todas as fontes") { ForEach(UIFont.familyNames.sorted(), id: \.self) { f in Button(f) { e.font(f) } } }
        } label: { HStack(spacing: 5) { Text(verbatim: L(e.fontName)).font(.subheadline.weight(.medium)).lineLimit(1).frame(maxWidth: 150); Image(systemName: "chevron.up.chevron.down").font(.caption2) }.padding(.horizontal, 12).frame(height: 42).background(p.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 12)) }.accessibilityLabel("Fonte")
        icon("minus", "Diminuir letra") { e.resize(-1) }
        Text(verbatim: e.look.size.formatted(.number.precision(.fractionLength(0...1)))).font(.subheadline.monospacedDigit().weight(.semibold)).frame(minWidth: 30)
        icon("plus", "Aumentar letra") { e.resize(1) }
        icon("bold", "Negrito", e.look.bold) { e.bold() }; icon("italic", "Itálico", e.look.italic) { e.italic() }
        Menu {
            ForEach(Self.colors, id: \.self) { c in Button { e.paint(c) } label: { Label { Text(verbatim: "#" + String(format: "%06X", c)) } icon: { FileTag.dot(c, e.look.rgb == c ? "checkmark.circle.fill" : "circle.fill") } } }
        } label: { Circle().fill(Color(hex: e.look.rgb)).frame(width: 24, height: 24).overlay(Circle().stroke(p.text.opacity(0.3), lineWidth: 1)).frame(width: 40, height: 42) }.accessibilityLabel("Cor do texto")
        ColorPicker("Outra cor", selection: Binding(get: { Color(hex: e.look.rgb) }, set: { e.paint($0.hex) }), supportsOpacity: false).labelsHidden()
        Menu { Picker("Alinhamento", selection: Binding(get: { e.align }, set: { e.set($0) })) { Label("Esquerda", systemImage: "text.alignleft").tag(PDFPageContent.Align.left); Label("Centro", systemImage: "text.aligncenter").tag(PDFPageContent.Align.center); Label("Direita", systemImage: "text.alignright").tag(PDFPageContent.Align.right); Label("Justificado", systemImage: "text.justify").tag(PDFPageContent.Align.justify) } }
            label: { Image(systemName: ["left": "text.alignleft", "center": "text.aligncenter", "right": "text.alignright"][e.align.rawValue] ?? "text.justify").font(.system(size: 17, weight: .medium)).frame(width: 42, height: 42) }.accessibilityLabel("Alinhamento")
        icon("trash", "Excluir") { e.delete() }
        Button("Cancelar") { e.cancel() }.buttonStyle(.gcp); done
    }
    private var done: some View { Button("Pronto") { e.finish() }.buttonStyle(.gcpPrimary) }
    private func pick(_ t: String, _ i: String) -> some View { PhotosPicker(selection: $photo, matching: .images) { Label(L(t), systemImage: i) }.buttonStyle(.gcp) }
    private func icon(_ i: String, _ t: String, _ on: Bool = false, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: i).font(.system(size: 17, weight: .medium)).frame(width: 42, height: 42).foregroundStyle(on ? p.background : p.text).background(on ? p.accent : .clear, in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle()) }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(Text(L(t))).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Substituição de texto no PDF inteiro.
enum PDFReplace {
    static func run(_ data: Data, _ find: String, _ new: String) throws -> (data: Data, count: Int) {
        guard let d = PDFDocument(data: data) else { throw PDFRaw.Failure.broken }
        var data = data, count = 0, raw = try PDFRaw(data)
        for i in 0..<d.pageCount {
            guard let p = d.page(at: i) else { continue }
            var skip = 0
            while count < 2000 {
                try Task.checkCancellation()
                let c = try PDFPageContent(raw, i, box: p.bounds(for: .cropBox), rotation: p.rotation)
                // O que já foi trocado não é procurado de novo.
                guard let k = c.blocks.indices.dropFirst(skip).first(where: { c.blocks[$0].runs.map(\.0).joined().range(of: find, options: [.caseInsensitive]) != nil }) else { break }
                skip = k + 1; let b = c.blocks[k], (runs, n) = swap(b, c, find, new); var r = b.rect
                if b.lines.count == 1, b.align != .justify { let more = CGFloat(c.room(b)) - r.width; switch b.align { case .center: let e = max(0, min(more, r.minX - 12)); r = r.insetBy(dx: -e, dy: 0); case .right: let e = max(0, r.minX - 24); r.origin.x -= e; r.size.width += e; default: r.size.width += max(0, more) } }
                data = runs.isEmpty ? try c.delete(b).data : try c.write(b, runs, align: b.align, origin: CGPoint(x: r.minX, y: b.lines[0].y), width: Double(r.width) * 1.005).data
                raw = try PDFRaw(data); count += n; if runs.isEmpty { skip = k }
            }
        }
        return (data, count)
    }
    private static func swap(_ b: PDFPageContent.Block, _ c: PDFPageContent, _ find: String, _ new: String) -> ([(String, PDFPageContent.Look)], Int) {
        let s = NSMutableAttributedString(), key = NSAttributedString.Key("s"); for (t, i) in b.runs { s.append(NSAttributedString(string: t, attributes: [key: i])) }
        var n = 0, at = 0
        while at < s.length { let r = (s.string as NSString).range(of: find, options: .caseInsensitive, range: NSRange(location: at, length: s.length - at)); guard r.location != NSNotFound else { break }
            let i = s.attribute(key, at: r.location, effectiveRange: nil) ?? b.runs[0].1; s.replaceCharacters(in: r, with: NSAttributedString(string: new, attributes: [key: i])); at = r.location + (new as NSString).length; n += 1 }
        var out: [(String, PDFPageContent.Look)] = []; if s.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ([], n) }
        s.enumerateAttribute(key, in: NSRange(location: 0, length: s.length)) { v, r, _ in let i = v as? Int ?? b.runs[0].1, st = c.styles[i], f = c.fonts[st.font]; out.append(((s.string as NSString).substring(with: r), PDFPageContent.Look(base: i, size: st.size, rgb: st.rgb, bold: f.bold, italic: f.italic))) }
        return (out, n)
    }
}
