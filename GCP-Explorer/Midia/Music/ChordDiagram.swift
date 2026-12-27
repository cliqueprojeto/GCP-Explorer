import PDFKit
import SwiftUI
import UIKit

enum ChordInstrument: String, CaseIterable { case guitar, ukulele, cavaquinho, keys
    var name: String { switch self { case .guitar: "Violão / Guitarra"; case .ukulele: "Ukulele"; case .cavaquinho: "Cavaquinho"; case .keys: "Teclado" } }
    var strings: [Int] { switch self { case .ukulele: ChordTheory.ukulele; case .cavaquinho: ChordTheory.cavaquinho; default: ChordTheory.guitar } }
}

/// Desenho único dos diagramas, usado na tela e no PDF.
enum ChordDiagramDrawer {
    static func text(_ s: String, _ size: CGFloat, _ color: UIColor, center: CGPoint, bold: Bool = false) {
        let a = NSAttributedString(string: s, attributes: [.font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .medium), .foregroundColor: color]), b = a.size()
        a.draw(at: CGPoint(x: center.x - b.width / 2, y: center.y - b.height / 2))
    }
    /// Proporção do quadro: 1 × 1,25, com o nome em cima.
    static func draw(_ c: CGContext, _ r: CGRect, name: String, frets: [Int]?, lefty: Bool, ink: UIColor, accent: UIColor, paper: UIColor) {
        UIGraphicsPushContext(c); defer { UIGraphicsPopContext() }
        let u = r.width / 100
        text(name, 15 * u, accent, center: CGPoint(x: r.midX, y: r.minY + 9 * u), bold: true)
        guard var f = frets else { text("?", 30 * u, ink, center: CGPoint(x: r.midX, y: r.midY)); return }
        if lefty { f.reverse() }
        let n = f.count, high = f.max() ?? 0, low = f.filter { $0 > 0 }.min() ?? 1, base = high <= 4 ? 1 : low, rows = max(4, high - base + 1)
        let left = r.minX + 20 * u, right = r.maxX - 12 * u, top = r.minY + 34 * u, bottom = r.minY + 120 * u
        let dx = (right - left) / CGFloat(n - 1), dy = (bottom - top) / CGFloat(rows)
        c.setStrokeColor(ink.withAlphaComponent(0.6).cgColor); c.setLineWidth(1 * u)
        for i in 0..<n { c.move(to: CGPoint(x: left + CGFloat(i) * dx, y: top)); c.addLine(to: CGPoint(x: left + CGFloat(i) * dx, y: bottom)) }
        for i in 0...rows { c.move(to: CGPoint(x: left, y: top + CGFloat(i) * dy)); c.addLine(to: CGPoint(x: right, y: top + CGFloat(i) * dy)) }
        c.strokePath()
        if base == 1 { c.setFillColor(ink.cgColor); c.fill(CGRect(x: left - 0.5 * u, y: top - 3 * u, width: right - left + u, height: 3.5 * u)) }
        // Número da casa de cada linha.
        for i in 0..<rows { text("\(base + i)", 8.5 * u, ink.withAlphaComponent(i == 0 && base > 1 ? 1 : 0.55), center: CGPoint(x: left - 13 * u, y: top + (CGFloat(i) + 0.5) * dy), bold: i == 0 && base > 1) }
        let radius = min(dx, dy) * 0.4, barre = ChordTheory.barre(lefty ? f.reversed() : f)
        c.setFillColor(accent.cgColor)
        if barre > 0 {
            let idx = f.indices.filter { f[$0] >= barre }
            // A pestana vai da primeira à última corda presa na casa dela.
            let on = f.indices.filter { f[$0] == barre }
            if let a = on.first, let b = lefty ? on.last : (idx.last ?? on.last) {
                let y = top + (CGFloat(barre - base) + 0.5) * dy
                c.addPath(UIBezierPath(roundedRect: CGRect(x: left + CGFloat(a) * dx - radius, y: y - radius * 0.8, width: CGFloat(b - a) * dx + 2 * radius, height: radius * 1.6), cornerRadius: radius * 0.8).cgPath); c.fillPath()
            }
        }
        for (i, v) in f.enumerated() {
            let x = left + CGFloat(i) * dx
            if v < 0 { text("×", 11 * u, ink, center: CGPoint(x: x, y: top - 9 * u)) }
            else if v == 0 { c.setStrokeColor(ink.cgColor); c.strokeEllipse(in: CGRect(x: x - 3 * u, y: top - 12 * u, width: 6 * u, height: 6 * u)) }
            else {
                let y = top + (CGFloat(v - base) + 0.5) * dy
                c.setFillColor(accent.cgColor); c.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
                text("\(v)", radius * 1.25, paper, center: CGPoint(x: x, y: y), bold: true)
            }
        }
    }
    static func keyboard(_ c: CGContext, _ r: CGRect, name: String, ink: UIColor, accent: UIColor, paper: UIColor) {
        UIGraphicsPushContext(c); defer { UIGraphicsPopContext() }
        let u = r.width / 100
        text(name, 15 * u, accent, center: CGPoint(x: r.midX, y: r.minY + 9 * u), bold: true)
        guard let s = ChordTheory.parse(name) else { return }
        let white = [0, 2, 4, 5, 7, 9, 11], w = r.width / 7, top = r.minY + 24 * u, h = 62 * u
        for (i, k) in white.enumerated() {
            let q = CGRect(x: r.minX + CGFloat(i) * w, y: top, width: w, height: h)
            c.setFillColor(s.all.contains(k) ? accent.cgColor : UIColor.white.cgColor); c.fill(q)
            c.setStrokeColor(UIColor.darkGray.cgColor); c.setLineWidth(0.8 * u); c.stroke(q)
            if s.all.contains(k) { text(ChordTheory.sharp[k], 9 * u, paper, center: CGPoint(x: q.midX, y: q.maxY - 9 * u), bold: true) }
        }
        for (i, k) in [(0, 1), (1, 3), (3, 6), (4, 8), (5, 10)] {
            let q = CGRect(x: r.minX + CGFloat(i + 1) * w - w * 0.3, y: top, width: w * 0.6, height: h * 0.62)
            c.setFillColor(s.all.contains(k) ? accent.cgColor : UIColor.black.cgColor); c.fill(q)
        }
    }
}

struct ChordDiagramView: View {
    let name: String, frets: [Int]?, lefty: Bool, instrument: ChordInstrument
    @Environment(\.palette) private var p
    var body: some View {
        Canvas { g, size in
            g.withCGContext { c in
                let r = CGRect(origin: .zero, size: size)
                if instrument == .keys { ChordDiagramDrawer.keyboard(c, r, name: name, ink: UIColor(p.text), accent: UIColor(p.accent), paper: UIColor(p.background)) }
                else { ChordDiagramDrawer.draw(c, r, name: name, frets: frets, lefty: lefty, ink: UIColor(p.text), accent: UIColor(p.accent), paper: UIColor(p.background)) }
            }
        }
        .aspectRatio(0.8, contentMode: .fit)
        .accessibilityElement().accessibilityLabel(Text(name)).accessibilityValue(Text((frets ?? []).map { $0 < 0 ? "x" : "\($0)" }.joined(separator: " ")))
    }
}

// MARK: Impressão

struct ChordPrintOptions: Codable, Equatable {
    var paper = "A4", landscape = false, margin = 12.0, font = 13.0, columns = 1, dict = "top", dictSize = 20.0, fit = false, color = true
    static let papers: [(String, String, Double, Double)] = [("A4", "A4", 210, 297), ("A5", "A5", 148, 210), ("A3", "A3", 297, 420), ("Letter", "Carta (Letter)", 215.9, 279.4), ("Legal", "Ofício (Legal)", 215.9, 355.6), ("Tabloid", "Tabloid", 279.4, 431.8)]
    var size: CGSize {
        let f = Self.papers.first { $0.0 == paper } ?? Self.papers[0], k = 72 / 25.4
        return landscape ? CGSize(width: f.3 * k, height: f.2 * k) : CGSize(width: f.2 * k, height: f.3 * k)
    }
}
enum ChordPDF {
    struct Song { let title: String, artist: String, key: String, text: String, chords: [(String, [Int]?)], lefty: Bool, instrument: ChordInstrument }

    static func make(_ s: Song, _ o: ChordPrintOptions) -> Data {
        guard o.fit else { return render(s, o, scale: 1).0 }
        // Reduz até caber em uma folha.
        var lo = 0.25, hi = 1.0
        if render(s, o, scale: 1).1 <= 1 { return render(s, o, scale: 1).0 }
        for _ in 0..<7 { let m = (lo + hi) / 2; if render(s, o, scale: m).1 <= 1 { lo = m } else { hi = m } }
        return render(s, o, scale: lo).0
    }
    private static func render(_ s: Song, _ o: ChordPrintOptions, scale: Double) -> (Data, Int) {
        let mm = 72 / 25.4, size = o.size, m = o.margin * mm, box = CGRect(origin: .zero, size: size).insetBy(dx: m, dy: m)
        let accent = o.color ? UIColor(red: 0.72, green: 0.2, blue: 0.1, alpha: 1) : .black
        let fs = o.font * scale, mono = UIFont.monospacedSystemFont(ofSize: fs, weight: .regular), bold = UIFont.monospacedSystemFont(ofSize: fs, weight: .bold), lh = fs * 1.28
        var pages = 0
        let info = UIGraphicsPDFRendererFormat()
        info.documentInfo = [kCGPDFContextTitle as String: s.title, kCGPDFContextCreator as String: "GCP Explorer"]
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size), format: info).pdfData { ctx in
            var y = box.minY
            func page() { ctx.beginPage(); pages += 1; y = box.minY }
            func line(_ t: String, _ f: UIFont, _ c: UIColor, _ gap: Double) {
                guard !t.isEmpty else { return }
                let a = NSAttributedString(string: t, attributes: [.font: f, .foregroundColor: c]), r = a.boundingRect(with: CGSize(width: box.width, height: 1000), options: .usesLineFragmentOrigin, context: nil)
                a.draw(with: CGRect(x: box.minX, y: y, width: box.width, height: r.height + 2), options: .usesLineFragmentOrigin, context: nil)
                y += r.height + gap
            }
            func dictionary() {
                guard !s.chords.isEmpty else { return }
                let w = o.dictSize * mm * scale, h = w * 1.25, gap = 6 * scale, per = max(1, Int((box.width + gap) / (w + gap)))
                for (i, c) in s.chords.enumerated() {
                    if i % per == 0 { if i > 0 { y += h + gap }; if y + h > box.maxY { page() } }
                    let r = CGRect(x: box.minX + Double(i % per) * (w + gap), y: y, width: w, height: h)
                    if s.instrument == .keys { ChordDiagramDrawer.keyboard(ctx.cgContext, r, name: c.0, ink: .black, accent: accent, paper: .white) }
                    else { ChordDiagramDrawer.draw(ctx.cgContext, r, name: c.0, frets: c.1, lefty: s.lefty, ink: .black, accent: accent, paper: .white) }
                }
                y += h + 10 * scale
            }
            page()
            line(s.title, .systemFont(ofSize: 20 * scale, weight: .bold), .black, 2)
            line(s.artist, .systemFont(ofSize: 12 * scale), .darkGray, 2)
            if !s.key.isEmpty { line(L("Tom") + ": " + s.key, .systemFont(ofSize: 12 * scale, weight: .semibold), accent, 8 * scale) } else { y += 6 * scale }
            if o.dict == "top" { dictionary() }

            let cols = max(1, min(3, o.columns)), gap = 14.0, cw = (box.width - gap * Double(cols - 1)) / Double(cols)
            let width = ("M" as NSString).size(withAttributes: [.font: mono]).width, chars = max(10, Int(cw / width))
            let rows = wrap(ChordTheory.lines(s.text), chars)
            var top = y, col = 0, deepest = y
            for (i, r) in rows.enumerated() {
                // Acorde e verso ficam juntos.
                let need = r.chord && i + 1 < rows.count && !rows[i + 1].chord ? 2 * lh : lh
                if y + need > box.maxY { deepest = box.maxY; col += 1; if col >= cols { page(); top = y; col = 0 } else { y = top } }
                let a = NSMutableAttributedString(string: r.text, attributes: [.font: r.chord ? bold : mono, .foregroundColor: r.chord ? accent : UIColor.black])
                a.draw(at: CGPoint(x: box.minX + Double(col) * (cw + gap), y: y))
                y += lh; deepest = max(deepest, y)
            }
            if o.dict == "bottom" { y = (cols > 1 ? deepest : y) + 10 * scale; dictionary() }
        }
        return (data, pages)
    }
    /// Quebra linhas longas, levando o acorde junto com o pedaço de verso em que ele está.
    static func wrap(_ lines: [String], _ n: Int) -> [(text: String, chord: Bool)] {
        var out: [(String, Bool)] = [], i = 0
        while i < lines.count {
            let isC = ChordTheory.isChordLine(lines[i]), pair = isC && i + 1 < lines.count && !ChordTheory.isChordLine(lines[i + 1])
            var a = Array(lines[i]), b = pair ? Array(lines[i + 1]) : []
            if max(a.count, b.count) <= n { out.append((lines[i], isC)); if pair { out.append((lines[i + 1], false)) } }
            else {
                while !a.isEmpty || !b.isEmpty {
                    var cut = min(n, max(a.count, b.count))
                    if max(a.count, b.count) > n {
                        func ok(_ k: Int) -> Bool { (k >= a.count || a[k] == " " || a[k - 1] == " ") && (k >= b.count || b[k] == " " || b[k - 1] == " ") }
                        if let k = stride(from: n, to: n / 2, by: -1).first(where: ok) { cut = k }
                    }
                    let x = String(a.prefix(cut)), y = String(b.prefix(cut))
                    if !x.trimmingCharacters(in: .whitespaces).isEmpty || !pair { out.append((x, isC)) }
                    if pair { out.append((y, false)) }
                    a = Array(a.dropFirst(cut)); b = Array(b.dropFirst(cut))
                }
            }
            i += pair ? 2 : 1
        }
        return out
    }
}
struct PDFPreview: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView { let v = PDFView(); v.autoScales = true; v.displayMode = .singlePageContinuous; v.backgroundColor = .secondarySystemBackground; return v }
    func updateUIView(_ v: PDFView, context: Context) { if v.document?.dataRepresentation() != data { v.document = PDFDocument(data: data); v.autoScales = true } }
}

struct ChordPrintView: View {
    let song: ChordPDF.Song
    @AppStorage("music.chord.print") private var saved = Data()
    @State private var o = ChordPrintOptions()
    @State private var pdf = Data()
    @State private var share: SharePayload?
    @Environment(\.palette) private var p
    @Environment(\.roomy) private var roomy
    var body: some View {
        NavigationStack {
            let layout = roomy ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                PDFPreview(data: pdf).frame(maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Papel", selection: $o.paper) { ForEach(ChordPrintOptions.papers, id: \.0) { Text(LocalizedStringKey($0.1)).tag($0.0) } }
                        Picker("Orientação", selection: $o.landscape) { Text("Retrato").tag(false); Text("Paisagem").tag(true) }.pickerStyle(.segmented)
                        AdjustSlider("Margens (mm)", value: $o.margin, range: 0...40, neutral: 12)
                        AdjustSlider("Tamanho da letra", value: $o.font, range: 8...28, neutral: 13)
                        Picker("Colunas", selection: $o.columns) { ForEach(1...3, id: \.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
                        Text("Dicionário de acordes").font(.subheadline)
                        ChoiceChips(options: [("top", "No topo"), ("bottom", "No final"), ("none", "Não incluir")], selection: $o.dict)
                        if o.dict != "none" { AdjustSlider("Tamanho dos diagramas (mm)", value: $o.dictSize, range: 12...40, neutral: 20) }
                        Toggle("Caber em uma folha", isOn: $o.fit)
                        Toggle("Acordes coloridos", isOn: $o.color)
                        HStack {
                            Button("Imprimir", systemImage: "printer", action: printIt).buttonStyle(.gcpPrimary)
                            Button("Salvar PDF", systemImage: "square.and.arrow.up", action: export).buttonStyle(.gcp)
                        }
                    }.padding()
                }.frame(maxWidth: roomy ? 340 : .infinity, maxHeight: roomy ? .infinity : 300).background(p.panel)
            }
            .navigationTitle("Imprimir / PDF da cifra").navigationBarTitleDisplayMode(.inline).toolbar { MusicCloseButton() }
        }
        .onAppear { if let v = try? JSONDecoder().decode(ChordPrintOptions.self, from: saved) { o = v }; pdf = ChordPDF.make(song, o) }
        .onChange(of: o) { pdf = ChordPDF.make(song, o); saved = (try? JSONEncoder().encode(o)) ?? Data() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
    }
    private func printIt() {
        let c = UIPrintInteractionController.shared, i = UIPrintInfo.printInfo()
        i.jobName = song.title; i.outputType = o.color ? .general : .grayscale
        c.printInfo = i; c.printingItem = pdf
        c.present(animated: true) { _, _, e in if let e { MediaLibrary.shared.error = e.localizedDescription } }
    }
    private func export() {
        do {
            let d = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            let u = d.appendingPathComponent((song.title.isEmpty ? "cifra" : song.title).replacingOccurrences(of: "/", with: "-") + ".pdf"); try pdf.write(to: u); share = SharePayload(urls: [u])
        } catch { MediaLibrary.shared.error = error.localizedDescription }
    }
}
